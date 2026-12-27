# frozen_string_literal: true

require_relative "../support/local_state"
require "tmpdir"
require_relative "../support/assertions"
require_relative "../../app/agent_runs"

include Assertions

Dir.mktmpdir("tnext-minimal-recovery-") do |state|
  store = TnextStateFixture.open(state)
  runs = TnextAgentRuns.new(state, nil, [])
  [true, nil].each do |minimal|
    record = { "key" => "fixture-agent-000000000000000000000001", "session_id" => "native-session" }
    entries = [!minimal, minimal].each_with_index.map do |mode, index|
      { "id" => "message-#{index}", "source" => "user", "prompt" => "Message #{index}",
        "state" => "queued", "minimal" => mode }
    end
    record["queue_entries"] = entries
    answer = { "id" => "answer", "source" => "inquiry_answer", "prompt" => "Inquiry answer" }
    entries << answer
    runs.send(:begin_input_with_queue, record, answer)
    equal(minimal, record["run_minimal"])
    assert(record["run_prompt"].start_with?("Inquiry answer\n\n"))
    assert(record["run_prompt"].include?("Message 0") && record["run_prompt"].include?("Message 1"))
    equal("answer", record["run_queue_id"])
    puts "PASS inquiry answer batch selects newest queued minimal=#{minimal.inspect}"

    # A new ordinary input still takes precedence over an existing batch.
    input = { "id" => "new-message", "source" => "user", "prompt" => "New message", "minimal" => !minimal }
    batch = runs.send(:queue_batch, record, record["run_queue_batch_id"])
    runs.send(:begin_batch_turn, record, batch, input)
    equal(!minimal, record["run_minimal"])
  end

  record = { "key" => "fixture-agent-000000000000000000000003", "queue_entries" => [] }
  answer = { "id" => "answer-only", "source" => "inquiry_answer", "prompt" => "Answer only" }
  record["queue_entries"] << answer
  runs.send(:begin_input_with_queue, record, answer)
  equal(nil, record["run_minimal"])
  equal("Answer only", record["run_prompt"])
  puts "PASS inquiry answer without a batch keeps ordinary mode"

  [true, nil].each do |minimal|
    record = { "key" => "fixture-agent-000000000000000000000002", "session_id" => "native-session",
               "current_run_id" => "stopped-run", "run_minimal" => minimal,
               "wait_incident" => { "id" => "stopped-run" } }
    runs.send(:settle_wait_incident, record, false)
    recovery = record.fetch("queue_entries").last
    command = %(tycho-next agent send #{record.fetch("key")} "Continue the work" --delay 60)
    assert(recovery.fetch("prompt").include?(command), "Recovery must address the agent in every supported shell")
    equal("sleep_circuit_breaker_recovery", recovery["source"])
    # Persist and reload the generated entry before dispatch, as a host restart does.
    record = store.read("agent", record["key"])
    recovery = record.fetch("queue_entries").last
    runs.send(:begin_input_with_queue, record, recovery)
    equal(minimal, record["run_minimal"])
    assert(record["run_wait_recovery"])
    runs.send(:begin_turn, record, "Next ordinary request", nil, nil)
    equal(nil, record["run_minimal"])
    puts "PASS wait recovery preserves minimal=#{minimal.inspect} without changing the next request"
  end
end
