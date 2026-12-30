# frozen_string_literal: true

module TnextCLI
  MEMORY_HELP = <<~TEXT
    Usage: tycho memory COMMAND
      handoffs [--server KEY] [--json]       Export successful Second Brain handoffs
    Use COMMAND --help for options.
  TEXT
  MEMORY_HANDOFFS_HELP = "Usage: tycho memory handoffs [--server KEY] [--json]"

  def self.memory(args)
    return puts(MEMORY_HELP) if args.empty? || (args.length == 1 && HELP_FLAGS.include?(args[0]))

    json = args.include?("--json")
    raise UsageError, "Unknown memory command. Use tycho memory --help." unless args[0] == "handoffs"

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
      lines << [run["run_id"], TnextDisplayTime.cli(run["finished_at"]), run["project_key"], outcome || "(none)"].join("\t")
    end
    lines.join("\n")
  end
end

TnextCLI.register("memory handoffs [--server KEY] [--json]", "Export successful Second Brain handoffs") do |args|
  TnextCLI.memory(args)
end
