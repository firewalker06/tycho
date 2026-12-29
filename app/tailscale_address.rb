# frozen_string_literal: true

require "json"
require "uri"

# Use the operator's optional, read-only Tailscale command.
class TnextTailscaleAddress
  DNS = /\A[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\z/
  attr_reader :host, :dns_name, :https

  def self.detect(command, port)
    status = read(command, ["status", "--self", "--json"])
    return unless status && status["BackendState"] == "Running"

    info = status["Self"]
    info = {} unless info.is_a?(Hash)
    ips = status["TailscaleIPs"]
    ips = info["TailscaleIPs"] unless ips.is_a?(Array) && !ips.empty?
    return unless ips.is_a?(Array)

    addresses = ips.select do |value|
      value.to_s.match?(/\A[0-9]{1,3}(?:\.[0-9]{1,3}){3}\z/) && value.split(".").all? { |part| part.to_i <= 255 }
    end
    ip = addresses.find { |value| value.start_with?("100.") } || addresses.first
    return unless ip

    dns = info["DNSName"].to_s.downcase.delete_suffix(".")
    dns = nil unless dns.match?(DNS)
    serve = read(command, ["serve", "status", "--json"]) if dns && port.positive?
    new(ip, dns, dns && https_port(serve, dns, port))
  end

  def self.read(command, arguments)
    output = IO.popen([command, *arguments], err: File::NULL, &:read)
    return unless $?.success?

    payload = JSON.parse(output)
    payload if payload.is_a?(Hash)
  rescue SystemCallError, IOError, JSON::ParserError
    nil
  end

  def self.https_port(config, dns, port)
    return unless config.is_a?(Hash)

    web = config["Web"]
    tcp = config["TCP"]
    if web.is_a?(Hash) && tcp.is_a?(Hash)
      web.each do |authority, entry|
        name, separator, exposed = authority.rpartition(":")
        next unless separator == ":" && [dns, "${TS_CERT_DOMAIN}"].include?(name)
        next unless exposed.match?(/\A[0-9]{1,5}\z/) && exposed.to_i.between?(1, 65_535)

        tcp_handler = tcp[exposed]
        next unless tcp_handler.is_a?(Hash) && tcp_handler["HTTPS"] == true
        next unless entry.is_a?(Hash) && entry["Handlers"].is_a?(Hash)

        target = entry["Handlers"]["/"]
        next unless target.is_a?(Hash)

        return exposed.to_i if proxy_target?(target["Proxy"].to_s, port)
      end
    end
    foreground = config["Foreground"]
    return unless foreground.is_a?(Hash)

    foreground.each_value do |entry|
      match = https_port(entry, dns, port)
      return match if match
    end
    nil
  end

  def self.proxy_target?(value, port)
    uri = URI.parse(value)
    uri.scheme == "http" && ["127.0.0.1", "localhost"].include?(uri.hostname) &&
      uri.port == port && ["", "/"].include?(uri.path) && !uri.userinfo && !uri.query && !uri.fragment
  rescue URI::InvalidURIError
    false
  end

  def initialize(ip, dns_name, https_port)
    @host = https_port ? "127.0.0.1" : ip
    @dns_name = dns_name
    @https = https_port
  end

  def origin(port)
    return "https://#{@dns_name}#{":#{@https}" unless @https == 443}" if @https

    "http://#{@dns_name || @host}#{":#{port}" unless port == 80}"
  end
end
