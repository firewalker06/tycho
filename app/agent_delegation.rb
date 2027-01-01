# frozen_string_literal: true

module TnextAgentDelegation
  def dispatch_delegated_reports(projects)
    with_lifecycle_lock do
      snapshot = @state.delegation_agents
      reports = snapshot.flat_map do |child|
        Array(child["delegation_outbox"]).map { |report| [child, report] }
      end
      reports.sort_by { |_, report| [report["finished_at"], report["report_id"]] }.each do |child, report|
        next if @recovery_holds.key?(child["key"]) || @recovery_holds.key?(report["parent_key"])

        deliver_delegated_report(child, report, projects)
      rescue TnextAgentRuns::RequestError, JSON::ParserError, SystemCallError, IOError
        next
      end
    end
  end

  private

  def delegation_server_id
    transaction = @state.begin_write
    id = @state.read("settings", "delegation-server") || @state.write("settings", "delegation-server", SecureRandom.uuid)
    @state.commit_write(transaction)
    id
  ensure
    @state.finish_write(transaction)
  end

  def check_delegate_parent(key, body, projects)
    parent_key = body["parent_agent_key"].to_s.strip
    return nil if parent_key.empty?

    check_delegation_server(body)
    ancestor = accessible_record!(parent_key, projects)
    require_writable_session(ancestor)
    while ancestor
      if ancestor["key"] == key
        raise TnextAgentRuns::RequestError.new(409, "An agent cannot delegate to itself or an ancestor")
      end
      next_key = ancestor.dig("delegation_edge", "parent_key")
      ancestor = next_key ? read_record(next_key) : nil
    end
    parent_key
  end

  def check_delegation_server(body)
    server_id = body["parent_server_id"]
    return if !server_id || body["parent_agent_key"].to_s.strip.empty? || server_id == delegation_server_id

    raise TnextAgentRuns::RequestError.new(409, "Delegation must stay on the same server")
  end

  def new_delegation(parent_key, origin, origin_at)
    { "id" => SecureRandom.uuid, "parent_key" => parent_key, "origin" => origin, "origin_at" => origin_at,
      "connected" => true, "owner" => "parent", "ownership_generation" => 1, "connection_generation" => 1 }
  end

  def apply_delegation_actor(record, body, projects)
    parent = check_delegate_parent(record["key"], body, projects)
    edge = record["delegation_edge"]
    if parent && edge && parent != edge["parent_key"]
      raise TnextAgentRuns::RequestError.new(409, "This agent already has a different parent")
    end
    if parent && !edge
      record["delegation_edge"] = new_delegation(parent, "agent_delegated", timestamp)
      return
    end
    return unless edge

    owner = parent ? "parent" : "user"
    return if edge["owner"] == owner

    edge["owner"] = owner
    edge["ownership_generation"] += 1
    edge["ownership_changed_at"] = timestamp
    release_queue_hold(record) if parent && record["result"] == "input_required"
  end

  def change_delegation(key, body, projects)
    connected = body["connected"]
    unless connected == true || connected == false
      raise TnextAgentRuns::RequestError.new(422, "connected must be true or false")
    end
    changed = false
    suppressed = 0
    cancelled = 0
    record = with_state(key) do |current|
      require_writable_session(current)
      edge = current["delegation_edge"]
      raise TnextAgentRuns::RequestError.new(409, "This agent has no parent") unless edge

      if edge["connected"] != connected
        edge["connected"] = connected
        edge["connection_generation"] += 1
        edge["connection_changed_at"] = timestamp
        changed = true
      end
      unless connected
        outbox = Array(current["delegation_outbox"])
        before = outbox.length
        outbox.delete_if { |report| report["relationship_id"] == edge["id"] }
        suppressed = before - outbox.length
      end
      advance(current) if changed || suppressed.positive?
      if changed && !connected
        cancelled = prune_delegated_queue(edge["parent_key"]) do |payload|
          payload["child_key"] == key && payload["relationship_id"] == edge["id"]
        end
      end
      current
    end
    edge = record["delegation_edge"]
    { "agent" => agent_with_links(record, projects), "relationship" => {
      "id" => edge["id"], "connected" => edge["connected"], "changed" => changed
    }, "cancelled_resumes" => cancelled, "suppressed_reports" => suppressed }
  end

  def delegated_run_stamp(record)
    edge = record["delegation_edge"]
    return nil unless edge && edge["connected"] && edge["owner"] == "parent"

    edge.dup
  end

  def delegated_action_run(parent_key)
    return if parent_key.to_s.empty?

    parent = read_record(parent_key)
    parent["current_run_id"] if parent && parent["phase"] == "running"
  end

  def save_delegated_result(record, recovery)
    stamp = record["run_delegation"]
    return unless stamp && record["current_run_id"] && current_report_authority?(record, stamp)

    report = {
      "report_id" => "delegation:#{record["current_run_id"]}", "child_key" => record["key"],
      "relationship_id" => stamp["id"], "parent_key" => stamp["parent_key"],
      "ownership_generation" => stamp["ownership_generation"], "connection_generation" => stamp["connection_generation"],
      "agent" => { "key" => record["key"], "name" => record["name"], "project_key" => record["project_key"] },
      "run_id" => record["current_run_id"], "run_number" => record["run_count"], "native_session_id" => record["session_id"],
      "status" => record["result"], "summary" => record["summary"], "finished_at" => record["finished_at"]
    }.merge(@attachments.references(record, record["result_details"] || {}, record["finished_at"])).compact
    report["recovery"] = recovery if recovery
    inquiry = current_inquiry(record)
    report["inquiry"] = visible_inquiry(inquiry) if inquiry
    outbox = Array(record["delegation_outbox"])
    return if outbox.any? { |entry| entry["report_id"] == report["report_id"] }

    outbox << report
    record["delegation_outbox"] = outbox
  end

  def current_report_authority?(child, stamp)
    edge = child && child["delegation_edge"]
    edge && edge["connected"] && edge["owner"] == "parent" &&
      edge["ownership_generation"] == stamp["ownership_generation"] &&
      edge["connection_generation"] == stamp["connection_generation"]
  end

  def deliver_delegated_report(child, report, projects)
    transaction = @state.begin_write
    child = read_record(child.fetch("key"))
    return unless child

    parent = read_record(report["parent_key"])
    if parent && current_report_authority?(child, report)
      return unless project_for(projects, parent["project_key"]) && project_for(projects, child["project_key"])
      if parent["archived"]
        with_state(parent["key"]) { |record| save_report_history(record, report, "parent_archived") }
      elsif !parent["archive_requested_at"]
        receipt = enqueue_delegated_reply(parent["key"], request_id: report["report_id"], payload: report, defer: true)
        with_state(parent["key"]) { |record| save_report_history(record, report, "queued") } if receipt["accepted"]
      else
        return
      end
    end
    with_state(child["key"]) do |record|
      record["delegation_outbox"].reject! { |entry| entry["report_id"] == report["report_id"] }
      save_record(record)
    end
    @state.commit_write(transaction)
  ensure
    @state.finish_write(transaction)
  end

  def save_report_history(parent, report, state)
    history = parent["delegation_reports"] ||= []
    return if history.any? { |entry| entry["report_id"] == report["report_id"] }

    history << report.merge("delivery_state" => state)
    advance(parent)
  end

  def prune_delegated_queue(key)
    return 0 unless key && read_record(key)

    with_state(key) do |record|
      entries = queue_entries(record).select do |entry|
        payload = entry["structured_payload"]
        entry["source"] == "delegation_callback" && payload.is_a?(Hash) && payload["child_key"] &&
          (!block_given? || yield(payload)) && queue_visible?(entry) && !%w[dispatching in_progress].include?(entry["state"]) &&
          !current_report_authority?(read_record(payload["child_key"]), payload)
      end
      entries.each { |entry| set_queue_disposition(record, entry, "superseded_with_reason", "Delegation changed", "removed") }
      advance_queue(record) unless entries.empty?
      entries.length
    end
  end

  def delegated_queue_ready?(record, entries)
    return true unless entries.any? { |entry| entry["source"] == "delegation_callback" }

    records.none? do |other|
      next unless other["key"] != record["key"] && other["workspace"] == record["workspace"]

      workspace_worker_active?(other)
    end
  end

  def workspace_worker_active?(record)
    return false unless TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
    return true unless record["phase"] == "pending" && @recovery_holds.key?(record["key"])

    # A worker can still own the lock between spawn and claim.
    path = run_file(record["key"], "run.lock")
    !TnextAgentRunPlatform.lock(path, File::LOCK_EX | File::LOCK_NB) { true }
  end

  def agent_with_links(record, projects, snapshot = records, events = {}, references: :full)
    agent = public_agent(record, events)
    style = TnextResponseStyle.saved_override(record)
    template = TnextProjectDefaults.template(project_for(projects, record["project_key"]), record["template_key"])
    agent["response_style"] = style
    agent["response_style_mode"] = TnextResponseStyle.mode(style, template && template["response_style"])
    child_records = snapshot.select { |child| child.dig("delegation_edge", "parent_key") == record["key"] }
    edge = record["delegation_edge"]
    if edge
      key = edge["parent_key"]
      relative = references == :full ? read_record(key) : @state.catalog_parent(key, status: references == :status)
      parent = delegation_reference(key, edge, projects, relative, validate_inquiry: references == :status)
    end
    children = child_records.map do |child|
      delegation_reference(child["key"], child["delegation_edge"], projects, child, validate_inquiry: references == :status)
    end
    agent.merge("delegation" => { "server_id" => delegation_server_id, "parent" => parent, "children" => children })
  end

  def delegation_reference(key, edge, projects, record = read_record(key), validate_inquiry: false)
    visible = agent_project(record, projects)
    reference = edge.select do |field, _|
      %w[connected owner ownership_generation ownership_changed_at connection_changed_at].include?(field)
    end
    reference.merge!("key" => key, "agent_key" => key, "relationship_id" => edge["id"],
                     "state" => visible ? (record["archived"] ? "archived" : "active") : (record ? "hidden" : "missing"))
    if visible
      status = record.key?("has_inquiry") ? reference_status(record, validate_inquiry) : agent_status(record)
      reference.merge!("name" => record["name"], "project_key" => record["project_key"],
                       "project_name" => visible["name"], "status" => status)
    end
    reference
  end

  def reference_status(record, validate_inquiry)
    # An answer ID suppresses the inquiry even when its queue entry is missing.
    if !record["archived"] && !record["archive_requested_at"] && !record["pending_inquiry_answer_id"] &&
        record["phase"] == "finished" && record["result"] == "input_required"
      raise IOError, "Invalid saved inquiry" if validate_inquiry && record["invalid_inquiry"] == 1

      inquiry = { "dismissed" => record["inquiry_dismissed"] == 1 } if record["has_inquiry"] == 1
    end
    # Catalog links use the saved ID alone. A direct status read also checks the queue.
    pending = !record["pending_inquiry_answer_id"].nil?
    pending = record["has_pending_answer"] == 1 if record.key?("has_pending_answer")
    agent_status(record, inquiry, pending)
  end

  def delegated_children(record, snapshot)
    snapshot.select { |child| child.dig("delegation_edge", "parent_key") == record["key"] }
  end

  # Keep attribution on the target record that commits the operation. A replay
  # or a later queue dispatch must not reassign it to the parent's current run.
  def delegated_summary_actions(children, runs, projects)
    finished_at = runs.to_h { |run| [run["current_run_id"], run["finished_at"]] }
    events = children.flat_map do |child|
      reference = delegation_reference(child["key"], child["delegation_edge"], projects, child)
      actions = [[child["delegation_creation_run_id"], child["created_at"], "agent_created", nil]]
      all_runs(child).each do |run|
        actions << [run["delegation_start_run_id"], run["output_started_at"], "agent_started", nil]
      end
      queue_entries(child).each do |entry|
        actions << [entry["delegation_action_run_id"], entry["accepted_at"], "agent_message_sent",
                    entry["accepted_queued"] ? "queued" : "accepted"]
      end
      actions.filter_map do |run_id, at, action, delivery|
        next unless at && finished_at[run_id] && at <= finished_at[run_id]

        [run_id, at, { "action" => action, "agent_reference" => reference, "delivery_status" => delivery }.compact]
      end
    end
    events.sort_by { |_, at, _| at }.group_by(&:first).transform_values { |rows| rows.map(&:last) }
  end

  def delegation_history(record, projects, children)
    events = []
    children.each do |child|
      edge = child.fetch("delegation_edge")
      reference = delegation_reference(child["key"], edge, projects)
      if %w[agent_created agent_delegated].include?(edge["origin"]) && edge["origin_at"]
        events << delegated_event(edge["origin"], edge["origin_at"], reference)
      end
      queue_entries(child).each do |entry|
        request = entry["request_payload"] || {}
        next unless entry["source"] == "user" && request["parent_agent_key"].to_s.strip == record["key"]

        event = delegated_event("agent_message_sent", entry["accepted_at"], reference)
        event["metadata"].merge!("message" => request["prompt"] || request["content"] || entry["prompt"],
                                 "delivery_status" => entry["accepted_queued"] ? "queued" : "accepted")
        events << event
      end
    end
    entries = queue_entries(record).select { |entry| entry["source"] == "delegation_callback" }
    receipts = entries.to_h { |entry| [entry["client_request_id"], entry] }
    reports = Array(record["delegation_reports"])
    groups = reports.group_by do |report|
      entry = receipts[report["report_id"]]
      entry&.dig("batch_id") || report["report_id"]
    end
    groups.each_value do |group|
      results = group.map do |report|
        child = children.find { |item| item["key"] == report["child_key"] }
        reference = delegation_reference(report["child_key"], child&.fetch("delegation_edge") || {}, projects, child)
        next { "agent_reference" => reference } if reference["state"] == "hidden"

        entry = receipts[report["report_id"]]
        state = if record["archived"] && entry && entry["state"] == "discarded"
                  "parent_archived"
                else
                  entry&.dig("disposition", "outcome") || report["delivery_state"]
                end
        result = child ? child_report(child, report) : missing_child_report(report)
        result.merge("delivery_state" => state, "agent_reference" => reference)
      end
      fields = if results.one?
                 { "agent_reference" => results.first["agent_reference"], "delegation_report" => results.first }
               else
                 { "delegation_reports" => results }
               end
      events << { "kind" => "delegation_callback", "role" => "user", "created_at" => group.last["finished_at"],
                  "content" => results.map { |report| report["summary"] }.compact.join("\n\n"), "metadata" => fields }
    end
    events
  end

  def child_report(child, report)
    if report["run_id"]
      run = all_runs(child).find { |entry| entry["current_run_id"] == report["run_id"] }
      details = run && (run["result_details"] || run)
      report = report.merge(details.slice("attachments", "summary_sections")) if details
    end
    @attachments.references(child, report, report["finished_at"])
  end

  def missing_child_report(report)
    result = report.dup
    if report["attachments"].is_a?(Array)
      result["attachments"] = report["attachments"].map { |item| missing_child_file(item) }
    end
    if report["summary_sections"].is_a?(Array)
      result["summary_sections"] = report["summary_sections"].map do |section|
        next section unless section.is_a?(Hash) && section["type"] == "attachment"

        section.merge("attachment" => missing_child_file(section["attachment"]))
      end
    end
    result
  end

  def missing_child_file(item)
    return item unless item.is_a?(Hash) && item["type"] == "file" && item["id"]

    item.slice("type", "title", "id").merge("unavailable" => true)
  end

  def delegated_event(event, time, reference)
    { "kind" => "delegation_event", "created_at" => time,
      "metadata" => { "event" => event, "agent_reference" => reference } }
  end
end
