# frozen_string_literal: true

require_relative "lifecycle_host"

class ProfileHost < LifecycleHost
  def connect_live
    ticket = api("/live/ticket", {}, origin: origin).fetch("ticket")
    uri = URI(origin)
    socket = TCPSocket.new(uri.host, uri.port)
    socket.write(["GET /live HTTP/1.1", "Host: #{uri.host}:#{uri.port}", "Origin: #{origin}",
                  "Upgrade: websocket", "Connection: Upgrade", "Sec-WebSocket-Version: 13",
                  "Sec-WebSocket-Key: #{SecureRandom.base64(16)}",
                  "Sec-WebSocket-Protocol: tycho-streams, ticket.#{ticket}", "", ""].join("\r\n"))
    Timeout.timeout(5) do
      headers = socket.gets("\r\n\r\n")
      raise "Live upgrade failed" unless headers&.start_with?("HTTP/1.1 101 ") && headers.end_with?("\r\n\r\n")
    end
    socket
  end

  def live_update(socket)
    Timeout.timeout(5) do
      kind, size = socket.read(2).unpack("CC")
      raise "Expected a text frame" unless kind == 0x81

      size = socket.read(2).unpack1("n") if size == 126
      socket.read(size)
    end
  end
end
