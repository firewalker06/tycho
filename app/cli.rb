# frozen_string_literal: true

require_relative "cli_client"
require_relative "cli_harness_list"
require_relative "backdrop_library"
require_relative "agent_cli"
require_relative "schedule_cli"
require_relative "queue_cli"
require_relative "cli_projects"
require_relative "cli_servers"
require_relative "cli_metrics"

module TnextCLI
  HELP = <<~TEXT
    Usage: tycho-next [command]
      (no arguments)                         Start the web host in the foreground
      -h, --help                             Show this help
      -v, --version                          Show the build version
      serve [--host HOST] [--port PORT]      Start the web host in the foreground
      serve restart [--server KEY] [--json]  Request a host restart
      update [--server KEY] [--json]         Request an update and restart
      doctor [--server KEY] [--json]         Check host connectivity and setup
      harness list                          List local harness catalogs. See harness list --help
      appearance images                      Manage shared backdrop images
      agent                                  Manage agents on a running host
      schedule --help                        Manage schedules and the scheduler daemon
      queue AGENT_KEY                        Read or inspect a queue-work batch
      queue-work --help                      Manage durable queue work
      project COMMAND [--server KEY] [--json]  Manage project records
      memory handoffs [--server KEY] [--json]  Export successful Second Brain handoffs
      server --help                          Manage connected server credentials
      metrics --help                         Query usage recorded for managed runs
  TEXT
  MEMORY_HELP = <<~TEXT
    Usage: tycho-next memory COMMAND
      handoffs [--server KEY] [--json]       Export successful Second Brain handoffs
    Use COMMAND --help for options.
  TEXT
  MEMORY_HANDOFFS_HELP = "Usage: tycho-next memory handoffs [--server KEY] [--json]"
  SERVE_HELP = <<~TEXT
    Usage: tycho-next serve [--host HOST] [--port PORT]
           tycho-next serve restart [--server KEY] [--json]
    The web host runs in the foreground. Use a service manager for background operation.
  TEXT
  IMAGE_COMMANDS = { "list" => "", "upload" => " ID FILE [--name NAME]", "remove" => " ID" }.freeze
  APPEARANCE_HELP = <<~TEXT
    Usage: tycho-next appearance images list [--server KEY] [--json]
           tycho-next appearance images upload ID FILE [--name NAME] [--server KEY] [--json]
           tycho-next appearance images remove ID [--server KEY] [--json]
  TEXT
  HELP_FLAGS = %w[-h --help].freeze
  VALUE_OPTIONS = { "--host" => "HOST", "--port" => "PORT", "--server" => "KEY", "--name" => "NAME",
                    "--model" => "MODEL", "--harness" => "KEY", "--template" => "KEY",
                    "--parent-agent" => "KEY", "--file" => "PATH", "--revision" => "N",
                    "--type" => "TYPE", "--delay" => "SECONDS", "--interval" => "SECONDS",
                    "--path" => "PATH" }.freeze
  FLAG_OPTIONS = %w[--json --daemon --run --root --archived --include-archived --handoff --dry-run
                    --discover].freeze
  BACKGROUND_UNAVAILABLE = "Background startup is unavailable. Run tycho-next serve under a service manager."

  class UsageError < StandardError; end

  def self.run(args)
    return serve([]) if args.empty?
    return puts(HELP) if args.length == 1 && HELP_FLAGS.include?(args[0])
    return puts(TnextRuntimeConfig.version) if args == ["--version"] || args == ["-v"]

    case args[0]
    when "serve"
      return request("restart", args.drop(2)) if args[1] == "restart"

      serve(args.drop(1))
    when "restart"
      warn "tycho-next restart is deprecated. Use tycho-next serve restart."
      request("restart", args.drop(1))
    when "update", "doctor"
      request(args[0], args.drop(1))
    when "harness"
      harness(args.drop(1))
    when "appearance"
      appearance(args.drop(1))
    when "agent"
      TnextAgentCLI.run(args.drop(1))
    when "schedule"
      schedule(args.drop(1))
    when "queue", "queue-work"
      queue_command(args[0], args.drop(1))
    when "project"
      TnextCliProjects.run(args.drop(1))
    when "memory"
      memory(args.drop(1))
    when "server"
      TnextCliServers.run(args.drop(1))
    when "metrics"
      TnextCliMetrics.run(args.drop(1))
    else
      raise UsageError, "Unknown command or option. Use tycho-next --help."
    end
  rescue UsageError => error
    failure(error, false, 64)
  rescue TnextRuntimeConfig::Error => error
    failure(error, false, 1)
  end

  def self.serve(args)
    return puts(SERVE_HELP) if args.length == 1 && HELP_FLAGS.include?(args[0])
    raise UsageError, BACKGROUND_UNAVAILABLE if args[0] == "daemon"

    options = parse(args, %w[--host --port --daemon])
    raise UsageError, BACKGROUND_UNAVAILABLE if options.key?("--daemon")
    if options["--host"] && !TnextRuntimeConfig.valid_host?(options["--host"])
      raise UsageError, "--host must be a hostname or an IP address."
    end
    if options["--port"] && !TnextRuntimeConfig.valid_port?(options["--port"])
      raise UsageError, "--port must be an integer between 0 and 65535."
    end
    ENV["TNEXT_HOST"] = options["--host"] if options["--host"]
    ENV["TNEXT_PORT"] = options["--port"] if options["--port"]
    TnextHost.run(TnextRuntimeConfig.state_dir, ENV.fetch("TNEXT_PORT", TnextRuntimeConfig::DEFAULT_PORT),
                  ENV["TNEXT_TOKEN_FILE"].to_s, ENV["TNEXT_CODEX"].to_s)
    nil
  end

  def self.request(action, args)
    usage = "Usage: tycho-next #{action == 'restart' ? 'serve restart' : action} [--server KEY] [--json]"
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
    raise UsageError, "Use tycho-next harness list. See harness --help." unless listing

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
      raise UsageError, "Unknown appearance command. Use tycho-next appearance --help."
    end

    usage = "tycho-next appearance images #{action}#{IMAGE_COMMANDS.fetch(action)} [--server KEY] [--json]"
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

  def self.memory(args)
    return puts(MEMORY_HELP) if args.empty? || (args.length == 1 && HELP_FLAGS.include?(args[0]))

    json = args.include?("--json")
    raise UsageError, "Unknown memory command. Use tycho-next memory --help." unless args[0] == "handoffs"

    arguments = args.drop(1)
    return puts(MEMORY_HANDOFFS_HELP) if arguments.length == 1 && HELP_FLAGS.include?(arguments[0])

    options = parse(arguments, %w[--server --json])
    server = server_key(options)
    client = TnextCliClient.new(server)
    payload = client.request("GET", "/memory-handoffs").merge("server" => server)
    puts(json ? JSON.generate(payload) : memory_handoffs_text(payload))
    nil
  rescue UsageError => error
    failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    failure(error, json, 1)
  end

  def self.memory_handoffs_text(payload)
    lines = ["Server: #{payload['server']}"]
    runs = payload["runs"]
    if runs.nil? || runs.empty?
      lines << "No memory handoffs found."
      return lines.join("\n")
    end

    lines << "Run\tFinished\tProject\tOutcome"
    runs.each do |run|
      handoff = run["metadata"].is_a?(Hash) ? run["metadata"]["memory_handoff"] : nil
      outcome = handoff.is_a?(Hash) ? handoff["outcome"] : nil
      lines << [run["run_id"], run["finished_at"], run["project_key"], outcome || "(none)"].join("\t")
    end
    lines.join("\n")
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
    json ? puts(JSON.generate({ "ok" => false, "error" => error.message })) : warn(error.message)
    status
  end
end
