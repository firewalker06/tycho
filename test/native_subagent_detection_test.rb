# frozen_string_literal: true

require "tmpdir"
require_relative "../lib/hq/domain/native_subagent_detection"
require_relative "browser/native_subagent_cost_fixture"

module NativeSubagentDetectionTest
  module_function

  def run!
    assert_explicit_signals
    assert_ordinary_and_managed_activity
    assert_process_output_boundary
    assert_scoped_detection_and_unchanged_snapshots
    assert_custom_adapter
    puts "native_subagent_detection_test: ok"
  end

  def signals
    {
      "codex" => { "type" => "item.completed", "item" => { "type" => "collab_tool_call", "tool" => "spawn_agent",
        "status" => "completed", "receiver_thread_ids" => ["child-thread"] } },
      "claude" => { "type" => "assistant", "message" => { "content" => [
        { "type" => "tool_use", "name" => "Agent", "input" => { "subagent_type" => "Explore" } }
      ] } },
      "opencode" => { "type" => "tool_use", "part" => { "type" => "tool", "tool" => "task",
        "state" => { "metadata" => { "sessionId" => "child-session" } } } },
      "pi" => { "type" => "tool_execution_start", "toolName" => "subagent", "toolCallId" => "child-call" }
    }
  end

  def detect(event, harness)
    HQ::NativeSubagentDetection.detected?(["not JSON", "{bad", JSON.generate(event)], harness:)
  end

  def assert_explicit_signals
    signals.each { |harness, event| check(detect(event, harness), "#{harness} explicit native signal") }
    task = JSON.parse(JSON.generate(signals["claude"]))
    task["message"]["content"][0]["name"] = "Task"
    check(detect(task, "claude"), "older Claude Task tool")
    check(detect({ "type" => "assistant", "parent_tool_use_id" => "native-parent", "message" => {} }, "claude"),
          "Claude child assistant context")
    check(detect({ "type" => "message_end", "message" => { "role" => "toolResult", "toolName" => "subagent" } }, "pi"),
          "Pi terminal result signal")
    %w[agy dsh].each { |h| check(!detect(signals["claude"], h), "#{h} has no established signal") }
  end

  def assert_ordinary_and_managed_activity
    ordinary = { "type" => "assistant", "message" => { "content" => [
      { "type" => "text", "text" => "Agent Task spawn_agent subagent" },
      { "type" => "tool_use", "name" => "Bash", "input" => { "command" => "tycho agent create web --parent-agent parent" } }
    ] }, "native_subagents_detected" => true }
    HQ::BUILTIN_HARNESSES.each do |harness|
      check(!detect(ordinary, harness), "#{harness} must ignore text, managed commands, and arbitrary flags")
      check(!detect({ "type" => "tycho.delegated_report", "child_agent_key" => "child" }, harness), "#{harness} managed report")
    end
    failed = JSON.parse(JSON.generate(signals["codex"]))
    failed["item"]["status"] = "failed"
    check(!detect(failed, "codex"), "failed spawn is not a positive use signal")
    failed["item"]["status"] = "completed"
    failed["item"]["receiver_thread_ids"] = []
    check(!detect(failed, "codex"), "spawn without a child identity")
    task = JSON.parse(JSON.generate(signals["opencode"]))
    task["part"]["state"]["metadata"] = {}
    check(!detect(task, "opencode"), "task without a child session")
  end

  def assert_process_output_boundary
    native = signals["claude"].to_json
    ordinary = { "type" => "assistant", "message" => { "content" => [{ "type" => "text", "text" => "ordinary" }] } }.to_json
    lines = ["prompt=Explain this JSON:", native, HQ::ManagedAgent::PROCESS_OUTPUT_MARKER, ordinary]
    check(!HQ::NativeSubagentDetection.detected?(lines, harness: "claude"), "prompt JSON is not harness evidence")
    check(HQ::NativeSubagentDetection.detected?(lines + [native], harness: "claude"), "native event after the output marker")
    check(!HQ::NativeSubagentDetection.detected?(["prompt=Explain this JSON:", native], harness: "claude"),
          "legacy prompt headers without a proven output boundary are not evidence")
  end

  def assert_scoped_detection_and_unchanged_snapshots
    Dir.mktmpdir("native-detection") do |root|
      agent = NativeSubagentCostFixture.build(root, root)
      before = agent.to_hash
      summaries = HQ::AgentMemory.new(agent).events.select { |event| event["type"] == "run_summary" }
      check(summaries.map { |e| e.dig("metadata", "native_subagents_detected") } == [nil, true, false, false, true, true, false],
            "run scope, managed delegation, and authoritative metadata")
      snapshots = summaries.map { |e| e.dig("metadata", "cost_snapshot") }
      check(snapshots.map { |s| s["amount_usd"] } == [458.58, 1.25, 1.25, 1.25, nil, 0.0, nil], "existing cost amounts")
      check(snapshots.none? { |s| s.key?("native_subagents_detected") }, "detection must not change snapshot schema")
      check(HQ::ManagedAgent.from_hash(JSON.parse(JSON.generate(before))).cost_snapshot == agent.cost_snapshot, "saved snapshot round trip")
      usage = HQ::AgentMemory.new(agent).events.select { |e| e["type"] == "token_usage" }
      check(usage.select { |e| e["run_id"] == "native-cost-native" }.all? { |e| e.dig("metadata", "native_subagents_detected") }, "stream detection")
      check(usage.select { |e| e["run_id"] == "native-cost-ordinary" }.none? { |e| e.dig("metadata", "native_subagents_detected") }, "fresh projector run scope")
      chat = HQ::AgentChatLog.new(agent)
      segments = chat.send(:split_raw_log_into_runs, agent.raw_log_path)
      rebuilt, = chat.send(:build_events_from_runs, segments)
      rebuilt_summaries = rebuilt.select { |e| e["type"] == "run_summary" }
      check(rebuilt_summaries.map { |e| e.dig("metadata", "native_subagents_detected") } == [true, false, false, true, true, false],
            "raw-log rebuild uses the same run-scoped signal contract")
      check(HQ::AgentMemory.new(agent).events.select { |e| e["type"] == "run_summary" } == summaries,
            "detection does not rewrite historical saved summaries")
    end
  end

  def assert_custom_adapter
    previous = HQ.custom_harnesses
    HQ.custom_harnesses = [HQ::HarnessConfig.new(key: "custom-claude", adapter: "claude")]
    check(detect(signals["claude"], "custom-claude"), "custom profiles follow their explicit adapter")
  ensure
    HQ.custom_harnesses = previous
  end

  def check(condition, message)
    raise message unless condition
  end
end

NativeSubagentDetectionTest.run! if $PROGRAM_NAME == __FILE__
