# frozen_string_literal: true

require "cgi"
require "io/wait"
require "json"
require "openssl"
require "securerandom"
require "websocket/driver"

module HQ
  class RemoteLiveStream
    PROTOCOL = "tycho-streams"
    CONNECTION_LIMIT = 64
    PER_ADDRESS_LIMIT = 16
    SNAPSHOT_INTERVAL = 0.25
    PING_INTERVAL = 20

    def initialize(logger:)
      @logger = logger
      @secret = SecureRandom.bytes(32)
      @mutex = Mutex.new
      @clients = {}
      @snapshot = nil
    end

    def ticket(origin)
      expires = Time.now.to_i + 20
      "#{expires}.#{signature(origin, expires)}"
    end

    def authorized?(origin, protocols)
      return false unless protocols.include?(PROTOCOL)

      token = protocols.find { |protocol| protocol.start_with?("ticket.") }
      expires, digest = token.to_s.delete_prefix("ticket.").split(".", 2)
      return false unless expires&.match?(/\A\d{1,12}\z/) && digest&.match?(/\A[0-9a-f]{64}\z/)
      return false if expires.to_i < Time.now.to_i

      OpenSSL.fixed_length_secure_compare(digest, signature(origin, expires))
    end

    def attach(client, address, env)
      @mutex.synchronize do
        return false if @closing || @clients.size >= CONNECTION_LIMIT || @clients.values.count(address) >= PER_ADDRESS_LIMIT

        @clients[client] = address
        Thread.new do
          begin
            serve(client, env)
          rescue IOError, SystemCallError
            nil
          rescue StandardError => e
            @logger.warn("RemoteStreams") { "Stream connection failed: #{e.class}" }
          ensure
            client.close unless client.closed?
            @mutex.synchronize { @clients.delete(client) }
          end
        end
      end
      true
    end

    def start(&load_snapshot)
      @producer = Thread.new do
        until @closing
          begin
            if @mutex.synchronize { @clients.any? }
              snapshot = load_snapshot.call
              @mutex.synchronize { @snapshot = snapshot }
            end
          rescue StandardError => e
            @logger.warn("RemoteStreams") { "Snapshot failed: #{e.class}" }
            @mutex.synchronize { @snapshot = nil }
          end
          sleep(SNAPSHOT_INTERVAL)
        end
      end
    end

    def close
      @mutex.synchronize do
        @closing = true
        @clients.each_key { |client| client.close unless client.closed? }
      end
      @producer&.join(1)
    end

    private

    def signature(origin, expires)
      OpenSSL::HMAC.hexdigest("SHA256", @secret, "#{origin}\n#{expires}")
    end

    # Driver.rack only needs the already parsed headers and a write adapter.
    # Each socket has its own bounded write path and never occupies an HTTP slot.
    SocketAdapter = Struct.new(:io, :env) do
      def write(bytes)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
        until bytes.empty?
          written = io.write_nonblock(bytes, exception: false)
          if written == :wait_writable
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            raise IOError, "Stream write timed out" unless remaining.positive? && io.wait_writable(remaining)
          else
            bytes = bytes.byteslice(written..)
          end
        end
      end
    end

    def serve(client, env)
      driver = WebSocket::Driver.rack(SocketAdapter.new(client, env), protocols: [PROTOCOL], max_length: 1024)
      driver.on(:message) { driver.close("Read-only stream", 1008) }
      return unless driver.start

      previous = nil
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      ping_at = now + PING_INTERVAL
      heard_pong = true
      until @closing || driver.ready_state != 1
        current = @mutex.synchronize { @snapshot }
        break if previous && !current

        if current && current != previous
          changes = current.reject { |key, value| previous && previous[key] == value }
          driver.text(stream_message(changes))
          previous = current
        end
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if now >= ping_at
          break unless heard_pong

          heard_pong = false
          driver.ping("tycho") { heard_pong = true }
          ping_at = now + PING_INTERVAL
        end
        next unless client.wait_readable(SNAPSHOT_INTERVAL)

        bytes = client.read_nonblock(4096, exception: false)
        break unless bytes

        driver.parse(bytes) unless bytes == :wait_readable
      end
    end

    def stream_message(changes)
      data = CGI.escapeHTML(JSON.generate(changes))
      %(<turbo-stream action="tycho_state" target="tycho-live-state"><template>#{data}</template></turbo-stream>)
    end
  end
end
