# frozen_string_literal: true

require "time"

require_relative "../lib/hq/domain/agent_cost_snapshot"
require_relative "../lib/hq/parser"

module AgentCostSnapshotTest
  module_function

  FakeAgent = Struct.new(:agent, :model, :cost_snapshot, :runs, :finished_at, keyword_init: true) do
    def run_count
      runs.length
    end
  end
  FakeRun = Struct.new(:session_id, :finished_at, :agent, :model, keyword_init: true)

  def run!
    assert_card_926_tier_and_historical_snapshot
    assert_resume_keeps_estimate_saved_at_an_older_price
    assert_claude_cost_accumulates_per_session
    assert_session_change_resets_cost
    assert_opencode_sums_step_costs
    assert_missing_history_is_marked_partial
    assert_codex_estimates_cost_from_cumulative_token_deltas
    assert_custom_codex_prices_openai_qualified_models
    assert_codex_prices_gpt_6_astra_cache_writes
    assert_unknown_codex_model_stays_unpriced
    assert_unknown_custom_codex_model_stays_unpriced
    assert_missing_cost_is_not_treated_as_zero
    puts "agent_cost_snapshot_test: ok"
  end

  def assert_card_926_tier_and_historical_snapshot
    first_run = run("current-session", 1)
    current = agent("codex", [first_run], nil, model: "gpt-6.2-sol")
    event = { "type" => "turn.completed", "service_tier" => "priority",
              "usage" => { "input_tokens" => 1_000, "cached_input_tokens" => 100, "output_tokens" => 100 } }
    _conversation, parsed = HQ::Parser.parse_stream([event.to_json], agent_type: "codex")
    entries = parsed.select { |entry| entry.type == :usage }
    first = advance(current, first_run, entries)
    assert((first["amount_usd"] - 0.00562).abs < 1e-12, "expected parsed priority tier to reach snapshot")
    saved = Marshal.load(Marshal.dump(first))
    second_run = run("current-session", 2)
    current.cost_snapshot = first
    current.runs << second_run
    event["service_tier"] = "default"
    event["usage"] = { "input_tokens" => 2_000, "cached_input_tokens" => 200, "output_tokens" => 200 }
    _conversation, parsed = HQ::Parser.parse_stream([event.to_json], agent_type: "codex")
    second = advance(current, second_run, parsed.select { |entry| entry.type == :usage })
    assert((second["run_amount_usd"] - 0.00281).abs < 1e-12, "expected resumed delta at current tier")
    assert((second["amount_usd"] - 0.00843).abs < 1e-12, "expected saved amount plus new delta")
    assert(first == saved, "expected prior amount, rates, assumptions and date to stay unchanged")
  end

  def assert_resume_keeps_estimate_saved_at_an_older_price
    # Saved by v0.17.0, when Luna was recorded at $1.00 input and $6.00 output.
    saved = {
      "currency" => "USD", "amount_usd" => 7.0, "run_amount_usd" => 7.0, "run_cost_scope" => "run",
      "basis" => "api_list_price_estimate", "coverage" => "complete", "source" => "codex_token_estimate",
      "session_id" => "luna-session", "through_run_count" => 1, "tracked_run_count" => 1, "missing_run_count" => 0,
      "model" => "gpt-5.6-luna",
      "pricing" => { "model" => "gpt-5.6-luna", "input_usd_per_million" => 1.0,
                     "cached_input_usd_per_million" => 0.1, "output_usd_per_million" => 6.0, "as_of" => "2026-07-22" },
      "token_snapshot" => { "input_tokens" => 1_000_000, "cached_input_tokens" => 0, "output_tokens" => 1_000_000 }
    }
    before = Marshal.load(Marshal.dump(saved))
    second_run = run("luna-session", 2)
    current = agent("codex", [run("luna-session", 1), second_run], saved, model: "gpt-5.6-luna")
    resumed = advance(current, second_run, [usage("turn.completed", "usage" => {
      "input_tokens" => 2_000_000, "cached_input_tokens" => 0, "output_tokens" => 2_000_000
    })])

    assert((resumed["run_amount_usd"] - 1.4).abs < 0.000_000_001, "expected the resumed delta at the current price")
    assert((resumed["amount_usd"] - 8.4).abs < 0.000_000_001, "expected the saved amount plus the new delta")
    assert(saved == before, "expected the saved estimate to stay unchanged")
  end

  def assert_codex_prices_gpt_6_astra_cache_writes
    current_run = run("astra-session", 1)
    agent = agent("codex", [current_run], nil, model: "gpt-6-astra")
    snapshot = advance(agent, current_run, [usage("turn.completed", "usage" => {
      "input_tokens" => 1_000,
      "cached_input_tokens" => 100,
      "cache_creation_input_tokens" => 200,
      "output_tokens" => 100
    })])

    assert((snapshot["run_amount_usd"] - 0.0146).abs < 0.000_000_001,
           "expected Astra cache writes to use the published rate")
    assert(snapshot.dig("pricing", "cache_write_usd_per_million") == 12.5,
           "expected the applied Astra cache-write rate to persist")
    assert(snapshot.dig("token_snapshot", "cache_creation_input_tokens") == 200,
           "expected cache-write counters to persist in Codex snapshots")
    assert(snapshot.dig("run_tokens", "cache_creation_input_tokens") == 200,
           "expected cache-write counters to reach the estimator")
  end

  def assert_claude_cost_accumulates_per_session
    first_run = run("session-1", 1)
    agent = agent("claude", [first_run])
    first = advance(agent, first_run, [usage("result", "total_cost_usd" => 1.25)])

    second_run = run("session-1", 2)
    agent.cost_snapshot = first
    agent.runs << second_run
    second = advance(agent, second_run, [usage("result", "total_cost_usd" => 0.75)])

    assert(second["amount_usd"] == 2.0, "expected Claude session cost to accumulate")
    assert(second["run_amount_usd"] == 0.75, "expected the latest Claude run cost")
    assert(second["coverage"] == "complete", "expected complete tracking from the first run")
    assert(second["basis"] == "harness_estimate", "expected Claude costs to remain estimates")
  end

  def assert_session_change_resets_cost
    old = {
      "amount_usd" => 4.0,
      "basis" => "harness_estimate",
      "coverage" => "complete",
      "session_id" => "session-1",
      "tracked_run_count" => 3,
      "missing_run_count" => 0
    }
    new_run = run("session-2", 4)
    agent = agent("claude", [run("session-1", 1), run("session-1", 2), run("session-1", 3), new_run], old)
    snapshot = advance(agent, new_run, [usage("result", "total_cost_usd" => 0.5)])

    assert(snapshot["amount_usd"] == 0.5, "expected a new native session to reset the total")
    assert(snapshot["coverage"] == "complete", "expected a newly observed session to have complete coverage")
  end

  def assert_opencode_sums_step_costs
    current_run = run("open-session", 1)
    agent = agent("opencode", [current_run])
    entries = [
      usage("step_finish", "total_cost_usd" => 0.1),
      usage("step_finish", "total_cost_usd" => 0.25),
      usage("message", "total_cost_usd" => 99)
    ]
    snapshot = advance(agent, current_run, entries)

    assert((snapshot["run_amount_usd"] - 0.35).abs < 0.000_001,
           "expected only OpenCode step costs to be summed")
    assert(snapshot["source"] == "opencode_step_finish", "expected the OpenCode source label")
  end

  def assert_missing_history_is_marked_partial
    old_run = run("session-1", 1)
    current_run = run("session-1", 2)
    agent = agent("claude", [old_run, current_run])
    snapshot = advance(agent, current_run, [usage("result", "total_cost_usd" => 0.5)])

    assert(snapshot["amount_usd"] == 0.5, "expected tracking to begin with the completed run")
    assert(snapshot["coverage"] == "partial", "expected older untracked runs to keep coverage partial")
  end

  def assert_codex_estimates_cost_from_cumulative_token_deltas
    first_run = run("codex-session", 1)
    agent = agent("codex", [first_run])
    first = advance(agent, first_run, [usage("turn.completed", "usage" => {
      "input_tokens" => 100,
      "cached_input_tokens" => 40,
      "output_tokens" => 20,
      "reasoning_output_tokens" => 5
    })])

    second_run = run("codex-session", 2)
    agent.cost_snapshot = first
    agent.runs << second_run
    second = advance(agent, second_run, [usage("turn.completed", "usage" => {
      "input_tokens" => 175,
      "cached_input_tokens" => 90,
      "output_tokens" => 32,
      "reasoning_output_tokens" => 8
    })])

    assert((first["run_amount_usd"] - 0.00092).abs < 0.000_000_001,
           "expected the first Codex run to use its cumulative token snapshot")
    assert((second["run_amount_usd"] - 0.00051).abs < 0.000_000_001,
           "expected the resumed Codex run to price only its token delta")
    assert((second["amount_usd"] - 0.00143).abs < 0.000_000_001,
           "expected Codex session cost to accumulate")
    assert(second["token_snapshot"]["input_tokens"] == 175, "expected cumulative Codex tokens")
    assert(second["run_tokens"]["input_tokens"] == 75, "expected Codex run deltas")
    assert(second["run_tokens"]["cached_input_tokens"] == 50, "expected cached-token deltas")
    assert(second["basis"] == "api_list_price_estimate", "expected API list-price basis")
    assert(second["model"] == "gpt-5.5", "expected the priced model to persist")
    assert(second.dig("pricing", "output_usd_per_million") == 30.0,
           "expected the applied output price to persist")
  end

  def assert_custom_codex_prices_openai_qualified_models
    previous = HQ.custom_harnesses
    HQ.custom_harnesses = [
      HQ::HarnessConfig.new(key: "company-codex", adapter: "codex", execution_command: "company-codex")
    ]
    current_run = run("custom-codex-session", 1, agent: "company-codex", model: "openai.gpt-5.6-sol")
    agent = agent("company-codex", [current_run], nil, model: "openai.gpt-5.6-sol")
    snapshot = advance(agent, current_run, [usage("turn.completed", "usage" => {
      "input_tokens" => 100,
      "cached_input_tokens" => 40,
      "output_tokens" => 20
    })])

    assert((snapshot["run_amount_usd"] - 0.00092).abs < 0.000_000_001,
           "expected a custom Codex profile to use the shared OpenAI list price")
    assert(snapshot["model"] == "openai.gpt-5.6-sol",
           "expected cost attribution to retain the configured qualified model")
    assert(snapshot.dig("pricing", "model") == "gpt-5.6-sol",
           "expected pricing attribution to record the canonical OpenAI model")
    assert(snapshot.dig("pricing", "source") == HQ::OpenAIModelPricing::SOURCE_URL,
           "expected custom Codex pricing to retain the authoritative source")
  ensure
    HQ.custom_harnesses = previous if defined?(previous)
  end

  def assert_unknown_codex_model_stays_unpriced
    current_run = run("codex-session", 1)
    agent = agent("codex", [current_run], nil, model: "codex-auto-review")
    snapshot = advance(agent, current_run, [usage("turn.completed", "usage" => {
      "input_tokens" => 100,
      "cached_input_tokens" => 40,
      "output_tokens" => 20
    })])

    assert(snapshot["amount_usd"].nil?, "expected unknown Codex models to stay unpriced")
    assert(snapshot["reason_unavailable"].include?("No OpenAI list price"),
           "expected an explicit missing-price reason")
    assert(snapshot["token_snapshot"]["input_tokens"] == 100,
           "expected token telemetry to survive missing pricing")
  end

  def assert_unknown_custom_codex_model_stays_unpriced
    previous = HQ.custom_harnesses
    HQ.custom_harnesses = [
      HQ::HarnessConfig.new(key: "company-codex", adapter: "codex", execution_command: "company-codex")
    ]
    current_run = run("custom-codex-session", 1, agent: "company-codex", model: "openai.private-model")
    agent = agent("company-codex", [current_run], nil, model: "openai.private-model")
    snapshot = advance(agent, current_run, [usage("turn.completed", "usage" => {
      "input_tokens" => 100,
      "cached_input_tokens" => 40,
      "output_tokens" => 20
    })])

    assert(snapshot["amount_usd"].nil?, "expected unknown qualified OpenAI models to stay unpriced")
    assert(snapshot["reason_unavailable"].include?("openai.private-model"),
           "expected the unavailable reason to identify the configured model")
    assert(snapshot["token_snapshot"]["input_tokens"] == 100,
           "expected custom Codex token telemetry to survive missing pricing")
  ensure
    HQ.custom_harnesses = previous if defined?(previous)
  end

  def assert_missing_cost_is_not_treated_as_zero
    current_run = run("session-1", 1)
    agent = agent("claude", [current_run])
    snapshot = advance(agent, current_run, [usage("result", {})])

    assert(snapshot["amount_usd"].nil?, "expected a missing cost to stay unavailable")
    assert(snapshot["coverage"] == "unavailable", "expected unavailable coverage")
    assert(snapshot["missing_run_count"] == 1, "expected the unpriced run to be counted")
  end

  def agent(harness, runs, cost_snapshot = nil, model: nil)
    model ||= "gpt-5.5" if harness == "codex"
    FakeAgent.new(
      agent: harness,
      model: model,
      runs: runs,
      cost_snapshot: cost_snapshot,
      finished_at: runs.last&.finished_at
    )
  end

  def run(session_id, index, agent: nil, model: nil)
    time = Time.utc(2026, 7, 22, 10, index, 0)
    FakeRun.new(session_id: session_id, finished_at: time, agent: agent, model: model)
  end

  def usage(event_type, values)
    HQ::Parser::SystemEntry.new(
      type: :usage,
      content: "usage",
      timestamp: Time.now,
      tool_name: nil,
      metadata: { "event_type" => event_type }.merge(values)
    )
  end

  def advance(agent, current_run, entries)
    HQ::AgentCostSnapshot.advance(agent: agent, run: current_run, usage_entries: entries)
  end

  def assert(condition, message)
    raise message unless condition
  end
end

AgentCostSnapshotTest.run! if $PROGRAM_NAME == __FILE__
