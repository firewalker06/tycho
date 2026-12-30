# frozen_string_literal: true

require_relative "connected_servers"
require_relative "remote_address"
require_relative "runtime_config"

class TnextCliClient
  class Error < StandardError
    attr_reader :details

    def initialize(message, details = nil)
      @details = details if details.is_a?(Hash)
      super(message)
    end
  end

  class TimeoutError < Error; end

  def initialize(server)
    state_dir = TnextRuntimeConfig.state_dir
    if server == "local"
      @origin = local_origin
      @token = TnextRuntimeConfig.token(state_dir, ENV["TYCHO_TOKEN_FILE"].to_s)
    else
      @origin, @token = TnextConnectedServers.cli_target(state_dir, server)
    end
    @http = TnextPeerHTTP.new(state_dir)
  end

  def setup
    request("GET", "/setup/summary")
    detailed_setup
  end

  def request(method, path, timeout = "5", body: "")
    response = @http.request(@origin + path, @token, method, "application/json", body, timeout)
    if response.status == 401
      raise Error, "HTTP 401: The host requires a valid token."
    end
    unless response.status.between?(200, 299)
      payload = response.json
      detail = payload["error"]
      if detail.is_a?(String) && !detail.empty?
        raise Error.new("HTTP #{response.status}: #{redact(detail)}", payload["details"])
      end
      raise Error, "The host returned HTTP #{response.status}."
    end
    payload = response.json
    raise Error, "The host did not return a JSON response." if payload.empty?

    payload
  rescue TnextPeerHTTP::TimeoutError
    raise TimeoutError, "The request to the host timed out."
  rescue TnextPeerHTTP::Error
    raise Error, "Could not reach the host. Check the address and that curl is available."
  end

  def redact(message)
    @token.empty? ? message : message.gsub(@token, "[redacted]")
  end

  private

  def detailed_setup
    setup = request("GET", "/setup", "30")["setup"]
    raise Error, "The host did not return setup diagnostics." unless setup.is_a?(Hash)

    setup
  rescue TimeoutError
    raise Error, "The host responded to the setup summary. Detailed setup diagnostics timed out."
  end

  def local_origin
    port = ENV.fetch("TYCHO_PORT", TnextRuntimeConfig::DEFAULT_PORT)
    unless TnextRuntimeConfig.valid_port?(port) && port.to_i.positive?
      raise Error, "Set TYCHO_PORT to the running host's port (1–65535)."
    end

    host = ENV["TYCHO_HOST"].to_s
    host = host[1...-1] if host.start_with?("[") && host.end_with?("]")
    host = TnextRemoteAddress::DEFAULT_HOST if host.empty? || host == "0.0.0.0"
    host = "::1" if host == "::"
    host = "[#{host}]" if host.include?(":")
    url = "http://#{host}:#{port.to_i}"
    raise Error, "Set TYCHO_HOST to the running host's address." unless url.match?(TnextRemoteAddress::URL_FORMAT)

    url
  end
end
