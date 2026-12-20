# frozen_string_literal: true

require "openssl"
require "socket"
require "base64"
require "securerandom"
require "json"
require "uri"

# The browser owns the subscription key. The provider receives only ciphertext.
module TnextWebPush
  CURVE = "prime256v1"
  PROVIDER_HOSTS = %w[fcm.googleapis.com updates.push.services.mozilla.com web.push.apple.com].freeze
  VAPID_HEADER = "eyJ0eXAiOiJKV1QiLCJhbGciOiJFUzI1NiJ9"
  RECORD_SIZE = 4096

  def self.encode(bytes)
    Base64.urlsafe_encode64(bytes, padding: false)
  end

  def self.decode(value)
    Base64.urlsafe_decode64(value)
  end

  def self.public_bytes(key)
    if RUBY_ENGINE == "spinel"
      key.public_key_bytes
    else
      key.public_key.to_octet_string(:uncompressed)
    end
  end

  def self.private_key(bytes)
    if RUBY_ENGINE == "spinel"
      OpenSSL::PKey::EC.from_private_bytes(CURVE, bytes)
    else
      # SEC 1 ECPrivateKey with a 32-byte scalar and the prime256v1 named curve.
      der = ["30310201010420"].pack("H*") + bytes + ["a00a06082a8648ce3d030107"].pack("H*")
      OpenSSL::PKey.read(der)
    end
  end

  def self.generate
    key = OpenSSL::PKey::EC.generate(CURVE)
    bytes = if RUBY_ENGINE == "spinel"
      key.private_key_bytes
    else
      key.private_key.to_s(2).rjust(32, "\0")
    end
    { "public_key" => encode(public_bytes(key)), "private_key" => encode(bytes) }
  end

  def self.origin(uri)
    uri.port == 443 ? "https://#{uri.host}" : "https://#{uri.host}:#{uri.port}"
  end

  def self.endpoint(value, relay)
    return nil unless value.is_a?(String) && value.bytesize.between?(1, 4096)

    uri = URI.parse(value)
    return nil unless uri.scheme == "https" && uri.host && !uri.userinfo && !uri.fragment && uri.path.start_with?("/")
    if relay.empty?
      host = uri.host.downcase
      return nil unless uri.port == 443 && (PROVIDER_HOSTS.include?(host) ||
        host.end_with?(".push.apple.com", ".notify.windows.com", ".push.services.mozilla.com"))
    else
      return nil unless origin(uri) == relay
    end
    uri
  rescue URI::InvalidURIError
    nil
  end

  def self.sign(key, unsigned)
    if RUBY_ENGINE == "spinel"
      key.sign_raw("SHA256", unsigned)
    else
      signature = key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest(unsigned))
      OpenSSL::ASN1.decode(signature).value.map { |component| component.value.to_s(2).rjust(32, "\0") }.join
    end
  end

  def self.authorization(uri, keys, subject)
    claims = JSON.generate({ "aud" => origin(uri), "exp" => Time.now.to_i + 43_200, "sub" => subject })
    unsigned = VAPID_HEADER + "." + encode(claims)
    signature = sign(private_key(decode(keys.fetch("private_key"))), unsigned)
    "vapid t=#{unsigned}.#{encode(signature)}, k=#{keys.fetch("public_key")}"
  end

  # Each Web Push derivation fits in one SHA-256 output block.
  def self.derive(key, salt, info, size)
    prk = OpenSSL::HMAC.digest("SHA256", salt, key)
    OpenSSL::HMAC.digest("SHA256", prk, info + "\x01").byteslice(0, size)
  end

  def self.encrypt(message, client_public, client_auth)
    raise ArgumentError, "Push payload is too large" if message.bytesize > 3993

    key = OpenSSL::PKey::EC.generate(CURVE)
    sender_public = public_bytes(key)
    shared = if RUBY_ENGINE == "spinel"
      key.dh_compute_key(client_public)
    else
      group = OpenSSL::PKey::EC::Group.new(CURVE)
      key.dh_compute_key(OpenSSL::PKey::EC::Point.new(group, OpenSSL::BN.new(client_public, 2)))
    end
    salt = SecureRandom.random_bytes(16)
    ikm = derive(shared, client_auth, "WebPush: info\0".b + client_public + sender_public, 32)
    cipher = OpenSSL::Cipher.new("aes-128-gcm")
    cipher.encrypt
    cipher.key = derive(ikm, salt, "Content-Encoding: aes128gcm\0", 16)
    cipher.iv = derive(ikm, salt, "Content-Encoding: nonce\0", 12)
    header = salt + [RECORD_SIZE, sender_public.bytesize].pack("NC") + sender_public
    header + cipher.update(message.b + "\x02") + cipher.final + cipher.auth_tag
  end

  def self.deliver(uri, keys, subject, subscription, payload, urgency, ttl)
    encrypted = encrypt(JSON.generate(payload), decode(subscription.fetch("p256dh")), decode(subscription.fetch("auth")))
    host = uri.port == 443 ? uri.host : "#{uri.host}:#{uri.port}"
    headers = [
      "POST #{uri.request_uri} HTTP/1.1", "Host: #{host}", "Connection: close",
      "Authorization: #{authorization(uri, keys, subject)}", "TTL: #{ttl}", "Urgency: #{urgency}",
      "Content-Encoding: aes128gcm", "Content-Type: application/octet-stream", "Content-Length: #{encrypted.bytesize}"
    ]
    post(uri, headers.join("\r\n").b + "\r\n\r\n".b + encrypted)
  end

  # This transport needs a status code only. The TLS implementation checks
  # both the provider certificate chain and its hostname.
  def self.post(uri, bytes)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 4
    socket = connect(uri.host, uri.port, deadline)
    context = OpenSSL::SSL::SSLContext.new
    context.set_params
    ssl = OpenSSL::SSL::SSLSocket.new(socket, context)
    ssl.hostname = uri.host
    loop do
      result = ssl.connect_nonblock(exception: false)
      break unless result.is_a?(Symbol)

      wait(socket, result, deadline)
    end

    offset = 0
    while offset < bytes.bytesize
      result = ssl.write_nonblock(bytes.byteslice(offset, bytes.bytesize - offset), exception: false)
      if result.is_a?(Integer) && result > 0
        offset += result
      else
        wait(socket, result, deadline)
      end
    end

    line = +"".b
    until line.include?("\r\n")
      data = ssl.read_nonblock(256, exception: false)
      if data.is_a?(String) && !data.empty?
        line << data
        raise IOError, "Invalid push provider reply" if line.bytesize > 1024
      else
        wait(socket, data, deadline)
      end
    end
    status = /\AHTTP\/1\.[01] ([1-5][0-9]{2})(?: |\r\n)/.match(line)
    raise IOError, "Invalid push provider status" unless status

    status[1].to_i
  ensure
    ssl.sysclose if ssl
    socket.close if socket && !socket.closed?
  end

  def self.connect(host, port, deadline)
    if RUBY_ENGINE == "spinel"
      socket = Socket.new(Socket::AF_INET, Socket::SOCK_STREAM, 0)
      begin
        socket.connect_nonblock(host, port)
      rescue IO::WaitWritable
        wait(socket, :wait_writable, deadline)
        begin
          socket.connect_nonblock(host, port)
        rescue Errno::EISCONN
          # A successful connection completed while the socket became writable.
        end
      end
      socket
    else
      Socket.tcp(host, port, connect_timeout: 4)
    end
  rescue StandardError
    socket.close if socket
    raise
  end

  def self.wait(socket, interest, deadline)
    remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
    raise IOError, "Push connection timed out" if remaining <= 0

    readiness = if interest == :wait_readable
      IO.select([socket], nil, nil, remaining)
    elsif interest == :wait_writable
      IO.select(nil, [socket], nil, remaining)
    end
    raise IOError, "Push provider did not respond" unless readiness
  end
end
