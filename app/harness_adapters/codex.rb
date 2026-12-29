# frozen_string_literal: true

module TnextCodexAdapter
  def self.command(run)
    session = run.session
    args = ["exec"]
    args << "resume" unless session.empty?
    args.concat(["--json", "--output-schema", run.schema, "-o", run.output, "--skip-git-repo-check"])
    args.concat(["-C", run.workspace]) if session.empty?
    args.concat(run.model_args)
    args.concat(["-c", "model_reasoning_effort=\"#{run.effort}\""]) unless run.effort.empty?
    if run.sandbox == "danger-full-access"
      args << "--dangerously-bypass-approvals-and-sandbox"
    elsif session.empty?
      args.concat(["--sandbox", run.sandbox])
    else
      # Codex resume accepts sandbox settings through config, not --sandbox.
      args.concat(["-c", "sandbox_mode=\"#{run.sandbox}\""])
    end
    args << session unless session.empty?
    args << "--"
    args << "-" unless %w[argv file].include?(run.transport)
    args
  end

  def self.consume(event, events)
    case event["type"]
    when "thread.started"
      TnextHarnessAdapters.capture_session(events, event["thread_id"])
    when "item.completed"
      item = event["item"]
      events["assistant"] = item["text"] if TnextHarnessAdapters.field(item, "type") == "agent_message"
    when "turn.started"
      events["started"] = true
    when "turn.completed"
      events["completed"] = true
    when "turn.failed", "error"
      error = event["error"]
      events["failed"] = true if event["type"] == "turn.failed"
      events["message"] = TnextHarnessAdapters.field(error, "message") || event["message"]
    end
  end
end
