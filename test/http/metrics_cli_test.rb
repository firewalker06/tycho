# frozen_string_literal: true

require "pathname"
require "uri"
require_relative "../support/assertions"
require_relative "../support/local_state"
require_relative "../support/provider_host"

include Assertions

ROOT = File.expand_path("../..", __dir__)

def invoke(command, env, *args, status: 0)
  out, err, process = Open3.capture3(env, *command, *args, unsetenv_others: true)
  assert(status == process.exitstatus, "#{args.inspect} exited #{process.exitstatus}, expected #{status}: #{out}#{err}")
  [out, err]
end

def metrics_json(command, env, *args, status: 0)
  out, err = invoke(command, env, "metrics", *args, "--json", status: status)
  equal("", err)
  result = JSON.parse(out)
  equal(false, result.fetch("ok")) unless status.zero?
  result
end

def check_arguments(command)
  env = ENV.slice("PATH", "SystemRoot", "WINDIR")
  assert(invoke(command, env, "metrics", "--help").first.include?("metrics backfill is retired"))
  assert(invoke(command, env, "metrics", "query", "--help").first.start_with?("Usage: tycho metrics query"))
  invalid = [["query", "--project", "bad-\xff".b]] unless Gem.win_platform?
  # Windows Ruby decodes argv bytes lossily to U+FFFD before Ruby sees them,
  # so an invalid UTF-8 value cannot be represented there. POSIX keeps it.
  [
    %w[unknown-command], %w[query --bogus-flag x], %w[query --from], %w[query --group],
    %w[query --group --status success], *Array(invalid)
  ].each { |args| metrics_json(command, env, *args, status: 64) }
  out, err = invoke(command, env, "metrics", "backfill", status: 64)
  equal("", out)
  assert(err.include?("retired") && err.include?("metrics query"))
  backfill_json = metrics_json(command, env, "backfill", status: 64)
  assert(backfill_json.fetch("error").include?("retired"))
end

def with_host(command, &block)
  Dir.mktmpdir("tnext-metrics-cli-") { |root| ProviderHost.open(root, command, &block) }
end

# Edits a finished run's timestamps directly in saved state. The host must be
# stopped first; this mirrors the recovery fixture in agent_runs_http_test.rb.
def set_run_timestamps(host, agent_key, started_at, finished_at)
  state = TnextStateFixture.open(host.state)
  record = state.read("agent", agent_key)
  record["started_at"] = started_at
  record["finished_at"] = finished_at
  state.save_agent(record)
end

def check_resumed_estimates(command)
  with_host(command) do |host|
    host.start
    rates = { "gpt-5.6-luna" => [0.000184, 0.0000368], "gpt-5.6-terra" => [0.00046, 0.000368] }
    rates.each do |model, (previous_cost, current_cost)|
      agent = host.terminal(host.create(model: model))
      close_amount(agent.fetch("cost_snapshot").fetch("run_amount_usd"), current_cost)
      # Simulate a completed run saved at the prices used by Next 17d4b7c.
      host.stop
      state = TnextStateFixture.open(host.state)
      record = state.read("agent", agent["key"])
      record.fetch("cost_snapshot").merge!("amount_usd" => previous_cost, "run_amount_usd" => previous_cost)
      record.fetch("run_usage")["cost_usd"] = previous_cost
      state.save_agent(record)
      host.start
      host.send_prompt(agent, "Resume")
      resumed = host.terminal(agent, 2)
      equal(agent["session_id"], resumed["session_id"])
      first, second = host.history(agent, "run_summary").map { |block| block.dig("metadata", "cost_snapshot") }
      close_amount(first.fetch("run_amount_usd"), previous_cost)
      close_amount(second.fetch("run_amount_usd"), current_cost)
      env = host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s)
      summary = metrics_json(command, env, "query", "--agent", agent["key"]).fetch("summary")
      close_amount(summary.fetch("known_estimated_cost_usd"), previous_cost + current_cost)
    end
  end
end

def check_metrics(command)
  with_host(command) do |host|
    host.start
    env = host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s)

    state = TnextStateFixture.open(host.state)
    state.write("settings", "display_time_zone", "America/New_York")
    boundaries = ["--from", "2026-01-01T18:30:00Z", "--to", "2026-07-01T18:30:00Z"]
    report, = invoke(command, env, "metrics", "query", *boundaries)
    assert(report.include?("2026-01-01T13:30:00-05:00 <= start < 2026-07-01T14:30:00-04:00"), report)
    equal(Time.utc(2026, 1, 1, 18, 30), Time.iso8601(metrics_json(command, env, "query", *boundaries).dig("query", "from")))
    state.delete("settings", "display_time_zone")

    team_b = Pathname(host.env.fetch("HOME")) / "team-b"
    team_b.mkdir(0o700)
    invoke(command, env, "project", "create", "team-b", "--path", team_b.to_s, "--group=Team B")

    codex_agent = host.create("codex", prompt: "codex run", model: "fixture-model")
    host.terminal(codex_agent)
    host.send_prompt(codex_agent, "codex run again")
    host.terminal(codex_agent, 2)

    claude_agent = host.create("claude", prompt: "claude run", model: "claude-model-b")
    host.terminal(claude_agent)

    code, created = host.response("/agents", { "project_key" => "team-b", "agent" => "claude", "name" => "team b run",
                                                 "prompt" => "team b run", "model" => "claude-model-b", "start" => true,
                                                 "sandbox_mode" => "read-only" })
    assert(code == 201, created.inspect)
    team_b_agent = created.fetch("agent")
    host.terminal(team_b_agent)

    # An unfiltered query sees every run. A codex run is unpriced (no reported
    # cost); a claude run is priced. Two codex runs share one native session.
    all_runs = metrics_json(command, env, "query")
    summary = all_runs.fetch("summary")
    equal(4, summary.fetch("run_starts"))
    equal(3, summary.fetch("managed_agents"))
    equal(3, summary.fetch("distinct_native_sessions"))
    equal(2, summary.fetch("priced_run_count"))
    equal(2, summary.fetch("unpriced_run_count"))
    equal(0.5, summary.fetch("priced_run_coverage"))
    close_amount(summary.fetch("known_estimated_cost_usd"), 0.018)
    codex_session_runs = all_runs.fetch("runs").select { |run| run.fetch("agent_key") == codex_agent.fetch("key") }
    equal(2, codex_session_runs.length)
    equal(codex_session_runs.first.fetch("native_session_id"), codex_session_runs.last.fetch("native_session_id"))

    text_out, text_err = invoke(command, env, "metrics", "query")
    equal("", text_err)
    assert(text_out.include?("Run starts: 4") && text_out.include?("Costs are estimates, not invoices."))

    # Filters: project, group, harness, model (observed and configured), status.
    equal(1, metrics_json(command, env, "query", "--project", "team-b").dig("summary", "run_starts"))
    equal(1, metrics_json(command, env, "query", "--group", "team b").dig("summary", "run_starts"))
    equal(0, metrics_json(command, env, "query", "--group", "no-such-group").dig("summary", "run_starts"))
    equal(2, metrics_json(command, env, "query", "--harness", "codex").dig("summary", "run_starts"))
    equal(2, metrics_json(command, env, "query", "--harness", "claude").dig("summary", "run_starts"))
    equal(4, metrics_json(command, env, "query", "--harness", "codex,claude").dig("summary", "run_starts"))
    equal(2, metrics_json(command, env, "query", "--model", "claude-model-b").dig("summary", "run_starts"))
    equal(2, metrics_json(command, env, "query", "--model", "claude-sonnet-4-6").dig("summary", "run_starts"))
    equal(4, metrics_json(command, env, "query", "--status", "success").dig("summary", "run_starts"))
    equal(0, metrics_json(command, env, "query", "--status", "failed").dig("summary", "run_starts"))
    equal(2, metrics_json(command, env, "query", "--agent", codex_agent.fetch("key")).dig("summary", "run_starts"))

    # Host-validated errors: unknown timezone and an inverted range exit 1,
    # unlike a CLI syntax error, which exits 64.
    rejected = metrics_json(command, env, "query", "--timezone", "Asia/Jakarta", status: 1)
    assert(rejected.fetch("error").include?("Unknown timezone"))
    rejected = metrics_json(command, env, "query", "--from", "2026-06-02", "--to", "2026-06-01", status: 1)
    assert(rejected.fetch("error").include?("--to must be after --from"))
    rejected = metrics_json(command, env, "query", "--from", "not-a-time", status: 1)
    assert(rejected.fetch("error").include?("Invalid from boundary"))

    # Boundaries convert the requested zone to UTC. Compute the reference
    # instants the same way the test machine's own clock would, so the
    # comparison holds under any local offset, including UTC itself.
    local_from = metrics_json(command, env, "query", "--from", "2026-06-01", "--timezone", "local").dig("query", "from")
    equal(Time.local(2026, 6, 1).utc.iso8601(6), local_from)
    utc_from = metrics_json(command, env, "query", "--from", "2026-06-01", "--timezone", "UTC").dig("query", "from")
    equal("2026-06-01T00:00:00.000000Z", utc_from)

    # A zoned boundary carries its own offset and ignores --timezone. The
    # accepted forms (a space or "T" separator, seconds optional, "Z" or a
    # numeric offset with or without a colon) must all parse, not just the
    # one with every part present.
    {
      "2026-06-01T00:00:00Z" => "2026-06-01T00:00:00.000000Z",
      "2026-06-01T00:00Z" => "2026-06-01T00:00:00.000000Z",
      "2026-06-01 00:00:00Z" => "2026-06-01T00:00:00.000000Z",
      "2026-06-01 09:00+07:00" => "2026-06-01T02:00:00.000000Z",
      "2026-06-01T09:00+0700" => "2026-06-01T02:00:00.000000Z",
      "2026-06-01T00:00:00-05:00" => "2026-06-01T05:00:00.000000Z"
    }.each do |text, expected|
      zoned_from = metrics_json(command, env, "query", "--from", text, "--timezone", "local").dig("query", "from")
      equal(expected, zoned_from)
    end

    host.stop
    boundary = Time.local(2026, 6, 1)
    set_run_timestamps(host, team_b_agent.fetch("key"), (boundary + 1).utc.iso8601(6), (boundary + 60).utc.iso8601(6))
    set_run_timestamps(host, claude_agent.fetch("key"), (boundary - 1).utc.iso8601(6), (boundary + 58).utc.iso8601(6))
    host.start
    env = host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s)

    after_boundary = metrics_json(command, env, "query", "--from", "2026-06-01", "--timezone", "local")
    kept = after_boundary.fetch("runs").map { |run| run.fetch("agent_key") }
    assert(kept.include?(team_b_agent.fetch("key")), "a run one second after local midnight is kept by --from")
    assert(!kept.include?(claude_agent.fetch("key")), "a run one second before local midnight is excluded by --from")
    before_boundary = metrics_json(command, env, "query", "--to", "2026-06-01", "--timezone", "local")
    kept = before_boundary.fetch("runs").map { |run| run.fetch("agent_key") }
    assert(kept.include?(claude_agent.fetch("key")), "a run before local midnight is kept by an exclusive --to")
    assert(!kept.include?(team_b_agent.fetch("key")), "a run at or after local midnight is excluded by --to")

    equal(401, host.response("/metrics", method: "GET", token: nil).first)
  end
end

def check_server(command)
  with_host(command) do |first|
    first.start
    with_host(command) do |host|
      host.start
      state = host.root / "cli-state"
      state.mkdir(0o700)
      peers = [{ "key" => "fixture", "url" => first.origin, "token_env" => "TYCHO_FIXTURE_TOKEN" }]
      TnextStateFixture.open(state.to_s).write("settings", "connected-servers", { "peers" => peers })
      env = host.env.merge("TYCHO_STATE_DIR" => state.to_s, "TYCHO_PORT" => nil, "TYCHO_FIXTURE_TOKEN" => first.token)
      assert(metrics_json(command, env, "query", "--server", "missing", status: 1).fetch("error").include?("Unknown connected server"))
      equal(0, metrics_json(command, env, "query", "--server", "fixture").dig("summary", "run_starts"))
      wrong_env = env.merge("TYCHO_FIXTURE_TOKEN" => "wrong")
      assert(metrics_json(command, wrong_env, "query", "--server", "fixture", status: 1).fetch("error").include?("HTTP 401"))
    end
  end
end

command = if ARGV.empty?
            [RbConfig.ruby, File.join(ROOT, "app/server.rb")]
          elsif ARGV.length == 2 && ARGV[0] == "--binary"
            [File.realpath(ARGV[1])]
          else
            abort "Usage: ruby test/http/metrics_cli_test.rb [--binary PATH]"
          end
check_arguments(command)
if Gem.win_platform?
  puts "PASS metrics CLI arguments. Host fixtures require POSIX process sessions."
  exit
end
check_metrics(command)
check_resumed_estimates(command)
check_server(command)
puts "PASS metrics CLI: query filters, time zone boundaries, JSON output and the retired backfill command"
