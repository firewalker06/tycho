# frozen_string_literal: true

require "openssl"
require "socket"

listener = TCPServer.new("127.0.0.1", 0)
client = TCPSocket.new("127.0.0.1", listener.addr[1])
peer = listener.accept
tls = OpenSSL::SSL::SSLSocket.new(client)

begin
  status = tls.connect_nonblock(exception: false)
  unless status == :wait_readable || status == :wait_writable
    raise "Expected the local TLS client to wait for its peer"
  end
  puts "OpenSSL and Winsock link probe passed"
ensure
  tls.sysclose
  peer.close
  client.close
  listener.close
end
