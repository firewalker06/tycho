# frozen_string_literal: true

require_relative "usage_metrics_test"
require_relative "../lib/hq/domain/agent_cost_snapshot"

module NativeSubagentUsageTest
  module_function

  def run!
    assert_pi_separate_nested_mixed_and_replayed_usage
    assert_pi_incomplete_nested_results_stay_partial
    assert_pi_parallel_nested_identities_and_resume
    assert_pi_token_estimates_use_child_model_and_tier
    assert_parent_tiers_and_conflicting_duplicates
    assert_partial_and_unavailable_usage
    assert_claude_inclusive_total_is_not_added_twice
    assert_codex_observed_model_and_unsupported_children
    assert_opencode_duplicate_steps_and_resume
    assert_claude_resume_preserves_inclusive_deltas
    assert_all_harnesses_and_custom_profiles
    puts "native_subagent_usage_test: ok"
  end

  def assistant(model: "gpt-6.2-sol", timestamp: 100, cost: 0.1, tier: nil)
    usage = { "input" => 100, "output" => 10, "cacheRead" => 20, "cacheWrite" => 10 }
    usage["cost"] = { "total" => cost } unless cost.nil?
    { "role" => "assistant", "model" => model, "provider" => "openai", "timestamp" => timestamp,
      "service_tier" => tier, "usage" => usage,
      "content" => [{ "type" => "text", "text" => "SENSITIVE CHILD TEXT" }] }.compact
  end

  def details(messages)
    { "mode" => "single", "results" => [{ "agent" => "worker", "task" => "SENSITIVE TASK",
      "messages" => messages, "usage" => { "cost" => 999 }, "model" => "WRONG AGGREGATE MODEL" }] }
  end

  def child_event(messages, call_id: "child-1")
    { "type" => "tool_execution_end", "toolName" => "subagent", "toolCallId" => call_id,
      "result" => { "details" => details(messages), "content" => "SENSITIVE TOOL OUTPUT" } }
  end

  def parent_event
    { "type" => "message_end", "message" => assistant(timestamp: 1, cost: 0.5) }
  end

  def record(harness, events, id: "first", hour: 10, runs: nil, agent_key: "demo-agent-1")
    current = UsageMetricsTest.run(id, hour, session_id: "session-1", model: "gpt-6.2-astra")
    agent = UsageMetricsTest.agent(harness, current.model, runs || [current], session_id: current.session_id)
    agent.key = agent_key
    entries = UsageMetricsTest.usage_entries(events.map(&:to_json), harness)
    [UsageMetricsTest.normalize(agent, current, entries), current, agent, entries]
  end

  def assert_pi_separate_nested_mixed_and_replayed_usage
    nested = { "role" => "toolResult", "toolName" => "subagent", "toolCallId" => "nested-1",
               "details" => details([assistant(timestamp: 300, cost: 0.3)]) }
    child = child_event([assistant, assistant(model: "gpt-6.1-terra", timestamp: 200, cost: 0.2), nested])
    echoed = { "type" => "message_end", "message" => { "role" => "toolResult", "toolName" => "subagent",
      "toolCallId" => "child-1", "details" => child.dig("result", "details") } }
    first, run, agent, entries = record("pi", [parent_event, child, child, echoed])
    native = first.fetch("native_subagents")
    close(native["estimated_cost_usd"], 0.6)
    close(first.dig("estimated_cost", "amount_usd"), 0.5)
    close(first.dig("cost_with_native_subagents", "amount_usd"), 1.1)
    check(native["model_attribution"].length == 3, "nested and echoed results must count once")
    check(native["model_attribution"].map { |r| r["observed_model"] }.uniq.sort ==
      %w[openai/gpt-6.1-terra openai/gpt-6.2-sol], "use actual child models")
    check(!first.to_json.include?("SENSITIVE") && !first.to_json.include?("WRONG AGGREGATE"), "safe telemetry boundary")
    provider = HQ::UsageMetrics::ProviderTelemetry.for("pi").usage_metadata(child)
    check(provider == entries.find { |e| e.metadata["event_type"] == "native_subagents" }.metadata.reject { |k, _| k == "_stream_sequence" },
          "live and backfill must use the same native telemetry")

    agent.define_singleton_method(:cost_snapshot) { nil }
    agent.define_singleton_method(:run_count) { runs.length }
    before = HQ::AgentCostSnapshot.advance(agent:, run:, usage_entries: entries)
    close(before["run_amount_usd"], 0.5)
    UsageMetricsTest.with_store do |store|
      store.upsert(first)
      resumed, = record("pi", [parent_event, child], id: "resumed", hour: 11, runs: [run, run])
      store.upsert(resumed)
      stored = store.runs.sort_by { |r| r["started_at"] }
      close(stored.last.dig("native_subagents", "estimated_cost_usd"), 0)
      close(store.sessions.first.dig("cost_with_native_subagents", "amount_usd"), 1.1)
      check(store.upsert(first) == :unchanged, "repeated ingestion is idempotent")
      # A Tycho-managed agent owns its own run. It is never attached to the
      # native tree, even when the synthetic native call IDs happen to match.
      managed, = record("pi", [parent_event, child], id: "managed-child", hour: 12, agent_key: "managed-child")
      store.upsert(managed)
      close(store.runs.find { |r| r["run_id"] == "managed-child" }.dig("native_subagents", "estimated_cost_usd"), 0.6)
      report = HQ::UsageMetrics.query({}, metrics_store: store)
      close(report.dig("summary", "known_cost_with_native_subagents_usd"), 2.2)
    end
    check(HQ::AgentCostSnapshot.advance(agent:, run:, usage_entries: entries) == before, "preserve snapshot semantics")
  end

  def nested_result(messages, call_id: "nested-1", **fields)
    { "role" => "toolResult", "toolName" => "subagent", "toolCallId" => call_id,
      "details" => details(messages) }.merge(fields.transform_keys(&:to_s))
  end

  def assert_pi_incomplete_nested_results_stay_partial
    invoking = assistant
    invoking["content"] << { "type" => "toolCall", "name" => "subagent", "id" => "nested-1",
                              "arguments" => { "task" => "SENSITIVE NESTED TASK" } }
    cases = {
      "missing" => [],
      "empty" => [nested_result([]).merge("details" => { "results" => [] })],
      "aborted" => [nested_result([assistant(timestamp: 300, cost: 0.2).merge("stopReason" => "aborted")])],
      "failed tool" => [nested_result([assistant(timestamp: 300, cost: 0.2)], isError: true)]
    }
    %w[pending running failed aborted].each do |status|
      nested = nested_result([assistant(timestamp: 300, cost: 0.2)])
      nested["details"]["results"][0]["status"] = status
      cases[status] = [nested]
    end
    failed_details = nested_result([assistant(timestamp: 300, cost: 0.2)])
    failed_details["details"]["isError"] = true
    cases["failed details"] = [failed_details]
    failed_exit = nested_result([assistant(timestamp: 300, cost: 0.2)])
    failed_exit["details"]["results"][0]["exitCode"] = 1
    cases["failed exit"] = [failed_exit]
    cases.each do |name, results|
      event = child_event([invoking, *results])
      row, run, = record("pi", [parent_event, event])
      check(row.dig("native_subagents", "coverage") == "partial", "#{name} nested usage must stay partial")
      check(row.dig("cost_with_native_subagents", "amount_usd").nil?, "#{name} nested cost is not a complete total")
      check(!row.dig("native_subagents", "unknown_reasons").empty?, "#{name} nested result needs an explicit reason")
      close(row.dig("native_subagents", "known_estimated_cost_usd"), results.empty? || name == "empty" ? 0.1 : 0.3)
      check(!row.to_json.include?("SENSITIVE"), "incomplete-call tracking must not retain tool arguments")
      UsageMetricsTest.with_store do |store|
        store.upsert(row)
        replay, = record("pi", [parent_event, event], id: "replayed", hour: 11, runs: [run, run])
        store.upsert(replay)
        check(store.sessions.first.dig("cost_with_native_subagents", "amount_usd").nil?,
              "#{name} replay must not turn incomplete work into a complete session")
      end
    end
    terminal = nested_result([assistant(timestamp: 300, cost: 0.2)])
    complete, = record("pi", [parent_event, child_event([invoking, terminal])])
    close(complete.dig("cost_with_native_subagents", "amount_usd"), 0.8)
  end

  def assert_pi_parallel_nested_identities_and_resume
    leaf = nested_result([assistant(timestamp: 300, cost: 0.3)])
    branch = details([assistant, leaf])["results"].first
    event = child_event([])
    event["result"]["details"] = { "mode" => "parallel", "results" => [branch, branch] }
    other = child_event([assistant, leaf], call_id: "other-root")
    echo = { "type" => "message_end", "message" => nested_result([], call_id: "child-1").merge(
      "details" => event.dig("result", "details")) }
    events = [parent_event, event, event, echo, other]
    row, run, = record("pi", events)
    close(row.dig("native_subagents", "estimated_cost_usd"), 1.2)
    check(row.dig("native_subagents", "model_attribution").length == 6,
          "equal nested IDs and timestamps in separate ancestor branches are distinct")
    UsageMetricsTest.with_store do |store|
      store.upsert(row)
      replay, = record("pi", events, id: "resumed", hour: 11, runs: [run, run])
      store.upsert(replay)
      close(store.sessions.first.dig("cost_with_native_subagents", "amount_usd"), 1.7)
      close(store.runs.find { |r| r["run_id"] == "resumed" }.dig("native_subagents", "estimated_cost_usd"), 0)
      check(store.upsert(row) == :unchanged, "ancestor identities must remain stable on re-ingestion")
    end
  end

  def assert_pi_token_estimates_use_child_model_and_tier
    child = child_event([assistant(cost: nil, tier: "priority")])
    row, = record("pi", [parent_event, child])
    attributed = row.dig("native_subagents", "model_attribution").first
    close(attributed["estimated_cost_usd"], 0.000654)
    check(attributed.dig("pricing", "model") == "gpt-6.2-sol", "never price at configured parent model")
    check(attributed.dig("pricing", "service_tier") == "priority", "use child pricing tier")
    check(attributed.dig("pricing", "cache_write_usd_per_million") == 5, "price cache writes separately")
    check(attributed["cost_source"] == "api_list_price_estimate", "reuse current pricing infrastructure")
    reported, = record("pi", [parent_event, child_event([assistant(cost: 0.9, tier: "unknown")])])
    close(reported.dig("native_subagents", "estimated_cost_usd"), 0.9)
    check(reported.dig("native_subagents", "model_attribution").first["cost_source"] == "pi_reported_message",
          "prefer reported cost over a list-price estimate")
    single, = record("pi", [parent_event, child_event([assistant, assistant(timestamp: 101)])])
    close(single.dig("native_subagents", "estimated_cost_usd"), 0.2)
    check(single.dig("native_subagents", "model_attribution").length == 2, "equal usage in distinct messages is not a duplicate")
  end

  def assert_parent_tiers_and_conflicting_duplicates
    event = parent_event
    event["message"]["service_tier"] = "priority"
    row, = record("pi", [event, child_event([assistant])])
    check(row["model_attribution"].first["service_tier"] == "priority", "retain reported parent tier")
    provider = HQ::UsageMetrics::ProviderTelemetry.for("pi").usage_metadata(event)
    check(provider["service_tier"] == "priority", "backfill retains reported parent tier")
    conflicting = parent_event
    conflicting["message"]["usage"]["cost"]["total"] = 0.7
    conflict, = record("pi", [parent_event, conflicting])
    check(conflict.dig("estimated_cost", "amount_usd").nil?, "conflicting parent costs are unknown, not zero")
    check(conflict.dig("cost_with_native_subagents", "known_amount_usd").nil?, "unknown parent costs stay unavailable")
  end

  def assert_partial_and_unavailable_usage
    unknown = assistant(model: "private-model", timestamp: 200, cost: nil)
    row, = record("pi", [parent_event, child_event([assistant, unknown])])
    check(row.dig("native_subagents", "coverage") == "partial", "missing child prices are partial")
    close(row.dig("cost_with_native_subagents", "known_amount_usd"), 0.6)
    check(row.dig("cost_with_native_subagents", "amount_usd").nil?, "unknown child cost is not zero")
    no_identity = assistant.reject { |key, _| key == "timestamp" }
    missing, = record("pi", [parent_event, child_event([no_identity])])
    check(missing.dig("native_subagents", "estimated_cost_usd").nil?, "missing identity cannot be counted safely")
    close(missing.dig("cost_with_native_subagents", "known_amount_usd"), 0.5)
    conflict, = record("pi", [parent_event, child_event([assistant, assistant(cost: 0.2)])])
    check(conflict.dig("native_subagents", "known_estimated_cost_usd").nil?, "conflicting duplicates cannot be priced")
    no_model, = record("pi", [parent_event, child_event([assistant.reject { |key, _| key == "model" }])])
    close(no_model.dig("native_subagents", "known_estimated_cost_usd"), 0.1)
    check(no_model.dig("native_subagents", "coverage") == "partial", "reported cost can be known without model attribution")
    aggregate = child_event([])
    aggregate["result"]["details"]["results"][0].delete("messages")
    partial, = record("pi", [parent_event, aggregate])
    close(partial.dig("native_subagents", "known_estimated_cost_usd"), 999)
    check(partial.dig("native_subagents", "model_attribution").first["observed_model"].nil?, "aggregate model is not reliable")
    bad = child_event([assistant.merge("usage" => { "cost" => "invalid" })])
    invalid, = record("pi", [parent_event, bad])
    check(invalid.dig("native_subagents", "estimated_cost_usd").nil?, "invalid telemetry remains unavailable")
  end

  def assert_claude_inclusive_total_is_not_added_twice
    events = UsageMetricsTest.fixture("claude_model_usage.jsonl").map { |line| JSON.parse(line) }
    row, = record("claude", events + events)
    close(row.dig("estimated_cost", "amount_usd"), 1.5)
    close(row.dig("cost_with_native_subagents", "amount_usd"), 1.5)
    check(row.dig("native_subagents", "parent_total_scope") == "inclusive", "Claude costs include native children")
    check(row.dig("native_subagents", "estimated_cost_usd").nil?, "do not invent a child-only share")
    check(row["model_attribution"].all? { |item| item["tier_attribution"] == "unavailable" }, "unknown tier must be explicit")
    check(row["model_attribution"].all? { |item| item["scope"] == "parent_and_native_subagents" }, "model buckets include children")
  end

  def assert_codex_observed_model_and_unsupported_children
    event = { "type" => "turn.completed", "model" => "gpt-6.1-terra", "service_tier" => "priority",
              "usage" => { "input_tokens" => 100, "cached_input_tokens" => 20, "output_tokens" => 10 } }
    row, = record("codex", [event])
    UsageMetricsTest.with_store do |store|
      store.upsert(row)
      stored = store.runs.first
      close(stored.dig("estimated_cost", "amount_usd"), 0.000262)
      check(stored.dig("estimated_cost", "pricing", "model") == "gpt-6.1-terra", "price observed parent model")
      check(stored.dig("cost_with_native_subagents", "amount_usd").nil?, "unknown child scope cannot be a complete total")
      mixed, = record("codex", [event, event.merge("model" => "gpt-6.2-sol")])
      store.upsert(mixed)
      check(store.runs.first.dig("estimated_cost", "amount_usd").nil?, "mixed parent counters cannot use final model rate")
    end
  end

  def assert_opencode_duplicate_steps_and_resume
    event = { "type" => "step_finish", "sessionID" => "session-1", "part" => {
      "id" => "step-1", "messageID" => "message-1", "cost" => 0.3,
      "tokens" => { "input" => 100, "output" => 10, "cache" => { "read" => 20, "write" => 5 } } } }
    first, run, = record("opencode", [event, event])
    close(first.dig("estimated_cost", "amount_usd"), 0.3)
    check(first.dig("tokens", "input_tokens") == 100, "deduplicate OpenCode token records")
    UsageMetricsTest.with_store do |store|
      store.upsert(first)
      second, = record("opencode", [event], id: "second", hour: 11, runs: [run, run])
      store.upsert(second)
      close(store.runs.sum { |r| r.dig("estimated_cost", "amount_usd") }, 0.3)
      check(store.runs.all? { |r| r.dig("cost_with_native_subagents", "amount_usd").nil? },
            "replayed parent steps cannot prove child completeness")
    end
  end

  def assert_claude_resume_preserves_inclusive_deltas
    require_relative "browser/claude_cost_fixture"
    Dir.mktmpdir("native-claude-resume") do |root|
      agent = ClaudeCostFixture.build(root, root)
      rows = HQ::UsageMetrics::Store.new(path: File.join(root, "cost-metrics.json")).runs
      close(rows.sum { |r| r.dig("cost_with_native_subagents", "amount_usd") }, 2.5)
      check(rows.map { |r| r.dig("estimated_cost", "amount_usd") }.sort == [0.5, 0.75, 1.25],
            "inclusive Claude totals use only consecutive run deltas")
      check(agent.cost_snapshot["amount_usd"] == 2.5, "native accounting does not change saved Claude totals")
    end
  end

  def assert_all_harnesses_and_custom_profiles
    HQ::BUILTIN_HARNESSES.each do |harness|
      row, = record(harness, [])
      check(row.dig("native_subagents", "coverage") == "unavailable", "#{harness} missing native telemetry")
      check(!row.dig("native_subagents", "unknown_reasons").empty?, "#{harness} needs an explicit limitation")
      check(row.dig("cost_with_native_subagents", "amount_usd").nil?, "#{harness} unavailable cost is not zero")
    end
    steps = [0.1, 0.2].map { |cost| { "type" => "step_finish", "part" => { "cost" => cost,
      "tokens" => { "input" => 10, "output" => 2 } } } }
    row, = record("opencode", steps)
    close(row.dig("cost_with_native_subagents", "known_amount_usd"), 0.3)
    check(row.dig("cost_with_native_subagents", "coverage") == "partial", "OpenCode child sessions are not emitted")
    previous = HQ.custom_harnesses
    HQ.custom_harnesses = [HQ::HarnessConfig.new(key: "custom-pi", adapter: "pi")]
    custom, = record("custom-pi", [parent_event, child_event([assistant])])
    close(custom.dig("native_subagents", "estimated_cost_usd"), 0.1)
  ensure
    HQ.custom_harnesses = previous if previous
  end

  def close(actual, expected)
    UsageMetricsTest.assert_close(actual, expected)
  end

  def check(condition, message)
    raise message unless condition
  end
end

NativeSubagentUsageTest.run! if $PROGRAM_NAME == __FILE__
