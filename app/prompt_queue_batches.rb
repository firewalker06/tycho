# frozen_string_literal: true

module TnextPromptQueueBatches
  private

  def queue_batches(record)
    Array(record["queue_batches"])
  end

  def queue_batch(record, id)
    return nil unless id

    queue_batches(record).find { |batch| batch["id"] == id } || legacy_queue_batch(record, id)
  end

  # Earlier records have a batch ID and read time on the entry itself.
  def legacy_queue_batch(record, id)
    entry = queue_entries(record).find { |candidate| candidate["batch_id"] == id }
    return nil unless entry

    { "id" => id, "entry_ids" => [entry["id"]], "read_at" => entry["read_at"],
      "read_id" => entry["read_at"] ? id : nil }
  end

  def save_queue_batch(record, batch)
    batches = record["queue_batches"] ||= []
    batches << batch unless batches.any? { |candidate| candidate["id"] == batch["id"] }
  end

  def batch_entries(record, batch)
    ids = batch["entry_ids"]
    queue_entries(record).select { |entry| ids.include?(entry["id"]) }
  end

  def unresolved_entries(record, batch)
    batch_entries(record, batch).reject { |entry| TnextPromptQueue::SETTLED_QUEUE_STATES.include?(entry["state"]) }
  end

  def active_queue_batch(record)
    entry = queue_entries(record).find do |candidate|
      candidate["batch_id"] && queue_visible?(candidate) && candidate["state"] != "queued"
    end
    queue_batch(record, entry["batch_id"]) if entry
  end

  def open_queue_batch(record, entries)
    batch = { "id" => SecureRandom.uuid, "entry_ids" => entries.map { |entry| entry["id"] } }
    entries.each { |entry| entry["batch_id"] = batch["id"] }
    save_queue_batch(record, batch)
    batch
  end

  def attach_queue_batch(record, batch, state)
    record["run_queue_batch_id"] = batch["id"]
    unresolved_entries(record, batch).each do |entry|
      entry["first_run_id"] ||= record["current_run_id"]
      entry["run_id"] = record["current_run_id"]
      entry["state"] = state
      entry["updated_at"] = timestamp
    end
  end

  def mark_batch_read(record, batch)
    save_queue_batch(record, batch)
    batch["read_id"] ||= "queue-read:#{batch["id"]}"
    batch["read_at"] ||= timestamp
    batch_entries(record, batch).each { |entry| entry["read_at"] ||= batch["read_at"] }
  end

  def queue_batch_state(record, batch)
    entries = unresolved_entries(record, batch)
    return "in_progress" if !entries.empty? && record["pending_inquiry_answer_id"] && batch["read_at"]
    return "in_progress" if !entries.empty? && interrupted_queue_batch?(record, batch)
    return entries.first["state"] unless entries.empty?

    batch_entries(record, batch).any? { |entry| entry.dig("disposition", "outcome") == "needs_input" } ? "blocked" : "resolved"
  end

  def queue_batch_payload(record, batch)
    entries = batch_entries(record, batch)
    pending = unresolved_entries(record, batch)
    { "id" => batch["id"], "batch_id" => batch["id"], "read_id" => batch["read_id"],
      "entries" => entries.map { |entry| queue_public_entry(entry) },
      "entry_ids" => batch["entry_ids"], "unresolved_entry_ids" => pending.map { |entry| entry["id"] },
      "dispositions" => entries.select { |entry| entry["disposition"] }.to_h { |entry| [entry["id"], entry["disposition"]] },
      "protected" => pending.any? { |entry| entry["source"] == "delegation_callback" },
      "state" => queue_batch_state(record, batch) }
  end

  def queue_contract(agent_key, batch, entries, previously_delivered = [])
    lines = ["[TYCHO QUEUE WORK CONTRACT]", JSON.generate({
      "protocol" => "tycho.queue_work/v1", "batch_id" => batch["id"], "entry_ids" => entries.map { |entry| entry["id"] },
      "completion_command" => "tycho queue-work complete #{agent_key} #{batch['id']} --dispositions-json '<JSON_ARRAY>'"
    }), @prompts.render("queue_work")]
    lines << @prompts.render("delegated_reports") if entries.any? { |entry| entry["source"] == "delegation_callback" }
    entries.each do |entry|
      report = entry["source"] == "delegation_callback"
      lines << ""
      lines << "#{report ? "DELEGATED REPORT" : "REQUIRED INSTRUCTION"} [#{entry["id"]}]"
      if previously_delivered.include?(entry["id"])
        lines << "Continue processing this report from the existing session."
      else
        lines << entry["prompt"]
        lines << JSON.generate(entry["structured_payload"]) if entry.key?("structured_payload")
      end
    end
    lines.join("\n")
  end

  def input_queue_batch(record, input)
    batch = active_queue_batch(record)
    return batch if batch

    eligible = queue_entries(record).select do |entry|
      entry["id"] != input["id"] && entry["state"] == "queued" && queue_due?(entry)
    end
    open_queue_batch(record, eligible) unless eligible.empty?
  end

  def begin_input_with_queue(record, input)
    batch = input_queue_batch(record, input)
    release_queue_hold(record) unless record["queue_only_ids"]
    if batch
      begin_batch_turn(record, batch, input)
    else
      begin_turn(record, input["prompt"], nil, nil, input["id"], minimal: input["minimal"])
      record["delegation_start_run_id"] = input["delegation_action_run_id"]
    end
    input["first_run_id"] = input["run_id"] = record["current_run_id"]
    input["state"] = "dispatching"
  end

  def begin_batch_turn(record, batch, input = nil, inquiry: nil)
    entries = unresolved_entries(record, batch)
    save_queue_batch(record, batch)
    acknowledged = batch["native_session_id"] == record["session_id"] ? Array(batch["native_report_ids"]) : []
    prompt = queue_contract(record.fetch("key"), batch, entries, acknowledged)
    prompt = "#{input['prompt']}\n\n#{prompt}" if input
    if inquiry
      prompt = "Continue with the queued instructions. The previous inquiry remains unanswered.\n" \
               "#{JSON.generate(visible_inquiry(inquiry))}\n\n#{prompt}"
    end
    origin = input || entries.last
    minimal_origin = input && input["source"] == "inquiry_answer" ? entries.last : origin
    begin_turn(record, prompt, nil, nil, (input || entries.first)["id"], minimal: minimal_origin["minimal"])
    if !origin["first_run_id"] && record.dig("delegation_edge", "owner") == "parent"
      record["delegation_start_run_id"] = origin["delegation_action_run_id"]
    end
    attach_queue_batch(record, batch, "dispatching")
    batch["native_run_id"] = record["current_run_id"]
  end

  def acknowledge_queue_reports(record, events)
    session = events["session_id"].to_s
    return unless (events["started"] || events["completed"]) && !session.empty? && session == record["session_id"]

    batch = queue_batch(record, record["run_queue_batch_id"])
    return unless batch && batch["native_run_id"] == record["current_run_id"]

    ids = batch_entries(record, batch).select { |entry| entry["source"] == "delegation_callback" }.map { |entry| entry["id"] }
    batch["native_report_ids"] = (Array(batch["native_report_ids"]) + ids).uniq
    batch["native_session_id"] = session
  end

  def mark_queue_delivery(record)
    entry = current_queue_entry(record)
    batch = run_queue_batch(record, entry)
    if batch
      mark_batch_read(record, batch)
      attach_queue_batch(record, batch, "in_progress")
    end
    if entry && (!batch || !batch["entry_ids"].include?(entry["id"]))
      entry["read_at"] ||= timestamp
      entry["state"] = "in_progress"
      entry["updated_at"] = timestamp
    end
    bump_queue_revision(record) if batch || entry
  end

  def mark_queue_delivery_interrupted(record)
    batch = queue_batch(record, record["run_queue_batch_id"])
    batch["interrupted_run_id"] = record["current_run_id"] if batch
  end

  def interrupted_queue_batch?(record, batch)
    batch && batch["interrupted_run_id"] && batch["interrupted_run_id"] == record["current_run_id"] &&
      record["result"] == "failed"
  end

  def finish_queue_turn(record, result)
    selected = record["queue_only_ids"]
    entry = current_queue_entry(record)
    batch = run_queue_batch(record, entry)
    if !batch && entry && entry["source"] != "inquiry_answer" && !entry["read_at"] && !TnextPromptQueue::SETTLED_QUEUE_STATES.include?(entry["state"])
      batch = open_queue_batch(record, [entry])
      record["run_queue_batch_id"] = batch["id"]
    end

    if entry && !entry["batch_id"]
      settle_queue_entry(record, entry, "completed")
      bump_queue_revision(record)
    elsif entry && !batch && !queue_delivery?(entry) && entry["read_at"]
      # A direct turn saved by the old host.
      settle_queue_entry(record, entry, "completed")
      bump_queue_revision(record)
    end

    successful = %w[success no_action_needed partial].include?(result)
    if batch
      unresolved_entries(record, batch).each do |queued|
        if successful
          set_queue_disposition(record, queued, default_queue_outcome(queued))
        else
          queued["state"] = result
          queued["updated_at"] = timestamp
        end
      end
      bump_queue_revision(record)
    end
    finish_queue_hold(record, successful, result, selected)
  end

  def finish_queue_hold(record, successful, result, selected)
    recovery = record["run_wait_recovery"]
    if recovery && record["queue_hold_incident"] && record["queue_hold_incident"] == recovery["incident_id"]
      if recovery["ownership_generation"] != record.dig("delegation_edge", "ownership_generation")
        hold_queue(record, "Agent ownership changed during recovery")
      elsif successful
        release_queue_hold(record)
      else
        hold_queue(record, "Automatic recovery ended with status #{result}")
      end
    elsif successful && selected && record["queue_hold"]
      record["queue_hold_reason"] = "The remaining prompts are paused after manual selection."
    elsif !successful && !selected
      if record["queue_hold"]
        record["queue_hold_reason"] ||= "The queue was already paused"
      else
        incident = recovery_entry(record) if result == "stopped"
        reason = incident ? "Waiting for automatic recovery" : "The last run ended with status #{result}"
        hold_queue(record, reason, incident && incident["source_key"])
      end
    end
  end

  def run_queue_batch(record, entry)
    id = record["run_queue_batch_id"]
    id ||= entry["batch_id"] if entry && queue_delivery?(entry)
    queue_batch(record, id)
  end

  def default_queue_outcome(entry)
    entry["source"] == "delegation_callback" ? "incorporated" : "completed"
  end

  def set_queue_disposition(record, entry, outcome, reason = "", state = "completed")
    entry["disposition"] = { "outcome" => outcome, "reason" => reason }
    settle_queue_entry(record, entry, state)
  end

  def queue_read_block(record, batch)
    entries = batch_entries(record, batch)
    payload = queue_batch_payload(record, batch)
    { "kind" => "queue_read", "content" => queue_contract(record.fetch("key"), batch, entries), "created_at" => batch["read_at"],
      "metadata" => { "queue_work_batch_id" => batch["id"], "read_id" => batch["read_id"],
                      "prompt_queue_entries" => payload["entries"], "queue_work_dispositions" => payload["dispositions"],
                      "state" => payload["state"] } }
  end
end
