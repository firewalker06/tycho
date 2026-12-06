# frozen_string_literal: true

require "json"
require "tmpdir"
require "time"

require_relative "../lib/hq/domain/managed_agent"

module ContextPressureTest
  module_function

  def run!
    assert_string_error_preserves_measurement
    assert_codex_rollout_measurement
    assert_codex_measured_warning_and_acknowledgement
    assert_dismissal_is_permanent_for_one_agent
    assert_later_low_measurement_clears_warning
    assert_stale_measurement_does_not_warn
    assert_claude_compaction_is_reported_without_invented_limit
    assert_pi_compaction_is_reported
    assert_unsupported_harness_is_unknown
    puts "context_pressure_test: ok"
  end

  def assert_string_error_preserves_measurement
    with_agent("codex") do |agent, log|
      append(log, "type" => "token_count", "context_tokens" => 90_000, "context_window" => 100_000)
      append(log, "type" => "error", "message" => "Reconnecting... 2/5 (Selected model is at capacity)")
      append(log, "type" => "event_msg", "payload" => [])
      append(log, "type" => "token_count", "info" => { "last_token_usage" => "unexpected" })
      append(log, "type" => "error", "error" => ["unexpected"])
      assert(agent.context_pressure["warning"], "unexpected event shapes must preserve valid context evidence")
    end
  end

  def assert_codex_rollout_measurement
    session_id = "01934567-1234-7890-abcd-1234567890ab"
    with_agent("codex") do |agent, log|
      agent = HQ::ManagedAgent.from_hash(agent.to_hash.merge("session_id" => session_id))
      append(log, "type" => "thread.started", "thread_id" => session_id)
      append(log, "type" => "turn.completed", "usage" => { "input_tokens" => 999_999 })
      sessions = File.join(File.dirname(log), "sessions", "2026", "10", "03")
      FileUtils.mkdir_p(sessions)
      previous_codex_home = ENV["CODEX_HOME"]
      begin
        ENV["CODEX_HOME"] = File.dirname(log)
        rollout = File.join(sessions, "rollout-2026-10-03T04-00-00-#{session_id}.jsonl")
        other = File.join(sessions, "rollout-2026-10-03T04-00-01-01934567-1234-7890-abcd-1234567890ac.jsonl")
        append(other, rollout_count(99_000, "2026-10-03 05:00:02"))
        assert(agent.context_pressure["state"] == "unknown",
               "cumulative usage and another session must leave pressure unknown")
        append(rollout, rollout_count(90_000, "2026-10-03 04:00:02"))
        append(rollout, "type" => "event_msg", "payload" => { "type" => "token_count", "info" => nil })
        pressure = agent.context_pressure
        assert(pressure["warning"] && pressure["used_tokens"] == 90_000 && pressure["limit_tokens"] == 100_000,
               "expected the active token count from the matching rollout")
        File.open(log, "a") { |file| file.puts("=== [2026-10-03 05:00:00] start ===") }
        stale = agent.context_pressure
        assert(stale["state"] == "stale" && stale["stale"] && !stale["warning"],
               "a resumed session must make the previous rollout sample stale as soon as the new run starts")
        append(log, "type" => "thread.started", "thread_id" => session_id)
        append(log, "type" => "turn.completed", "usage" => { "input_tokens" => 999_999 })
        append(rollout, rollout_count(98_000, "2026-10-03 05:00:00"))
        append(rollout, rollout_count(98_000, "2026-10-03 05:00:03").merge("timestamp" => "invalid"))
        assert(agent.context_pressure["state"] == "stale",
               "a sample from the same second as an imprecise start, or with an invalid timestamp, cannot clear staleness")
        append(rollout, rollout_count(10_000, "2026-10-03 05:00:02"))
        assert(agent.context_pressure["state"] == "normal",
               "new rollout telemetry must update pressure even when the raw log has not changed")
        File.open(log, "a") { |file| file.puts("=== [2026-10-03 06:00:00] start ===") }
        start = Time.strptime("2026-10-03 06:00:00", "%Y-%m-%d %H:%M:%S")
        run = HQ::ManagedAgent::AgentRun.new(started_at: start + 0.5, log_path: log)
        reloaded = HQ::ManagedAgent.from_hash(agent.to_hash.merge("runs" => [run.to_hash]))
        append(rollout, rollout_count(10_000, "2026-10-03 06:00:00").merge("timestamp" => (start + 0.25).utc.iso8601(3)))
        assert(reloaded.context_pressure["state"] == "stale", "a sample before the precise start must stay stale")
        append(rollout, rollout_count(95_000, "2026-10-03 06:00:00").merge("timestamp" => (start + 0.75).utc.iso8601(3)))
        assert(reloaded.context_pressure["state"] == "critical", "a current sample within the start second must be usable")
      ensure
        ENV["CODEX_HOME"] = previous_codex_home
      end
    end
  end

  def rollout_count(active_tokens, local_time)
    {
      "type" => "event_msg",
      "timestamp" => Time.strptime(local_time, "%Y-%m-%d %H:%M:%S").utc.iso8601,
      "payload" => {
        "type" => "token_count",
        "info" => {
          "last_token_usage" => { "total_tokens" => active_tokens },
          "total_token_usage" => { "total_tokens" => 999_999 },
          "model_context_window" => 100_000
        }
      }
    }
  end

  def assert_later_low_measurement_clears_warning
    with_agent("codex") do |agent, log|
      append(log, "type" => "event_msg", "payload" => {
        "type" => "token_count", "info" => {
          "last_token_usage" => { "total_tokens" => 90_000 }, "model_context_window" => 100_000
        }
      })
      append(log, "type" => "event_msg", "payload" => {
        "type" => "token_count", "info" => {
          "last_token_usage" => { "total_tokens" => 10_000 }, "model_context_window" => 100_000
        }
      })

      pressure = agent.context_pressure
      assert(pressure["state"] == "normal" && !pressure["warning"],
             "expected the latest valid low measurement to clear the earlier warning")
      assert(pressure["used_tokens"] == 10_000 && pressure["utilization"] == 0.1,
             "expected the latest measurement to define the current context state")
      assert(pressure["detail"] == "The harness reported 10% active-context usage.",
             "expected the normal measured report to use a percentage")
    end
  end

  def assert_codex_measured_warning_and_acknowledgement
    with_agent("codex") do |agent, log|
      append(log, "type" => "event_msg", "payload" => {
        "type" => "token_count", "info" => {
          "last_token_usage" => { "total_tokens" => 90_000 }, "model_context_window" => 100_000
        }
      })
      pressure = agent.context_pressure
      assert(pressure["warning"] && pressure["basis"] == "measured", "expected measured Codex warning")
      assert(pressure["used_tokens"] == 90_000 && pressure["limit_tokens"] == 100_000,
             "expected exact harness values")
      assert(pressure["detail"] == "The harness reported 90% active-context usage." &&
             !pressure["detail"].include?("90000"),
             "expected the measured report to show a percentage instead of an x-of-y count")
      agent.acknowledge_context_pressure!(pressure.fetch("signal_id"))
      assert(!agent.context_pressure["warning"] && agent.to_hash["context_pressure_acknowledged_signal"],
             "expected keep-going acknowledgement to persist")
      reloaded = HQ::ManagedAgent.from_hash(agent.to_hash)
      assert(reloaded.context_pressure["acknowledged"] && !reloaded.context_pressure["warning"],
             "expected the persisted acknowledgement to survive agent reload")
    end
  end

  def assert_dismissal_is_permanent_for_one_agent
    with_agent("claude") do |agent, log|
      append(log, "type" => "system", "subtype" => "compact_boundary", "compact_metadata" => { "trigger" => "auto" })
      agent.dismiss_context_pressure!
      assert(agent.context_pressure["dismissed"] && !agent.context_pressure["warning"], "expected dismissal to hide this agent warning")
      append(log, "type" => "compaction_end", "reason" => "threshold")
      assert(!agent.context_pressure["warning"], "expected later compaction to stay dismissed for this agent")
      reloaded = HQ::ManagedAgent.from_hash(agent.to_hash)
      assert(reloaded.context_pressure["dismissed"] && !reloaded.context_pressure["warning"], "expected dismissal to persist")
      other = HQ::ManagedAgent.new(key: "other", name: "Other", project_key: "demo", template_key: "custom", workspace: File.dirname(log), prompt: "Prompt", agent: "claude", log_path: log)
      assert(other.context_pressure["warning"], "expected a separate agent to retain its own warning")
    end
  end

  def assert_stale_measurement_does_not_warn
    with_agent("codex") do |agent, log|
      append(log, "type" => "event_msg", "payload" => {
        "type" => "token_count", "info" => {
          "last_token_usage" => { "total_tokens" => 90_000 }, "model_context_window" => 100_000
        }
      })
      File.open(log, "a") { |file| file.puts("=== [2026-10-03 05:00:00] start ===") }
      append(log, "type" => "turn.completed", "usage" => { "input_tokens" => 999_999 })
      pressure = agent.context_pressure
      assert(pressure["state"] == "stale" && !pressure["warning"],
             "expected a later run without context telemetry to make the old percentage stale")
      assert(!pressure["detail"].match?(/\d+(?:\.\d+)?%/),
             "expected stale telemetry not to reuse a measured percentage")
    end
  end

  def assert_claude_compaction_is_reported_without_invented_limit
    with_agent("claude") do |agent, log|
      append(log, "type" => "system", "subtype" => "compact_boundary", "compact_metadata" => {
        "trigger" => "auto", "pre_tokens" => 167_000, "post_tokens" => 12_000
      })
      pressure = agent.context_pressure
      assert(pressure["warning"] && pressure["source"] == "harness_compaction", "expected Claude compaction warning")
      assert(pressure["basis"] == "measured" && pressure["limit_tokens"].nil?,
             "expected measured before/after values without an invented limit")
      assert(!pressure["detail"].include?("%"),
             "expected compaction-only evidence without a limit not to invent a percentage")
    end
  end

  def assert_pi_compaction_is_reported
    with_agent("pi") do |agent, log|
      append(log, "type" => "compaction_end", "reason" => "threshold")
      pressure = agent.context_pressure
      assert(pressure["warning"] && pressure["basis"] == "reported", "expected Pi compaction warning")
      assert(!pressure["detail"].include?("%"), "expected reported compaction not to invent a percentage")
    end
  end

  def assert_unsupported_harness_is_unknown
    with_agent("custom") do |agent, log|
      append(log, "type" => "result", "usage" => { "input_tokens" => 500_000, "output_tokens" => 10 })
      pressure = agent.context_pressure
      assert(pressure["state"] == "unknown" && !pressure["warning"],
             "expected token totals without a context limit to stay unknown")
      assert(!pressure["detail"].include?("%"), "expected unsupported harness state not to invent a percentage")
    end
  end

  def with_agent(harness)
    Dir.mktmpdir("tycho-context-pressure") do |dir|
      log = File.join(dir, "agent.raw.log")
      File.write(log, "=== [2026-10-03 04:00:00] start ===\n")
      agent = HQ::ManagedAgent.new(
        key: "context-agent", name: "Context agent", project_key: "demo", template_key: "custom",
        workspace: dir, prompt: "Prompt", agent: harness, log_path: log
      )
      yield agent, log
    end
  end

  def append(path, payload)
    File.open(path, "a") { |file| file.puts(JSON.generate(payload)) }
  end

  def assert(condition, message)
    raise message unless condition
  end
end

ContextPressureTest.run!
