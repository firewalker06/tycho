# frozen_string_literal: true

module TnextAgentContext
  private

  def context_pressure(record, events = {})
    signal = events["context_signal"] || record["context_signal"]
    return nil unless signal

    id = Digest::SHA256.hexdigest(JSON.generate([record["current_run_id"], signal]))
    acknowledged = record["context_acknowledged"] == id
    dismissed = record["context_dismissed"] == true
    signal.merge(
      "signal_id" => id, "acknowledged" => acknowledged, "dismissed" => dismissed,
      "warning" => !acknowledged && !dismissed && %w[warning critical].include?(signal["state"]),
      "actions" => { "keep_going" => true, "archive" => context_archivable?(record), "clone_fresh" => true, "clone_with_handoff" => true }
    )
  end

  def set_context_pressure(key, action, body, projects)
    current = with_state(key) do |record|
      require_writable_session(record)
      if action == "acknowledge"
        pressure = context_pressure(record, live_run_events(record))
        unless pressure && pressure["signal_id"] == body["signal_id"]
          raise TnextAgentRuns::RequestError.new(409, "Context pressure changed. Refresh and try again.")
        end
        field, value = "context_acknowledged", pressure["signal_id"]
      else
        field, value = "context_dismissed", true
      end
      if record[field] != value
        record[field] = value
        advance(record)
      end
      record
    end
    { "agent" => agent_with_links(current, projects, records, live_run_events(current)) }
  end

  def require_replacement_ready(record)
    if record["context_pending_at"] || record["context_replacement_recovery"]
      raise TnextAgentRuns::RequestError.new(409, "Resolve context replacement before sending more work.")
    end
  end

  def context_archivable?(record)
    return false if record["archived"] || record["archive_requested_at"] || TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
    !archive_work_pending?(record)
  end

  def clone_context(source, body, projects, schedule_key)
    raise TnextAgentRuns::RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)

    archive = body["archive_source"] == true
    handoff = body["context_handoff"] == true
    start = body["start"] == true
    request_id = body["client_request_id"] || SecureRandom.uuid
    key = source["key"]
    options = [key, archive, handoff, start]
    existing = records.find { |entry| entry["request_id"] == request_id }
    if existing
      unless existing["context_options"] == options
        raise TnextAgentRuns::RequestError.new(409, "This creation request was already used with different options.")
      end
      candidate = reconcile(existing)
    else
      if archive && !context_archivable?(reconcile(source))
        raise TnextAgentRuns::RequestError.new(409, "The source cannot be archived while it has an active run, question, or queued work.")
      end
      params = {
        "project_key" => source["project_key"], "prompt" => handoff ? context_handoff(source, archive, schedule_key) : source["prompt"],
        "agent" => source["agent"], "name" => source["name"], "model" => source["model"], "start" => start,
        "reasoning_effort" => source["reasoning_effort"], "sandbox_mode" => TnextProjectDefaults.saved_sandbox(source),
        "template_key" => source["template_key"], "response_style_mode" => source["response_style_mode"], "client_request_id" => request_id
      }
      candidate = create(params, projects, nil, options)
    end
    archived = read_record(key)["context_replaced_by"] == candidate["key"]
    { "agent" => agent_with_links(candidate, projects, records, live_run_events(candidate)), "archived" => archived }
  end

  def reconcile_context_replacement(record)
    return record if @recovery_holds.key?(record["key"])
    return record unless record["context_pending_at"] && !record["context_options"][4]

    started = context_candidate_started?(record)
    failed = record["phase"] == "finished" || Time.iso8601(record["context_pending_at"]) + 4 <= Time.now
    return record unless started || failed

    target = record["key"]
    source_key = record["context_options"].first
    return record if @recovery_holds.key?(source_key)

    archived = false
    if started
      archived = with_state(source_key) do |source|
        if source && context_archivable?(source)
          source["context_replaced_by"] = target
          archive_record(source, nil)
          true
        else
          source && source["context_replaced_by"] == target
        end
      end
    end
    with_state(target) do |candidate|
      if candidate.delete("context_pending_at")
        unless archived
          record_context_recovery(candidate, source_key, archive_rejected: started)
        end
        advance(candidate)
      end
      candidate
    end
  end

  def record_context_recovery(candidate, source_key, archive_rejected:)
    request_stop(candidate, candidate["current_run_id"]) if TnextAgentRunHistory::ACTIVE_PHASES.include?(candidate["phase"])
    notice = archive_rejected ? @prompts.render("context_handoff_rejected") :
      "The replacement did not start. The source agent remains active."
    recovery = {
      "source_agent_key" => source_key, "pending_actions" => TnextAgentRunHistory::ACTIVE_PHASES.include?(candidate["phase"]) ? ["stop_replacement"] : [],
      "notice" => notice, "archive_rejected" => archive_rejected, "recorded_at" => timestamp
    }
    candidate["context_replacement_recovery"] = recovery
    candidate["replacement_notice"] = recovery
  end

  def context_candidate_started?(record)
    return true unless record["context_options"][3]
    return %w[success no_action_needed partial input_required].include?(record["result"]) if record["phase"] == "finished"

    !live_run_events(record)["session_id"].to_s.empty?
  end

  def context_handoff(source, archive, schedule_key, transfer = false)
    saved = Array(source["history"]).reverse.find { |run| !run["summary"].to_s.strip.empty? }
    last = source["finished_at"] ? source : saved
    summary = last && last["summary"]
    semantic = last && last.dig("result_details", "memory_handoff")
    heading = "Previous summary"
    if semantic.is_a?(Hash) && semantic["outcome"].is_a?(String) && !semantic["outcome"].strip.empty?
      sections = [semantic["outcome"]]
      %w[decisions continuing_context references lessons].each do |field|
        values = Array(semantic[field]).select { |item| item.is_a?(String) && !item.strip.empty? }
        sections << values.join("\n") unless values.empty?
      end
      summary = sections.join("\n\n")
      heading = "Handoff summary"
    end
    summary = "No completed-run summary is available." if summary.to_s.strip.empty?
    policy = archive ? "handoff_archived" : "handoff_active"
    move = transfer ? "The schedule connection moves to this replacement agent. " : ""
    state = @prompts.render("#{policy}_state", "transfer" => move)
    pending = archive_pending_entries(source)
    queued = pending.length
    inquiry = current_inquiry(source) || pending_inquiry_answer(source) ? "yes" : "no"
    if archive
      noun = pending.length == 1 ? "report" : "reports"
      queued = pending.empty? ? "none" : "#{pending.length} callback-only #{noun} preserved in archived history"
      inquiry = "none"
    end
    label = transfer ? "replaced schedule" : "schedule"
    instruction = @prompts.render("#{policy}_instruction")
    if archive
      instruction = "If this replacement does not start, the source stays active with its current state.\n#{instruction}"
    end
    <<~PROMPT.strip
      #{@prompts.render("context_handoff", "source_key" => source["key"])}

      #{heading}:
      #{limited_text(summary, 12 * 1024)}

      #{state}
      - queued work: #{queued}
      - unresolved inquiry: #{inquiry}
      - #{label}: #{schedule_key || "none"}

      #{instruction}
    PROMPT
  end

  def recover_context(key, action, projects)
    current = reconcile(read_record(key))
    recovery = current["context_replacement_recovery"]
    raise TnextAgentRuns::RequestError.new(409, "No context replacement recovery is pending.") unless recovery

    source = read_record(recovery["source_agent_key"].to_s)
    committed = source && source["context_replaced_by"] == key
    if action == "retry" && !committed && TnextAgentRunHistory::ACTIVE_PHASES.include?(current["phase"])
      change_run(key, "stop", { "run_id" => current["current_run_id"] }, projects)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3.0
      loop do
        current = reconcile(read_record(key))
        break unless TnextAgentRunHistory::ACTIVE_PHASES.include?(current["phase"])
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.05
      end
    end
    current = with_state(key) do |record|
      if !committed && (TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"]) || queue_entries(record).any? { |entry| queue_visible?(entry) })
        raise TnextAgentRuns::RequestError.new(409, "Stop the replacement and finish its queued work before clearing recovery.")
      end
      record.delete("context_replacement_recovery")
      advance(record)
      record
    end
    { "agent" => agent_with_links(current, projects) }
  end
end
