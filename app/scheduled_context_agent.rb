# frozen_string_literal: true

module TnextScheduledContextAgent
  def scheduled_context_candidate(id, options)
    candidate = records.find { |item| item["request_id"] == id }
    if candidate && candidate["context_options"] != options
      raise TnextAgentRuns::RequestError.new(409, "This creation request was already used with different options.")
    end
    candidate
  end

  def scheduled_context_source(options)
    key, archive = options
    reconcile_run(read_record(key))
    with_state(key) do |source|
      require_writable_session(source)
      require_replacement_ready(source)
      if TnextAgentRunHistory::ACTIVE_PHASES.include?(source["phase"])
        raise TnextAgentRuns::RequestError.new(409, "Stop the running agent before context replacement.")
      end
      if current_inquiry(source) || pending_inquiry_answer(source)
        raise TnextAgentRuns::RequestError.new(409, "Answer or retire the unresolved inquiry before context replacement.")
      end
      unless scheduled_context_archivable?(source, archive)
        raise TnextAgentRuns::RequestError.new(409, "Process or remove ordinary queued work before context replacement.")
      end
      source
    end
  end

  def scheduled_context_parameters(source, options, id)
    _, archive, handoff, start, schedule = options
    handoff_prompt = if handoff
                       context_handoff(source, archive) +
                         "\n\nThe schedule connection moves to this replacement agent when it is ready. Schedule: #{schedule}."
                     end
    {
      "project_key" => source["project_key"], "prompt" => source["prompt"], "handoff_prompt" => handoff_prompt,
      "agent" => source["agent"], "name" => source["name"], "model" => source["model"], "start" => start,
      "reasoning_effort" => source["reasoning_effort"], "sandbox_mode" => TnextProjectDefaults.saved_sandbox(source),
      "template_key" => source["template_key"], "response_style_mode" => source["response_style_mode"],
      "client_request_id" => id
    }
  end

  def create_scheduled_context(operation, projects)
    create(operation.fetch("params"), projects, operation.fetch("system_message"), operation.fetch("options"))
  end

  def scheduled_context_outcome(candidate, operation)
    key, archive, _, start = operation.fetch("options")
    target = candidate.fetch("key")
    current = reconcile_run(candidate)
    session = current["session_id"] || live_run_events(current)["session_id"]
    started = !start || (!current["stop_requested_at"] && session.to_s.match?(/\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,255}\z/))

    source = read_record(key)
    return :committed if source && source["context_replaced_by"] == target
    return :rejected if !source || current["archive_requested_at"] || current["archived"]
    return current["phase"] == "finished" ? :failed : :pending unless started

    reconcile_run(source)
    with_state(key) do |source|
      if !source || source["current_run_id"] != operation["source_run_id"] || !scheduled_context_archivable?(source, archive)
        next :rejected
      end

      source["context_replaced_by"] = target
      archive ? archive_record(source, nil) : advance(source)
      :committed
    end
  end

  def finish_scheduled_context(target, source, outcome, schedule)
    with_state(target) do |candidate|
      if candidate.delete("context_pending_at")
        if outcome == :committed
          candidate["context_schedule_result"] = schedule
        else
          notice = outcome == :rejected ? "The source agent remains active because new work arrived before its archive completed." :
            "The replacement did not start. The source agent remains active."
          record_context_recovery(candidate, source, notice)
          candidate.delete("context_schedule_prompt")
          candidate.delete("context_handoff_prompt")
        end
        advance(candidate)
      end
      candidate
    end
  end

  def scheduled_context_reply(candidate, options, projects)
    schedule = candidate["context_schedule_result"]
    {
      "agent" => agent_with_links(candidate, projects).merge("schedule_key" => schedule && options[4]),
      "source_agent_key" => options[0], "archived" => schedule ? options[1] : false,
      "schedule_replacement" => schedule
    }.compact
  end

  private

  def scheduled_context_archivable?(source, archive)
    context_archivable?(source) &&
      (archive || queue_entries(source).none? { |entry| queue_visible?(entry) })
  end
end
