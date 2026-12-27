# frozen_string_literal: true

module TnextCliMigration
  HELP = <<~TEXT
    Usage: tycho-next migration report --config PATH [--json]
    Read a legacy hq.yml locally. List command changes and counts of data to transfer manually.
    The report excludes configuration values. Reading YAML requires Ruby on PATH.
  TEXT

  COMMANDS = {
    "tycho serve daemon" => "Run tycho-next serve under a service manager",
    "tycho serve --daemon" => "Run tycho-next serve under a service manager",
    "tycho restart" => "tycho-next serve restart",
    "tycho debug claude" => "Settings > Automation > Claude Code > Check authentication",
    "tycho doctor --claude" => "Settings > Automation > Claude Code > Check authentication",
    "tycho debug claude --run-agent" => nil,
    "tycho doctor --claude --run-agent" => nil,
    "tycho server login KEY --no-verify" => "tycho-next server login KEY with verification",
    "tycho server migrate" => "Add each server in Settings > Servers and use tycho-next server login KEY",
    "tycho project create PROJECT_KEY --pr-url" => "Add the PR URL on the agent's Review page",
    "tycho project create PROJECT_KEY --response-style" => "Set the global response style or use the agent's response-style settings",
    "tycho project create PROJECT_KEY --hidden" => "Change visibility in Settings > Hidden projects",
    "tycho project update PROJECT_KEY --pr-url" => "Add the PR URL on the agent's Review page",
    "tycho project update PROJECT_KEY --response-style" => "Set the global response style or use the agent's response-style settings",
    "tycho project update PROJECT_KEY --hidden" => "Change visibility in Settings > Hidden projects",
    "tycho agent logs AGENT_KEY" => "tycho-next agent logs AGENT_KEY reads Conversation by default",
    "tycho agent logs AGENT_KEY --type raw" => nil,
    "tycho agent logs AGENT_KEY --follow" => "Open Conversation for live activity",
    "tycho agent finalize" => "The host completes runs automatically",
    "tycho agent store backups" => nil,
    "tycho agent store restore" => nil,
    "tycho schedule daemon" => "tycho-next schedule daemon start or tycho-next schedule daemon stop",
    "tycho schedule daemon --once" => nil,
    "tycho schedule reload" => "tycho-next schedule restart",
    "tycho queue-work cleanup-migrations" => nil,
    "tycho metrics backfill" => "tycho-next metrics query"
  }.freeze

  TRANSFERS = {
    "groups" => "Recreate groups and visibility settings",
    "projects" => "Add projects and check their settings and templates",
    "custom_harnesses" => "Configure custom harnesses in Settings > Automation",
    "harness_catalogs" => "Copy supported model and effort suggestions in Settings > Automation",
    "remote_servers" => "Add peers in Settings > Servers and verify credentials with tycho-next server login KEY",
    "managed_prompts" => "Review and copy custom prompts",
    "session_loops" => "Set session loop defaults",
    "quick_agent" => "Select the default Quick Agent project"
  }.freeze

  # As in agent hooks, use external Ruby for YAML so the native host needs no YAML library.
  # Only counts for known sections leave the reader, even when keys contain secrets.
  READER = <<~RUBY
    path = ARGV.shift
    config = YAML.safe_load(File.read(path), aliases: true, permitted_classes: [Symbol])
    abort unless config.is_a?(Hash)
    counts = {}
    ARGV.each do |key|
      entries = config[key]
      next if entries.nil?
      if key == "quick_agent"
        abort unless entries.is_a?(Hash)
        project = entries["default_project_key"]
        counts[key] = 1 if project.is_a?(String) && !project.strip.empty?
      else
        type = %w[projects custom_harnesses remote_servers].include?(key) ? Array : Hash
        abort unless entries.is_a?(type)
        counts[key] = entries.size unless entries.empty?
      end
    end
    print JSON.generate(counts)
  RUBY

  def self.run(args)
    json = args.include?("--json")
    return puts(HELP) if args.length == 1 && TnextCLI::HELP_FLAGS.include?(args.first)
    raise TnextCLI::UsageError, HELP unless args.first == "report"

    args = args.drop(1)
    return puts(HELP) if args.length == 1 && TnextCLI::HELP_FLAGS.include?(args.first)

    options = TnextCLI.parse(args, %w[--config --json])
    path = options["--config"]
    raise TnextCLI::UsageError, HELP unless path

    counts = read_counts(path)
    transfers = counts.map do |key, count|
      { "section" => key, "count" => count, "action" => TRANSFERS.fetch(key) }
    end
    if json
      puts JSON.generate({ "commands" => COMMANDS, "manual_transfer" => transfers })
    else
      puts "Command changes"
      COMMANDS.each { |command, replacement| puts "#{command} -> #{replacement || 'Unavailable'}" }
      puts "Manual transfer"
      puts "None" if transfers.empty?
      transfers.each { |row| puts "#{row['section']} (#{row['count']}) - #{row['action']}" }
    end
    nil
  rescue TnextCLI::UsageError => error
    TnextCLI.failure(error, json, 64)
  rescue SystemCallError, IOError, JSON::ParserError, ArgumentError
    error = IOError.new("Cannot read legacy configuration. Check the file, YAML format and Ruby on PATH.")
    TnextCLI.failure(error, json, 1)
  end

  def self.read_counts(path)
    raise IOError unless File.file?(path)

    command = ["ruby", "-rjson", "-ryaml", "-e", READER, "--", path, *TRANSFERS.keys]
    output = IO.popen(command, err: File::NULL, &:read)
    JSON.parse(output)
  end
end

TnextCLI.register("migration report --config PATH", "Report legacy command changes and manual transfers") do |args|
  TnextCliMigration.run(args)
end
