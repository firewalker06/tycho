# frozen_string_literal: true

module TnextScheduleLifecycle
  def session_action(key, action, projects)
    synchronize do
      data = read_data
      record = active_record(data, key)
      require_context_cutover_finished(record)
      now = schedule_now
      if action == "refresh-session" && expired?(record, now)
        raise TnextScheduleStore::Error.new("Schedule #{key.inspect} ended at #{record["ends_at"]}", 409)
      end
      validate_message_file(record) if action == "refresh-session" && !record["archiving_target"]

      finish_dispatch(data, record, projects) if record["pending_dispatch"]
      archived = archive_session_record(data, record, now, action == "refresh-session")
      if action == "refresh-session"
        set_status(record, "scheduled")
        record["next_due_at"] = next_due(record, now)
        begin
          start_dispatch(data, record, projects, now)
        rescue TnextScheduleStore::Error => error
          if error.status < 500
            set_status(record, "stopped")
            record.merge!("last_status" => "failed", "last_error" => error.message)
            persist(data)
          end
          raise
        end
      else
        archived
      end
    end
  end

  def archive_sessions(projects)
    keys = synchronize do
      read_data.fetch("schedules").reject { |record| record["archived"] == true }.map { |record| record["key"] }
    end
    archived = []
    skipped = []
    failed = []
    keys.each do |key|
      begin
        result = session_action(key, "archive-session", projects)
        (result["archived"] ? archived : skipped) << result
      rescue TnextScheduleStore::Error => error
        outcome = { "schedule_key" => key, "error" => error.message }
        (error.status == 409 ? skipped : failed) << outcome
      end
    end
    { "archived" => archived, "skipped" => skipped, "failed" => failed, "archive_count" => archived.length }
  end

  def remove(key, archive_definition, projects)
    synchronize do
      data = read_data
      record = active_record(data, key)
      require_context_cutover_finished(record)
      if record["pending_dispatch"] || record["archiving_target"]
        raise TnextScheduleStore::Error.new("A schedule operation is being recovered. Try again.", 409)
      end

      if archive_definition
        @runs.with_idle_schedule_agent(target_key(record), record["project_key"]) do
          record.merge!("archived" => true, "next_due_at" => nil)
          set_status(record, "archived")
          persist(data)
        end
        next({ "schedule" => payload(record) })
      end

      target = @runs.agent_for_schedule(target_key(record), projects)
      target = nil if target && target["project_key"] != record["project_key"]
      data.fetch("schedules").delete(record)
      persist(data)
      agents = target ? [target] : []
      { "deleted" => true, "key" => key, "agents" => agents,
        "agent" => target, "detached_agent_keys" => agents.map { |agent| agent["key"] } }
    end
  rescue TnextAgentRuns::Busy => error
    raise TnextScheduleStore::Error.new(error.message, error.status)
  end

  def loop_definition(agent_key, projects)
    agent = @runs.agent_for_schedule(agent_key, projects)
    raise TnextScheduleStore::Error.new("Unknown agent: #{agent_key}", 404) unless agent

    synchronize do
      data = read_data
      rows = data.fetch("schedules")
      existing = rows.find { |record| record["archived"] != true && target_key(record) == agent_key }
      keys = rows.map { |record| record["key"] }
      stem = "#{agent["project_key"]}-#{agent["name"]}-loop".downcase.gsub(/[^a-z0-9-]+/, "-")
      key = stem
      suffix = 2
      while keys.include?(key)
        key = "#{stem}-#{suffix}"
        suffix += 1
      end
      settings = loop_settings
      { "agent" => agent, "existing" => existing && payload(existing), "key" => key,
        "settings" => settings, "ends_at" => default_loop_end(settings["end_time"]) }
    end
  end

  def create_loop(agent_key, attrs, projects)
    result = synchronize do
      data = read_data
      rows = data.fetch("schedules")
      agent = @runs.agent_for_schedule(agent_key, projects)
      raise TnextScheduleStore::Error.new("Unknown agent: #{agent_key}", 404) unless agent
      raise TnextScheduleStore::Error.new("Archived sessions are read-only.", 409) if agent["archived"]
      if agent["context_replacement_pending"] || agent["context_replacement_recovery"]
        raise TnextScheduleStore::Error.new("Resolve context replacement before starting a loop.", 409)
      end
      raise TnextScheduleStore::Error.new("Stop the running agent before starting a loop.", 409) if agent["running"]
      if rows.any? { |record| record["archived"] != true && target_key(record) == agent_key }
        raise TnextScheduleStore::Error.new("This session already belongs to a schedule.", 409)
      end

      key = attrs["schedule_key"].to_s.strip
      raise TnextScheduleStore::Error.new("Schedule key is required.") if key.empty?
      if rows.any? { |record| record["key"] == key }
        raise TnextScheduleStore::Error.new("Duplicate schedule key #{key.inspect}.", 409)
      end

      interval = Integer(attrs["interval_minutes"].to_s, 10)
      raise TnextScheduleStore::Error.new("Loop interval must be between 1 and 59 minutes.") unless interval.between?(1, 59)
      end_value = attrs["ends_at"].to_s
      local = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})\z/.match(end_value)
      if local
        date = Time.local(local[1].to_i, local[2].to_i, local[3].to_i, local[4].to_i, local[5].to_i)
        raise ArgumentError unless date.strftime("%Y-%m-%dT%H:%M") == end_value

        end_value = date.iso8601
      end
      ends_at = parse_end(key, end_value)
      now = schedule_now
      unless ends_at && Time.iso8601(ends_at) > now
        raise TnextScheduleStore::Error.new("Loop end time must be in the future.")
      end

      message = attrs["message"].to_s.strip
      template_key = attrs["loop_template"].to_s
      unless template_key.empty?
        template = loop_settings.fetch("prompt_templates").find { |item| item["key"] == template_key }
        unless template && message == template["prompt"].strip
          raise TnextScheduleStore::Error.new("The prompt template changed. Reload this form to choose a current prompt.", 409)
        end
      end

      name = attrs["name"].to_s.strip
      name = "Loop #{agent["name"]}" if name.empty?
      record = {
        "key" => key, "name" => name, "cron" => "*/#{interval} * * * *", "timezone" => "local", "ends_at" => ends_at,
        "agent_key" => agent_key, "agent_name" => agent["name"], "project_key" => agent["project_key"],
        "agent" => agent["agent"], "model" => agent["model"], "reasoning_effort" => agent["reasoning_effort"],
        "system_message" => self.class.system_prompt(name), "message_source" => "inline", "message" => message
      }
      validate(record, projects)
      rows << record
      begin
        start_dispatch(data, record, projects, now, install_system_message: true)
      rescue TnextScheduleStore::Error => error
        if error.status < 500
          rows.delete(record)
          persist(data)
        end
        raise
      end
    end
    begin
      unless TnextScheduleDaemon::ACTIVE.include?(@daemon.status["status"])
        @daemon.control("start", { "ensure_running" => true, "dry_run" => false })
      end
    rescue TnextScheduleStore::Error => error
      result["warning"] = "Loop started. #{error.message}"
    end
    result["daemon"] = @daemon.status
    result
  rescue ArgumentError
    raise TnextScheduleStore::Error.new("Loop interval and end time must be valid.")
  end

  private

  def default_loop_end(end_time)
    now = schedule_now.getlocal
    hour, minute = end_time.split(":").map(&:to_i)
    end_at = Time.local(now.year, now.month, now.day, hour, minute)
    if end_at <= now
      tomorrow = Time.utc(now.year, now.month, now.day) + 86_400
      end_at = Time.local(tomorrow.year, tomorrow.month, tomorrow.day, hour, minute)
    end
    end_at.strftime("%Y-%m-%dT%H:%M")
  end

  def clear_archived_session(record, previous)
    record.merge!("previous_target_key" => previous, "last_target_key" => nil,
                  "agent_key" => nil, "last_run_id" => nil, "session_run_count" => 0, "run_count" => 0,
                  "last_status" => nil, "last_error" => nil, "active_dispatches" => [], "last_occurrence_id" => nil)
  end

  def archive_session_record(data, record, now, refreshing = false)
    key = record.fetch("key")
    target = record["archiving_target"] || target_key(record)
    if target.empty?
      return { "archived" => false, "schedule_key" => key, "reason" => "no_session", "schedule" => payload(record, now) }
    end

    # Keep this intent until both stores agree. A repeat or the daemon can
    # finish a stop or archive after a process exit between the two writes.
    record["archiving_target"] = target
    record["archiving_refresh"] ||= refreshing
    persist(data)
    archived = @runs.archive_schedule_agent(target, record["project_key"], record["archiving_refresh"])
    clear_archived_session(record, archived ? target : nil)
    record.delete("archiving_target")
    record.delete("archiving_refresh")
    persist(data)
    { "archived" => archived, "schedule_key" => key, "agent_key" => archived ? target : nil,
      "reason" => archived ? nil : "no_session", "schedule" => payload(record, now) }
  rescue TnextAgentRuns::Busy => error
    record.delete("archiving_target")
    record.delete("archiving_refresh")
    persist(data)
    raise TnextScheduleStore::Error.new(error.message, error.status)
  rescue TnextAgentRuns::RequestError => error
    raise TnextScheduleStore::Error.new(error.message, error.status)
  end
end
