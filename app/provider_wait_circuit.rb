# frozen_string_literal: true

require_relative "shell_command_classifier"

# Reads only native tool-start records. The classifier does not invoke a shell.
class TnextProviderWaitCircuit
  THRESHOLD = 3
  ADAPTERS = %w[codex claude pi].freeze
  SHELL_TOOLS = %w[bash shell sh zsh exec command_execution].freeze
  WAITS = %w[sleep usleep wait].freeze

  def initialize(adapter)
    @adapter = adapter
    @classifier = TnextShellCommandClassifier.new(blocking_commands: WAITS)
    @seen = {}
    @count = 0
    @offset = 0
    @discard = false
  end

  def next_attempt
    @offset = 0
    @discard = false
    @seen.clear
  end

  def scan(path, max_event)
    return @incident if @incident
    return unless ADAPTERS.include?(@adapter) && File.file?(path)

    File.open(path, "rb") do |file|
      file.seek(@offset)
      file.each_line("\n", max_event + 1) do |line|
        complete = line.end_with?("\n")
        break if !complete && line.bytesize <= max_event

        @offset += line.bytesize
        found = inspect_line(line) if complete && !@discard && line.bytesize <= max_event
        return @incident = found if found

        @discard = !complete
      end
    end
    nil
  rescue Errno::ENOENT
    nil
  end

  private

  def inspect_line(line)
    event = JSON.parse(line.force_encoding(Encoding::UTF_8))
    return unless event.is_a?(Hash)

    calls(event).each do |id, tool, command|
      next unless id.is_a?(String) && !id.empty? && !@seen[id] && SHELL_TOOLS.include?(tool.to_s.downcase)

      @seen[id] = true
      next unless command.is_a?(String) && command.bytesize <= 32_768 && @classifier.blocking_wait?(command)

      @count += 1
      if @count >= THRESHOLD
        return { "observed_at" => Time.now.utc.iso8601(6), "threshold" => THRESHOLD,
                 "blocking_call_count" => @count, "trigger_call_id" => id, "adapter" => @adapter }
      end
    end
    nil
  rescue JSON::ParserError, ArgumentError
    nil
  end

  def calls(event)
    case @adapter
    when "codex"
      item = TnextProviderUsage.object(event["item"])
      return [[item["id"], item["type"], item["command"]]] if event["type"] == "item.started" && item["type"] == "command_execution"
    when "claude"
      if event["type"] == "assistant"
        message = TnextProviderUsage.object(event["message"])
        return Array(message["content"]).select { |part| TnextProviderUsage.object(part)["type"] == "tool_use" }.map do |part|
          [part["id"], part["name"], TnextProviderUsage.object(part["input"])["command"]]
        end
      end
    when "pi"
      if event["type"] == "tool_execution_start"
        return [[event["toolCallId"], event["toolName"], TnextProviderUsage.object(event["args"])["command"]]]
      end
    end
    []
  end
end

module TnextProviderCircuitRecovery
  private

  def recovery_entry(record)
    queue_entries(record).find do |entry|
      entry["source"] == "sleep_circuit_breaker_recovery" && entry["state"] == "queued" &&
        entry["source_key"] == record.dig("wait_incident", "id")
    end
  end

  def record_wait_incident(record, incident)
    return if record["wait_incident"] || record["stop_requested_at"]

    record["wait_incident"] = incident.merge("id" => record["current_run_id"], "ownership_generation" =>
      record.dig("delegation_edge", "ownership_generation"))
    advance(record)
  end

  def settle_wait_incident(record, invalid_session)
    incident = record["wait_incident"]
    record["assistant"] = nil
    report = {
      "type" => "sleep_circuit_breaker", "incident_id" => incident.fetch("id"), "expected_safety_behavior" => true,
      "parent_action" => "required", "cancels_on" => %w[manual_prompt ownership_change]
    }
    if record["run_wait_recovery"]
      report.merge!("state" => "suppressed", "reason" => "recovery_loop")
      notice = "Automatic recovery stopped after repeated waits. Review the run before continuing."
    elsif (reason = wait_recovery_blocker(record, incident, invalid_session))
      report.merge!("state" => "not_scheduled", "reason" => reason)
      notice = "Automatic recovery could not resume this native session. Review the run before continuing."
    else
      now = Time.now.utc
      command = %(tycho agent send #{record.fetch("key")} "Continue the work" --delay 60)
      instruction = @prompts.render("sleep_recovery", "command" => command)
      prompt = instruction
      delay = 60
      recovery = {
        "incident_id" => incident["id"], "instruction" => instruction, "delay_seconds" => delay,
        "stopped_at" => now.iso8601(6), "accepted_at" => now.iso8601(6),
        "not_before" => (now + delay).iso8601(6), "ownership_generation" => incident["ownership_generation"]
      }
      record["queue_entries"] ||= []
      record["queue_entries"] << {
        "id" => "sleep-recovery:#{incident['id']}", "source" => "sleep_circuit_breaker_recovery",
        "source_key" => incident["id"], "prompt" => prompt, "state" => "queued", "accepted_queued" => true,
        "accepted_at" => recovery["accepted_at"], "updated_at" => recovery["accepted_at"],
        "not_before" => recovery["not_before"], "wait_recovery" => recovery,
        "minimal" => record["run_minimal"]
      }
      report.merge!("state" => "scheduled", "parent_action" => "none", "scheduled_at" => recovery["accepted_at"],
                    "not_before" => recovery["not_before"], "delay_seconds" => recovery["delay_seconds"])
      bump_queue_revision(record)
      notice = "Stopped due to overusing sleep-like commands. Recovery is queued for 60 seconds."
    end
    stop_notice = provider_notice("system_notice", notice, incident)
    stop_notice["transcript_index"] = Array(record["transcript"]).length
    (record["provider_notices"] ||= []) << stop_notice
    finish(record, "stopped", notice, recovery: report)
  end

  def wait_recovery_blocker(record, incident, invalid_session)
    return "invalid_session" if invalid_session
    return "archive_requested" if record["archive_requested_at"]
    return "session_unavailable" unless record["session_id"]
    return "ownership_change" if record.dig("delegation_edge", "ownership_generation") != incident["ownership_generation"]

    nil
  end

  def eligible_wait_recovery(record, cancel_stale_recovery)
    return if record["context_pending_at"] || record["context_replacement_recovery"]

    entry = recovery_entry(record)
    return unless entry

    if entry.dig("wait_recovery", "ownership_generation") != record.dig("delegation_edge", "ownership_generation")
      cancel_wait_recovery(record, "Automatic recovery was cancelled because agent ownership changed.") if cancel_stale_recovery
      return
    end
    queue_due?(entry) ? [entry] : []
  end

  def cancel_wait_recovery(record, reason)
    entry = recovery_entry(record)
    return unless entry

    hold_queue(record, reason) if record["queue_hold_incident"] == entry["source_key"]
    settle_queue_entry(record, entry, "discarded")
    (record["provider_notices"] ||= []) << provider_notice("system_notice", reason, {})
    advance_queue(record)
    []
  end
end
