# frozen_string_literal: true

module TnextAgyAdapter
  def self.command(run)
    args = ["--mode", "plan", "--sandbox"] + run.model_args
    args.concat(["--conversation", run.session]) unless run.session.empty?
    args + ["--output-format", "stream-json", "--print-timeout", "120s",
            "--input-format", "text", "--json-schema", run.schema, "--print"]
  end

  def self.consume(event, events)
    result = event["result"]
    TnextHarnessAdapters.capture_session(events, event["conversation_id"] ||
      TnextHarnessAdapters.field(result, "conversation_id"))
    case event["event"]
    when "init"
      events["finish_seen"] = false
    when "step_update"
      step = event["step_update"]
      if TnextHarnessAdapters.field(step, "step_type") == "finish" && step["state"] == "DONE"
        events["finish_seen"] = true
      end
    when "result"
      return unless result.is_a?(Hash)

      if result["status"] != "SUCCESS"
        events["failed"] = true
        TnextHarnessAdapters.authentication(events, [result["response"], result["error"]])
      elsif events["finish_seen"]
        events["assistant"] = TnextHarnessAdapters.structured(result["structured_output"]) || result["response"]
        events["completed"] = true
      else
        events["assistant"] = nil
        events["failed"] = true
        events["message"] = "Antigravity returned no finished result"
      end
      events["finish_seen"] = false
    end
  end
end
