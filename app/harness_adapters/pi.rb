# frozen_string_literal: true

module TnextPiAdapter
  def self.command(run)
    args = ["--mode", run.transport ? "json" : "rpc"] + run.model_args + run.effort_args("--thinking")
    args.concat(["--tools", "read,grep,find,ls"]) unless run.sandbox == "danger-full-access"
    args.concat(["--session", run.session]) unless run.session.empty?
    args
  end

  def self.consume(event, events)
    type = event["type"]
    case type
    when "session"
      TnextHarnessAdapters.capture_session(events, event["id"])
    when "response"
      if %w[tycho-state tycho-prompt tycho-completion].include?(event["id"]) && event["success"] == false
        events["failed"] = true
        TnextHarnessAdapters.authentication(events, event["error"])
      end
    when "message_end"
      assistant(event["message"], events)
    when "agent_end"
      last = Array(event["messages"]).reverse.find do |message|
        TnextHarnessAdapters.field(message, "role") == "assistant"
      end
      failure(last, events) if last
      events["completed"] = true
    when "agent_settled"
      events["completed"] = true
    end
  end

  def self.assistant(message, events)
    return unless TnextHarnessAdapters.field(message, "role") == "assistant"

    return if failure(message, events)

    text = TnextHarnessAdapters.text_blocks(message["content"])
    events["assistant"] = text unless text.empty?
  end

  def self.failure(message, events)
    return false unless %w[error aborted].include?(message["stopReason"])

    events["failed"] = true
    TnextHarnessAdapters.authentication(events, message["errorMessage"])
    true
  end
end
