# frozen_string_literal: true

module TnextOpenCodeAdapter
  def self.command(run)
    args = ["run", "--format", "json", "--dir", run.workspace] + run.model_args + run.effort_args("--variant")
    args << "--auto" if run.sandbox == "danger-full-access"
    args.concat(["--session", run.session]) unless run.session.empty?
    args
  end

  def self.consume(event, events)
    type = event["type"].to_s
    part = event["part"]
    id = event["session_id"] || event["sessionID"] || event["sessionId"] ||
      TnextHarnessAdapters.field(event["session"], "id") || TnextHarnessAdapters.field(event["session"], "session_id") ||
      TnextHarnessAdapters.field(part, "sessionID")
    id ||= event["id"] if type.include?("session")
    TnextHarnessAdapters.capture_session(events, id)
    if type.match?(/error|fail/i) || event["is_error"] == true
      events["failed"] = true
      TnextHarnessAdapters.authentication(events, [event["error"], event["message"]])
    elsif type == "step_finish"
      reason = TnextHarnessAdapters.field(part, "reason")
      events["completed"] = reason == "stop"
      events["failed"] = true if reason == "error"
    elsif type == "text" && TnextHarnessAdapters.field(part, "type") == "text"
      events["assistant"] = part["text"]
    elsif type.match?(/assistant|message|result/i) && !type.include?("delta")
      message = event["message"]
      role = event["role"] || TnextHarnessAdapters.field(message, "role")
      return if role && role != "assistant"

      text = TnextHarnessAdapters.text_blocks(event["text"] || event["content"] ||
        TnextHarnessAdapters.field(message, "content"))
      events["assistant"] = text unless text.empty?
    end
  end
end
