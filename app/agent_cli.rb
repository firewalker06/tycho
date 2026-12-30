# frozen_string_literal: true

require_relative "focus_store"
require_relative "review_store"
require_relative "worker_continuation"

module TnextAgentCLI
  OPTIONS = {
    "create" => ["PROJECT_KEY PROMPT [--model MODEL] [--reasoning-effort EFFORT] [--harness HARNESS] [--name NAME] [--template KEY] [--sandbox MODE] [--run] [--minimal] [--parent-agent KEY|--root]",
                 2, 2, %w[--model --reasoning-effort --harness --name --template --sandbox --run --minimal --parent-agent --root]],
    "list" => ["[PROJECT_KEY] [--archived|--include-archived]", 0, 1, %w[--archived --include-archived]],
    "status" => ["AGENT_KEY", 1, 1, []],
    "focus" => ["AGENT_KEY [--file PATH --revision N]", 1, 1, %w[--file --revision]],
    "run" => ["AGENT_KEY [--parent-agent KEY]", 1, 1, %w[--parent-agent]],
    "stop" => ["AGENT_KEY", 1, 1, []],
    "logs" => ["AGENT_KEY [--type conversation|system]", 1, 1, %w[--type]],
    "send" => ["AGENT_KEY MESSAGE [--minimal] [--delay SECONDS] [--parent-agent KEY]", 2, 2, %w[--minimal --delay --parent-agent]],
    "archive" => ["AGENT_KEY", 1, 1, []],
    "clone" => ["AGENT_KEY [--run] [--handoff]", 1, 1, %w[--run --handoff]],
    "pr-diff add" => ["AGENT_KEY URL", 2, 2, []],
    "pr-diff remove" => ["AGENT_KEY URL_OR_ID", 2, 2, []]
  }.freeze
  COMMON = "[--server KEY] [--json]"
  CREATE_FIELDS = { "--model" => "model", "--reasoning-effort" => "reasoning_effort", "--harness" => "agent", "--name" => "name", "--template" => "template_key",
                    "--sandbox" => "sandbox_mode" }.freeze

  def self.run(args)
    action, *arguments = args
    json = action == "focus" || TnextCLI.json_requested?(args)
    return help if !action || TnextCLI::HELP_FLAGS.include?(action) && args.length == 1
    if action == "pr-diff"
      return help("pr-diff ") if arguments.empty? || arguments.length == 1 && TnextCLI::HELP_FLAGS.include?(arguments[0])

      action = "pr-diff #{arguments.shift}"
    end
    if action == "finalize"
      raise TnextCLI::UsageError, "The host records run completion and delivers callbacks automatically."
    elsif action == "store"
      raise TnextCLI::UsageError, "Tycho Next has no agent store backup or restore commands."
    end
    spec = OPTIONS[action]
    raise TnextCLI::UsageError, "Unknown agent command. Use tycho agent --help." unless spec
    if arguments.length == 1 && TnextCLI::HELP_FLAGS.include?(arguments[0])
      puts "Usage: #{usage(action, spec)}"
      puts "  --minimal  Request a brief reply for this prompt." if spec[3].include?("--minimal")
      if action == "create"
        puts "  --sandbox accepts read-only, workspace-write or danger-full-access."
        puts "  The template sets the default. Full access lets commands change files outside the workspace."
        puts "  Antigravity always uses plan mode and the sandbox."
      end
      return
    end

    positional = []
    if action == "logs" && arguments.take_while { |arg| arg != "--" }.any? { |arg| arg == "--follow" || arg.start_with?("--follow=") }
      raise TnextCLI::UsageError, "Live log follow is unavailable. Open Conversation to view live activity."
    end
    options = TnextCLI.parse(arguments, spec[3] + %w[--server --json], positional: positional)
    raise TnextCLI::UsageError, "Usage: #{usage(action, spec)}" unless positional.length.between?(spec[1], spec[2])

    key, value = positional
    server = TnextCLI.server_key(options)
    key = agent_key(key) unless %w[create list].include?(action)
    value = utf8(value) if value
    body = command_body(action, key, value, options)
    result = if action == "send" && server == "local" && body.key?("delay") &&
                !body.key?("parent_agent_key") && TnextWorkerContinuation.local_send?(key)
               TnextWorkerContinuation.submit(key, body)
             else
               request(TnextCliClient.new(server), action, key, value, options, body)
             end
    puts(json ? JSON.generate(result) : message(action, key, result))
    nil
  rescue TnextCLI::UsageError => error
    TnextCLI.failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, TnextWorkerContinuation::Error,
         SystemCallError, IOError => error
    TnextCLI.failure(error, json, 1)
  end

  def self.usage(action, spec)
    "tycho agent #{action} #{spec[0]} #{COMMON}"
  end

  def self.help(prefix = "")
    puts "Usage:"
    OPTIONS.each { |action, spec| puts "  #{usage(action, spec)}" if action.start_with?(prefix) }
    nil
  end

  def self.agent_key(value)
    unless value.ascii_only? && value.match?(TnextAgentRuns::KEY)
      raise TnextCLI::UsageError, "Use an agent key from tycho agent list."
    end

    value
  end

  def self.utf8(value)
    value = value.dup.force_encoding(Encoding::UTF_8)
    raise TnextCLI::UsageError, "Text arguments must be valid UTF-8." unless value.valid_encoding?

    value
  end

  def self.unsigned(value, option)
    unless value.ascii_only? && value.match?(/\A[0-9]{1,18}\z/)
      raise TnextCLI::UsageError, "#{option} requires a non-negative integer."
    end

    value.to_i
  end

  def self.command_body(action, key, value, options)
    body = {}
    parent = options["--parent-agent"]
    body["parent_agent_key"] = agent_key(parent) if parent
    body["minimal"] = true if options.key?("--minimal")
    case action
    when "create"
      raise TnextCLI::UsageError, "Use either --parent-agent or --root." if parent && options.key?("--root")

      body.merge!("project_key" => utf8(key), "prompt" => value, "start" => options.key?("--run"))
      CREATE_FIELDS.each { |flag, field| body[field] = utf8(options[flag]) if options.key?(flag) }
    when "list"
      if options.key?("--archived") && options.key?("--include-archived")
        raise TnextCLI::UsageError, "Use either --archived or --include-archived."
      end
    when "focus"
      file = options["--file"]
      revision = options["--revision"]
      raise TnextCLI::UsageError, "Use --file and --revision together." if file.nil? != revision.nil?

      body = { "revision" => unsigned(revision, "--revision"), "sections" => focus_sections(file) } if file
    when "logs"
      unless %w[conversation system].include?(options.fetch("--type", "conversation"))
        raise TnextCLI::UsageError, "Use --type conversation or --type system. Raw logs are unavailable."
      end
    when "send"
      body.merge!("prompt" => value, "start" => true, "client_request_id" => SecureRandom.uuid)
      body["delay"] = unsigned(options["--delay"], "--delay") if options.key?("--delay")
    when "clone"
      body["start"] = options.key?("--run")
      body["context_handoff"] = true if options.key?("--handoff")
    end
    body
  end

  def self.focus_sections(file)
    limit = TnextFocusStore::MAX_BYTES
    raw = if file == "-"
            STDIN.read(limit + 1)
          elsif File.file?(file)
            File.binread(file, limit + 1)
          end
    if !raw || raw.bytesize > limit
      raise TnextCliClient::Error, "Choose a Focus JSON file of at most 128 KiB."
    end

    sections = JSON.parse(utf8(raw))
    raise TnextCLI::UsageError, "The Focus file must contain a JSON sections array." unless sections.is_a?(Array)

    sections
  rescue JSON::ParserError
    raise TnextCLI::UsageError, "The Focus file must contain a valid JSON sections array."
  end

  def self.request(client, action, key, value, options, body)
    path = "/agents/#{key}"
    case action
    when "create" then write(client, "POST", "/agents", body)
    when "list" then list(client, key && utf8(key), options)
    when "status" then client.request("GET", path)
    when "focus"
      reply = body.empty? ? client.request("GET", path + "/focus") : write(client, "PUT", path + "/focus", body)
      object_field(reply, "focus")
    when "run", "stop" then change_run(client, path, action, body)
    when "logs" then logs(client, path, options.fetch("--type", "conversation"))
    when "send" then write(client, "POST", path + "/messages", body)
    when "archive" then write(client, "POST", path + "/archive", body)
    when "clone"
      if body["context_handoff"] && object_field(client.request("GET", path), "agent")["archived"]
        raise TnextCliClient::Error, "This agent is archived."
      end

      write(client, "POST", path + "/clone", body)
    when "pr-diff add", "pr-diff remove" then pull_request(client, path + "/pull-requests", action, value)
    end
  end

  def self.write(client, method, path, body)
    client.request(method, path, "30", body: JSON.generate(body))
  end

  def self.list(client, project, options)
    agents = []
    agents.concat(array_field(client.request("GET", "/agents"), "agents")) unless options.key?("--archived")
    if options.key?("--archived") || options.key?("--include-archived")
      agents.concat(array_field(client.request("GET", "/agents/archived"), "agents"))
    end
    agents.select! { |agent| agent["project_key"] == project } if project
    { "agents" => agents }
  end

  def self.change_run(client, path, action, body)
    current = object_field(client.request("GET", path), "agent")
    raise TnextCliClient::Error, "This agent is archived." if current["archived"]

    if action == "stop"
      raise TnextCliClient::Error, "This agent is not running." unless current["running"]

      return write(client, "POST", path + "/stop", { "run_id" => current.fetch("current_run_id") })
    end
    raise TnextCliClient::Error, "This agent is already running." if current["running"]
    if current["status"] != "idle" && !current["answer_saved"]
      raise TnextCliClient::Error, "This agent has already run. Use tycho agent send with a new message."
    end

    write(client, "POST", path + "/start", body)
  end

  def self.logs(client, path, type)
    route = path + "/conversation"
    page = client.request("GET", route)
    digest = page["conversation_digest"]
    count = page["conversation_block_count"]
    pages = [array_field(page, "conversation")]
    while page["conversation_has_older"]
      first = page["conversation_window_start"]
      unless digest.is_a?(String) && count.is_a?(Integer) && first.is_a?(Integer) && first.between?(1, count)
        raise TnextCliClient::Error, "The host did not return a conversation cursor."
      end

      page = client.request("GET", route + "?before=#{count - first}")
      unless page["conversation_digest"] == digest && page["conversation_window_start"].is_a?(Integer) &&
          page["conversation_window_start"] < first
        raise TnextCliClient::Error, "Conversation changed while reading logs. Run the command again."
      end

      pages << array_field(page, "conversation")
    end
    blocks = pages.reverse.flatten(1).select do |block|
      dialogue = block["kind"] == "message" && %w[user assistant].include?(block["role"])
      type == "conversation" ? dialogue : !dialogue
    end
    { "type" => type, "blocks" => blocks }
  end

  def self.pull_request(client, path, action, target)
    add = action == "pr-diff add"
    reference = TnextReviewStore.manual_reference(target)
    id = reference && reference["id"]
    id ||= target if !add && target.match?(/\A[0-9a-f]{20}\z/)
    raise TnextCLI::UsageError, "Use an exact GitHub pull request URL or, for removal, its Next Review ID." unless id

    catalog = client.request("GET", path)
    revision = catalog["catalog_revision"]
    raise TnextCliClient::Error, "The host did not return a Review revision." unless revision.is_a?(Integer)

    body = { "catalog_revision" => revision }
    if add
      write(client, "POST", path, body.merge("url" => reference["url"]))
    else
      write(client, "DELETE", path + "/#{id}", body)
    end
  end

  def self.object_field(result, name)
    value = result[name]
    raise TnextCliClient::Error, "The host did not return #{name}." unless value.is_a?(Hash)

    value
  end

  def self.array_field(result, name)
    value = result[name]
    unless value.is_a?(Array) && value.all? { |item| item.is_a?(Hash) }
      raise TnextCliClient::Error, "The host did not return #{name}."
    end

    value
  end

  def self.message(action, key, result)
    case action
    when "create"
      agent = object_field(result, "agent")
      "Created #{agent['key']}. Sandbox: #{agent['sandbox_mode']}."
    when "clone" then "Cloned #{key} to #{object_field(result, 'agent')['key']}."
    when "list"
      agents = result.fetch("agents")
      agents.empty? ? "No agents." : agents.map { |agent| agent.values_at("key", "project_key", "name", "status").join("\t") }
    when "status"
      agent = object_field(result, "agent")
      fields = { "Key" => "key", "Name" => "name", "Project" => "project_key", "Harness" => "agent",
                 "Model" => "model", "Sandbox" => "sandbox_mode", "Status" => "status", "Runs" => "run_count", "Workspace" => "workspace",
                 "Started" => "started_at", "Finished" => "finished_at", "Exit" => "last_exit_code" }
      fields.map do |label, field|
        value = field.end_with?("_at") ? TnextDisplayTime.cli(agent[field]) : agent[field]
        "#{label}\t#{value}"
      end + ["Archived\t#{agent['archived']}"]
    when "run" then "Start accepted for #{key}."
    when "stop" then "Stop accepted for #{key}."
    when "send"
      return "Message accepted for #{key}." unless result["queued"]

      entry = object_field(result, "queue_entry")
      due = entry["not_before"] ? " for #{TnextDisplayTime.cli(entry['not_before'])}" : ""
      "Queued message #{entry['id']}#{due}."
    when "archive" then "Archived #{key}."
    when "logs"
      blocks = result.fetch("blocks")
      return "No #{result.fetch('type')} log entries." if blocks.empty?

      blocks.map { |block| "[#{block['role'] || block['tool_name'] || block['kind']}] #{block['content']}" }
    when "pr-diff add" then "Linked pull request #{result['pull_request_id']}."
    when "pr-diff remove" then "Removed pull request link #{result['pull_request_id']}."
    end
  end
end

TnextCLI.register("agent", "Manage agents on a running host") do |args|
  TnextAgentCLI.run(args)
end
