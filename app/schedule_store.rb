# frozen_string_literal: true

require "digest"
require "json"
require_relative "agent_runs"
require_relative "schedule_cron"
require_relative "schedule_execution"
require_relative "schedule_lifecycle"
require_relative "schedule_loop_settings"
require_relative "scheduled_context"

class TnextScheduleStore
  include TnextScheduleExecution
  include TnextScheduleLifecycle
  include TnextScheduleLoopSettings
  include TnextScheduledContext

  class Error < StandardError
    attr_reader :status

    def initialize(message, status = 400)
      @status = status
      super(message)
    end
  end

  class Expired < Error
    attr_reader :ends_at

    def initialize(record)
      @ends_at = record.fetch("ends_at")
      super("Schedule #{record.fetch("key").inspect} ended at #{@ends_at}", 409)
    end
  end

  class MissingMessageFile < Error; end

  attr_reader :harnesses

  FIELDS = %w[name cron timezone ends_at project_key agent_name agent_key agent model reasoning_effort
              system_message message_source message message_file].freeze

  def initialize(state_dir, runs, daemon, clock_file = "")
    @harnesses = runs.harnesses
    @state = TnextLocalState.new(state_dir)
    @lock = File.join(state_dir, "schedules.lock")
    @message_root = File.join(state_dir, "schedules")
    @runs = runs
    @daemon = daemon
    @clock_file = clock_file
  end

  def system_prompt(title)
    TnextManagedPrompts.new(@state).render("schedule", "title" => title)
  end

  def list(include_archived = false)
    synchronize do
      data = read_data
      rows = data.fetch("schedules")
      rows = rows.reject { |record| record["archived"] == true } unless include_archived
      now = schedule_now
      changed = rows.map { |record| record["archived"] != true && reconcile_run(record, now) }.any?
      persist(data) if changed
      schedules = rows.map do |record|
        row = payload(record, now)
        missing = record["archived"] ? nil : missing_message_file(record)
        row["missing_message_file"] = missing if missing
        row
      end
      [schedules, @daemon.status(data.fetch("daemon", { "status" => "stopped" }))]
    end
  end

  def agent_roles
    synchronize do
      now = schedule_now
      read_definitions.fetch("schedules").filter_map do |record|
        next if record["archived"] || target_key(record).empty?

        { "agent_key" => target_key(record), "status" => schedule_status(record, now) }
      end
    end
  end

  def daemon_control(action, attrs)
    return @daemon.control(action, attrs) if action == "stop"

    missing = synchronize do
      read_data.fetch("schedules").filter_map do |record|
        next if record["archived"] == true

        cron_expression(record)
        path = missing_message_file(record, action)
        { "key" => record["key"], "path" => path } if path
      end
    end
    result = @daemon.control(action, attrs)
    result["missing_message_files"] = missing if action == "restart"
    result
  end

  def validate_definitions(projects)
    synchronize do
      read_definitions.fetch("schedules").each do |record|
        validate(record.dup, projects) unless record["archived"] == true
      end
    end
  end

  def find(key)
    synchronize do
      data = read_data
      record = active_record(data, key)
      now = schedule_now
      persist(data) if reconcile_run(record, now)
      payload(record, now)
    end
  end

  def project_schedule_keys(project_key)
    synchronize do
      read_data.fetch("schedules").select { |record| record["project_key"] == project_key && !record["archived"] }
        .map { |record| record["key"] }
    end
  end

  def save(key, attrs, projects)
    synchronize do
      data = read_definitions
      existing = active_record(data, key) if key
      new_key = key || attrs["key"].to_s.strip
      raise Error.new("Schedule key cannot be changed") if key && attrs.key?("key") && attrs["key"].to_s.strip != key
      raise Error.new("Schedule requires key") if new_key.empty?
      if !existing && data.fetch("schedules").any? { |record| record["key"] == new_key }
        raise Error.new("Duplicate schedule key #{new_key.inspect}")
      end
      if existing
        require_context_cutover_finished(existing)
        check_version(attrs, definition_version(existing))
      end
      if existing && (existing["pending_dispatch"] || existing["archiving_target"])
        raise Error.new("A schedule operation is being recovered. Try the edit again.", 409)
      end
      if existing && attrs.key?("message_version")
        reference = existing["message_file"].to_s
        content = read_message(message_path(key, reference))
        check_version({ "version" => attrs["message_version"] }, message_version(existing, reference, content))
      end

      record = existing ? existing.dup : { "key" => new_key, "ends_at" => nil, "next_due_at" => nil }
      FIELDS.each do |field|
        record[field] = attrs[field].to_s.strip unless attrs[field].nil?
      end
      retarget(record, existing) if existing && !attrs["agent_key"].nil?
      validate(record, projects)
      if !existing || %w[cron timezone ends_at].any? { |field| record[field] != existing[field] }
        record["next_due_at"] = next_due(record)
      end

      rows = data.fetch("schedules")
      existing ? rows[rows.index(existing)] = record : rows << record
      persist(data)
      payload(record)
    end
  end

  def message(key, attrs = nil, override = nil, file_alias = false)
    synchronize do
      record = active_record(read_data, key)
      unless record["message_source"] == "file"
        raise Error.new("Schedule #{key.inspect} does not use a message_file", file_alias ? 400 : 404)
      end

      reference = override.to_s.strip
      reference = record["message_file"].to_s if reference.empty?
      path = message_path(key, reference)
      content = read_message(path)

      revision = message_version(record, reference, content)
      if attrs
        check_version(attrs, revision)
        content = attrs["content"].to_s
        TnextAgentRunPlatform.replace(path, content)
        revision = message_version(record, reference, content)
      end
      { "key" => key, "message_file" => reference, "path" => path, "content" => content, "version" => revision }
    end
  rescue Errno::ENOENT, Errno::EACCES
    raise Error.new("Run message file unavailable", 404)
  end

  private

  def synchronize(&operation)
    TnextAgentRunPlatform.lock(@lock, File::LOCK_EX, &operation)
  rescue SystemCallError, IOError, JSON::ParserError
    raise Error.new("Schedule storage is unavailable", 503)
  end

  def read_data(projects = nil)
    data = read_definitions
    recover_context_replacements(data, projects)
    data
  end

  def read_definitions
    rows = @state.all("schedule")
    unless rows.all? { |record| record.is_a?(Hash) && record["key"].is_a?(String) }
      raise Error.new("Schedule storage is invalid", 503)
    end

    extras = @state.read("scheduler", "definitions") || {}
    extras.merge("schedules" => rows)
  rescue JSON::ParserError
    raise Error.new("Schedule storage is invalid", 503)
  end

  def persist(data)
    if (due = data["due_record"])
      @state.save_schedule(due)
    else
      @state.save_schedules(data.fetch("schedules"), data.reject { |key, _| key == "schedules" })
    end
  end

  def lookup(data, key)
    data.fetch("schedules").find { |record| record["key"] == key } ||
      raise(Error.new("Unknown schedule: #{key}", 404))
  end

  def version(record)
    Digest::SHA256.hexdigest(JSON.generate(record))
  end

  def message_version(record, reference, content)
    version([record["key"], reference, record["message_source"], record["message_file"], content])
  end

  def check_version(attrs, current)
    return unless attrs.key?("version") && attrs["version"] != current

    raise Error.new("This schedule changed. Cancel and reopen the editor to load the saved version.", 409)
  end

  def definition_version(record)
    version(record.select { |field, _| field == "key" || FIELDS.include?(field) })
  end

  def schedule_status(record, now)
    return "archived" if record["archived"] == true
    return "stopped" if expired?(record, now)

    record["status"] || (record["paused"] ? "paused" : record["stopped"] ? "stopped" : "scheduled")
  end

  def payload(record, now = schedule_now)
    row = record.reject do |field, _|
      field == TnextScheduledContext::PENDING || %w[pending_dispatch manual_receipts active_dispatches last_occurrence_id archiving_target archiving_refresh
         interaction_boundary interaction_resume_at operator_input_count resume_input_ids].include?(field)
    end
      .merge("version" => definition_version(record))
    row["name"] = row["key"] if row["name"].to_s.empty?
    row["agent_name"] = row["name"] if row["agent_name"].to_s.empty?
    row["timezone"] = "local" if row["timezone"].to_s.empty?
    row["message_source"] ||= row["message_file"].to_s.empty? ? "inline" : "file"
    row["status"] = schedule_status(row, now)
    row["next_due_at"] = nil if expired?(row, now)
    row["enabled"] = row["archived"] != true
    row["paused"] = row["status"] == "paused"
    row["stopped"] = row["status"] == "stopped"
    row["run_count"] = row["run_count"].to_i
    row["skip_count"] = row["skip_count"].to_i
    row["stopped_reason"] = record["stopped_reason"]
    row["last_resume_reason"] = record["last_resume_reason"]
    count = row["archived"] == true ? nil : @runs.schedule_session_count(target_key(row), row["project_key"])
    row["session_run_count"] = count || row.fetch("session_run_count", row["run_count"]).to_i
    row
  rescue ArgumentError
    raise Error.new("Schedule storage is invalid", 503)
  end

  def validate(record, projects)
    key = record.fetch("key")
    project_key = record["project_key"].to_s
    raise Error.new("Schedule #{key.inspect} target requires project_key") if project_key.empty?
    project = projects.find { |entry| entry["key"] == project_key }
    unless project
      raise Error.new("Schedule #{key.inspect} references unknown project #{project_key.inspect}")
    end

    record["timezone"] = "local" if record["timezone"].to_s.empty?
    unless %w[local UTC].include?(record["timezone"])
      raise Error.new("Schedule #{key.inspect} timezone must be local or UTC")
    end
    record["ends_at"] = parse_end(key, record["ends_at"])
    cron_expression(record)
    record["agent"] = record["agent"].to_s.strip.downcase
    record["reasoning_effort"] = record["reasoning_effort"].to_s.strip.downcase
    unless record["agent"].empty? || @harnesses.names.include?(record["agent"])
      raise Error.new("Schedule #{key.inspect} has unsupported harness #{record["agent"].inspect}")
    end
    target, = dispatch_target(record)
    @runs.validate_schedule_overrides(target, project, schedule_execution_overrides(record))

    record["message_source"] = record["message_file"].to_s.empty? ? "inline" : "file" if record["message_source"].to_s.empty?
    if record["message_source"] == "file"
      message_path(key, record["message_file"].to_s)
      record.delete("message")
    else
      raise Error.new("Schedule #{key.inspect} target requires message") if record["message"].to_s.empty?

      record["message_source"] = "inline"
      record.delete("message_file")
    end
  rescue TnextAgentRuns::RequestError => error
    raise Error.new("Schedule #{key.inspect}: #{error.message}", error.status)
  end

  def parse_end(key, value)
    return nil if value.to_s.empty?

    time = Time.iso8601(value)
    raise ArgumentError unless time.strftime("%Y-%m-%dT%H:%M:%S") == value[0, 19]

    time.iso8601
  rescue ArgumentError
    raise Error.new("Schedule #{key.inspect} ends_at must be an ISO 8601 timestamp")
  end

  def cron_expression(record)
    key = record.fetch("key")
    raise Error.new("Schedule #{key.inspect} requires cron") if record["cron"].to_s.empty?

    TnextScheduleCron.new(record["cron"])
  rescue ArgumentError => error
    raise Error.new("Schedule #{key.inspect} has invalid cron: #{error.message}")
  end

  def next_due(record, now = schedule_now)
    return nil if expired?(record, now)
    due = cron_expression(record).next_after(now, record["timezone"])
    return nil if due && expired?(record, due)

    due&.iso8601
  end

  def missing_message_file(record, action = nil)
    validate_message_file(record)
    nil
  rescue MissingMessageFile => error
    raise Error.new(error.message) if action == "start"

    record["message_file"]
  rescue Error => error
    raise Error.new(error.message) if action
  end

  def validate_message_file(record)
    reference = record["message_file"].to_s
    source = record["message_source"]
    message_path(record["key"], reference) if source == "file" || (source.nil? && !reference.empty?)
  end

  def message_path(key, reference)
    components = reference.split("/", -1)
    if components.shift != "schedules" || components.empty? ||
        components.any? { |component| ["", ".", ".."].include?(component) || component.match?(/[\\:\x00-\x1f]/) }
      raise Error.new("Schedule #{key.inspect} message_file must be a relative path under schedules/")
    end

    path = @message_root
    raise Error.new("Schedule message cannot use a symbolic link") if File.symlink?(path)
    components.each do |component|
      path = File.join(path, component)
      raise Error.new("Schedule message cannot use a symbolic link") if File.symlink?(path)
    end
    unless File.file?(path)
      raise MissingMessageFile.new("Schedule #{key.inspect} message_file does not exist: #{reference}", 404)
    end

    path
  end

  def read_message(path)
    content = File.binread(path).force_encoding(Encoding::UTF_8)
    raise Error.new("Run message file must contain UTF-8 text") unless content.valid_encoding?

    content
  rescue Errno::ENOENT
    raise MissingMessageFile.new("Run message file unavailable", 404)
  rescue Errno::EACCES
    raise Error.new("Run message file unavailable", 404)
  end
end
