# frozen_string_literal: true

require "uri"
require_relative "tailscale_address"

# Keep the listening address separate from the browser address advertised by a proxy.
class TnextRemoteAddress
  DEFAULT_HOST = "127.0.0.1"
  WILDCARDS = ["0.0.0.0", "::"].freeze
  URL_FORMAT = %r{\Ahttps?://(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(?::[0-9]{1,5})?/?\z}

  attr_reader :host, :server_origin, :public_origin, :protected_access

  def initialize(port, protected_access)
    @protected_access = protected_access
    @host = ENV["TYCHO_HOST"].to_s
    @host = @host[1...-1] if @host.start_with?("[") && @host.end_with?("]")
    advertised = ENV["TYCHO_PUBLIC_URL"].to_s
    command = ENV["TYCHO_TAILSCALE"].to_s
    @tailscale = TnextTailscaleAddress.detect(command, port) if @host.empty? && advertised.empty? && !command.empty?
    @host = (@tailscale && @tailscale.host) || DEFAULT_HOST if @host.empty?
    @public_origin = origin(advertised) unless advertised.empty?
    abort "TYCHO_PUBLIC_URL must be an HTTP or HTTPS origin" if !advertised.empty? && !@public_origin
    abort "Set TYCHO_PUBLIC_URL to an address browsers can open with a wildcard TYCHO_HOST" if
      WILDCARDS.include?(@host) && !@public_origin
  end

  def listening(address)
    port = address[1]
    numeric_host = address[3]
    @server_origin = direct_origin(@host, port)
    @public_origin ||= @tailscale.origin(port) if @tailscale
    @direct = []
    unless WILDCARDS.include?(@host)
      @direct = [@server_origin, direct_origin(numeric_host, port)]
      if ["localhost", DEFAULT_HOST, "::1"].include?(@host)
        @direct << direct_origin("localhost", port)
      end
    end
    @local_bind = loopback?(numeric_host)
    @local_public = @public_origin && loopback?(URI.parse(@public_origin).hostname)
  end

  def ui_url
    (@public_origin || @server_origin) + "/"
  end

  def auth_status
    return "token required" if @protected_access

    warning ? "token recommended" : "local access"
  end

  def warning
    return if @protected_access || (@local_bind && (!@public_origin || @local_public))

    "Set a private token before using Remote UI from another device."
  end

  def transport
    return "Tailscale" if @tailscale
    return "HTTPS proxy" if @public_origin && @public_origin.start_with?("https://")

    "Local"
  end

  def naming
    @tailscale && @tailscale.dns_name ? "MagicDNS" : "Direct URL"
  end

  def verified_origin(headers)
    browser = headers["origin"]
    authority = headers["host"].to_s.downcase
    direct = "http://#{authority}"
    if browser == direct && @direct.include?(direct) && (@protected_access || @local_bind)
      return browser
    end
    return unless @public_origin && browser == @public_origin
    return unless @protected_access || (@local_bind && @local_public)

    # A proxy can preserve its Host header or rewrite it to the known backend.
    browser if browser.split("://", 2).last == authority || @direct.include?(direct)
  end

  private

  def origin(value)
    return unless value.match?(URL_FORMAT)

    uri = URI.parse(value.downcase)
    return unless uri.host && uri.port.between?(1, 65_535) && !WILDCARDS.include?(uri.hostname)

    format_origin(uri.scheme, uri.host, uri.port)
  rescue URI::InvalidURIError
    nil
  end

  def direct_origin(host, port)
    host = "[#{host}]" if host.include?(":")
    format_origin("http", host.downcase, port)
  end

  def format_origin(scheme, host, port)
    default_port = scheme == "https" ? 443 : 80
    port == default_port ? "#{scheme}://#{host}" : "#{scheme}://#{host}:#{port}"
  end

  def loopback?(host)
    host == "localhost" || host == "::1" || host.match?(/\A127(?:\.[0-9]{1,3}){3}\z/)
  end
end
