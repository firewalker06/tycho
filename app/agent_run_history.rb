# frozen_string_literal: true

module TnextAgentRunHistory
  ACTIVE_PHASES = %w[pending claimed running].freeze
  RUN_FIELDS = %w[
    current_run_id run_count run_usage cost_snapshot provider_status provider_baseline provider_notices native_subagents_detected started_at output_started_at finished_at last_exit_code result summary assistant transcript
    run_prompt run_request_id run_request_fingerprint result_details summary_sections attachments run_queue_id run_queue_batch_id run_system_message run_minimal run_delegation delegation_start_run_id inquiry inquiry_response response_style_source provider_turn_completed
  ].freeze
  PRIVATE_FIELDS = %w[
    attachment_fallback retry_transcript attempt_output_started_at provider_codex_home run_attempt provider_resumed provider_baseline provider_notices retry_usage retry_pricing_context retry_claude_session_total retry_subagents wait_incident run_wait_recovery
    tycho_archive request_id fingerprint phase assistant transcript output_started_at result history context_signal context_acknowledged context_dismissed replacement_notice context_options context_pending_at project_context provider_turn_completed
    context_schedule_prompt context_schedule_result context_handoff_prompt
    run_prompt run_request_id run_adapter session_adapter auto_name_default
    run_request_fingerprint stop_requested_at result_details summary_sections
    stop_escalated_at queue_entries queue_batches queue_operations queue_only_ids queue_hold_reason queue_hold_incident queue_hold queue_resume_pending run_queue_id run_queue_batch_id run_system_message run_minimal archive_requested_at archive_receipt archive_intent archive_replacement
    clone_pending clone_source clone_request_id clone_fingerprint clone_work_token project_hidden_at_archive
    delegation_edge delegation_outbox delegation_reports run_delegation delegation_creation_run_id delegation_start_run_id archived_queue
    inquiry inquiry_response inquiry_receipts pending_inquiry_answer_id
  ].freeze

  private

  def change_run(key, action, body, projects)
    raise TnextAgentRuns::RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)

    reconcile(read_record(key))
    accepted_id = nil
    current = with_state(key) do |record|
      if action == "stop"
        require_writable_session(record)
        request_stop(record, body["run_id"].to_s)
      else
        accepted_id = accept_turn(record, body, projects)
      end
      record
    end
    current = reconcile(current)
    { "agent" => agent_with_links(current, projects), "run_id" => accepted_id }
  end

  def accept_turn(record, body, projects)
    require_writable_session(record)
    require_replacement_ready(record)
    request_id = body["client_request_id"].to_s.strip
    if body.key?("client_request_id") && !request_id.match?(TnextAgentRuns::REQUEST_ID)
      raise TnextAgentRuns::RequestError.new(400, "Invalid run request ID")
    end
    # A saved Start result still requires the delegated server identity.
    check_delegation_server(body)
    previous = request_id.empty? ? nil : all_runs(record).find { |run| run["run_request_id"] == request_id }
    answer = pending_inquiry_answer(record)
    # Use the answer text that this Start will save as the run prompt.
    prompt = previous ? previous["run_prompt"] : answer && answer["prompt"]
    prompt = (prompt || record["prompt"]).to_s
    fingerprint = Digest::SHA256.hexdigest(JSON.generate(body["parent_agent_key"].to_s.empty? ? [true, prompt] : [true, prompt, body["parent_agent_key"]]))
    if previous
      unless previous["run_request_fingerprint"] == fingerprint
        raise TnextAgentRuns::RequestError.new(409, "This run request was already used with a different prompt or action")
      end
      return previous["current_run_id"]
    end

    if answer
      return record["current_run_id"] if queue_entries(record).any? { |entry| queue_visible?(entry) }

      require_inquiry_run_available(record)
      apply_delegation_actor(record, body, projects)
      begin_input_with_queue(record, answer)
      record["delegation_start_run_id"] = delegated_action_run(body["parent_agent_key"].to_s.strip)
      record["run_request_id"] = request_id
      record["run_request_fingerprint"] = fingerprint
      advance_queue(record)
      return record["current_run_id"]
    end

    # Start is the action for the saved, unused prompt. Sending a later
    # instruction requires the composer and a new run request.
    return record["current_run_id"] if record["phase"] != "idle"
    unless directory_available?(record["workspace"].to_s)
      raise TnextAgentRuns::RequestError.new(400, "Project workspace is unavailable")
    end
    agent = record["agent"] || "codex"
    ensure_executable(agent, harness_execution(agent))

    apply_delegation_actor(record, body, projects)
    begin_turn(record, prompt, request_id, fingerprint, minimal: record["run_minimal"])
    record["delegation_start_run_id"] = delegated_action_run(body["parent_agent_key"].to_s.strip)
    advance(record)
    record["current_run_id"]
  end

  def begin_turn(record, prompt, request_id, fingerprint, queue_id = nil, system_message = nil, minimal: nil)
    entry = queue_entries(record).find { |item| item["id"] == queue_id } if queue_id
    recovery = entry if entry && entry["wait_recovery"]
    cancel_wait_recovery(record, "Automatic recovery was cancelled when a new run started.") unless recovery
    if record["current_run_id"]
      history = record["history"] ||= []
      saved = record.select { |field, _| RUN_FIELDS.include?(field) }
      saved["run_prompt"] ||= record["prompt"]
      history << saved
    end
    if (handoff = record.delete("context_handoff_prompt"))
      prompt = "#{handoff}\n\n#{prompt}"
    end
    make_directory(File.join(@root, record["key"].to_s))
    record.merge!(
      "phase" => "pending", "current_run_id" => SecureRandom.uuid, "run_count" => record["run_count"].to_i + 1,
      "run_prompt" => prompt, "run_request_id" => request_id, "run_request_fingerprint" => fingerprint, "run_queue_id" => queue_id, "run_queue_batch_id" => nil,
      "run_system_message" => system_message, "run_minimal" => minimal, "run_delegation" => delegated_run_stamp(record), "response_style_source" => nil,
      "delegation_start_run_id" => nil,
      "started_at" => timestamp, "output_started_at" => nil, "transcript" => nil, "finished_at" => nil, "last_exit_code" => nil, "pid" => nil,
      "summary" => "Run in progress", "assistant" => nil, "result" => nil, "stop_requested_at" => nil,
      "provider_turn_completed" => nil,
      "result_details" => nil, "summary_sections" => nil, "attachments" => nil,
      "run_usage" => nil, "cost_snapshot" => nil, "provider_status" => nil, "context_signal" => nil
    )
    %w[context_signal provider_codex_home run_attempt provider_resumed provider_baseline provider_notices retry_usage retry_pricing_context attachment_fallback retry_transcript attempt_output_started_at
       retry_claude_session_total retry_subagents wait_incident native_subagents_detected run_usage cost_snapshot provider_status].each do |field|
      record.delete(field)
    end
    record["run_wait_recovery"] = recovery && recovery["wait_recovery"]
    record.delete("inquiry")
    record.delete("inquiry_response")
    record.delete("pending_inquiry_answer_id") if queue_id && queue_id == record["pending_inquiry_answer_id"]
  end

  def require_writable_session(record)
    if record["archived"] || record["archive_requested_at"]
      raise TnextAgentRuns::RequestError.new(409, "This session is archived or is being archived.")
    end
  end

  def request_stop(record, requested_id)
    if !requested_id.empty? && requested_id != record["current_run_id"]
      return if all_runs(record).any? { |run| run["current_run_id"] == requested_id }

      raise TnextAgentRuns::RequestError.new(409, "The selected run has changed. Refresh the conversation.")
    end
    unless ACTIVE_PHASES.include?(record["phase"])
      cancel_wait_recovery(record, "The operator cancelled automatic recovery.")
      return
    end
    return if record["stop_requested_at"]

    record["stop_requested_at"] = timestamp
    if record["phase"] == "pending"
      finish(record, "stopped", "Run stopped.")
    else
      advance(record)
    end
  end

  def with_state(key)
    if @state.write_transaction_open?
      result = yield read_record(key)
    else
      file = File.open(File.join(@root, "#{key}.lock"), File::RDWR | File::CREAT, 0o600)
      if file.flock(File::LOCK_EX)
        transaction = @state.begin_write
        result = yield read_record(key)
        @state.commit_write(transaction)
      end
    end
    result
  ensure
    @state.finish_write(transaction)
    file.close if file
  end

  def all_runs(record)
    runs = Array(record["history"])
    record["current_run_id"] ? runs + [record] : runs
  end

  def run_summary(record, run, actions)
    details = run["result_details"] || run
    native = run.dig("run_usage", "native_subagents")
    {
      "kind" => "run_summary", "content" => run["summary"],
      "created_at" => run["finished_at"], "metadata" => @attachments.references(record, {
        "summary_id" => run["current_run_id"], "run_id" => run["current_run_id"], "run_number" => run["run_count"], "status" => run["result"],
        "started_at" => run["started_at"], "cost_snapshot" => run["cost_snapshot"],
        "native_subagents_detected" => run["native_subagents_detected"] || (native.is_a?(Hash) && !native.empty?),
        "summary_sections" => details["summary_sections"], "attachments" => details["attachments"],
        "delegated_actions" => actions,
        "response_style_source" => run["response_style_source"]
      }.compact, run["finished_at"])
    }
  end

  def run_blocks(record, projects = nil, live = nil, snapshot = nil)
    blocks = []
    runs = all_runs(record)
    children = projects ? delegated_children(record, snapshot || records) : []
    actions = delegated_summary_actions(children, runs, projects)
    if !runs.empty? || record["project_context"]
      blocks << message("system", project_context_text(record, projects), record["created_at"])
    end
    if runs.empty? && !record["run_system_message"].to_s.empty?
      blocks << message("system", record["run_system_message"], record["created_at"])
    end
    if runs.empty? && record["run_count"] == 0 && !record["clone_source"] && !record["context_options"] &&
       !record["prompt"].to_s.empty?
      blocks << message("user", record["prompt"], record["created_at"])
    end
    runs.each do |run|
      instruction = run["run_system_message"].to_s
      blocks << message("system", instruction, run["started_at"]) unless instruction.empty?
      unless run["run_queue_id"] || (record["tycho_archive"] && run["run_prompt"] == "")
        handoff = run["run_count"] == 1 && record.dig("context_options", 2)
        input = message(handoff ? "system" : "user", (run["run_prompt"] || record["prompt"]).to_s, run["started_at"])
        input["metadata"] = run["inquiry_response"] if run["inquiry_response"]
        blocks << input
      end
      events = {}
      transcript = run["transcript"]
      assistant = run["assistant"].to_s
      if run["finished_at"].nil? && record["phase"] == "running"
        events = live || live_run_events(record)
        transcript = Array(run["retry_transcript"]) + attempt_transcript(run, events)
        assistant = events["assistant"].to_s
        assistant = "" if structured_result?(parse_object(assistant))
      end
      output_at = run["output_started_at"] || run["started_at"]
      output = Array(transcript)
      notices = Array(run["provider_notices"]).group_by { |event| [event["transcript_index"].to_i, output.length].min }
      output.each_with_index do |event, index|
        append_provider_notices(blocks, notices[index])
        blocks << event.merge("created_at" => event["created_at"] || output_at)
      end
      append_provider_notices(blocks, notices[output.length])
      last_output = output.reverse.find { |event| event["role"] == "assistant" }
      if !assistant.strip.empty? && (!last_output || last_output["content"] != assistant)
        blocks << message("assistant", assistant, run["finished_at"] || output_at)
      end
      if events["provider_turn_completed"] || provider_turn_completed?(record, run)
        blocks << { "kind" => "turn_completed", "content" => "turn.completed", "created_at" => run["finished_at"] || output_at,
                    "metadata" => { "run_id" => run["current_run_id"] } }
      end
      preview = run["finished_at"] ? run : provider_usage_state(run, events)
      usage = usage_block(run, preview["run_usage"], preview["provider_status"])
      blocks << usage if usage
      if run["finished_at"] && (!record["tycho_archive"] || run["summary"])
        blocks << run_summary(record, run, actions[run["current_run_id"]])
      end
    end
    if (notice = record["replacement_notice"])
      blocks << { "kind" => "context_replacement_notice", "content" => notice["notice"],
                  "metadata" => notice, "created_at" => notice["recorded_at"] }
    end
    blocks.concat(delegation_history(record, projects, children)) if projects
    archived_queue = Array(record["archived_queue"])
    archived_inquiry = current_inquiry(record) if record["archived"]
    unless archived_queue.empty? && !archived_inquiry
      blocks << { "kind" => "archived_work", "created_at" => record["archived_at"],
                  "content" => archived_queue.empty? ? "" : "Pending work was archived without running.",
                  "metadata" => { "entries" => archived_queue, "inquiry" => archived_inquiry }.compact }
    end
    blocks.reject! { |block| block["kind"] == "delegation_event" && block.dig("metadata", "event") == "agent_started" }
    queue_blocks(record, blocks)
  end

  def project_context_text(record, projects = nil)
    key = record["project_key"]
    context = record["project_context"] || {}
    name = context["name"] || project_for(Array(projects), key)&.fetch("name", nil) || key
    path = context["path"] || record["workspace"]
    @prompts.render("project_context", "project_key" => key, "project_name" => name, "project_path" => path)
  end

  def provider_turn_completed?(record, run)
    return run["provider_turn_completed"] if run.key?("provider_turn_completed")
    return false unless run["finished_at"]

    # Older records saved the provider log before they saved this event flag.
    run_id = run["current_run_id"].to_s
    return false unless run_id.match?(self.class::REQUEST_ID)

    key = record["key"]
    results = (@legacy_turn_completions ||= {})
    results.fetch([key, run_id]) do
      directory = run_file(key, run_id)
      results[[key, run_id]] = @logs.paths(directory).any? do |path|
        File.basename(path).match?(/\A(?:[0-9]+-)?events\.jsonl\z/) && log_contains_completed_turn?(path)
      end
    end
  end

  def log_contains_completed_turn?(path)
    each_saved_event_line(path) do |line|
      return true if line.include?('"turn.completed"') && parse_object(line)["type"] == "turn.completed"
    end
    false
  rescue SystemCallError, IOError
    false
  end

  def attempt_transcript(record, events)
    observed_at = record["attempt_output_started_at"] || record["output_started_at"] || record["started_at"]
    Array(events["transcript"]).map { |event| event.merge("created_at" => observed_at) }
  end

  def append_provider_notices(blocks, notices)
    Array(notices).each { |notice| blocks << notice.reject { |key, _| key == "transcript_index" } }
  end
end
