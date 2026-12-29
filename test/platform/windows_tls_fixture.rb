# frozen_string_literal: true

require "openssl"
require "socket"
require "timeout"
require "tmpdir"

def make_certificate(key, name, serial, authority = nil, signer = key)
  certificate = OpenSSL::X509::Certificate.new
  certificate.version = 2
  certificate.serial = serial
  certificate.subject = OpenSSL::X509::Name.new([["CN", name]])
  certificate.issuer = authority ? authority.subject : certificate.subject
  certificate.public_key = key
  certificate.not_before = Time.now - 60
  certificate.not_after = Time.now + 3600
  extensions = OpenSSL::X509::ExtensionFactory.new(authority || certificate, certificate)
  if authority
    certificate.add_extension(extensions.create_extension("basicConstraints", "CA:FALSE", true))
    certificate.add_extension(extensions.create_extension("keyUsage", "digitalSignature", true))
    certificate.add_extension(extensions.create_extension("extendedKeyUsage", "serverAuth"))
    certificate.add_extension(extensions.create_extension("subjectAltName", "DNS:localhost"))
  else
    certificate.add_extension(extensions.create_extension("basicConstraints", "CA:TRUE", true))
    certificate.add_extension(extensions.create_extension("keyUsage", "keyCertSign", true))
  end
  certificate.sign(signer, OpenSSL::Digest::SHA256.new)
  certificate
end

def receive_request(listener, context, host)
  server = OpenSSL::SSL::SSLServer.new(listener, context)
  begin
    stream = server.accept
  rescue OpenSSL::SSL::SSLError
    return :tls_error
  rescue Errno::ECONNRESET
    # Winsock can report a reset when the client closes after rejecting the certificate.
    return :tcp_reset
  end

  request = [stream.gets, stream.gets, stream.gets, stream.gets]
  expected = ["POST /probe HTTP/1.1\r\n", "Host: #{host}\r\n", "Content-Length: 5\r\n", "\r\n"]
  raise "Unexpected request headers" unless request == expected
  raise "Unexpected request bytes" unless stream.read(5) == [0, 1, 128, 255, 13].pack("C*")

  stream.write("HTTP/1.1 201 Created\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
  :received
ensure
  stream&.close
end

def client_output(command, environment)
  IO.popen(environment, command, err: [:child, :out], unsetenv_others: true) do |child|
    begin
      Timeout.timeout(15) { child.read }
    rescue Timeout::Error
      Process.kill("KILL", child.pid)
      raise "The TLS client did not finish"
    end
  end
end

def check_tls(command, context, root, host, cafile, trusted)
  listener = TCPServer.new("127.0.0.1", 0)
  server = Thread.new { receive_request(listener, context, host) }
  server.report_on_exception = false
  environment = %w[SystemRoot WINDIR PATH].to_h { |name| [name, ENV[name]] }.compact
  environment.merge!("SSL_CERT_FILE" => cafile, "SSL_CERT_DIR" => root, "TMPDIR" => root, "TEMP" => root)
  output = client_output(command + ["https://#{host}:#{listener.addr[1]}/probe"], environment)
  status = $?
  raise "The TLS peer did not finish" unless server.join(5)

  peer = server.value
  if trusted
    raise "Expected verified HTTP 201. Client said #{output.strip}" unless status.success? && output.strip == "201"
    raise "The server did not receive the expected bytes" unless peer == :received
  else
    unless status.exited? && !status.success? && output.match?(/certificate verify failed/i) &&
        [:tls_error, :tcp_reset].include?(peer)
      raise "Expected certificate verification to fail during the handshake. Client said #{output.strip}. Peer: #{peer}"
    end
  end
  peer
ensure
  server&.kill if server&.alive?
  server&.join
  listener&.close
end

abort "Usage: ruby test/platform/windows_tls_fixture.rb CLIENT [CLIENT_SCRIPT]" unless (1..2).cover?(ARGV.size)

Dir.mktmpdir("tnext-verified-tls-") do |root|
  ca_key = OpenSSL::PKey::EC.generate("prime256v1")
  ca = make_certificate(ca_key, "Tycho fixture CA", 1)
  other_key = OpenSSL::PKey::EC.generate("prime256v1")
  other_ca = make_certificate(other_key, "Unrelated fixture CA", 2)
  key = OpenSSL::PKey::EC.generate("prime256v1")
  context = OpenSSL::SSL::SSLContext.new
  context.cert = make_certificate(key, "localhost", 3, ca, ca_key)
  context.key = key
  context.min_version = OpenSSL::SSL::TLS1_2_VERSION

  trusted = File.join(root, "trusted.pem")
  untrusted = File.join(root, "untrusted.pem")
  File.write(trusted, ca.to_pem)
  File.write(untrusted, other_ca.to_pem)
  # Keep the CA files outside the directory used for hashed trust lookups.
  trust_dir = File.join(root, "empty")
  Dir.mkdir(trust_dir)
  check_tls(ARGV, context, trust_dir, "localhost", trusted, true)
  puts "Verified TLS exchanged request bytes and returned HTTP 201"
  peer = check_tls(ARGV, context, trust_dir, "localhost", untrusted, false)
  puts "TLS rejected a certificate from an untrusted CA (peer: #{peer})"
  peer = check_tls(ARGV, context, trust_dir, "127.0.0.1", trusted, false)
  puts "TLS rejected a certificate for the wrong hostname (peer: #{peer})"
end
