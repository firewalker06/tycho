# frozen_string_literal: true

require "json"
require "openssl"
require "securerandom"
require "tmpdir"
require_relative "process_group"

# The host worker keeps both file handles and the signing value for one provider
# attempt. The sandboxed command needs only its temporary files.
class TnextWorkerContinuation
  class Error < StandardError; end

  PATH_ENV = "TNEXT_CONTINUATION_PATH"
  PROOF_ENV = "TNEXT_CONTINUATION_PROOF"
  REQUEST_LIMIT = 512 * 1024
  REPLY_LIMIT = 12 * 1024 * 1024
  TIMEOUT = 10

  def self.local_send?(key)
    ENV["TYCHO_AGENT_KEY"] == key && (ENV.key?(PATH_ENV) || ENV.key?(PROOF_ENV))
  end

  def self.submit(key, body)
    path = ENV[PATH_ENV].to_s
    proof = ENV[PROOF_ENV].to_s
    unless !path.empty? && proof.match?(/\A[0-9a-f]{64}\z/)
      raise Error, "The managed continuation authority is incomplete."
    end

    id = body.fetch("client_request_id")
    expires = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
    packet = frame("request", proof, body.merge("agent_key" => key))
    raise Error, "The continuation request exceeds the size limit." if packet.bytesize > REQUEST_LIMIT

    File.open(path + ".request", File::RDWR) do |request|
      request.binmode
      until request.flock(File::LOCK_EX | File::LOCK_NB)
        wait(expires)
      end
      File.open(path + ".response", "rb") do |response|
        write_frame(request, packet)
        loop do
          reply = verify("response", proof, read_frame(response, REPLY_LIMIT))
          if reply && reply["id"] == id
            raise Error, reply.fetch("error") if reply.key?("error")

            return reply.fetch("result")
          end
          wait(expires)
        end
      end
    end
  rescue SystemCallError, IOError
    raise Error, "The managed continuation channel is unavailable."
  end

  def self.wait(expires)
    if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= expires
      raise Error, "The host worker did not confirm the continuation."
    end
    sleep 0.05
  end

  def initialize
    @proof = SecureRandom.hex(32)
    if TnextProcessGroup.windows?
      create_windows_files
    else
      create_files(File.expand_path(Dir.tmpdir))
    end
  rescue SystemCallError, IOError
    close
    raise
  end

  def environment
    { PATH_ENV => @path, PROOF_ENV => @proof }
  end

  def poll
    packet = TnextWorkerContinuation.read_frame(@request, REQUEST_LIMIT)
    return if !packet || packet == @last_request

    @last_request = packet
    body = TnextWorkerContinuation.verify("request", @proof, packet)
    return unless body && body["client_request_id"].is_a?(String)

    reply = yield body
    packet = TnextWorkerContinuation.frame("response", @proof, reply.merge("id" => body["client_request_id"]))
    TnextWorkerContinuation.write_frame(@response, packet) if packet.bytesize <= REPLY_LIMIT
  rescue SystemCallError, IOError
    # The CLI requires a signed receipt before it can report success.
    nil
  end

  def close
    @request = nil if @request && remove_file(@request, ".request")
    @response = nil if @response && remove_file(@response, ".response")
    return false if @request
    return false if @response

    true
  end

  def self.frame(kind, proof, payload)
    json = JSON.generate(payload)
    OpenSSL::HMAC.hexdigest("SHA256", proof, kind + "\n" + json) + "\n" + json
  end

  def self.verify(kind, proof, packet)
    return unless packet

    mac, separator, json = packet.partition("\n")
    return unless !separator.empty? && mac.bytesize == 64

    expected = OpenSSL::HMAC.hexdigest("SHA256", proof, kind + "\n" + json)
    return unless TnextHost.secure_match?(expected, mac)

    payload = JSON.parse(json.force_encoding(Encoding::UTF_8))
    payload if payload.is_a?(Hash)
  rescue JSON::ParserError
    nil
  end

  def self.read_frame(file, limit)
    file.rewind
    packet = file.read(limit + 1)
    packet if packet && !packet.empty? && packet.bytesize <= limit
  end

  def self.write_frame(file, packet)
    file.rewind
    # The reader accepts a frame only when all its bytes match the signature.
    file.truncate(0)
    file.write(packet)
    file.flush
  end

  private

  def create_windows_files
    %w[TMPDIR TEMP TMP].each do |name|
      return if try_temporary_directory(ENV[name].to_s)
    end
    runtime = begin
      Dir.tmpdir
    rescue ArgumentError, SystemCallError, IOError
      ""
    end
    return if try_temporary_directory(runtime)

    raise IOError, "No usable Windows temporary directory"
  end

  def try_temporary_directory(value)
    return false if value.empty?

    path = File.expand_path(value.tr("\\", "/"))
    return false unless File.directory?(path)

    # Windows file access predicates can succeed even when creation is denied.
    create_files(path)
    true
  rescue ArgumentError, SystemCallError, IOError
    raise unless close

    false
  end

  def create_files(directory)
    @path = File.join(directory, "tnext-continuation-#{SecureRandom.hex(16)}")
    @request = create_file(".request")
    @request.close_on_exec = true
    @request.binmode
    @response = create_file(".response")
    @response.close_on_exec = true
    @response.binmode
  end

  def create_file(suffix)
    File.open(@path + suffix, File::RDWR | File::CREAT | File::EXCL, 0o600)
  end

  def remove_file(file, suffix)
    file.close unless file.closed?
    File.unlink(@path + suffix)
    true
  rescue Errno::ENOENT
    true
  rescue SystemCallError, IOError
    false
  end
end
