# frozen_string_literal: true

require_relative "inquiry_fields"

module TnextAgentInquiries
  ROUTE = %r{\A/agents/[^/]+/inquiries/[^/]+/(?:answer|dismiss|restore)/?\z}
  WINDOW = 7 * 24 * 60 * 60
  CAPACITY = 128

  private

  def change_inquiry(key, id, action, body, projects)
    raise TnextAgentRuns::RequestError.new(400, "Expected a JSON object") unless body.is_a?(Hash)
    if body.key?("parent_agent_key") || body.key?("sender_agent_key")
      raise TnextAgentRuns::RequestError.new(403, "Only users can change inquiries")
    end

    legacy = action == "answer" && body["response_mode"] != "answer_receipt" && !body.key?("expected_server_id")
    if legacy
      body = body.merge("client_request_id" => SecureRandom.uuid, "expected_server_id" => inquiry_server_id,
                        "intent_created_at" => timestamp)
    end

    payload = {}
    current = with_state(key) do |record|
      require_writable_session(record)
      if action == "answer"
        payload = accept_inquiry_answer(record, id, body, legacy, projects)
      else
        set_inquiry_visibility(record, id, action)
      end
      record
    end
    if payload.key?("answer_receipt")
      receipt = payload["answer_receipt"]
      unless receipt["replayed"]
        entry = queue_entries(current).find { |item| item["source"] == "inquiry_answer" && item["client_request_id"] == receipt["client_request_id"] }
        @hooks.publish("agent.message.user_added", current, "content" => entry["prompt"], "attachment_count" => entry["inquiry_attachments"].length)
        @hooks.publish("agent.inquiry.answered", current, "answer" => entry["prompt"])
      end
      current = reconcile(current)
      payload["conversation"] = conversation(current, {}, projects)["conversation"]
    end
    if legacy
      if payload["answer_rejection"]
        raise TnextAgentRuns::RequestError.new(409, payload["error"])
      end
      payload.delete("answer_receipt")
    end
    payload["agent"] = agent_with_links(current, projects)
    [200, payload]
  end

  def set_inquiry_visibility(record, id, action)
    inquiry = current_inquiry(record)
    unless inquiry && inquiry["id"] == id
      raise TnextAgentRuns::RequestError.new(409, "The inquiry has changed. Refresh the conversation.")
    end

    dismiss = action == "dismiss"
    return if inquiry["dismissed"] == dismiss

    inquiry["dismissed"] = dismiss
    advance_queue(record)
  end

  def accept_inquiry_answer(record, id, body, legacy, projects)
    request_id = body["client_request_id"].to_s
    unless request_id.match?(TnextAgentRuns::REQUEST_ID)
      raise TnextAgentRuns::RequestError.new(400, "A valid answer request ID is required")
    end
    server_id = inquiry_server_id
    unless body["expected_server_id"] == server_id
      raise TnextAgentRuns::RequestError.new(409, "Answer destination has changed")
    end

    created = inquiry_intent_time(body["intent_created_at"])
    fingerprint = inquiry_fingerprint(id, body)
    receipts = record["inquiry_receipts"] ||= {}
    binding = {
      "version" => 1, "client_request_id" => request_id, "inquiry_id" => id,
      "agent_key" => record["key"], "server_id" => server_id
    }
    accepted_entries = queue_entries(record).select { |entry| entry["source"] == "inquiry_answer" }
    prior = receipts[request_id] || accepted_entries.find { |entry| entry["client_request_id"] == request_id }
    if prior
      unless prior["fingerprint"] == fingerprint
        raise TnextAgentRuns::RequestError.new(409, "This request ID belongs to a different answer")
      end
      return inquiry_receipt(binding, prior, true)
    end

    receipts.delete_if { |_, receipt| receipt["created_at"].to_i < Time.now.to_i - WINDOW }
    retained = accepted_entries.count { |entry| entry["created_at"].to_i >= Time.now.to_i - WINDOW }
    if receipts.length + retained >= CAPACITY
      raise TnextAgentRuns::RequestError.new(409, "The answer receipt limit is full. Try again later.")
    end
    receipt = { "fingerprint" => fingerprint, "created_at" => created }
    inquiry = current_inquiry(record)
    if !inquiry || inquiry["id"] != id || inquiry["dismissed"]
      return reject_inquiry_answer(record, receipts, binding, receipt, "Inquiry has changed; refresh and try again", {})
    end
    answer, error, fields = legacy ? legacy_inquiry_answer(body) : TnextInquiryFields.answer(inquiry, body)
    error = "Answer is too large." if answer && answer.bytesize > TnextAgentRuns::MAX_PROMPT
    files = []
    unless error
      begin
        files = prepare_inquiry_attachments(body["attachments"])
      rescue ArgumentError => invalid_file
        error = invalid_file.message
      end
    end
    return reject_inquiry_answer(record, receipts, binding, receipt, error, fields) if error

    start = %w[true yes on 1].include?(body["start"].to_s.downcase)
    if start && record["session_id"].to_s.empty?
      raise TnextAgentRuns::RequestError.new(409, "The native session is unavailable. The answer was not saved.")
    end
    require_inquiry_run_available(record) if start
    apply_delegation_actor(record, {}, projects)
    now = timestamp
    entry = receipt.merge(
      "id" => SecureRandom.uuid, "prompt" => answer, "source" => "inquiry_answer", "source_key" => id,
      "client_request_id" => request_id, "server_id" => server_id, "accepted_at" => now, "updated_at" => now,
      "inquiry_attachments" => files, "start_result" => start ? "started" : "not_requested"
    )
    (record["queue_entries"] ||= []) << entry
    if start
      begin_input_with_queue(record, entry)
    else
      hold_inquiry_answer(record, entry)
    end
    advance_queue(record)
    inquiry_receipt(binding, entry, false)
  end

  def reject_inquiry_answer(record, receipts, binding, receipt, error, fields)
    receipt.merge!("error" => error, "field_errors" => fields)
    receipts[binding["client_request_id"]] = receipt
    advance(record)
    inquiry_receipt(binding, receipt, false)
  end

  def legacy_inquiry_answer(body)
    text = (body["answer"] || body["prompt"]).to_s.strip
    raise TnextAgentRuns::RequestError.new(400, "Answer is required.") if text.empty?

    feedback = body["feedback"].to_s.strip
    values = begin
      JSON.parse(text)
    rescue JSON::ParserError
      nil
    end
    if values.is_a?(Hash)
      values["user_feedback"] = feedback.empty? ? nil : feedback if body.key?("feedback") || !values.key?("user_feedback")
      text = JSON.pretty_generate(values)
    elsif !feedback.empty?
      text += "\n\n#{feedback}"
    end
    [text, nil, {}]
  end

  def pending_inquiry_answer(record)
    id = record["pending_inquiry_answer_id"]
    queue_entries(record).find { |entry| entry["id"] == id } if id
  end

  def hold_inquiry_answer(record, entry)
    record["pending_inquiry_answer_id"] = entry["id"]
    hold_queue(record, "Waiting for the saved inquiry answer")
    entry["state"] = "saved"
    batch = input_queue_batch(record, entry)
    return unless batch

    unresolved_entries(record, batch).each { |item| item["state"] = "input_required" if item["state"] == "queued" }
    mark_batch_read(record, batch)
  end

  def require_inquiry_run_available(record)
    unless queue_workspace_available?(record)
      raise TnextAgentRuns::RequestError.new(400, "The workspace is unavailable.")
    end
    agent = record["agent"] || TnextProjectDefaults::HARNESS
    ensure_executable(agent, harness_execution(agent))
  end

  def inquiry_receipt(binding, receipt, replayed)
    if receipt["error"]
      return { "answer_rejection" => binding, "error" => receipt["error"], "field_errors" => receipt["field_errors"] }
    end

    { "answer_receipt" => binding.merge(
      "accepted" => true, "replayed" => replayed, "accepted_at" => receipt["accepted_at"],
      "start_result" => receipt["start_result"] || "started",
      "run_id" => receipt["start_result"] == "not_requested" ? nil : receipt["first_run_id"] || receipt["run_id"]
    ) }
  end

  def inquiry_fingerprint(id, body)
    Digest::SHA256.hexdigest(JSON.generate([id, body.sort.to_h]))
  rescue JSON::GeneratorError
    raise TnextAgentRuns::RequestError.new(400, "The answer contains an invalid value")
  end

  def inquiry_intent_time(value)
    created = Time.iso8601(value.to_s).to_i
    now = Time.now.to_i
    return created if created >= now - WINDOW && created <= now + 60

    raise TnextAgentRuns::RequestError.new(409, "The answer request is outside the retry window")
  rescue ArgumentError
    raise TnextAgentRuns::RequestError.new(400, "A valid answer creation time is required")
  end

  def current_inquiry(record)
    return nil if record["pending_inquiry_answer_id"]
    return nil unless record["phase"] == "finished" && record["result"] == "input_required"

    inquiry = record["inquiry"]
    return nil unless inquiry
    unless inquiry.is_a?(Hash) && inquiry["id"] == record["current_run_id"] && inquiry["fields"].is_a?(Array)
      raise IOError, "Invalid saved inquiry"
    end

    inquiry
  end

  def visible_inquiry(inquiry)
    inquiry.reject { |key, _| key == "dismissed" }
  end

  def inquiry_server_id
    return @inquiry_server_id if @inquiry_server_id

    transaction = @state.begin_write
    id = @state.read("settings", "inquiry-server") || @state.write("settings", "inquiry-server", SecureRandom.uuid)
    raise IOError, "Invalid inquiry destination identity" unless id.match?(TnextAgentRuns::REQUEST_ID)

    @state.commit_write(transaction)
    @inquiry_server_id = id
  ensure
    @state.finish_write(transaction)
  end
end
