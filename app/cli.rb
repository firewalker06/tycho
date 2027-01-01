# frozen_string_literal: true

require_relative "cli_client"
require_relative "display_time"
require_relative "local_state"
require_relative "cli_harness_list"
require_relative "backdrop_library"
require_relative "backup"
require_relative "agent_runs"
require_relative "web_daemon"
require_relative "dotenv"
require_relative "lucide_license"

module TnextCLI
  HELP_HEADER = <<~TEXT
    Usage: tycho [command]
      (no arguments)                         Start the web host in the foreground
      -h, --help                             Show this help
      -v, --version                          Show the build version
      --icon-licenses                        Show the Lucide and Feather icon licenses
      serve [--daemon] [--host HOST] [--port PORT]
                                             Start the web host, optionally in the background
      serve restart [--server KEY] [--json]  Request a host restart
      update [--server KEY] [--json]         Request an update and restart
      doctor [--server KEY] [--json]         Check host connectivity and setup
      harness list                          List local harness catalogs. See harness list --help
      appearance images                      Manage shared backdrop images
  TEXT
  SERVE_HELP = <<~TEXT
    Usage: tycho serve [--daemon] [--host HOST] [--port PORT]
           tycho serve restart [--server KEY] [--json]
    The web host runs in the foreground by default.
    Use --daemon to run in the background and enable restart from Settings > Servers.
  TEXT
  IMAGE_COMMANDS = { "list" => "", "upload" => " ID FILE [--name NAME]", "remove" => " ID" }.freeze
  APPEARANCE_HELP = <<~TEXT
    Usage: tycho appearance images list [--server KEY] [--json]
           tycho appearance images upload ID FILE [--name NAME] [--server KEY] [--json]
           tycho appearance images remove ID [--server KEY] [--json]
  TEXT
  HELP_FLAGS = %w[-h --help].freeze
  VALUE_OPTIONS = { "--host" => "HOST", "--port" => "PORT", "--server" => "KEY", "--name" => "NAME",
                    "--model" => "MODEL", "--harness" => "KEY", "--template" => "KEY", "--sandbox" => "MODE",
                    "--parent-agent" => "KEY", "--file" => "PATH", "--revision" => "N",
                    "--type" => "TYPE", "--delay" => "SECONDS", "--interval" => "SECONDS",
                    "--path" => "PATH", "--config" => "PATH" }.freeze
  FLAG_OPTIONS = %w[--json --daemon --run --root --archived --include-archived --handoff --dry-run
                    --discover --minimal --verify-only].freeze

  class UsageError < StandardError; end

  COMMANDS = {}
  COMMAND_HELP = []

  def self.register(usage, description, &handler)
    name = usage.partition(" ").first
    raise ArgumentError, "Duplicate CLI command: #{name}" if COMMANDS.key?(name)

    COMMANDS[name] = handler
    COMMAND_HELP << "  #{usage.ljust(37)}  #{description}" if description
  end

  def self.run(args)
    TnextDotenv.load(File.join(File.dirname(TnextHost.native_entry), ".env")) if RUBY_ENGINE == "spinel"
    return serve([]) if args.empty?
    return puts(HELP_HEADER, COMMAND_HELP) if args.length == 1 && HELP_FLAGS.include?(args[0])
    return puts(TnextRuntimeConfig.version) if args == ["--version"] || args == ["-v"]
    return puts(TnextLucideLicense::TEXT) if args == ["--icon-licenses"]

    handler = COMMANDS[args[0]]
    raise UsageError, "Unknown command or option. Use tycho --help." unless handler

    handler.call(args.drop(1))
  rescue UsageError => error
    failure(error, false, 64)
  rescue TnextRuntimeConfig::Error => error
    failure(error, false, 1)
  end

  def self.serve(args)
    return puts(SERVE_HELP) if args.length == 1 && HELP_FLAGS.include?(args[0])
    raise UsageError, "Use tycho serve --daemon to run in the background." if args[0] == "daemon"

    options = parse(args, %w[--host --port --daemon])
    if options["--host"] && !TnextRuntimeConfig.valid_host?(options["--host"])
      raise UsageError, "--host must be a hostname or an IP address."
    end
    if options["--port"] && !TnextRuntimeConfig.valid_port?(options["--port"])
      raise UsageError, "--port must be an integer between 0 and 65535."
    end
    ENV["TYCHO_HOST"] = options["--host"] if options["--host"]
    ENV["TYCHO_PORT"] = options["--port"] if options["--port"]
    state_dir = TnextRuntimeConfig.state_dir
    return TnextWebDaemon.start(state_dir, TnextHost.worker_command) if options.key?("--daemon")

    start_host(state_dir)
  end

  def self.start_host(state_dir, ready_path = nil)
    TnextHost.run(state_dir, ENV.fetch("TYCHO_PORT", TnextRuntimeConfig::DEFAULT_PORT),
                  ENV["TYCHO_TOKEN_FILE"].to_s, ENV["TYCHO_CODEX"].to_s, ready_path)
    nil
  end

  def self.request(action, args)
    usage = "Usage: tycho #{action == 'restart' ? 'serve restart' : action} [--server KEY] [--json]"
    return puts(usage) if args.length == 1 && HELP_FLAGS.include?(args[0])

    json = args.include?("--json")
    if action == "doctor" && args.include?("--claude")
      raise UsageError, "Claude diagnostics are unavailable here. Use Settings > Automation for harness status."
    end
    options = parse(args, %w[--server --json])
    server = server_key(options)
    client = TnextCliClient.new(server)
    if action == "doctor"
      setup = client.setup
      result = { "ok" => true, "doctor" => "host connectivity", "server" => server, "setup" => setup }
      message = "Tycho Next doctor: #{server} reachable."
      if server == "local"
        state_dir = TnextRuntimeConfig.state_dir
        state = TnextLocalState.new(state_dir)
        record = state.read("runtime", "database")
        instance = setup.dig("server", "instance")
        unless instance && record && record["instance"] == instance
          raise TnextCliClient::Error, "Cannot confirm the host database. Check TYCHO_STATE_DIR."
        end
        database = record.slice("path", "user_version")
        result["database"] = database
        message << "\nSQLite database: #{database.fetch("path")}\nSchema version: #{database.fetch("user_version")}"
        gaps = TnextAgentRuns.uncollected_worker_logs(state_dir)
        result["uncollected_worker_logs"] = gaps
        gaps.each do |gap|
          message << "\nAgent #{gap['agent_key']} run #{gap['run_id']}\n#{gap['file']}\n" \
                     "Saved offset #{gap['saved_offset']} bytes. #{gap['remaining_bytes']} bytes remaining."
        end
      else
        result["setup"] = setup.slice("server", "build", "counts", "refresh_intervals")
      end
    else
      path = action == "restart" ? "/server/restart" : "/update"
      reply = client.request("POST", path, action == "update" ? "12" : "5")
      raise TnextCliClient::Error, "The host did not accept #{action}." unless reply["restarting"] == true

      result = { "restarting" => true }
      message = action == "restart" ? "Restart accepted." : "Update accepted. The host will restart."
    end
    puts(json ? JSON.generate(result) : message)
    nil
  rescue UsageError => error
    failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    failure(error, json, 1)
  end

  def self.harness(args)
    listing = args[0] == "list"
    args = args.drop(1) if listing
    return puts(TnextCliHarnessList::HELP) if args.length == 1 && HELP_FLAGS.include?(args[0])

    json = args.include?("--json")
    raise UsageError, "Use tycho harness list. See harness --help." unless listing

    args = args.map { |arg| String.new(arg).force_encoding(Encoding::UTF_8) }
    raise UsageError, "Harness list arguments must be valid UTF-8." unless args.all?(&:valid_encoding?)

    options = parse(args, %w[--harness --model --discover --json])
    registry = TnextHarnessRegistry.new(TnextRuntimeConfig.state_dir)
    catalogs = registry.catalogs(options["--harness"], options.key?("--discover"))
    rows = TnextCliHarnessList.rows(catalogs, options["--model"])
    if rows.empty?
      raise UsageError, "Model #{options['--model'].inspect} is absent from this catalog. Provider availability is unknown."
    end

    TnextCliHarnessList.write(rows, options.key?("--discover"), json)
    nil
  rescue UsageError => error
    failure(error, json, 64)
  rescue TnextHarnessRegistry::Error => error
    failure(error, json, error.status == 404 ? 64 : 1)
  rescue TnextRuntimeConfig::Error, SystemCallError, IOError => error
    failure(error, json, 1)
  end

  def self.appearance(args)
    return puts(APPEARANCE_HELP) if args.empty? || args == ["images"] ||
                                   (args.size == 1 && HELP_FLAGS.include?(args[0])) ||
                                   (args.size == 2 && args[0] == "images" && HELP_FLAGS.include?(args[1]))

    json = json_requested?(args)
    action = args[1]
    unless args[0] == "images" && IMAGE_COMMANDS.key?(action)
      raise UsageError, "Unknown appearance command. Use tycho appearance --help."
    end

    usage = "tycho appearance images #{action}#{IMAGE_COMMANDS.fetch(action)} [--server KEY] [--json]"
    arguments = args.drop(2)
    return puts("Usage: #{usage}") if arguments.size == 1 && HELP_FLAGS.include?(arguments[0])

    positional = []
    allowed = action == "upload" ? %w[--server --json --name] : %w[--server --json]
    options = parse(arguments, allowed, positional: positional)
    expected = { "list" => 0, "upload" => 2, "remove" => 1 }.fetch(action)
    raise UsageError, "Usage: #{usage}" unless positional.size == expected

    id, file = positional
    if id && (!id.ascii_only? || !id.match?(TnextBackdropLibrary::ID))
      raise UsageError, "Use an image ID that starts with a lowercase letter and contains up to 40 lowercase letters, digits or hyphens."
    end

    name = backdrop_name(file, options) if file
    path = TnextBackdropRoutes::ROOT
    path += "/#{id}" if id
    client = TnextCliClient.new(server_key(options))
    case action
    when "list"
      result = client.request("GET", path)
      images = result["images"]
      unless images.is_a?(Array) && images.all? { |image| image.is_a?(Hash) && image["id"].is_a?(String) && image["name"].is_a?(String) }
        raise TnextCliClient::Error, "The host did not return a backdrop list."
      end
      message = images.empty? ? "No backdrop images." : images.map { |image| "#{image['id']}\t#{image['name']}" }
    when "upload"
      body = backdrop_upload_body(file, name)
      result = client.request("PUT", path, "30", body: body)
      image = result["image"]
      unless image.is_a?(Hash) && image["id"] == id
        raise TnextCliClient::Error, "The host did not confirm the backdrop upload."
      end
      message = "Uploaded backdrop #{id}."
    when "remove"
      result = client.request("DELETE", path)
      raise TnextCliClient::Error, "The host did not confirm the backdrop removal." unless result["removed"] == id

      message = "Removed backdrop #{id}."
    end
    puts(json ? JSON.generate(result) : message)
    nil
  rescue UsageError => error
    failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    failure(error, json, 1)
  end

  def self.backdrop_name(file, options)
    name = options.fetch("--name") { File.basename(file) }.dup.force_encoding(Encoding::UTF_8)
    raise UsageError, "The backdrop display name must be valid UTF-8." unless name.valid_encoding?

    name
  end

  def self.backdrop_upload_body(file, name)
    limit = TnextBackdropPNG::MAX_BYTES
    bytes = File.binread(file, limit + 1) if File.file?(file)
    if !bytes || bytes.empty? || bytes.bytesize > limit
      raise TnextCliClient::Error, "Choose a PNG file of at most 5 MiB."
    end

    JSON.generate({ "name" => name, "data" => [bytes].pack("m0") })
  end

  def self.server_key(options)
    server = options.fetch("--server", "local")
    unless server.ascii_only? && server.match?(TnextConnectedServers::KEY)
      raise UsageError, "--server requires a connected server key."
    end

    server
  end

  def self.json_requested?(args)
    terminator = args.index("--")
    (terminator ? args.take(terminator) : args).include?("--json")
  end

  def self.parse(args, allowed, fields: {}, positional: nil)
    options = {}
    index = 0
    while index < args.length
      if positional && args[index] == "--"
        positional.concat(args.drop(index + 1))
        break
      end
      if positional && !args[index].start_with?("-")
        positional << args[index]
        index += 1
        next
      end
      name, separator, value = args[index].partition("=")
      raise UsageError, "Unexpected argument. Use --help for command usage." unless allowed.include?(name)

      if FLAG_OPTIONS.include?(name)
        raise UsageError, "#{name} takes no value." unless separator.empty?
      else
        if separator.empty?
          index += 1
          value = args[index]
        end
        stdin_file = name == "--file" && value == "-"
        field = fields[name]
        if !stdin_file && (value.nil? || (separator.empty? && value.start_with?("-")) ||
            (!field && (value.empty? || (value.start_with?("-") && name != "--name" && name != "--model"))))
          raise UsageError, "#{name} requires #{field || VALUE_OPTIONS.fetch(name)}."
        end
      end
      options[name] = value
      index += 1
    end
    options
  end

  def self.failure(error, json, status)
    if json
      puts(JSON.generate({ "ok" => false, "error" => error.message }))
    else
      message = error.message
      ends_at = error.details&.fetch("ends_at", nil) if error.is_a?(TnextCliClient::Error)
      if ends_at.is_a?(String) && !ends_at.empty? && message.end_with?(ends_at)
        message = message.delete_suffix(ends_at) + TnextDisplayTime.cli(ends_at)
      end
      warn(message)
    end
    status
  end
end

# Startup, compatibility aliases and built-ins have custom help in HELP_HEADER.
TnextCLI.register("serve", nil) do |args|
  args[0] == "restart" ? TnextCLI.request("restart", args.drop(1)) : TnextCLI.serve(args)
end
TnextCLI.register("restart", nil) do |args|
  warn "tycho restart is deprecated. Use tycho serve restart."
  TnextCLI.request("restart", args)
end
TnextCLI.register("update", nil) { |args| TnextCLI.request("update", args) }
TnextCLI.register("doctor", nil) { |args| TnextCLI.request("doctor", args) }
TnextCLI.register("harness", nil) { |args| TnextCLI.harness(args) }
TnextCLI.register("appearance", nil) { |args| TnextCLI.appearance(args) }

require_relative "cli_commands"

TnextCLI.register("backup COMMAND", "Create a backup or verify it before restore") do |args|
  usage = "Usage: tycho backup create|verify DIRECTORY\n       tycho backup restore --verify-only DIRECTORY"
  next puts(usage) if args.length == 1 && TnextCLI::HELP_FLAGS.include?(args.first)

  action = args.first
  positional = []
  options = TnextCLI.parse(args.drop(1), %w[--verify-only], positional: positional)
  directory = positional.first
  unless %w[create verify restore].include?(action) && positional.length == 1 && !directory.empty? &&
         options.key?("--verify-only") == (action == "restore")
    raise TnextCLI::UsageError, usage
  end

  begin
    if action == "restore"
      TnextBackup.with_verified_stage(directory) { }
    else
      TnextBackup.create(TnextRuntimeConfig.state_dir, directory) if action == "create"
      TnextAssetBackup.verify(directory)
    end
    puts "Verified #{directory}"
    0
  rescue SystemCallError, IOError, RuntimeError, JSON::ParserError => error
    TnextCLI.failure(error, false, 1)
  end
end
