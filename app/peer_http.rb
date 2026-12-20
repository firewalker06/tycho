# frozen_string_literal: true

require "json"
require "securerandom"

# Spinel does not bundle Net::HTTP. Use the system HTTP client for TLS and
# HTTP framing. Only the client process reads the bearer, from a private pipe.
class TnextPeerHTTP
  LIMIT = 12 * 1024 * 1024
  CURL = "curl"

  class Error < StandardError; end
  class TimeoutError < Error; end

  Response = Struct.new(:status, :type, :body) do
    def json
      value = JSON.parse(body)
      value.is_a?(Hash) ? value : {}
    rescue JSON::ParserError
      {}
    end
  end

  def initialize(state_dir)
    @state_dir = state_dir
  end

  def request(url, token, method, accept, body, timeout)
    temporary = File.join(@state_dir, "peer-http-#{SecureRandom.hex(12)}")
    Dir.mkdir(temporary, 0o700)
    payload = File.join(temporary, "body")
    output = File.join(temporary, "output")
    args = ["-q", "--config", "-", "--silent", "--include", "--globoff", "--path-as-is",
            "--noproxy", "*", "--proto", "=http,https", "--max-time", timeout,
            "--connect-timeout", "1.5", "--max-filesize", LIMIT.to_s,
            "--header", "Accept: #{accept}"]
    args += method == "HEAD" ? ["--head"] : ["--request", method]
    unless body.empty?
      File.open(payload, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(body) }
      args += ["--header", "Content-Type: application/json", "--data-binary", "@#{payload}"]
    end
    reader, writer = IO.pipe
    File.open(output, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
      process = Process.spawn(CURL, *args, "--url", url, in: reader, out: file, err: File::NULL)
      reader.close
      begin
        writer.write("header = \"Authorization: Bearer #{token}\"\n") unless token.empty?
      ensure
        writer.close
        result = Process.waitpid2(process)[1]
      end
      raise TimeoutError, "The peer request timed out." if result.exitstatus == 28
      raise Error, "Could not reach the peer server." unless result.success?
    end
    parse(File.binread(output, LIMIT + 1))
  rescue SystemCallError, IOError
    raise Error, "Could not reach the peer server."
  ensure
    reader.close if reader && !reader.closed?
    writer.close if writer && !writer.closed?
    if temporary && File.directory?(temporary)
      [payload, output].each { |path| File.unlink(path) if path && File.exist?(path) }
      Dir.rmdir(temporary)
    end
  end

  private

  def parse(raw)
    raise Error, "The peer response is too large." if raw.bytesize > LIMIT

    loop do
      headers, marker, body = raw.partition("\r\n\r\n")
      lines = headers.split("\r\n")
      status = lines.shift.to_s.split(" ")[1].to_i
      raise Error, "Invalid reply from the peer server." if marker.empty? || status < 100 || status > 599

      if status >= 200
        type = lines.find { |line| line.downcase.start_with?("content-type:") }
        return Response.new(status, type.to_s.split(":", 2)[1].to_s.strip, body)
      end
      raw = body
    end
  end
end
