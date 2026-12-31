# frozen_string_literal: true

require "digest"
require_relative "agent_runs"

module TnextCLI
  QUEUE_WORK_HELP = <<~TEXT
    Usage: tycho queue-work COMMAND [--server KEY] [--json]
      process AGENT_KEY --entry-ids IDS --expected-entry-ids IDS [--continue-batch ID] [--continue-inquiry ID]
      remove AGENT_KEY --entry-ids IDS --expected-entry-ids IDS [--reason REASON]
      complete AGENT_KEY BATCH_ID --dispositions-json JSON
      discard AGENT_KEY [--reason REASON] [--expected-batch-id BATCH_ID]
    Use COMMAND --help for options.
  TEXT
  QUEUE_USAGE = {
    "read" => "queue AGENT_KEY",
    "process" => "queue-work process AGENT_KEY --entry-ids IDS --expected-entry-ids IDS [--continue-batch ID] [--continue-inquiry ID]",
    "remove" => "queue-work remove AGENT_KEY --entry-ids IDS --expected-entry-ids IDS [--reason REASON]",
    "complete" => "queue-work complete AGENT_KEY BATCH_ID --dispositions-json JSON",
    "discard" => "queue-work discard AGENT_KEY [--reason REASON] [--expected-batch-id BATCH_ID]"
  }.freeze
  QUEUE_FIELDS = {
    "--entry-ids" => "IDS", "--expected-entry-ids" => "IDS", "--dispositions-json" => "JSON", "--reason" => "REASON",
    "--expected-batch-id" => "BATCH_ID", "--continue-batch" => "ID", "--continue-inquiry" => "ID"
  }.freeze
  QUEUE_OPTIONS = {
    "read" => [], "process" => %w[--entry-ids --expected-entry-ids --continue-batch --continue-inquiry],
    "remove" => %w[--entry-ids --expected-entry-ids --reason],
    "complete" => %w[--dispositions-json], "discard" => %w[--reason --expected-batch-id]
  }.freeze

  def self.queue_command(group, args)
    read = group == "queue"
    if !read && (args.empty? || (args.length == 1 && HELP_FLAGS.include?(args[0])))
      return puts(QUEUE_WORK_HELP)
    end

    terminator = args.index("--")
    json = (terminator ? args.take(terminator) : args).include?("--json")
    action = read ? "read" : args[0]
    if action == "cleanup-migrations"
      raise UsageError, "queue-work cleanup-migrations is retired. Tycho Next has no Tycho queue migration receipts."
    end
    if !read && (action == "read" || !QUEUE_USAGE.key?(action))
      raise UsageError, "Unknown queue-work command. Use tycho queue-work --help."
    end

    usage = "Usage: tycho #{QUEUE_USAGE.fetch(action)} [--server KEY] [--json]"
    arguments = read ? args : args.drop(1)
    return puts(usage) if arguments.length == 1 && HELP_FLAGS.include?(arguments[0])

    positional = []
    allowed = %w[--server --json] + QUEUE_OPTIONS.fetch(action)
    options = parse(arguments, allowed, fields: QUEUE_FIELDS, positional: positional)
    raise UsageError, usage unless positional.length == (action == "complete" ? 2 : 1)

    key, batch_id = positional
    unless key.ascii_only? && key.match?(TnextAgentRuns::KEY)
      raise UsageError, "Use the exact Tycho Next agent key."
    end
    expected_batch = options["--expected-batch-id"]
    if (batch_id || expected_batch) && !queue_id?(batch_id || expected_batch)
      raise UsageError, "Use the exact queue-work batch ID."
    end

    payload = queue_command_payload(action, options)
    reason = queue_reason(options, "Discarded by operator after failed dispatch") if action == "discard"
    client = TnextCliClient.new(server_key(options))
    queue = "/agents/#{key}/prompt-queue"
    path = batch_id ? "/agents/#{key}/queue-work/#{batch_id}/complete" : "#{queue}/#{action}"
    payload = JSON.generate(queue_discard_body(client, queue, expected_batch, reason)) if action == "discard"
    result = client.request("POST", path, body: payload)
    result.delete("agent")
    print_queue_command(action, result, json)
  rescue UsageError => error
    failure(error, json, 64)
  rescue TnextCliClient::Error, TnextRuntimeConfig::Error, TnextConnectedServers::Error, SystemCallError, IOError => error
    failure(error, json, 1)
  end

  def self.queue_command_payload(action, options)
    case action
    when "process", "remove"
      ids = queue_ids(options, "--entry-ids")
      expected = queue_ids(options, "--expected-entry-ids")
      body = { "entry_ids" => ids.sort, "expected_entry_ids" => expected }
      body["reason"] = queue_reason(options, "") if action == "remove" && options.key?("--reason")
      %w[--continue-batch --continue-inquiry].each do |flag|
        next unless options.key?(flag)

        raise UsageError, "Use the exact ID for #{flag}" unless queue_id?(options[flag])
        body[flag.delete_prefix("--").tr("-", "_")] = options[flag]
      end
      # The canonical selection and snapshot identify a retry after response loss.
      body["client_request_id"] = "client-queue-#{Digest::SHA256.hexdigest(JSON.generate([action, body]))}"
      JSON.generate(body)
    when "complete"
      queue_completion_payload(options["--dispositions-json"])
    else
      "{}"
    end
  end

  def self.queue_completion_payload(value)
    label = "--dispositions-json"
    text = queue_utf8(value, label)
    # An odd number of backslashes starts a real escape. The native encoder
    # truncates decoded strings at a zero byte, including object keys.
    if text.match?(/(?:\A|[^\\])(?:\\\\)*\\u0000/)
      raise UsageError, "#{label} cannot contain an escape for a zero byte."
    end

    dispositions = JSON.parse(text)
    unless dispositions.is_a?(Array) && !dispositions.empty?
      raise UsageError, "#{label} requires a non-empty JSON array."
    end

    # Check the encoded request too. The native JSON parser can decode an
    # unpaired surrogate to bytes that are invalid UTF-8.
    request = queue_utf8(JSON.generate({ "dispositions" => dispositions }), label)
    # Spinel keeps the last value for repeated object keys. Count keys in
    # complete string tokens so escaped quotes and colons in values are safe.
    if queue_json_key_count(request) != queue_json_key_count(text) + 1
      raise UsageError, "#{label} cannot contain duplicate object keys."
    end

    request
  rescue JSON::ParserError
    raise UsageError, "#{label} requires a non-empty JSON array."
  rescue JSON::GeneratorError
    raise UsageError, "#{label} cannot be encoded as a JSON request."
  end

  def self.queue_json_key_count(text)
    text.scan(/"(?:[^"\\]|\\.)*"[ \t\r\n]*:?/).count { |token| token.end_with?(":") }
  end

  def self.queue_utf8(value, label)
    text = value.to_s.dup.force_encoding(Encoding::UTF_8)
    raise UsageError, "#{label} must be valid UTF-8." unless text.valid_encoding?

    text
  end

  def self.queue_reason(options, default)
    reason = queue_utf8(options["--reason"], "--reason").strip
    reason.empty? ? default : reason
  end

  def self.queue_ids(options, name)
    text = options[name].to_s
    ids = text.split(",", -1).map(&:strip) if text.ascii_only?
    unless ids && !ids.empty? && ids.uniq == ids && ids.all? { |id| queue_id?(id) }
      raise UsageError, "#{name} requires a comma-separated list of distinct queue entry IDs."
    end

    ids
  end

  def self.queue_id?(id)
    id.ascii_only? && id.match?(TnextPromptQueueActions::QUEUE_ENTRY_ID)
  end

  def self.queue_discard_body(client, path, expected_batch, reason)
    snapshot = client.request("GET", path)["prompt_queue"]
    unless snapshot.is_a?(Hash) && snapshot["revision"].is_a?(Integer)
      raise TnextCliClient::Error, "The host did not return a queue snapshot."
    end
    batch = snapshot["queue_work"]
    unless batch.is_a?(Hash) && batch["batch_id"].is_a?(String) && batch["state"] == "failed"
      raise TnextCliClient::Error, "There is no failed queue batch to discard."
    end
    if expected_batch && expected_batch != batch["batch_id"]
      raise TnextCliClient::Error, "The queue batch changed. Review it and try again."
    end

    { "reason" => reason, "expected_batch_id" => batch["batch_id"], "expected_revision" => snapshot["revision"] }
  end

  def self.print_queue_command(action, result, json)
    case action
    when "read"
      unless result["read"] == true && result["batch"].is_a?(Hash) && result["content"].is_a?(String)
        raise TnextCliClient::Error, "The host did not return a queue claim."
      end
      message = ["Read queue for #{result['agent_key']} (#{result['consumed_count']} entries).",
                 "Queue-work batch #{result['batch']['batch_id']} (#{result['batch']['state']}).", "", result["content"]]
    when "process", "remove"
      status, field = action == "process" ? ["started", "processed_entry_ids"] : ["removed", "removed_entry_ids"]
      unless result["status"] == status && result[field].is_a?(Array)
        raise TnextCliClient::Error, "The host did not accept the queue selection."
      end
      message = ["Queue action #{status} (#{result[field].length} entries)."]
      message << "The host already accepted this selection." if result["replayed"]
    when "complete", "discard"
      batch = result["batch"]
      unless batch.is_a?(Hash) && (action == "complete" ? [true, false].include?(result["accepted"]) : result["discarded"] == true)
        raise TnextCliClient::Error, "The host did not return a queue batch outcome."
      end
      message = ["Queue-work batch #{batch['batch_id']} (#{batch['state']})."]
      unresolved = Array(result["unresolved_entry_ids"])
      message << "Unresolved entries: #{unresolved.join(', ')}" unless unresolved.empty?
      if result["accepted"] == false
        result.merge!("ok" => false, "error" => "The host rejected one or more dispositions.")
        if json
          puts JSON.generate(result)
        else
          warn(result["error"], *message)
          Array(result["errors"]).each { |error| warn "#{error['entry_id']}: #{error['code']}" }
        end
        return 1
      end
    end
    json ? puts(JSON.generate(result)) : puts(message)
    nil
  end
end

TnextCLI.register("queue AGENT_KEY", "Read or inspect a queue-work batch") do |args|
  TnextCLI.queue_command("queue", args)
end

TnextCLI.register("queue-work --help", "Manage durable queue work") do |args|
  TnextCLI.queue_command("queue-work", args)
end
