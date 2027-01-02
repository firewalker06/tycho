# frozen_string_literal: true

module TnextPromptQueue
  SETTLED_QUEUE_STATES = %w[completed removed discarded].freeze
  CONTINUABLE_QUEUE_STATES = %w[failed blocked input_required stopped].freeze
  RECOVERY_QUEUE_STATES = (CONTINUABLE_QUEUE_STATES + ["open"]).freeze
  LAST_ISO8601_SECOND = 253_402_300_799

  # The schedule owner supplies one stable occurrence ID for each requested run.
  def enqueue_scheduled(key, prompt:, schedule_key:, request_id:)
    if schedule_key.to_s.empty? || request_id.to_s.empty? || request_id.to_s.bytesize > 256
      raise TnextAgentRuns::RequestError.new(400, "Schedule key and occurrence ID are required")
    end

    body = { "prompt" => prompt, "start" => true }
    accept_message(key, body, "schedule", schedule_key.to_s, request_id.to_s)
  end

  # Only trusted Ruby callers can supply a protected source.
  def enqueue_delegated_reply(key, prompt: nil, request_id:, payload: nil, defer: false)
    if request_id.to_s.empty? || request_id.to_s.bytesize > 256
      raise TnextAgentRuns::RequestError.new(400, "A delegated reply ID is required")
    end

    body = { "prompt" => prompt || "Delegated report", "start" => true }
    body["defer_callback"] = true if defer
    body["structured_payload"] = payload unless payload.nil?
    accept_message(key, body, "delegation_callback", "", request_id.to_s)
  end

  def dispatch_ready_queues(projects)
    # A finished worker can leave a report or free a shared workspace during
    # reconciliation. Settle active runs before selecting any parent's batch.
    @state.due_agents("").each do |record|
      next unless TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"]) || record["context_pending_at"]
      next if @recovery_holds.key?(record["key"]) || !project_for(projects, record["project_key"])

      reconcile(record)
    rescue JSON::ParserError, SystemCallError, IOError
      next
    end
    dispatch_delegated_reports(projects)
    @state.due_agents(timestamp).each do |record|
      next if record["archived"] || record["clone_pending"] || @recovery_holds.key?(record["key"])
      next unless project_for(projects, record["project_key"])

      prune_delegated_queue(record["key"]) if queue_entries(record).any? { |entry| entry["source"] == "delegation_callback" && queue_visible?(entry) }
      next if TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"]) || queue_entries(record).none? { |entry| queue_visible?(entry) }

      key = record["key"]
      # The agent lock commits the choice and the new native run together.
      picked = with_state(key) do |current|
        if legacy_recovered_hold?(current)
          release_queue_hold(current)
          advance_queue(current)
        end
        entries = next_queue_entries(current)
        unless entries.empty? || !delegated_queue_ready?(current, entries)
          begin_batch_turn(current, open_queue_batch(current, entries))
          advance(current)
          current
        end
      end
      launch(picked) if picked
    rescue JSON::ParserError, SystemCallError, IOError
      # Keep a transient error for one agent from stopping the queue clock.
      next
    end
  end

  private

  def enqueue_worker_continuation(key, run_id, request)
    unless request["agent_key"] == key && request["delay"].is_a?(Integer) &&
        request["client_request_id"].match?(TnextAgentRuns::REQUEST_ID)
      raise TnextAgentRuns::RequestError.new(403, "The managed continuation must target its own agent with a delay.")
    end

    body = request.slice("prompt", "delay", "minimal", "client_request_id").merge("start" => true)
    with_lifecycle_lock do
      projects = TnextProjectCatalog.work_projects(@catalog_path)
      accessible_record!(key, projects, :write)
      accept_message(key, body, "internal_continuation", run_id)
    end
  end

  def accept_message(key, body, source = "user", source_key = "", request_id = nil, projects = nil)
    raise TnextAgentRuns::RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)

    request_id ||= body["client_request_id"].to_s.strip
    if source == "user" && body.key?("client_request_id") && !request_id.match?(TnextAgentRuns::REQUEST_ID)
      raise TnextAgentRuns::RequestError.new(400, "Invalid message request ID")
    end

    request_payload = body.reject { |name, _| name == "client_request_id" }
    retained_payload = request_payload.reject { |name, _| name == "attachments" }
    serialized = JSON.generate(request_payload.sort.to_h)
    if JSON.generate(retained_payload).bytesize > 512 * 1024
      raise TnextAgentRuns::RequestError.new(400, "Message payload exceeds the size limit")
    end
    fingerprint = Digest::SHA256.hexdigest(serialized)
    original = read_record(key)
    raise TnextAgentRuns::RequestError.new(404, "Unknown agent: #{key}") unless original

    reconcile(original)
    replayed = false
    legacy = nil
    entry = nil
    current = with_state(key) do |record|
      if source == "internal_continuation" &&
          (record["current_run_id"] != source_key || record["phase"] != "running" || record["stop_requested_at"])
        raise TnextAgentRuns::RequestError.new(409, "The managed continuation run has ended or is stopping.")
      end

      entries = record["queue_entries"] ||= []
      if !request_id.empty?
        entry = entries.find do |candidate|
          candidate["client_request_id"] == request_id && candidate["source"] == source && candidate["source_key"] == source_key
        end
        legacy = all_runs(record).find { |run| run["run_request_id"] == request_id && !run["run_queue_id"] } if source == "user" && !entry
      end
      if entry
        queue_conflict("This message request was already used with different options") unless entry["fingerprint"] == fingerprint
        replayed = true
      elsif legacy
        prompt = queue_prompt(body).strip
        parts = [false, prompt]
        parts << body["retire_inquiry_id"] if body["retire_inquiry_id"]
        old_fingerprint = Digest::SHA256.hexdigest(JSON.generate(parts))
        if body.key?("delay") || body["attachments"] || lifecycle_flag?(body["minimal"]) || legacy["run_request_fingerprint"] != old_fingerprint
          queue_conflict("This run request was already used with different options")
        end
        replayed = true
      else
        require_writable_session(record)
        require_replacement_ready(record) if source == "user" || source == "internal_continuation"
        reject_unsupported_message_fields(body)
        uploads = prepare_message_attachments(body["attachments"]) if source == "user"
        inquiry = current_inquiry(record)
        retire = body["retire_inquiry_id"]
        if retire && (source != "user" || !inquiry || !inquiry["dismissed"] || inquiry["id"] != retire)
          raise TnextAgentRuns::RequestError.new(409, "The inquiry has changed. Refresh the conversation.", true)
        end
        prompt = queue_prompt(body, uploads && !uploads.empty?)
        delay = queue_delay(body)
        immediate = %w[true yes on 1].include?(body["start"].to_s.downcase) && delay.nil?
        if retire && !immediate
          raise TnextAgentRuns::RequestError.new(400, "Send the new instruction now to retire the inquiry.", true)
        end
        require_inquiry_run_available(record) if retire
        deferred = source == "delegation_callback" && body["defer_callback"]
        can_send = retire || (!inquiry && !pending_inquiry_answer(record) && immediate && !deferred && !record["queue_only_ids"] && queue_workspace_available?(record) &&
                   !TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"]) &&
                   active_queue_batch(record).nil? && !entries.any? { |item| item["state"] == "queued" && queue_due?(item) })
        now = Time.now.utc
        entry = {
          "id" => SecureRandom.uuid, "prompt" => prompt, "state" => "queued", "source" => source,
          "source_key" => source_key, "client_request_id" => request_id, "fingerprint" => fingerprint,
          "accepted_at" => now.iso8601(6), "updated_at" => now.iso8601(6),
          "not_before" => delay.nil? ? nil : (now + delay).iso8601(6),
          "accepted_queued" => !can_send, "request_payload" => retained_payload
        }
        entry["minimal"] = true if lifecycle_flag?(body["minimal"])
        if source == "delegation_callback" && body.key?("structured_payload")
          entry["structured_payload"] = entry["request_payload"]["structured_payload"]
        end
        if source == "user" && projects
          apply_delegation_actor(record, body, projects)
          entry["delegation_action_run_id"] = delegated_action_run(body["parent_agent_key"].to_s.strip)
        end
        entry["message_uploads"] = @attachments.store_uploads(record, entry["id"], uploads) if uploads && !uploads.empty?
        entries << entry
        release_queue_hold(record) if deferred && record["phase"] == "idle" && !record.key?("queue_hold")
        if retire
          begin_input_with_queue(record, entry)
        elsif can_send
          release_queue_hold(record) if source == "user"
          if queue_delivery?(entry)
            begin_batch_turn(record, open_queue_batch(record, [entry]))
          else
            begin_turn(record, entry["prompt"], nil, nil, entry["id"], minimal: entry["minimal"])
            record["delegation_start_run_id"] = entry["delegation_action_run_id"]
            entry["first_run_id"] = entry["run_id"] = record["current_run_id"]
            entry["state"] = "dispatching"
          end
        elsif !inquiry && !pending_inquiry_answer(record) && immediate && source == "user" && !record["queue_only_ids"] &&
              active_queue_batch(record).nil? && !TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
          # A new Send can restart ordinary pending work. It keeps its place behind
          # already eligible entries. Failed work has its own explicit recovery.
          release_queue_hold(record)
        end
        advance_queue(record)
      end
      record
    end
    current = reconcile(current)
    if legacy
      return { "accepted" => true, "queued" => false, "started" => true, "replayed" => true,
               "client_request_id" => request_id, "run_id" => legacy["current_run_id"], "agent" => public_agent(current),
               "conversation" => conversation(current, {})["conversation"] }
    end

    entry = queue_entries(current).find { |candidate| candidate["id"] == entry["id"] }
    if source == "user" && !replayed
      @hooks.publish("agent.message.user_added", current, "content" => entry["prompt"], "attachment_count" => Array(entry["message_uploads"]).length)
    end
    queue_message_receipt(current, entry, replayed)
  end

  def queue_message_receipt(current, entry, replayed)
    queued = entry["accepted_queued"]
    { "accepted" => true, "queued" => queued, "started" => !queued, "replayed" => replayed,
      "client_request_id" => entry["client_request_id"], "run_id" => entry["first_run_id"],
      "queue_entry" => queue_public_entry(entry), "agent" => public_agent(current),
      "attachments" => @attachments.uploads(current, entry).reject { |item| item["removed"] },
      "conversation" => conversation(current, {})["conversation"] }
  end

  def read_message_receipt(record, request_id)
    entry = queue_entries(record).find { |candidate| candidate["source"] == "user" && candidate["client_request_id"] == request_id }
    raise TnextAgentRuns::RequestError.new(404, "Message acceptance has not been recorded") unless entry

    queue_message_receipt(record, entry, true)
  end

  def reject_unsupported_message_fields(body)
    %w[pull_request_context pull_request_contexts sender_agent_key].each do |field|
      next unless body[field] && !body[field].to_s.empty? && body[field] != []

      raise TnextAgentRuns::RequestError.new(400, "This composer does not accept #{field}", true)
    end
  end

  def queue_prompt(body, has_uploads = false)
    text = body["prompt"] || body["content"]
    text = "Please review the attached files." if has_uploads && (text.nil? || text.is_a?(String) && text.strip.empty?)
    unless text.is_a?(String) && !text.strip.empty? && text.bytesize <= TnextAgentRuns::MAX_PROMPT && !text.include?("\0")
      raise TnextAgentRuns::RequestError.new(400, "Enter a prompt within the size limit", true)
    end

    text
  end

  def queue_delay(body)
    return nil unless body.key?("delay")

    delay = Float(body["delay"])
    unless delay >= 0 && delay <= LAST_ISO8601_SECOND - Time.now.to_i
      raise TnextAgentRuns::RequestError.new(400, "Enter a non-negative delay that fits the queue timestamp", true)
    end

    delay
  rescue ArgumentError, TypeError
    raise TnextAgentRuns::RequestError.new(400, "Delay must be a non-negative number of seconds", true)
  end

  def queue_entries(record)
    Array(record["queue_entries"])
  end

  def queue_visible?(entry)
    state = entry["state"]
    entry["source"] != "inquiry_answer" && !SETTLED_QUEUE_STATES.include?(state) && (queue_delivery?(entry) || !%w[dispatching in_progress].include?(state))
  end

  def queue_delivery?(entry)
    entry["accepted_queued"] || %w[schedule delegation_callback].include?(entry["source"])
  end

  def queue_due?(entry)
    !entry["not_before"] || entry["not_before"] <= timestamp
  end

  def queue_workspace_available?(record)
    workspace = record["workspace"].to_s
    directory_available?(workspace) && File.readable?(workspace)
  end

  def queue_conflict(message)
    raise TnextAgentRuns::RequestError.new(409, message)
  end

  def next_queue_entries(record, cancel_stale_recovery: true)
    return [] if record["archived"] || record["archive_requested_at"] || record["context_pending_at"] ||
                 record["context_replacement_recovery"] || current_inquiry(record) || pending_inquiry_answer(record)
    return [] if TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"]) || active_queue_batch(record) ||
                 !queue_workspace_available?(record)

    manual = record["queue_only_ids"]
    recovery = eligible_wait_recovery(record, cancel_stale_recovery)
    return recovery if !manual && recovery
    return [] if !manual && queue_paused?(record)

    queue_entries(record).select do |entry|
      entry["state"] == "queued" && entry["source"] != "sleep_circuit_breaker_recovery" && (manual ? manual.include?(entry["id"]) : queue_due?(entry))
    end
  end

  # Before holds had an owner, only a direct user Send gives us proof
  # that automatic processing was enabled. Require the uninterrupted recovery
  # immediately after it. Later runs or missing records need operator review.
  def legacy_recovered_hold?(record)
    return false unless record["queue_hold"] && !record["queue_hold_reason"] && record["result"] == "success"

    recovery = record["run_wait_recovery"]
    incident = Array(record["history"]).last
    entry = current_queue_entry(record)
    return false unless recovery && incident && entry && entry["source"] == "sleep_circuit_breaker_recovery" &&
                        entry["source_key"] == incident["current_run_id"] && recovery["incident_id"] == entry["source_key"] &&
                        entry["run_id"] == record["current_run_id"] && entry.dig("disposition", "outcome") == "completed" &&
                        recovery["ownership_generation"] == record.dig("delegation_edge", "ownership_generation") &&
                        incident["result"] == "stopped" && !incident["run_queue_batch_id"]

    return false if record["queue_only_ids"] || record["pending_inquiry_answer_id"] ||
                    queue_entries(record).any? { |item| item.dig("disposition", "outcome") == "needs_input" }

    input = queue_entries(record).find { |item| item["id"] == incident["run_queue_id"] }
    input && input["source"] == "user" && input["accepted_queued"] == false && input["run_id"] == incident["current_run_id"]
  end

  def hold_queue(record, reason, incident = nil)
    record["queue_hold"] = true
    record["queue_hold_reason"] = reason
    record["queue_hold_incident"] = incident
  end

  def release_queue_hold(record)
    record["queue_hold"] = false
    record.delete("queue_hold_reason")
    record.delete("queue_hold_incident")
  end

  def queue_paused?(record)
    return record["queue_hold"] if record.key?("queue_hold")

    record["phase"] == "idle" || %w[failed blocked input_required stopped].include?(record["result"])
  end

  def queue_pause_reason(record)
    return record["queue_hold_reason"] if record["queue_hold_reason"]
    return "The agent has not started" if record["phase"] == "idle" && !record.key?("queue_hold")

    "The saved queue has no pause reason. Resume to process eligible work."
  end

  def settle_queue_entry(record, entry, state)
    entry["state"] = state
    entry["updated_at"] = timestamp
    ids = record["queue_only_ids"]
    return unless ids

    ids.delete(entry["id"])
    record["queue_only_ids"] = nil if ids.empty?
  end

  def current_queue_entry(record)
    id = record["run_queue_id"]
    queue_entries(record).find { |entry| entry["id"] == id } if id
  end

  def bump_queue_revision(record)
    record["queue_revision"] = record["queue_revision"].to_i + 1
  end

  def advance_queue(record)
    bump_queue_revision(record)
    advance(record)
  end

  def queue_public_entry(entry)
    item = entry.reject { |name, _| %w[fingerprint accepted_queued first_run_id request_payload message_uploads delegation_action_run_id].include?(name) }
    item["attachments"] = entry["message_uploads"] if entry["message_uploads"]
    item.merge("protected" => entry["source"] == "delegation_callback")
  end

  def queue_selection_restriction(record, batch)
    return "Wait for the agent to finish." if TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
    return "Answer the inquiry to process queued messages." if current_inquiry(record)
    return "Process the saved answer first." if batch && pending_inquiry_answer(record)
    return "Restore the queue workspace to process messages." unless queue_workspace_available?(record)
    return "Resolve context replacement before processing messages." if record["context_pending_at"] || record["context_replacement_recovery"]
    return unless batch
    return if CONTINUABLE_QUEUE_STATES.include?(queue_batch_state(record, batch))

    "Process the current batch first."
  end

  def queue_projection(record)
    entries = queue_entries(record).select { |entry| queue_visible?(entry) }
    paused = queue_paused?(record)
    batch = active_queue_batch(record)
    interrupted = interrupted_queue_batch?(record, batch)
    failure = batch && RECOVERY_QUEUE_STATES.include?(queue_batch_state(record, batch))
    waiting = entries.select { |entry| entry["state"] == "queued" }
    future = waiting.map { |entry| entry["not_before"] }.compact.min
    state, message = if entries.empty?
                       ["empty", "No queued work"]
                     elsif TnextAgentRunHistory::ACTIVE_PHASES.include?(record["phase"])
                       ["running", "Waiting for this agent to finish"]
                     elsif current_inquiry(record)
                       ["inquiry", "Waiting for an inquiry answer or your next prompt"]
                     elsif pending_inquiry_answer(record)
                       ["stopped", "Waiting for you to process the remaining queue work"]
                     elsif interrupted
                       ["stopped", "queue not processed since state is failed"]
                     elsif failure && queue_batch_state(record, batch) != "open"
                       ["failed", "Could not process the queue."]
                     elsif !queue_workspace_available?(record)
                       ["stopped", "Queue workspace is unavailable"]
                     elsif failure || (paused && !record["queue_only_ids"])
                       ["stopped", queue_pause_reason(record)]
                     elsif waiting.none? { |entry| queue_due?(entry) }
                       ["delayed", "Waiting for the scheduled queue time"]
                     else
                       ["ready", "Ready to process"]
                     end
    {
      "revision" => record["queue_revision"].to_i, "pending_count" => entries.length,
      "entries" => entries.each_with_index.map { |entry, index| queue_public_entry(entry).merge("position" => index + 1) },
      "processing" => { "state" => state, "message" => message, "not_before" => state == "delayed" ? future : nil,
                        "interrupted" => !!interrupted },
      "pause_reason" => paused && record["queue_hold_reason"],
      "can_resume" => state == "stopped" && paused && !batch && !pending_inquiry_answer(record) && !recovery_entry(record) && queue_workspace_available?(record),
      "selection_restriction" => (queue_selection_restriction(record, batch) unless waiting.empty?),
      "processing_stopped" => state == "stopped",
      "blocked_by_inquiry" => !current_inquiry(record).nil?,
      "unprocessed_reason" => interrupted ? message : nil,
      "dispatch_error" => state == "failed" ? { "batch_id" => batch["id"], "message" => message } : nil,
      "queue_work" => batch && queue_batch_payload(record, batch)
    }
  end

  def queue_blocks(record, blocks)
    batches = queue_batches(record).dup
    queue_entries(record).each do |entry|
      if entry["source"] == "inquiry_answer"
        input = message("user", entry["prompt"], entry["accepted_at"])
        input["metadata"] = { "inquiry_id" => entry["source_key"], "client_request_id" => entry["client_request_id"],
                              "inquiry_intent_id" => entry["client_request_id"], "server_id" => entry["server_id"],
                              "attachments" => @attachments.inquiry_references(record, entry) }
        blocks << input
        next
      end
      next unless entry["read_at"]

      if queue_delivery?(entry) || batches.any? { |batch| batch["id"] == entry["batch_id"] }
        id = entry["batch_id"]
        batches << legacy_queue_batch(record, id) if id && batches.none? { |batch| batch["id"] == id }
      else
        input = message("user", entry["prompt"], entry["read_at"])
        attachments = @attachments.uploads(record, entry)
        input["metadata"] = { "attachments" => attachments } unless attachments.empty?
        blocks << input
      end
    end
    batches.each { |batch| blocks << queue_read_block(record, batch) if batch["read_at"] }
    blocks.each_with_index.sort_by { |block, index| [block["created_at"] || "9999", index] }.map(&:first)
  end
end
