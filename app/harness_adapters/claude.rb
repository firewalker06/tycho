# frozen_string_literal: true

module TnextClaudeAdapter
  def self.command(run)
    session = run.session
    session_args = session.empty? ? ["--session-id", SecureRandom.uuid] : ["--resume", session]
    permissions = run.sandbox == "danger-full-access" ? ["--dangerously-skip-permissions"] : []
    run.model_args + run.effort_args("--effort") + permissions +
      ["--print", "--output-format", "stream-json", "--verbose"] + session_args +
      ["--json-schema", File.read(run.schema)]
  end

  def self.consume(event, events)
    return if event.empty?

    TnextHarnessAdapters.capture_session(events, event["session_id"])
    if event["type"] == "result" && (event["is_error"] == true || event["subtype"].to_s.start_with?("error"))
      events["failed"] = true
      TnextHarnessAdapters.authentication(events, [event["result"], event["errors"]])
      return
    end

    case event["type"]
    when "assistant"
      blocks = Array(TnextHarnessAdapters.field(event["message"], "content"))
      events["structured"] = nil
      blocks.each do |part|
        if TnextHarnessAdapters.field(part, "name").to_s.downcase == "structuredoutput" && part["type"] == "tool_use"
          events["structured"] = TnextHarnessAdapters.structured(part["input"])
        end
      end
      text = TnextHarnessAdapters.text_blocks(blocks)
      events["assistant"] = text unless text.empty?
    when "result"
      final = TnextHarnessAdapters.structured(event["structured_output"]) || events["structured"]
      result = event["result"]
      final ||= result if result.is_a?(String) && !result.strip.empty?
      events["assistant"] = final if final
      events["completed"] = true
    end
  end
end
