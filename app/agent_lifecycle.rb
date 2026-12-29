# frozen_string_literal: true

module TnextAgentLifecycle
  SETTINGS = %w[name template_key prompt agent model reasoning_effort sandbox_mode].freeze

  def self.lifecycle_route?(method, parts)
    return method == "POST" && [nil, "preview"].include?(parts[3]) && parts.length <= 4 if parts[2] == "archive"

    (%w[PATCH PUT DELETE].include?(method) && parts.length == 3) ||
      (method == "POST" && parts.length == 4 && %w[archive clone].include?(parts[3])) ||
      (%w[PATCH PUT].include?(method) && parts.length == 4 && parts[3] == "delegation")
  end

  def lifecycle_request(method, parts, body, projects, schedules = nil)
    # Schedule recovery can lock agent records. Check the hold before the lifecycle lock.
    if schedules && (method == "DELETE" || (method == "POST" && parts[3] == "archive"))
      schedules.require_context_archive_safe(parts[2])
    elsif schedules && method == "POST" && parts[2] == "archive" && parts.length == 3 && body.is_a?(Hash)
      archive_keys(body).each { |key| schedules.require_context_archive_safe(key) }
    elsif schedules && method == "POST" && parts[3] == "clone" && body.is_a?(Hash) && lifecycle_flag?(body["archive_source"])
      schedules.require_context_archive_safe(parts[2])
    end
    raise TnextAgentRuns::RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)

    payload = with_lifecycle_lock do
      if parts[2] == "archive"
        parts[3] == "preview" ? archive_preview(body, projects) : archive_many(body, projects)
      else
        key = parts[2]
        hidden_access = :write if method == "DELETE" || parts[3] == "archive"
        accessible_record!(key, projects, hidden_access)
        case parts[3]
        when "clone" then clone_saved_agent(key, body, projects)
        when "archive" then archive_one(key, body)
        when "delegation" then change_delegation(key, body, projects)
        else
          method == "DELETE" ? archive_one(key, body) : { "agent" => edit_saved_agent(key, body, projects) }
        end
      end
    end
    [200, payload]
  end

  def lifecycle_view(key, mode, projects)
    hidden_access = :read if mode == "archive"
    record = accessible_record!(key, projects, hidden_access)
    agent = agent_with_links(reconcile(record), projects)
    preview = nil
    if mode == "archive" && !agent["archived"]
      preview = lifecycle_preview({ "keys" => [key] }, projects)
    end
    [agent, preview, TnextProjectDefaults.templates(project_for(projects, record["project_key"]))]
  end

  def lifecycle_preview(body, projects)
    raise TnextAgentRuns::RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)

    with_lifecycle_lock { archive_preview(body, projects) }
  end

  private

  def with_lifecycle_lock(&block)
    TnextAgentRunPlatform.lock(File.join(@root, "lifecycle.lock"), File::LOCK_EX, &block)
  end

  def accessible_record!(key, projects, hidden_access = nil)
    record = read_record(key)
    unless agent_project(record, projects, hidden_access)
      raise TnextAgentRuns::RequestError.new(404, "Unknown agent: #{key}")
    end
    record
  end

  def saved_settings(record, body, project)
    options = record.select { |field, _| SETTINGS.include?(field) }
    options.merge!(body.select { |field, _| SETTINGS.include?(field) })
    SETTINGS.each do |field|
      options[field] = options[field].to_s.strip
    end
    options["reasoning_effort"] = options["reasoning_effort"].downcase
    saved_template = record["template_key"].to_s
    saved_template = "custom" if saved_template.empty?
    options["template_key"] = saved_template if options["template_key"].empty?
    options["agent"] = options["agent"].downcase
    options["agent"] = TnextProjectDefaults::HARNESS if options["agent"].empty?
    options["sandbox_mode"] = TnextProjectDefaults.saved_sandbox(record) if options["sandbox_mode"].empty?
    if options["name"].empty?
      raise TnextAgentRuns::RequestError.new(400, "Name is required")
    end
    if body.key?("workspace") && body["workspace"] != record["workspace"]
      raise TnextAgentRuns::RequestError.new(400, "Use the saved workspace")
    end
    template = TnextProjectDefaults.template(project, options["template_key"])
    if !template && options["template_key"] != saved_template
      raise TnextAgentRuns::RequestError.new(400, "Unknown agent template: #{options["template_key"]}")
    end
    style = lifecycle_response_style(record, body, template)
    options["response_style"] = style
    options["response_style_mode"] = TnextResponseStyle.storage_mode(style)
    validate_creation(options, record["workspace"].to_s, options["prompt"], options["sandbox_mode"],
                      options["model"], options["reasoning_effort"], options["agent"], false)
    if options["agent"] != record["agent"] || options["reasoning_effort"] != record["reasoning_effort"].to_s
      validated_harness(options["agent"], options["reasoning_effort"])
    end
    %w[model reasoning_effort].each { |field| options[field] = nil if options[field].empty? }
    options
  end

  def lifecycle_response_style(record, body, template)
    case body["response_style_mode"].to_s.strip.downcase
    when "global" then nil
    when "disabled" then false
    when "template" then template ? template["response_style"] : TnextResponseStyle.saved_override(record)
    when "", "current" then TnextResponseStyle.saved_override(record)
    else raise TnextAgentRuns::RequestError.new(400, "Invalid response style")
    end
  end

  def edit_saved_agent(key, body, projects)
    reconcile(read_record(key))
    updated = with_state(key) do |current|
      require_writable_session(current)
      if TnextAgentRunHistory::ACTIVE_PHASES.include?(current["phase"])
        raise TnextAgentRuns::RequestError.new(409, "Agent is running")
      end
      settings = saved_settings(current, body, project_for(projects, current["project_key"]))
      changed = settings.any? { |field, value| current[field] != value }
      renamed = settings["name"] != current["name"] || (body.key?("name") && !changed)
      preserved_name = current.delete("auto_name_default") if renamed
      if changed || preserved_name
        current["run_prompt"] ||= current["prompt"] if current["current_run_id"]
        current.merge!(settings)
        advance(current)
      end
      current
    end
    @hooks.publish("agent.updated", updated, updated.slice("name", "workspace", "template_key", "agent", "model", "reasoning_effort"))
    agent_with_links(updated, projects)
  end

  def clone_saved_agent(key, body, projects)
    request_id = body["client_request_id"].to_s.strip
    if body.key?("client_request_id") && !request_id.match?(TnextAgentRuns::REQUEST_ID)
      raise TnextAgentRuns::RequestError.new(400, "Invalid clone request ID")
    end
    if lifecycle_flag?(body["context_handoff"]) || lifecycle_flag?(body["replace_schedule_target"])
      raise TnextAgentRuns::RequestError.new(409, "This clone is unavailable")
    end
    archive = lifecycle_flag?(body["archive_source"])
    start = lifecycle_flag?(body["start"])
    confirmed = lifecycle_flag?(body["archive_unresolved_inquiry"])
    token = body["expected_work_token"]
    if confirmed || token
      unless confirmed && archive && !start && !body.key?("context_handoff")
        raise TnextAgentRuns::RequestError.new(409, "Confirmation applies only to Clone and archive.")
      end
      raise TnextAgentRuns::RequestError.new(400, "Missing archive work confirmation") if token.to_s.empty?
    end
    fingerprint = Digest::SHA256.hexdigest(JSON.generate(body.sort.to_h))
    previous = nil
    created = with_state(key) do |current|
      unless request_id.empty?
        previous = records.find { |record| record["clone_source"] == key && record["clone_request_id"] == request_id }
      end
      if previous
        if fingerprint != previous["clone_fingerprint"]
          raise TnextAgentRuns::RequestError.new(409, "This clone request was used with different options")
        end
        finish_saved_clone(previous, current)
      else
        require_writable_session(current)
        check_clone_archive(current, token) if archive
        project = project_for(projects, current["project_key"])
        options = saved_settings(current, body, project)
        workspace = current["workspace"].to_s
        unless directory_available?(workspace)
          raise TnextAgentRuns::RequestError.new(400, "Project workspace is unavailable")
        end
        if start
          execution = validated_harness(options["agent"], options["reasoning_effort"].to_s)
          ensure_executable(options["agent"], execution, true)
        end
        build_agent_record(options.merge("workspace" => workspace), project, "", nil, start).tap do |target|
          target.merge!("clone_source" => key, "clone_request_id" => request_id, "clone_fingerprint" => fingerprint)
          target["clone_pending"] = true if archive
          target["clone_work_token"] = token if confirmed
          save_record(target)
          finish_saved_clone(target, current)
        end
      end
    end
    unless previous
      fields = created.slice("name", "agent", "model", "reasoning_effort").merge("source_agent_key" => key)
      @hooks.publish("agent.cloned", created, fields)
    end
    public_target = agent_with_links(reconcile(created), projects)
    { "agent" => public_target, "source_agent_key" => key, "archived" => archive }
  end

  def lifecycle_flag?(value)
    %w[true yes on 1].include?(value.to_s.downcase)
  end

  def check_clone_archive(source, token)
    if token && (token != archive_work_token(source) || !current_inquiry(source))
      raise TnextAgentRuns::RequestError.new(409, "Source work changed. Review the inquiry again.")
    end
    if source["archived"] || source["archive_requested_at"] || TnextAgentRunHistory::ACTIVE_PHASES.include?(source["phase"]) ||
        archive_work_pending?(source, token)
      raise TnextAgentRuns::RequestError.new(409, "Stop the agent and resolve queued work before clone and archive")
    end
  end

  def finish_saved_clone(target, source)
    if target["clone_pending"]
      unless source["archived"] && source["archive_replacement"] == target["key"]
        check_clone_archive(source, target["clone_work_token"])
        source["archive_replacement"] = target["key"]
        archive_record(source, nil)
      end
      target.delete("clone_pending")
      target.delete("clone_work_token")
      save_record(target)
    end
    target
  end

  def recover_lifecycle
    with_lifecycle_lock do
      records.each do |record|
        next if @recovery_holds.key?(record["key"]) || @recovery_holds.key?(record["clone_source"])

        if record["clone_pending"]
          with_state(record["clone_source"]) do |source|
            if source && source["archive_replacement"] == record["key"]
              finish_saved_clone(record, source)
            else
              @state.delete_agent(record["key"])
            end
          end
        elsif record["archive_intent"]
          commit_archive(record["key"], record["archive_intent"])
        end
      rescue TnextAgentRuns::RequestError
        next
      end
    end
  end

  def archive_keys(body)
    keys = body["keys"]
    unless keys.is_a?(Array) && !keys.empty? && keys.length <= 500 &&
        keys.all? { |key| key.is_a?(String) && key.match?(TnextAgentRuns::KEY) }
      raise TnextAgentRuns::RequestError.new(400, "Specify valid agent keys")
    end
    keys.uniq
  end

  def archive_preview(body, projects)
    roots = archive_keys(body)
    roots.each { |key| require_writable_session(accessible_record!(key, projects, :read)) }
    members = archive_members(roots, projects)
    { "scope" => { "root_keys" => roots.sort, "member_keys" => members.sort },
      "agents" => members.map { |key| agent_with_links(reconcile(read_record(key)), projects) } }
  end

  def archive_members(roots, projects)
    visible = records.select do |record|
      !record["archived"] && !record["clone_pending"] && project_for(projects, record["project_key"])
    end
    members = roots.dup
    index = 0
    until index == members.length
      parent = members[index]
      visible.each do |record|
        next unless record.dig("delegation_edge", "parent_key") == parent

        members << record["key"] unless members.include?(record["key"])
      end
      index += 1
    end
    members
  end

  def archive_many(body, projects)
    keys = archive_keys(body)
    expected = body["expected_work_states"]
    scope = body["expected_descendant_scope"]
    if body.key?("expected_work_states") && (!expected.is_a?(Hash) || expected.keys.sort != keys.sort ||
        !expected.values.all? { |token| token.is_a?(String) && !token.empty? })
      raise TnextAgentRuns::RequestError.new(400, "Archive work confirmation is incomplete")
    end
    if scope
      unless expected && scope.is_a?(Hash) && %w[root_keys member_keys].all? { |field| scope[field].is_a?(Array) && !scope[field].empty? &&
          scope[field].all? { |key| key.is_a?(String) && key.match?(TnextAgentRuns::KEY) } } &&
          (keys - scope["member_keys"]).empty? && (scope["root_keys"] - scope["member_keys"]).empty?
        raise TnextAgentRuns::RequestError.new(400, "Invalid descendant scope confirmation")
      end
      # A previously accepted member can disappear from the active catalog during a retry.
      accepted = keys.select { |key| expected[key].is_a?(String) && read_record(key)&.fetch("archive_receipt", nil) == expected[key] }
      actual = archive_members(scope["root_keys"], projects)
      if ((actual + accepted).uniq - accepted).sort != (scope["member_keys"].uniq - accepted).sort
        raise TnextAgentRuns::RequestError.new(409, "Descendants changed after confirmation. Review and confirm again.",
                                               false, { "scope_changed" => true })
      end
    end
    archived = []
    failed = []
    keys.each do |key|
      accessible_record!(key, projects, :write)
      archived << commit_archive(key, expected && expected[key])
    rescue TnextAgentRuns::RequestError => error
      failed << { "agent_key" => key, "error" => error.message }
    rescue SystemCallError, IOError
      failed << { "agent_key" => key, "error" => "Could not save this archive. Try again." }
    end
    { "archived" => archived, "skipped" => [], "failed" => failed, "archive_count" => archived.length }
  end

  def archive_one(key, body)
    token = body["expected_work_token"]
    if body["guard_work_state"] == true && token.to_s.empty?
      raise TnextAgentRuns::RequestError.new(400, "Missing archive work confirmation")
    end
    commit_archive(key, token).merge("archived" => true)
  end

  def archive_pending_entries(record)
    queue_entries(record).select { |entry| queue_visible?(entry) }
  end

  def archive_work_pending?(record, confirmed = nil)
    (!confirmed && current_inquiry(record)) || pending_inquiry_answer(record) ||
      archive_pending_entries(record).any? { |entry| entry["source"] != "delegation_callback" }
  end

  def archive_work_token(record)
    phase = TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"]) ? "running" : record["phase"]
    inquiry = current_inquiry(record)
    work = [record["key"], phase, record["current_run_id"], record["queue_revision"], record["result"],
            inquiry && inquiry.values_at("id", "dismissed")]
    Digest::SHA256.hexdigest(JSON.generate(work))
  end

  def archive_record(record, token)
    state = TnextProjectCatalog.read_state(@catalog_path)
    if TnextProjectCatalog.hidden_project(state, record["project_key"])
      record["project_hidden_at_archive"] = true
    end

    pending = archive_pending_entries(record)
    record["archived_delegation_callback_count"] = pending.count { |entry| entry["source"] == "delegation_callback" }
    record["archived_queue"] = pending.map { |entry| queue_public_entry(entry).merge("state" => "archived_unperformed") }
    pending.each { |entry| settle_queue_entry(record, entry, "discarded") }
    answer = pending_inquiry_answer(record)
    if answer
      settle_queue_entry(record, answer, "discarded")
      record.delete("pending_inquiry_answer_id")
    end
    bump_queue_revision(record) if answer || !pending.empty?
    record.delete("archive_requested_at")
    record.delete("archive_intent")
    record["archive_receipt"] = token if token
    record["archived"] = true
    record["archived_at"] = timestamp
    advance(record)
    @hooks.publish("agent.deleted", record, "name" => record["name"])
  end

  def commit_archive(key, token)
    current = reconcile(read_record(key))
    unless current["archived"]
      with_state(key) do |record|
        running = TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
        unless record["archive_intent"] && record["archive_intent"] == token
          if token && token != archive_work_token(record)
            raise TnextAgentRuns::RequestError.new(409, "Agent work changed after confirmation. Review and confirm again.")
          end
          if !token && (running || archive_work_pending?(record))
            raise TnextAgentRuns::RequestError.new(409, "Review running work, queued prompts, and pending inquiry work before archiving")
          end
        end
        if running
          record["archive_intent"] = token
          record["archive_requested_at"] ||= timestamp
          request_stop(record, record["current_run_id"].to_s)
        else
          archive_record(record, token)
        end
      end
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3.0
      loop do
        current = reconcile(read_record(key))
        break if current["archived"]
        unless TnextAgentRunHistory::ACTIVE_PHASES.include?(current["phase"])
          current = with_state(key) do |record|
            archive_record(record, token) unless record["archived"]
            record
          end
          break
        end
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          raise TnextAgentRuns::RequestError.new(409, "Agent is still stopping. Try archive again.")
        end

        sleep 0.05
      end
    end
    if token && current["archive_receipt"] != token
      raise TnextAgentRuns::RequestError.new(409, "This agent is already archived")
    end
    { "agent_key" => key, "archived_delegation_callback_count" => current["archived_delegation_callback_count"].to_i }
  end
end
