# frozen_string_literal: true

module TnextDshAdapter
  def self.command(run)
    model = run.model.empty? ? "deepseek-flash" : run.model
    selection = { "provider" => "deepseek-official", "model" => model }
    selection["reasoningEffort"] = run.effort unless run.effort.empty?
    path = run.private_file("dsh-model.json", JSON.generate([{ "id" => "agent-default-model", "config" => selection }]))
    args = ["--patch", path, "--profile", "headless", "--json",
            "--permission-mode", run.sandbox, "--approval-policy", "never"]
    args.concat(["--session-id", run.session]) unless run.session.empty?
    args + ["--", "-"]
  end

  def self.consume(event, events)
    case event["type"]
    when "session"
      TnextHarnessAdapters.capture_session(events, event["sessionId"])
    when "final"
      session = events["session_id"]
      if session && session == event["sessionId"] && TnextHarnessAdapters.field(event["reason"], "kind") == "completed"
        events["assistant"] = event["text"]
        events["completed"] = true
      else
        events["failed"] = true
        events["assistant"] = nil
        events["message"] = "DeepSeek Harness returned no completed result for this session"
      end
    when "error"
      events["failed"] = true
      TnextHarnessAdapters.authentication(events, event["message"])
    end
  end
end
