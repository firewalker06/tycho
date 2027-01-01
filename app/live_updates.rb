# frozen_string_literal: true

require "digest"
require "json"
require "securerandom"
require_relative "local_state"

# A single host loop multiplexes read-only streams and ordinary HTTP requests.
# Workers publish through SQLite.
class TnextLiveUpdates
  PROTOCOL = "tycho-streams"
  KEY_SUFFIX = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
  TICKET_SECONDS = 20
  SAMPLE_SECONDS = 0.25
  PING_SECONDS = 20
  MAX_STREAMS = 16 # The host has one listening address.
  Stream = Struct.new(:input, :output, :revision, :ping_at, :heard_pong, :closing, :write_by)

  def initialize(address, state_dir)
    @address = address
    @state = TnextLocalState.new(state_dir)
    # HMAC-SHA256 uses a 64-byte block. The 32-byte key needs zero padding.
    key = SecureRandom.bytes(32).bytes + Array.new(32, 0)
    @ticket_inner = key.map { |byte| byte ^ 0x36 }.pack("C*")
    @ticket_outer = key.map { |byte| byte ^ 0x5c }.pack("C*")
    @streams = {}
    @revision = nil
    @previous = nil
    @sample_at = 0
  end

  def ticket(client, request)
    origin = @address.verified_origin(request.headers)
    return 403 unless origin

    expires = Time.now.to_i + TICKET_SECONDS
    value = "#{expires}.#{signature(origin, expires)}"
    TnextHost.write_response(client, 200, TnextHost::JSON_TYPE, JSON.generate({ "ticket" => value }),
      false, "Cache-Control: no-store\r\n")
    200
  end

  def upgrade(client, request)
    origin = @address.verified_origin(request.headers)
    return 403 unless origin

    headers = request.headers
    protocols = header_tokens(headers, "sec-websocket-protocol")
    return 401 unless valid_ticket?(origin, protocols)

    key = headers["sec-websocket-key"].to_s
    valid = request.method == "GET" && headers["upgrade"].to_s.downcase == "websocket" &&
      header_tokens(headers, "connection").map(&:downcase).include?("upgrade") &&
      headers["sec-websocket-version"] == "13" && key.match?(/\A[A-Za-z0-9+\/]{22}==\z/) &&
      !headers.key?("transfer-encoding") && [nil, "0"].include?(headers["content-length"]) && request.body_prefix.empty?
    return 400 unless valid
    return 429 if @streams.length >= MAX_STREAMS

    accept = Digest::SHA1.base64digest(key + KEY_SUFFIX)
    response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" \
      "Sec-WebSocket-Accept: #{accept}\r\nSec-WebSocket-Protocol: #{PROTOCOL}\r\n\r\n"
    now = monotonic
    return 400 unless TnextHost.write_bytes(client, response, now + TnextHost::RESPONSE_TIMEOUT)

    @streams[client] = Stream.new(+"".b, +"".b, nil, now + PING_SECONDS, true, false, nil)
    101
  end

  def wait(listener)
    if @streams.empty?
      @sample_at = 0
      @previous = nil
      return IO.select([listener], nil, nil, SAMPLE_SECONDS) ? listener.accept : nil
    end

    ready = IO.select([listener] + @streams.keys, nil, nil, SAMPLE_SECONDS)
    readable = ready ? ready[0] : []
    now = monotonic
    sample(now) if now >= @sample_at
    @streams.keys.each do |socket|
      service(socket, readable.include?(socket), now)
    end
    readable.include?(listener) ? listener.accept : nil
  end

  private

  def header_tokens(headers, name)
    headers[name].to_s.split(",").map(&:strip)
  end

  def signature(origin, expires)
    inner = Digest::SHA256.digest(@ticket_inner + "#{origin}\n#{expires}")
    Digest::SHA256.hexdigest(@ticket_outer + inner)
  end

  def valid_ticket?(origin, protocols)
    return false unless protocols.include?(PROTOCOL)

    token = protocols.find { |value| value.start_with?("ticket.") }
    expires, mac = token.to_s.delete_prefix("ticket.").split(".", 2)
    return false unless expires.to_s.match?(/\A[0-9]{1,12}\z/) && mac.to_s.match?(/\A[0-9a-f]{64}\z/)
    return false if expires.to_i < Time.now.to_i

    TnextHost.secure_match?(mac, signature(origin, expires))
  end

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def sample(now)
    @sample_at = now + SAMPLE_SECONDS
    catalog = @state.revisions(%w[settings agent agent-read focus removed-attachment])
    schedules = @state.revisions(%w[schedule scheduler])
    archive = @state.revisions(%w[settings archive])
    return if @previous == [catalog, schedules, archive]

    @previous = [catalog, schedules, archive]
    @revision = {
      "catalog" => Digest::SHA256.hexdigest(JSON.generate(catalog)),
      "archive" => Digest::SHA256.hexdigest(JSON.generate(archive)),
      "schedules" => Digest::SHA256.hexdigest(JSON.generate(schedules))
    }
  rescue SystemCallError, IOError
    @revision = nil
    @previous = nil
  end

  def service(socket, readable, now)
    stream = @streams.fetch(socket)
    if readable && !stream.closing
      data = socket.read_nonblock(512, exception: false)
      return disconnect(socket) if data.nil? || data == ""
      if data.is_a?(String)
        stream.input = stream.input + data
        consume(stream, now)
      end
    end
    if !stream.closing && now >= stream.ping_at
      return disconnect(socket) unless stream.heard_pong && stream.output.empty?

      enqueue(stream, frame(9, "".b), now)
      stream.heard_pong = false
      stream.ping_at = now + PING_SECONDS
    end
    if !stream.closing && stream.output.empty? && @revision && @revision != stream.revision
      json = JSON.generate(@revision)
      enqueue(stream, frame(1, %(<turbo-stream action="tycho_state" target="tycho-live-state"><template>#{json}</template></turbo-stream>)), now)
      stream.revision = @revision
    end
    flush(socket, stream, now)
  rescue SystemCallError, IOError
    disconnect(socket)
  end

  def consume(stream, now)
    while stream.input.bytesize >= 2 && !stream.closing
      first = stream.input.getbyte(0)
      second = stream.input.getbyte(1)
      opcode = first & 15
      length = second & 127
      if first < 136 || first > 138 || second < 128 || length > 125
        # The browser may send only close, ping and pong on this read-only stream.
        return close_frame(stream, [first == 129 || first == 130 ? 1008 : 1002].pack("n"), now)
      end
      return if stream.input.bytesize < 6 + length

      mask = stream.input.byteslice(2, 4)
      payload = stream.input.byteslice(6, length)
      stream.input = stream.input.byteslice(6 + length, stream.input.bytesize)
      if opcode == 8
        close_frame(stream, [1000].pack("n"), now)
      elsif opcode == 9
        if stream.output.bytesize > 1024
          close_frame(stream, [1008].pack("n"), now)
        else
          bytes = []
          length.times { |i| bytes << (payload.getbyte(i) ^ mask.getbyte(i % 4)) }
          enqueue(stream, frame(10, bytes.pack("C*")), now)
        end
      elsif length.zero?
        stream.heard_pong = true
      end
    end
  end

  def close_frame(stream, payload, now)
    stream.closing = true
    enqueue(stream, frame(8, payload), now)
  end

  def frame(opcode, payload)
    size = payload.bytesize
    # Pack the header and payload together to keep the extended length binary.
    header = size < 126 ? [128 | opcode, size] : [128 | opcode, 126, size >> 8, size & 255]
    (header + payload.bytes).pack("C*")
  end

  def enqueue(stream, bytes, now)
    stream.write_by = now + TnextHost::RESPONSE_TIMEOUT if stream.output.empty?
    # Spinel's mutable append on a struct field loses bytes after a NUL.
    stream.output = stream.output + bytes
  end

  def flush(socket, stream, now)
    unless stream.output.empty?
      return disconnect(socket) if now >= stream.write_by

      # Use a binary String for the socket write. Extended frame lengths contain a NUL.
      chunk = +"".b
      chunk << stream.output.byteslice(0, stream.output.bytesize)
      count = socket.write_nonblock(chunk, exception: false)
      if count.is_a?(Integer)
        return disconnect(socket) if count.zero?

        stream.output = stream.output.byteslice(count, stream.output.bytesize)
      end
    end
    disconnect(socket) if stream.closing && stream.output.empty?
  end

  def disconnect(socket)
    @streams.delete(socket)
    socket.close
  end
end
