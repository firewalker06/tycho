# frozen_string_literal: true

module TnextScheduledContext
  PENDING = "pending_context_replacement"

  def replace_scheduled_context(source, body, projects)
    key = body["expected_schedule_key"].to_s.strip
    raise TnextScheduleStore::Error.new("A schedule target replacement requires the expected schedule key.", 409) if key.empty?

    id = body.fetch("client_request_id") { SecureRandom.uuid }
    unless id.is_a?(String) && id.match?(TnextAgentRuns::REQUEST_ID)
      raise TnextScheduleStore::Error.new("Invalid creation request ID.")
    end

    options = [source["key"], body["archive_source"] == true, body["context_handoff"] == true, body["start"] == true, key]
    synchronize do
      data = read_data
      candidate = @runs.scheduled_context_candidate(id, options)
      next @runs.scheduled_context_reply(candidate, options, projects) if candidate && !candidate["context_pending_at"]

      record = data.fetch("schedules").find { |row| row["key"] == key && !row["archived"] }
      unless record
        raise TnextScheduleStore::Error.new("Schedule #{key.inspect} no longer exists.", 409)
      end
      operation = record[PENDING]
      if operation
        unless operation["request_id"] == id && operation["options"] == options
          raise TnextScheduleStore::Error.new("A context replacement is already pending for this schedule.", 409)
        end
      else
        validate_context_target(record, source)
        source = @runs.scheduled_context_source(options)
        system_message = record["system_message"].to_s
        system_message = self.class.system_prompt(record["name"] || key) if system_message.empty?
        operation = {
          "request_id" => id, "options" => options, "source_run_id" => source["current_run_id"],
          "params" => @runs.scheduled_context_parameters(source, options, id), "system_message" => system_message
        }
        record[PENDING] = operation
        persist(data)
      end

      candidate = settle_context_replacement(data, record, projects)
      @runs.scheduled_context_reply(candidate, options, projects)
    end
  end

  def require_context_archive_safe(agent_key)
    synchronize do
      read_data.fetch("schedules").each do |record|
        operation = record[PENDING]
        next unless operation

        if operation["options"][0] == agent_key || @runs.scheduled_context_candidate(operation["request_id"], operation["options"])&.fetch("key") == agent_key
          require_context_cutover_finished(record)
        end
      end
    end
  end

  private

  def validate_context_target(record, source)
    source_key = source["key"]
    configured = record["agent_key"].to_s
    unless record["project_key"] == source["project_key"] && record["last_target_key"] == source_key &&
        (configured.empty? || configured == source_key)
      raise TnextScheduleStore::Error.new("Schedule #{record["key"].inspect} no longer targets agent #{source_key.inspect}.", 409)
    end
    if record["pending_dispatch"] || record["archiving_target"]
      raise TnextScheduleStore::Error.new("A schedule operation is being recovered. Try context replacement again.", 409)
    end
  end

  def require_context_cutover_finished(record)
    return unless record[PENDING]

    raise TnextScheduleStore::Error.new("This schedule has a pending context replacement.", 409)
  end

  def recover_context_replacements(data, projects)
    data.fetch("schedules").each { |record| recover_context_replacement(data, record, projects) }
  end

  def recover_context_replacement(data, record, projects)
    settle_context_replacement(data, record, projects) if record[PENDING]
  rescue TnextAgentRuns::RequestError => error
    raise if error.status >= 500
  end

  def settle_context_replacement(data, record, projects)
    operation = record.fetch(PENDING)
    id = operation.fetch("request_id")
    options = operation.fetch("options")
    begin
      candidate = @runs.scheduled_context_candidate(id, options)
      candidate ||= @runs.create_scheduled_context(operation, projects) if projects
    rescue TnextAgentRuns::RequestError => error
      if error.status < 500
        record.delete(PENDING)
        persist(data)
      end
      raise
    end
    return nil unless candidate
    unless candidate["context_pending_at"]
      record.delete(PENDING)
      persist(data)
      return candidate
    end

    # Hold the scheduler lock across the two stores. The source-side marker is
    # the commit decision. A restart can publish the target after that write.
    target = candidate.fetch("key")
    if record["last_target_key"] == target
      outcome = :committed
    else
      outcome = @runs.scheduled_context_outcome(candidate, operation)
      if outcome == :committed
        reconcile_run(record, schedule_now)
        record["previous_target_key"] = options[0]
        record["last_target_key"] = target
        record["agent_key"] = target unless record["agent_key"].to_s.empty?
        record["interaction_boundary"] = candidate["run_count"].to_i
        record.delete("interaction_resume_at")
        record["operator_input_count"] = 0 if record.key?("operator_input_count")
        persist(data)
      end
    end
    return candidate if outcome == :pending

    schedule = payload(record) if outcome == :committed
    candidate = @runs.finish_scheduled_context(target, options[0], outcome, schedule)
    record.delete(PENDING)
    persist(data)
    candidate
  end
end
