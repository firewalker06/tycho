# frozen_string_literal: true

module TnextPromptQueueActions
  QUEUE_ENTRY_ID = /\A[0-9a-f-]{36}\z/

  private

  def queue_request(record, method, tail, body)
    action = tail[1].to_s
    if method == "GET"
      refreshed = reconcile(record)
      return { "prompt_queue" => queue_projection(refreshed) } if action.empty?

      entries = queue_entries(refreshed).select { |entry| entry["state"] == "queued" }
      delegated = entries.count { |entry| entry["source"] == "delegation_callback" }
      notice = unless entries.empty?
                 { "agent_key" => record["key"], "pending_count" => entries.length,
                   "user_prompt_count" => entries.length - delegated, "delegated_reply_count" => delegated }
               end
      return { "queue_notice" => notice }
    end

    reconcile(record)
    key = record["key"]
    payload = nil
    latest = with_state(key) do |current|
      payload = queue_operation(current, method, tail, body)
      current
    end
    latest = reconcile(latest)
    payload.merge("agent" => public_agent(latest))
  end

  def queue_operation(record, method, tail, body)
    raise TnextAgentRuns::RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)
    require_writable_session(record)

    request_id = body["client_request_id"].to_s
    if !request_id.empty? && !request_id.match?(TnextAgentRuns::REQUEST_ID)
      raise TnextAgentRuns::RequestError.new(400, "Invalid queue operation ID")
    end

    receipts = record["queue_operations"] ||= {}
    fingerprint = request_id.empty? ? "" : Digest::SHA256.hexdigest(JSON.generate([method, tail, body.sort.to_h]))
    previous = receipts[request_id]
    if previous
      queue_conflict("This queue operation was already used with different options") unless previous["fingerprint"] == fingerprint
      return previous["result"].merge("replayed" => true)
    end

    queue_changed if body.key?("expected_revision") && body["expected_revision"] != record["queue_revision"].to_i

    result = mutate_queue(record, method, tail, body)
    receipts[request_id] = { "fingerprint" => fingerprint, "result" => result } unless request_id.empty?
    advance_queue(record) unless result["idempotent"] && request_id.empty?
    result
  end

  def queue_changed
    raise TnextAgentRuns::RequestError.new(409, "The queue changed. Review it and try again.", false, { "stale_queue" => true })
  end

  def mutate_queue(record, method, tail, body)
    action = tail[1]
    return complete_queue_batch(record, action, body) if tail[0] == "queue-work"
    return change_queue_entry(record, method, action, body) if method != "POST"

    case action
    when "resume"
      queue_conflict("Review the current queue before resuming") unless queue_projection(record)["can_resume"]
      release_queue_hold(record)
      { "resumed" => true }
    when "process", "remove"
      change_queue_selection(record, action, body)
    when "retry", "discard"
      recover_queue_entry(record, action, body)
    when "read"
      read_queue_batch(record)
    end
  end

  def change_queue_entry(record, method, id, body)
    entry = find_queue_entry(record, id)
    if method == "DELETE" && entry["state"] == "removed"
      return { "deleted" => queue_public_entry(entry), "idempotent" => true }
    end

    require_editable_entry(entry)
    if body.key?("expected_updated_at") && body["expected_updated_at"] != entry["updated_at"]
      queue_conflict("This queued message changed. Open the editor again to review it.")
    end
    if method == "DELETE"
      settle_queue_entry(record, entry, "removed")
      { "deleted" => queue_public_entry(entry) }
    else
      entry["prompt"] = queue_prompt(body)
      entry["updated_at"] = timestamp
      { "queue_entry" => queue_public_entry(entry) }
    end
  end

  def find_queue_entry(record, id)
    entry = queue_entries(record).find { |candidate| candidate["id"] == id }
    return entry if entry

    raise TnextAgentRuns::RequestError.new(404, "Queued message not found")
  end

  def require_editable_entry(entry)
    queue_conflict("This delegated reply is protected") if entry["source"] == "delegation_callback"
    queue_conflict("The queued message has already moved to processing") unless entry["state"] == "queued"
  end

  def change_queue_selection(record, action, body)
    queue_conflict("Wait for the agent to finish") if TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
    entries = queue_entries(record).select { |entry| queue_visible?(entry) }
    current_ids = entries.map { |entry| entry["id"] }
    queue_changed unless body["expected_entry_ids"] == current_ids

    ids = body["entry_ids"]
    unless ids.is_a?(Array) && !ids.empty? && ids.uniq == ids && (ids - current_ids).empty?
      raise TnextAgentRuns::RequestError.new(400, "Select current queue entries")
    end

    selected = entries.select { |entry| ids.include?(entry["id"]) }
    ordered_ids = selected.map { |entry| entry["id"] }
    if action == "remove"
      selected.each { |entry| require_editable_entry(entry) }
      reason = body["reason"]
      if body.key?("reason") && !reason.is_a?(String)
        raise TnextAgentRuns::RequestError.new(400, "Enter a text reason for removal")
      end
      reason = reason.to_s.strip
      reason = "Removed from the queue by an operator" if reason.empty?
      selected.each { |entry| set_queue_disposition(record, entry, "declined_with_reason", reason, "removed") }
      dispositions = selected.to_h { |entry| [entry["id"], entry["disposition"]] }
      return { "status" => "removed", "removed_entry_ids" => ordered_ids, "dispositions" => dispositions }
    end

    require_replacement_ready(record)
    if body.key?("continue_batch") || body.key?("continue_inquiry")
      return continue_queue_selection(record, selected, body)
    end

    queue_conflict("Resolve the inquiry before processing queued work") if current_inquiry(record)
    if (answer = pending_inquiry_answer(record))
      batch = active_queue_batch(record)
      if batch
        required_ids = unresolved_entries(record, batch).map { |entry| entry["id"] }
        queue_conflict("Select the saved answer's full queue batch.") unless ordered_ids == required_ids
      else
        queue_conflict("Select queued messages") unless selected.all? { |entry| entry["state"] == "queued" }
        open_queue_batch(record, selected)
        selected.each { |entry| entry["state"] = "open" }
      end

      require_inquiry_run_available(record)
      select_queue_entries(record, ordered_ids)
      begin_input_with_queue(record, answer)
      return { "status" => "started", "processed_entry_ids" => ordered_ids }
    end
    if (batch = active_queue_batch(record))
      queue_conflict("Resolve current queue work before processing more entries") unless interrupted_queue_batch?(record, batch)
      required_ids = unresolved_entries(record, batch).map { |entry| entry["id"] }
      queue_conflict("Select the full interrupted queue batch.") unless ordered_ids == required_ids
      select_queue_entries(record, ordered_ids)
      recover_queue_entry(record, "retry", body)
      return { "status" => "started", "processed_entry_ids" => ordered_ids }
    end
    queue_conflict("Queue workspace is unavailable") unless queue_workspace_available?(record)
    queue_conflict("Select queued messages") unless selected.all? { |entry| entry["state"] == "queued" }

    select_queue_entries(record, ordered_ids)
    begin_batch_turn(record, open_queue_batch(record, selected))
    { "status" => "started", "processed_entry_ids" => ordered_ids }
  end

  def continue_queue_selection(record, selected, body)
    inquiry = current_inquiry(record)
    batch = active_queue_batch(record)
    queue_changed unless body["continue_inquiry"] == (inquiry && inquiry["id"])
    queue_changed unless body["continue_batch"] == (batch && batch["id"])
    queue_conflict("Process the saved answer first") if pending_inquiry_answer(record)
    unless inquiry
      queue_conflict("There is no batch to continue") unless batch
      restriction = queue_selection_restriction(record, batch)
      queue_conflict(restriction) if restriction
    end
    require_inquiry_run_available(record)
    queue_conflict("Select queued messages") unless selected.all? { |entry| entry["state"] == "queued" }

    if batch
      # Keep the original claim, dispositions and native report acknowledgments.
      selected.each do |entry|
        entry["batch_id"] = batch["id"]
        batch["entry_ids"] << entry["id"]
      end
    else
      batch = open_queue_batch(record, selected)
    end
    ids = unresolved_entries(record, batch).map { |entry| entry["id"] }
    select_queue_entries(record, ids)
    begin_batch_turn(record, batch, inquiry: inquiry)
    { "status" => "started", "processed_entry_ids" => ids }
  end

  def select_queue_entries(record, ordered_ids)
    record["queue_hold"] = queue_paused?(record)
    # Explicit completion can clear the selected IDs before the run finishes.
    # A later disposition can replace this reason with a request for input.
    record["queue_hold_reason"] = "The remaining prompts are paused after manual selection." if record["queue_hold"]
    record["queue_only_ids"] = ordered_ids
  end

  def recover_queue_entry(record, action, body)
    queue_conflict("Wait for the agent to finish") if TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])

    queue_conflict("Resolve the inquiry before recovering queued work") if current_inquiry(record)
    batch = active_queue_batch(record)
    queue_conflict("There is no queue work to recover") unless batch
    if body.key?("expected_batch_id") && body["expected_batch_id"] != batch["id"]
      queue_conflict("The queue batch changed. Review it and try again.")
    end
    if body.key?("expected_entry_ids") && body["expected_entry_ids"] != queue_projection(record)["entries"].map { |item| item["id"] }
      queue_changed
    end
    if (answer = pending_inquiry_answer(record))
      queue_conflict("Process the saved answer before discarding queued work.") if action == "discard"

      require_inquiry_run_available(record)
      begin_input_with_queue(record, answer)
      return { "status" => "started", "batch" => queue_batch_payload(record, batch) }
    end
    release_queue_hold(record) unless record["queue_only_ids"]
    if action == "discard"
      pending = unresolved_entries(record, batch)
      queue_conflict("This batch has a protected delegated reply") if pending.any? { |entry| entry["source"] == "delegation_callback" }
      reason = body["reason"].to_s.strip
      raise TnextAgentRuns::RequestError.new(400, "Enter a reason for discard") if reason.empty?

      pending.each { |entry| set_queue_disposition(record, entry, "declined_with_reason", reason, "discarded") }
      return { "discarded" => true, "batch" => queue_batch_payload(record, batch) }
    end

    queue_conflict("Queue workspace is unavailable") unless queue_workspace_available?(record)
    begin_batch_turn(record, batch)
    { "status" => "started", "batch" => queue_batch_payload(record, batch) }
  end

  def read_queue_batch(record)
    batch = active_queue_batch(record)
    if batch && queue_batch_state(record, batch) == "dispatching" && !batch["read_at"]
      queue_conflict("Queued work is already claimed for delivery")
    end
    unless batch
      queue_conflict("Resolve the inquiry before claiming queued work") if current_inquiry(record) || pending_inquiry_answer(record)
      entries = queue_entries(record).select { |entry| entry["state"] == "queued" && queue_due?(entry) }
      queue_conflict("No eligible queued work to read") if entries.empty?

      batch = open_queue_batch(record, entries)
      if TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
        attach_queue_batch(record, batch, "in_progress")
        batch["native_run_id"] = record["current_run_id"]
      else
        entries.each { |entry| entry["state"] = "open" }
      end
    end

    idempotent = !batch["read_at"].nil?
    mark_batch_read(record, batch) unless idempotent
    entries = batch_entries(record, batch)
    delegated = entries.count { |entry| entry["source"] == "delegation_callback" }
    { "read" => true, "agent_key" => record["key"], "read_id" => batch["read_id"],
      "consumed_count" => entries.length, "delegated_reply_count" => delegated,
      "user_prompt_count" => entries.length - delegated, "content" => queue_contract(record.fetch("key"), batch, unresolved_entries(record, batch)),
      "entries" => entries.map { |entry| queue_public_entry(entry) },
      "batch" => queue_batch_payload(record, batch), "idempotent" => idempotent }
  end

  def complete_queue_batch(record, batch_id, body)
    batch = queue_batch(record, batch_id)
    raise TnextAgentRuns::RequestError.new(404, "Queue batch not found") unless batch

    dispositions = body["dispositions"]
    unless dispositions.is_a?(Array) && !dispositions.empty?
      raise TnextAgentRuns::RequestError.new(400, "Supply dispositions for the entries in this batch")
    end
    queue_conflict("This batch has not been read") unless batch["read_at"]

    entries = batch_entries(record, batch)
    grouped = dispositions.group_by { |item| item.is_a?(Hash) ? item["entry_id"].to_s : "" }
    errors = []
    changed = false
    grouped.each do |id, items|
      entry = entries.find { |candidate| candidate["id"] == id }
      error = if !entry
                "unknown_entry"
              elsif items.length != 1
                "duplicate_entry"
              else
                item = items.first
                record_queue_disposition(record, entry, item)
              end
      if error == "saved"
        changed = true
      elsif error
        errors << { "entry_id" => id, "code" => error }
      end
    end

    payload = queue_batch_payload(record, batch)
    { "accepted" => errors.empty?, "errors" => errors, "unresolved_entry_ids" => payload["unresolved_entry_ids"],
      "batch" => payload, "idempotent" => !changed && errors.empty? }
  end

  def record_queue_disposition(record, entry, item)
    outcome = item["outcome"].to_s
    choices = entry["source"] == "delegation_callback" ? %w[incorporated superseded_with_reason] : %w[completed needs_input declined_with_reason]
    reason = item["reason"].to_s.strip
    return "invalid_outcome" unless choices.include?(outcome) && (!outcome.end_with?("_with_reason") || !reason.empty?)

    if entry["disposition"]
      return entry["disposition"] == { "outcome" => outcome, "reason" => reason } ? nil : "conflicting_outcome"
    end

    hold_queue(record, "A queue entry needs input") if outcome == "needs_input"
    set_queue_disposition(record, entry, outcome, reason)
    "saved"
  end
end
