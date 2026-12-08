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
    assert_persisted_pi_usage_run_identity
    assert_legacy_replay_prompt_boundary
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

  def pi_usage(cost)
    { "type" => "message_end", "message" => { "role" => "assistant", "model" => "fixture-model",
      "usage" => { "input" => 100, "output" => 20, "cost" => { "total" => cost } } } }
  end

  def capture_fixture_run(agent, events, index:, preamble: [])
    started_at = Time.utc(2026, 12, 1, 10, index)
    offset = File.exist?(agent.raw_log_path) ? File.size(agent.raw_log_path) : 0
    File.open(agent.raw_log_path, "a") do |file|
      file.puts "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
      preamble.each { |line| file.puts line }
      events.each { |event| file.puts JSON.generate(event) }
    end
    run = HQ::ManagedAgent::AgentRun.new(run_id: "fixture-run-#{index}", started_at:,
      finished_at: started_at + 10, status: "success", exit_code: 0, agent: agent.agent,
      log_path: agent.raw_log_path, log_start_offset: offset)
    data = agent.to_hash.merge("started_at" => started_at.iso8601, "finished_at" => run.finished_at.iso8601)
    agent = HQ::ManagedAgent.from_hash(JSON.parse(JSON.generate(data)))
    agent.summary = "Synthetic completed run"
    agent.structured_result = { "status" => "success", "summary" => agent.summary }
    agent.runs << run
    agent.send(:capture_run_memory!, run)
    HQ::ManagedAgent.from_hash(JSON.parse(JSON.generate(agent.to_hash)))
  end

  def with_pi_agent
    Dir.mktmpdir("native-pi-persistence") do |root|
      agent = HQ::ManagedAgent.new(key: "pi-fixture", name: "Pi fixture", project_key: "fixture", template_key: "custom",
        workspace: root, prompt: "Synthetic prompt", agent: "pi", log_path: File.join(root, "pi.raw.log"))
      yield agent
    end
  end

  def assert_persisted_pi_usage_run_identity
    with_pi_agent do |agent|
      agent = capture_fixture_run(agent, [pi_usage(1.25), signals["pi"], pi_usage(0.25)], index: 0)
      first_snapshot = agent.cost_snapshot.dup
      first_events = HQ::AgentMemory.new(agent).events
      agent = capture_fixture_run(agent, [pi_usage(0.5)], index: 1)
      blocks = HQ::AgentChatLog.new(agent).chat_blocks
      usage = blocks.select { |block| block.metadata&.dig("summary_entry_type").to_s == "usage" }
      check(usage.map { |block| block.metadata["run_id"] } == %w[fixture-run-0 fixture-run-0 fixture-run-1],
            "persisted Pi usage retains its original run identity after another run")
      # The early usage predates the native tool event and must resolve through its own summary.
      first = usage.first.metadata
      check(!first["native_subagents_detected"], "early usage has no positive signal yet")
      events = HQ::AgentMemory.new(agent).events
      check(events.any? { |event| event["type"] == "run_summary" && event.dig("metadata", "run_id") == first["run_id"] &&
        event.dig("metadata", "native_subagents_detected") == true }, "early usage matches the native run summary")
      check(usage.map { |block| block.metadata["total_cost_usd"] } == [1.25, 0.25, 0.5], "Pi costs stay intact")
      check(events.first(first_events.length) == first_events, "subsequent capture preserves earlier events and snapshots")
      check(events.find { |event| event["type"] == "run_summary" }.dig("metadata", "cost_snapshot") == first_snapshot,
            "saved Pi snapshot stays intact")
    end
  end

  def assert_legacy_replay_prompt_boundary
    [false, true].each do |marked|
      with_pi_agent do |agent|
        preamble = ["prompt=Explain this JSON:", JSON.generate(signals["pi"]), ""]
        preamble << HQ::ManagedAgent::PROCESS_OUTPUT_MARKER if marked
        agent = capture_fixture_run(agent, [pi_usage(1.25)], index: 0, preamble:)
        blocks = HQ::AgentChatLog.new(agent).chat_blocks
        check(blocks.none? { |block| block.metadata&.dig("native_subagents_detected") == true },
              "prompt JSON must not mark persisted replay usage or summary (marker=#{marked})")
        check(blocks.any? { |block| block.metadata&.dig("total_cost_usd") == 1.25 }, "replay keeps numeric cost")
        check(agent.cost_snapshot["amount_usd"] == 1.25, "replay keeps the existing snapshot")
        if marked
          agent = capture_fixture_run(agent, [signals["pi"], pi_usage(0.5)], index: 1,
            preamble: ["prompt=Ordinary prompt", HQ::ManagedAgent::PROCESS_OUTPUT_MARKER])
          check(HQ::AgentChatLog.new(agent).chat_blocks.any? do |block|
            block.metadata&.dig("run_id") == "fixture-run-1" && block.metadata["native_subagents_detected"] == true
          end, "real native output after the marker remains positive")
        end
      end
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
