# frozen_string_literal: true

require "uri"

module TnextCLI
  SCHEDULE_HELP = <<~TEXT
    Usage: tycho-next schedule COMMAND [--server KEY] [--json]
      create SCHEDULE_KEY       Create a schedule
      update SCHEDULE_KEY       Edit a schedule
      list [--include-archived]
      validate                  Validate saved active definitions
      run SCHEDULE_KEY          Request a run now
      pause SCHEDULE_KEY        Pause automatic runs
      resume SCHEDULE_KEY       Resume automatic runs
      archive SCHEDULE_KEY      Archive a definition and keep its history
      daemon start [--interval SECONDS] [--dry-run]
      daemon stop
      restart                   Restart the scheduler daemon
    Use COMMAND --help for options.
  TEXT
  SCHEDULE_DAEMON_HELP = <<~TEXT
    Usage: tycho-next schedule daemon start [--interval SECONDS] [--dry-run] [--server KEY] [--json]
           tycho-next schedule daemon stop [--server KEY] [--json]
    Use tycho-next schedule restart to restart the daemon.
  TEXT
  SCHEDULE_FIELDS = {
    "--name" => "NAME", "--cron" => "CRON", "--timezone" => "ZONE", "--project-key" => "PROJECT",
    "--agent-name" => "NAME", "--agent-key" => "KEY", "--agent" => "HARNESS", "--model" => "MODEL",
    "--reasoning-effort" => "EFFORT", "--system-message" => "TEXT", "--message" => "TEXT",
    "--ends-at" => "TIMESTAMP"
  }.freeze
  SCHEDULE_RECORDS = %w[create update run pause resume archive].freeze
  SCHEDULE_ACTION_LABELS = { "create" => "Created schedule", "update" => "Updated schedule", "pause" => "Paused",
                             "resume" => "Resumed", "archive" => "Archived" }.freeze

  def self.schedule(args)
    return puts(SCHEDULE_HELP) if args.empty? || (args.length == 1 && HELP_FLAGS.include?(args[0]))

    json = args.include?("--json")
    action = args[0]
    args = args.drop(1)
    if action == "daemon"
      return puts(SCHEDULE_DAEMON_HELP) if args.length == 1 && HELP_FLAGS.include?(args[0])

      action = args.shift
      unless %w[start stop].include?(action)
        raise UsageError, "Use tycho-next schedule daemon start or stop. The foreground daemon and --once are retired."
      end
    elsif action == "reload"
      raise UsageError, "tycho-next schedule reload is retired. Use tycho-next schedule restart."
    elsif !SCHEDULE_RECORDS.include?(action) && !%w[list validate restart].include?(action)
      raise UsageError, "Unknown schedule command. Use tycho-next schedule --help."
    end

    record = SCHEDULE_RECORDS.include?(action)
    fields = %w[create update].include?(action) ? SCHEDULE_FIELDS : {}
    flags = case action
            when "list" then %w[--include-archived]
            when "start" then %w[--interval --dry-run]
            else []
            end
    if args.length == 1 && HELP_FLAGS.include?(args[0])
      usage = "Usage: tycho-next schedule #{%w[start stop].include?(action) ? "daemon " : ""}#{action}"
      usage += " [--] SCHEDULE_KEY" if record
      flags.each { |flag| usage += " [#{[flag, VALUE_OPTIONS[flag]].compact.join(' ')}]" }
      fields.each { |flag, label| usage += " [#{flag} #{label}]" }
      return puts(usage + " [--server KEY] [--json]")
    end

    if record
      literal = args.first == "--"
      json = args.drop(2).include?("--json") if literal
      args.shift if literal
      key = schedule_utf8(args.shift.to_s, "Schedule key")
      key = key.strip unless literal && action != "create"
      if key.empty? || (!literal && key.start_with?("-"))
        raise UsageError, "Schedule #{action} requires SCHEDULE_KEY. Use -- before a key that starts with a dash."
      end
    end
    options = parse(args, %w[--server --json] + flags + fields.keys, fields: fields)
    body = fields.keys.select { |name| options.key?(name) }.to_h do |name|
      [name.delete_prefix("--").tr("-", "_"), schedule_utf8(options.fetch(name), name)]
    end
    body["message_source"] = "inline" if options.key?("--message")
    case action
    when "create"
      body["key"] = key
    when "start"
      interval = options["--interval"]
      if interval && (!interval.match?(/\A[0-9]+\z/) || !interval.to_i.positive?)
        raise UsageError, "--interval must be a positive integer."
      end
      body["interval"] = interval if interval
      body["dry_run"] = options.key?("--dry-run")
    end

    client = TnextCliClient.new(server_key(options))
    method, path = schedule_endpoint(action, key, options)
    reply = client.request(method, path, body: method == "GET" ? "" : JSON.generate(body))
    json ? puts(JSON.generate(reply)) : print_schedule_result(action, key, reply)
    nil
  rescue UsageError => error
    failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    failure(error, json, 1)
  end

  def self.schedule_utf8(value, label)
    text = value.dup.force_encoding(Encoding::UTF_8)
    raise UsageError, "#{label} must be valid UTF-8." unless text.valid_encoding?

    text
  end

  def self.schedule_endpoint(action, key, options)
    case action
    when "create" then ["POST", "/schedules"]
    when "list"
      ["GET", options.key?("--include-archived") ? "/schedules?include_archived=true" : "/schedules"]
    when "validate" then ["POST", "/schedules/validate"]
    when "start", "stop", "restart" then ["POST", "/schedules/daemon/#{action}"]
    else
      # Escape dot segments so curl passes legacy keys through unchanged.
      path = "/schedules/#{URI.encode_www_form_component(key).gsub('+', '%20').gsub('.', '%2E')}"
      action == "update" ? ["PATCH", path] : ["POST", "#{path}/#{action}"]
    end
  end

  def self.print_schedule_result(action, key, reply)
    case action
    when "list"
      puts "Daemon: #{reply.dig('daemon', 'status')}"
      rows = reply.fetch("schedules")
      puts "No schedules configured." if rows.empty?
      rows.each { |row| puts [row["key"], row["status"], row["next_due_at"] || "n/a"].join("\t") }
    when "validate" then puts "Schedules valid."
    when "run" then puts "#{reply['queued'] ? 'Queued' : 'Started'} schedule #{key}."
    when "start" then puts "Scheduler daemon start accepted."
    when "stop" then puts(reply["stopped"] ? "Scheduler daemon stopped." : "Scheduler daemon is already stopped.")
    when "restart"
      puts "Scheduler daemon restart accepted."
      reply["missing_message_files"].to_a.each do |file|
        puts "Missing message file for #{file['key']}: #{file['path']}"
      end
    else puts "#{SCHEDULE_ACTION_LABELS.fetch(action)} #{reply.dig('schedule', 'key')}."
    end
  end
end

TnextCLI.register("schedule --help", "Manage schedules and the scheduler daemon") do |args|
  TnextCLI.schedule(args)
end
