# frozen_string_literal: true

require_relative "cli_client"

module TnextCliServers
  COMMANDS = { "login" => "KEY", "logout" => "KEY", "status" => "[KEY]", "verify" => "KEY" }.freeze
  HELP = <<~TEXT
    Usage: tycho-next server login KEY [--json]
           tycho-next server logout KEY [--json]
           tycho-next server status [KEY] [--json]
           tycho-next server verify KEY [--json]
    Run against the local host. Login reads a token from standard input and verifies it before saving.
  TEXT

  def self.run(args)
    return puts(HELP) if args.empty? || (args.size == 1 && TnextCLI::HELP_FLAGS.include?(args[0]))

    json = TnextCLI.json_requested?(args)
    action, *arguments = args
    if action == "migrate"
      raise TnextCLI::UsageError, "Use server login KEY to save a verified token. See docs/CLI.md for migration."
    end
    syntax = COMMANDS[action]
    raise TnextCLI::UsageError, "Unknown server command. Use server --help." unless syntax

    usage = "Usage: tycho-next server #{action} #{syntax} [--json]"
    return puts(usage) if arguments.size == 1 && TnextCLI::HELP_FLAGS.include?(arguments[0])
    if action == "login" && arguments.include?("--no-verify")
      raise TnextCLI::UsageError, "Login requires verification. Run server login KEY when the peer is available."
    end

    keys = []
    TnextCLI.parse(arguments, %w[--json], positional: keys)
    raise TnextCLI::UsageError, usage if keys.size > 1 || (keys.empty? && action != "status")

    key = keys.first
    if key && (!key.ascii_only? || !key.match?(TnextConnectedServers::KEY) || key == "local")
      raise TnextCLI::UsageError, "Choose a remote server key. Use server status to list keys."
    end

    client = TnextCliClient.new("local")
    result, message = execute(client, action, key)
    puts(json ? JSON.generate(result) : message)
    nil
  rescue TnextCLI::UsageError => error
    TnextCLI.failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    TnextCLI.failure(error, json, 1)
  end

  def self.execute(client, action, key)
    path = "/servers/#{key}/credentials"
    case action
    when "login"
      raise TnextCliClient::Error, "Supply the token through a private file or a pipe." if $stdin.tty?

      input = $stdin.read(4099).to_s.b
      raise TnextCliClient::Error, "Enter one valid remote token." if input.bytesize > 4098

      token = TnextConnectedServers.token(input)
      result = client.request("POST", path, "10", body: JSON.generate({ "token" => token }))
      server = result["server"]
      unless server.is_a?(Hash) && server["key"] == key && server["auth_configured"] == true
        raise TnextCliClient::Error, "The host did not confirm the saved credential."
      end

      [{ "stored" => true, "key" => key }, "Stored verified credential for #{key}."]
    when "logout"
      result = client.request("DELETE", path)
      server = metadata(result["server"], key)
      removed = result["removed"]
      unless removed == true || removed == false
        raise TnextCliClient::Error, "The host did not confirm the logout result."
      end

      message = removed ? "Removed saved credential for #{key}." : "No saved credential for #{key}."
      message += " Environment credential: #{server.fetch('state')}." if server["source"] == "external"
      [{ "removed" => removed, "server" => server }, message]
    when "verify"
      result = client.request("POST", "#{path}/verify", "10")
      raise TnextCliClient::Error, "The host did not confirm verification." unless result["verified"] == true

      server = metadata(result["server"], key)
      [{ "verified" => true, "server" => server }, "Verified #{server.fetch('source')} credential for #{key}."]
    when "status"
      result = client.request("GET", key ? path : "/server/credentials")
      servers = key ? [result["server"]] : result["servers"]
      raise TnextCliClient::Error, "The host did not return a credential list." unless servers.is_a?(Array)

      servers = servers.map { |server| metadata(server, key) }
      rows = servers.map { |server| server.values_at("key", "source", "state", "url", "token_env").compact.join("\t") }
      [key ? { "server" => servers.first } : { "servers" => servers },
       rows.empty? ? "No remote servers configured." : ["Key\tSource\tState\tURL\tToken environment", *rows]]
    end
  end

  def self.metadata(server, key)
    if server.is_a?(Hash) && server["key"].is_a?(String) && server["key"].match?(TnextConnectedServers::KEY) &&
       (!key || server["key"] == key) && server["url"].is_a?(String) &&
       %w[stored external inline none].include?(server["source"]) && %w[configured missing].include?(server["state"]) &&
       (!server.key?("token_env") || server["token_env"].is_a?(String))
      return server.slice("key", "url", "source", "state", "token_env")
    end

    raise TnextCliClient::Error, "The host did not return credential metadata."
  end
end

TnextCLI.register("server --help", "Manage connected server credentials") do |args|
  TnextCliServers.run(args)
end
