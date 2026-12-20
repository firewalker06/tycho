# frozen_string_literal: true

module TnextScheduleExecution
  def control(key, action, projects, request_id = nil)
    running_now = %w[run resume-and-run].include?(action)
    if running_now && request_id && (!request_id.is_a?(String) || !request_id.match?(TnextAgentRuns::REQUEST_ID))
      raise TnextScheduleStore::Error.new("Invalid schedule request ID.")
    end
    request_id = nil unless running_now
    synchronize do
      data = read_data
      record = active_record(data, key)
      now = schedule_now
      archive_session_record(data, record, now) if record["archiving_target"]
      persist(data) if reconcile_run(record, now)
      previous = record.fetch("manual_receipts", {})[request_id] if request_id
      if previous
        check_dispatch_action(previous, action)
        return replay_dispatch(record, previous, projects, now)
      end
      require_context_cutover_finished(record)
      pending = record["pending_dispatch"]
      if running_now && pending
        same_request = !pending["automatic"] && pending["manual_id"] == request_id
        check_dispatch_action(pending, action) if same_request
        receipt = finish_dispatch(data, record, projects)
        return receipt if same_request
      end

      if expired?(record, now)
        raise TnextScheduleStore::Error.new("Schedule #{key.inspect} ended at #{record["ends_at"]}", 409)
      end

      case action
      when "pause"
        set_status(record, "paused")
        record["paused_at"] = now.iso8601
        record["last_resume_reason"] = nil
      when "resume", "resume-and-run"
        resume_schedule(record, now)
        session_count = @runs.schedule_session_count(target_key(record), record["project_key"])
        if session_count.nil?
          record.delete("interaction_boundary")
        else
          record["interaction_boundary"] = session_count
        end
      end
      if running_now
        start_dispatch(data, record, projects, now, action: action, manual_id: request_id)
      else
        @runs.acknowledge_schedule_result(target_key(record), record["project_key"], key) if action == "resume"
        persist(data)
        { "schedule" => payload(record, now) }
      end
    end
  end

  def recover_context(projects)
    synchronize { read_data(projects) }
  end

  def recover_dispatches(projects)
    synchronize do
      data = read_data(projects)
      data.fetch("schedules").each do |record|
        next if record["archived"] == true

        begin
          archive_session_record(data, record, schedule_now) if record["archiving_target"]
          finish_dispatch(data, record, projects) if record["pending_dispatch"]
        rescue TnextScheduleStore::Error => error
          raise if error.status >= 500
        end
      end
    end
  end

  def tick(projects)
    synchronize do
      now = schedule_now
      result = { "started" => 0, "skipped" => 0, "queued" => 0, "completed" => 0, "failed" => 0, "dry_run" => false }
      @state.due_schedules(now.utc.iso8601(6)).each do |record|
        next if record["archived"] == true

        data = { "due_record" => record }
        recover_context_replacement(data, record, projects)
        next if record[TnextScheduledContext::PENDING]

        begin
          dispatch = nil
          archive_session_record(data, record, now) if record["archiving_target"]
          if record["pending_dispatch"]
            dispatch = finish_dispatch(data, record, projects)
          else
            persist(data) if reconcile_run(record, now)
            next if expired?(record, now) || %w[paused stopped].include?(payload(record, now)["status"])

            if record["next_due_at"].to_s.empty?
              due = next_due(record, now)
              if due
                record["next_due_at"] = due
                persist(data)
              end
            elsif Time.iso8601(record["next_due_at"]) <= now
              dispatch = start_dispatch(data, record, projects, now, automatic: true)
            end
          end
          if dispatch
            phase = %w[skipped queued started].find { |label| dispatch[label] }
            result[phase] += 1 if phase
          end
        rescue TnextScheduleStore::Error => error
          raise if error.status >= 500

          result["failed"] += 1 if record["last_status"] == "failed"
          if record["last_error"].to_s != error.message && error.status != 409
            record.merge!("last_error" => error.message, "last_status" => "failed")
            set_status(record, "stopped")
            persist(data)
          end
        end
      end
      result
    end
  end

  def schedule_for_agent(agent_key, project_key)
    synchronize do
      data = read_data
      record = data.fetch("schedules").find do |item|
        item["archived"] != true && item["project_key"] == project_key && target_key(item) == agent_key
      end
      next nil unless record

      now = schedule_now
      persist(data) if reconcile_run(record, now)
      payload(record, now) if target_key(record) == agent_key
    end
  end

  def user_schedule_resumptions(agent_key, input_id)
    synchronize do
      data = read_data
      rows = data.fetch("schedules").select { |row| !row["archived"] && target_key(row) == agent_key }
      return [] if rows.empty?

      now = schedule_now
      changed = rows.map { |row| reconcile_run(row, now) }.any?
      persist(data) if changed
      rows.filter_map do |row|
        row.slice("key", "name") if Array(row["resume_input_ids"]).include?(input_id)
      end
    end
  end

  private

  def expired?(record, now)
    !record["ends_at"].to_s.empty? && Time.iso8601(record["ends_at"]) <= now
  end

  def schedule_now
    return Time.now if @clock_file.empty?

    Time.iso8601(File.read(@clock_file).strip)
  rescue SystemCallError, IOError, ArgumentError
    raise TnextScheduleStore::Error.new("Schedule clock is unavailable.", 503)
  end

  def target_key(record)
    key = record["last_target_key"].to_s
    key.empty? ? record["agent_key"].to_s : key
  end

  def dispatch_target(record)
    return ["", nil] if record["archiving_target"]

    target = target_key(record)
    return [target, nil] if target.empty? || record["pending_dispatch"] || record[TnextScheduledContext::PENDING]

    archived = @runs.archived_schedule_target(target, record["project_key"])
    [archived ? "" : target, archived]
  end

  def retarget(record, existing)
    previous = target_key(existing)
    return if previous.empty? || record.values_at("agent_key", "project_key") == [previous, existing["project_key"]]

    if !existing["last_target_key"].to_s.empty? && @runs.schedule_target_busy?(previous, existing["project_key"], existing["key"])
      raise TnextScheduleStore::Error.new("Wait for the scheduled session to finish before changing its target.", 409)
    end

    # Keep completed runs and request receipts. Clear state that refers to the old session.
    record["previous_target_key"] = previous
    %w[last_target_key last_run_id last_occurrence_id last_status last_error last_started_at last_finished_at
       active_dispatches session_run_count interaction_boundary interaction_resume_at operator_input_count
       stopped_reason last_resume_reason].each { |field| record.delete(field) }
  end

  def schedule_execution_overrides(record)
    overrides = {}
    %w[agent model reasoning_effort].each do |field|
      value = record[field].to_s.strip
      overrides[field] = value unless value.empty?
    end
    overrides
  end

  def active_record(data, key)
    record = lookup(data, key)
    raise TnextScheduleStore::Error.new("Unknown schedule: #{key}", 404) if record["archived"] == true

    record
  end

  def set_status(record, status)
    record.merge!("status" => status, "paused" => status == "paused", "stopped" => status == "stopped")
    record.delete("stopped_reason")
    record.delete("operator_input_count")
  end

  def resume_schedule(record, now, reason = nil)
    set_status(record, "scheduled")
    record.merge!("resumed_at" => now.iso8601, "next_due_at" => next_due(record, now), "last_resume_reason" => reason)
    record.delete("interaction_resume_at")
  end

  def hold_for_operator(record, status, summary, input_count)
    set_status(record, "stopped")
    record.merge!("last_status" => status, "last_error" => summary, "stopped_reason" => "awaiting_input",
                  "last_resume_reason" => nil, "operator_input_count" => input_count)
  end

  def reconcile_operator_reply(record, now)
    count = record["operator_input_count"]
    return false unless record["stopped_reason"] == "awaiting_input" && count

    input = @runs.schedule_inputs(target_key(record))[count]
    return false unless input

    id = input["source"] == "inquiry_answer" ? input["client_request_id"] : input["id"]
    (record["resume_input_ids"] ||= []) << id
    resume_schedule(record, now, "user_message")
    record["interaction_resume_at"] = Time.now.utc.iso8601
    true
  end

  def start_dispatch(data, record, projects, now, install_system_message: false, automatic: false, action: nil, manual_id: nil)
    key = record.fetch("key")
    target, = dispatch_target(record)
    prompt = if record["message_source"] == "file" || (record["message_source"].nil? && record["message_file"])
               read_message(message_path(key, record["message_file"].to_s)).strip
             else
               record["message"].to_s.strip
             end
    system_message = nil
    if target.empty? || install_system_message
      system_message = record["system_message"].to_s
      system_message = self.class.system_prompt(record["name"] || key) if system_message.empty?
    end
    options = {
      "project_key" => record["project_key"], "name" => record["agent_name"] || record["name"] || key
    }.merge(schedule_execution_overrides(record))
    record["pending_dispatch"] = {
      "target" => target, "options" => options, "message" => prompt, "system_message" => system_message,
      "request_id" => "client-schedule-#{SecureRandom.hex(16)}", "requested_at" => now.iso8601,
      "automatic" => automatic, "action" => action, "manual_id" => manual_id
    }
    persist(data)
    finish_dispatch(data, record, projects)
  end

  def finish_dispatch(data, record, projects)
    error = nil
    transaction = @state.begin_write
    begin
      result = apply_dispatch(data, record, projects)
    rescue TnextScheduleStore::Error => failure
      error = failure
    end
    @state.commit_write(transaction)
    @state.finish_write(transaction)
    transaction = nil
    raise error if error

    key = result && result.dig("agent", "key")
    @runs.launch_scheduled_run(key) if key
    result
  ensure
    @state.finish_write(transaction)
  end

  def apply_dispatch(data, record, projects)
    pending = record.fetch("pending_dispatch")
    now = schedule_now
    receipt = lookup_dispatch_receipt(record, pending)
    if !receipt && expired?(record, now)
      record.delete("pending_dispatch")
      reconcile_run(record, now)
      persist(data)
      raise TnextScheduleStore::Error.new("Schedule #{record["key"].inspect} ended at #{record["ends_at"]}", 409)
    end
    receipt ||= deliver_dispatch(record, pending, projects)
    agent = receipt.fetch("agent")
    run_id = receipt["run_id"]
    entry = receipt["queue_entry"]
    accepted = {
      "occurrence_id" => pending["request_id"], "agent_key" => agent["key"], "run_id" => run_id,
      "first_run_id" => run_id, "queue_entry_id" => entry && entry["id"], "action" => pending["action"]
    }
    if pending["manual_id"]
      (record["manual_receipts"] ||= {})[pending["manual_id"]] = accepted.dup
      accepted["manual_id"] = pending["manual_id"]
    end
    if !record["active_dispatches"] && record["last_status"] == "started" && record["last_run_id"]
      record["active_dispatches"] = [{ "agent_key" => target_key(record), "run_id" => record["last_run_id"] }]
    end
    (record["active_dispatches"] ||= []) << accepted
    record.delete("pending_dispatch")
    record.merge!(
      "last_target_key" => agent["key"], "last_run_id" => run_id, "last_occurrence_id" => accepted["occurrence_id"],
      "last_status" => run_id ? "started" : "queued", "last_started_at" => run_id ? pending["requested_at"] : nil,
      "last_finished_at" => nil, "last_error" => nil, "last_resume_reason" => nil,
      "run_count" => record["run_count"].to_i + (run_id ? 1 : 0), "session_run_count" => agent["run_count"].to_i,
      "next_due_at" => next_due(record, now)
    )
    record["interaction_boundary"] = agent["run_count"].to_i if run_id
    record.delete("interaction_resume_at") if run_id
    reconcile_run(record, now)
    persist(data)
    dispatch_result(record, now, pending["request_id"], receipt)
  rescue TnextAgentRuns::ScheduleSkip => skipped
    record.delete("pending_dispatch")
    record["last_occurrence_id"] = pending["request_id"]
    if skipped.reason == "awaiting_input"
      hold_for_operator(record, skipped.operator_status, skipped.summary, skipped.input_count)
    else
      record.merge!("last_status" => "skipped", "last_error" => skipped.reason,
                    "skip_count" => record["skip_count"].to_i + 1, "next_due_at" => next_due(record, now))
      if skipped.reason == "interactive"
        set_status(record, "stopped")
        record.merge!("stopped_reason" => "interactive", "last_resume_reason" => nil)
      end
    end
    if pending["manual_id"]
      (record["manual_receipts"] ||= {})[pending["manual_id"]] = {
        "action" => pending["action"], "occurrence_id" => pending["request_id"], "skipped" => true
      }
    end
    persist(data)
    { "skipped" => true }
  rescue TnextAgentRuns::RequestError => error
    record.delete("pending_dispatch")
    record.merge!("last_status" => "failed", "last_error" => error.message)
    set_status(record, "stopped")
    persist(data)
    raise TnextScheduleStore::Error.new(error.message, 409)
  end

  def check_dispatch_action(entry, action)
    return if entry["action"].nil? || entry["action"] == action

    raise TnextScheduleStore::Error.new("This schedule request already used a different action.", 409)
  end

  def dispatch_result(record, now, request_id, receipt)
    result = receipt.select { |field, _| %w[agent accepted queued started queue_entry run_id replayed].include?(field) }
    result.merge("schedule" => payload(record, now), "occurrence_id" => request_id)
  end

  def replay_dispatch(record, accepted, projects, now)
    return { "skipped" => true } if accepted["skipped"]

    request_id = accepted["occurrence_id"]
    key = accepted["agent_key"]
    receipt = @runs.scheduled_acceptance(key, record["key"], request_id) if accepted["queue_entry_id"]
    receipt ||= {
      "agent" => @runs.agent_for_schedule(key, projects), "run_id" => accepted["run_id"],
      "accepted" => true, "queued" => false, "started" => true, "replayed" => true
    }
    dispatch_result(record, now, request_id, receipt)
  end

  def lookup_dispatch_receipt(record, pending)
    target = pending["target"]
    request_id = pending["request_id"]
    unless target.empty? || pending["system_message"]
      receipt = @runs.scheduled_acceptance(target, record["key"], request_id)
      return receipt if receipt
    end

    direct = @runs.schedule_receipt(target, request_id)
    if direct
      { "agent" => direct[0], "run_id" => direct[1], "accepted" => true, "queued" => false, "started" => true, "replayed" => true }
    end
  end

  def deliver_dispatch(record, pending, projects)
    key = record.fetch("key")
    target = pending["target"]
    request_id = pending["request_id"]
    unless target.empty? || projects.any? { |project| project["key"] == pending["options"]["project_key"] }
      raise TnextAgentRuns::RequestError.new(409, "The scheduled session is unavailable for this project.")
    end
    @runs.acknowledge_schedule_result(target, pending["options"]["project_key"], key) unless pending["automatic"]
    boundary = record["interaction_boundary"]
    if !boundary && record["last_run_id"]
      run = @runs.scheduled_run(target, record["last_run_id"])
      boundary = run["run_count"].to_i if run
    end
    agent, run_id = @runs.schedule_turn(target, pending["options"], projects, request_id, pending["message"], pending["system_message"],
                                        boundary, record["interaction_resume_at"])
    { "agent" => agent, "run_id" => run_id, "accepted" => true, "queued" => false, "started" => true, "replayed" => false }
  end

  def reconcile_run(record, now)
    changed = reconcile_dispatches(record)
    _, archived = dispatch_target(record)
    if archived
      prompt = (archived["run_system_message"] || archived["prompt"]).to_s
      record["system_message"] = prompt if record["system_message"].to_s.empty? && !prompt.empty?
      clear_archived_session(record, archived.fetch("key"))
      unless expired?(record, now)
        set_status(record, "scheduled")
        record["next_due_at"] ||= next_due(record, now)
      end
      changed = true
    end
    if expired?(record, now)
      return changed if record["last_status"] == "expired"

      set_status(record, "stopped")
      record.merge!("next_due_at" => nil, "last_status" => "expired", "last_error" => nil)
      return true
    end
    return true if reconcile_operator_reply(record, now)
    return changed if record["active_dispatches"] || record["last_status"] != "started"

    run = @runs.scheduled_run(target_key(record), record["last_run_id"])
    return false unless run && run["finished_at"]

    apply_run_outcome(record, run, true)
    true
  end

  def reconcile_dispatches(record)
    changed = false
    Array(record["active_dispatches"]).delete_if do |dispatch|
      entry = if dispatch["queue_entry_id"]
                @runs.scheduled_queue_entry(dispatch["agent_key"], record["key"], dispatch["occurrence_id"], dispatch["queue_entry_id"])
              end
      latest = dispatch["occurrence_id"] == record["last_occurrence_id"] && record["last_status"] != "expired"
      run_id = entry && entry["run_id"] || dispatch["run_id"]
      run = @runs.scheduled_run(dispatch["agent_key"], run_id) if run_id
      if !dispatch["first_run_id"] && !dispatch["run_id"] && entry && entry["first_run_id"]
        record["run_count"] = record["run_count"].to_i + 1
        dispatch["first_run_id"] = entry["first_run_id"]
        receipt = record.fetch("manual_receipts", {})[dispatch["manual_id"]] if dispatch["manual_id"]
        receipt["run_id"] = dispatch["first_run_id"] if receipt
        changed = true
      end
      if run_id && run_id != dispatch["run_id"]
        dispatch["run_id"] = run_id
        dispatch.delete("observed_run_id")
        if latest
          record.merge!("last_run_id" => run_id, "last_status" => "started", "interaction_boundary" => run && run["run_count"].to_i)
        end
        changed = true
      end
      if run && run["finished_at"] && dispatch["observed_run_id"] != run_id
        apply_run_outcome(record, run, latest)
        dispatch["observed_run_id"] = run_id
        changed = true
      end
      settled = if entry
                  %w[completed removed discarded].include?(entry["state"]) && (!run_id || dispatch["observed_run_id"])
                else
                  dispatch["observed_run_id"]
                end
      record["last_status"] = entry["state"] if latest && settled && !run_id
      changed = true if settled
      settled
    end
    changed
  end

  def apply_run_outcome(record, run, latest)
    return if !latest && record["last_status"] == "skipped"

    outcome = run["result"].to_s
    if (operator = @runs.schedule_operator_status(run))
      return unless latest

      record.merge!("last_status" => operator, "last_error" => run["summary"], "last_finished_at" => run["finished_at"])
      target = target_key(record)
      if @runs.schedule_session_count(target, record["project_key"]) == run["run_count"]
        hold_for_operator(record, operator, run["summary"], @runs.schedule_inputs(target).length)
      end
      return
    end
    failed = !%w[success no_action_needed partial].include?(outcome)
    if latest || (failed && record["last_status"] != "expired")
      record["last_started_at"] = run["started_at"]
      record["last_finished_at"] = run["finished_at"]
      record["last_status"] = outcome == "success" ? "succeeded" : outcome
      record["last_error"] = failed ? run["summary"] : nil
    end
    set_status(record, "stopped") if failed
  end
end
