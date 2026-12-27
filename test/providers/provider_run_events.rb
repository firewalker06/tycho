# frozen_string_literal: true

require "optparse"
require_relative "../support/provider_host"
require_relative "../support/assertions"
include Assertions
include TestWait

def check_order(host, agent, *messages)
  content = host.conversation(agent).fetch("conversation").map { |row| row.fetch("content") }
  positions = messages.map { |message| content.index(message) || raise("Missing #{message}") }
  assert(positions.each_cons(2).all? { |left, right| left < right }, messages)
end

def check_correction(host)
  agent = host.terminal(host.create(prompt: "correct-me", model: "gpt-6.2-sol"))
  equal("Saved correction", agent["summary"])
  retries = host.history(agent, "validation_retry")
  equal(1, retries.size)
  equal(1, retries.first.dig("metadata", "next_correction_attempt"))
  check_order(host, agent, "First attempt output", retries.first["content"], "Correction output")
  launches = host.launches.select { |row| row["session"] == agent["session_id"] }
  equal([false, true], launches.map { |row| row["resume"] })
  assert(launches.last["correction"])
  usage = host.history(agent, "agent_usage").first.dig("metadata", "usage")
  equal(200, usage.dig("tokens", "input_tokens"))
  equal(16, usage.dig("tokens", "reasoning_output_tokens"))
  close_amount(usage["cost_usd"], 0.000648)
  check_follow_up_order(host, agent)
end

# Conversation shows each follow-up above the output of the run that it starts.
def check_follow_up_order(host, agent)
  path = "/agents/#{agent['key']}/messages"
  [["message", {start: true}], ["queue_read", {delay: 0}]].each_with_index do |(kind, options), index|
    prompt = "correct-me follow-up #{index}"
    host.request(path, {prompt: prompt, client_request_id: SecureRandom.uuid, **options})
    agent = host.terminal(agent, index + 2)
    rows = host.conversation(agent).fetch("conversation").slice_after { |row| row["kind"] == "agent_usage" }.to_a.last
    equal([kind, "First attempt output"], [rows[0]["kind"], rows[1]["content"]])
    assert(rows[0]["content"].include?(prompt), rows[0])
  end
  agent
end

def check_claude(host)
  agent = host.terminal(host.create("claude"))
  id = SecureRandom.uuid
  2.times { host.send_prompt(agent, "Continue Claude", id) }
  equal(agent["session_id"], host.terminal(agent, 2)["session_id"])
  first, second = host.history(agent, "run_summary").map { |row| row.dig("metadata", "cost_snapshot") }
  close_amount(first["run_amount_usd"], 0.009)
  close_amount(second["run_amount_usd"], 0.003)
  close_amount(second["amount_usd"], 0.012)
  bill = host.history(agent, "agent_usage").last.fetch("metadata")
  equal(9, bill.dig("usage", "native_subagents", "toolu_child", "output_tokens"))
  equal(0.012, bill.dig("usage", "models", "claude-sonnet-4-6", "cost_usd"))
  equal({"code" => "allowed", "message" => "", "reset_at" => 2_000_000_000}, bill["provider_status"])
  equal(2, host.launches.count { |row| row["session"] == agent["session_id"] })
  agent
end

def saved_recoveries(host, agent)
  TnextStateFixture.open(host.state).read("agent", agent["key"]).fetch("queue_entries")
    .select { |entry| entry["source"] == "sleep_circuit_breaker_recovery" }
end

# A parent creates the agent and its run stops with one pending recovery. A user message then takes over.
def change_owner(host)
  parent = host.terminal(host.create(prompt: "Delegating parent"))
  child = host.request("/agents", {project_key: "fixture", agent: "codex", name: "Contested recovery", start: true,
    model: "fixture-model", sandbox_mode: "read-only", prompt: "wait-recovery", parent_agent_key: parent["key"],
    client_request_id: SecureRandom.uuid}).fetch("agent")
  child = host.terminal(child)
  equal("stopped", child["status"])
  equal([["queued", 1]], saved_recoveries(host, child).map { |row| [row["state"], row.dig("wait_recovery", "ownership_generation")] })
  # The delay keeps this message out of the queue. Only the recovery can start a run.
  host.request("/agents/#{child['key']}/messages", {prompt: "The user takes over", delay: 3600, client_request_id: SecureRandom.uuid})
  owner = host.request("/agents/#{child['key']}").dig("agent", "delegation", "parent")
  equal([parent["key"], "user", 2], owner.values_at("key", "owner", "ownership_generation"))
  equal(["queued"], saved_recoveries(host, child).map { |row| row["state"] })
  child
end

# Call this while the host is stopped.
def make_recovery_due(host, agent)
  state = TnextStateFixture.open(host.state)
  record = state.read("agent", agent["key"])
  recovery = record["queue_entries"].find { |entry| entry["source"] == "sleep_circuit_breaker_recovery" }
  recovery["not_before"] = (Time.now.utc - 60).iso8601(6)
  state.save_agent(record)
end

# The host takes due agents in due order. A later message on another agent marks the end of each pass.
def process_queue(host, marker, count)
  host.request("/agents/#{marker['key']}/messages", {prompt: "Queue pass #{count}", delay: 0, client_request_id: SecureRandom.uuid})
  host.terminal(marker, count + 1)
end

def check_cancelled_recovery(host, agent)
  equal(["discarded"], saved_recoveries(host, agent).map { |row| row["state"] })
  notices = host.history(agent, "system_notice").map { |row| row["content"] }
  equal(1, notices.count("Automatic recovery was cancelled because agent ownership changed."))
  current = host.request("/agents/#{agent['key']}").fetch("agent")
  equal([1, agent["current_run_id"], false], current.values_at("run_count", "current_run_id", "running"))
  equal(["The user takes over"], current.dig("prompt_queue", "entries").map { |row| row["prompt"] })
  equal([], host.history(agent, "circuit_breaker_recovery"))
  equal(1, host.launches.count { |row| row["session"] == agent["session_id"] })
  workers = (host.state / "agent-runs" / agent["key"]).children.select(&:directory?).map { |path| path.basename.to_s }
  equal([agent["current_run_id"]], workers)
end

def exercise(host, rendered)
  host.start
  marker_text = "RECOVERY-MARKER"
  _, settings = host.response("/settings/managed-prompts")
  host.response("/settings/managed-prompts", { "revision" => settings.dig("managed_prompts", "revision"), "prompts" => {
    "sleep_recovery" => "#{marker_text} Continue without blocking waits. %{command}"
  } }, method: "PATCH")
  recovery = host.terminal(host.create(prompt: "wait-recovery"))
  equal("stopped", recovery["status"])
  entries = host.request("/agents/#{recovery['key']}").dig("agent", "prompt_queue", "entries")
  queued = entries.select { |row| row["source"] == "sleep_circuit_breaker_recovery" }
  equal(1, queued.size)
  equal(60, queued.first.dig("wait_recovery", "delay_seconds"))
  fragment = "/ui/fragments/agents/#{recovery['key']}"
  pending_html = host.request(fragment, html: true)
  assert(!pending_html.include?(marker_text), "Recovery instructions leaked into the pending queue")
  assert(pending_html.include?("Automatic recovery"))
  equal(1, host.launches.size)

  contested = change_owner(host)
  marker = host.terminal(host.create(prompt: "Queue pass marker"))
  corrected = check_correction(host)
  (host.workspace / "case").write("unfixed")
  failed = host.terminal(host.create(prompt: "unfixed"))
  equal([65, "failed"], failed.values_at("last_exit_code", "status"))
  equal([true, true, false], host.history(failed, "validation_retry").map { |row| row.dig("metadata", "will_retry") })
  (host.workspace / "case").write("")

  measured = check_claude(host)
  expected = {"pi" => [20, 0.004], "opencode" => [34, 0.004], "dsh" => [44, nil], "agy" => [37, nil]}
  unpriced = nil
  expected.each do |adapter, (tokens, price)|
    agent = host.terminal(host.create(adapter))
    equal("Saved #{adapter}", agent["summary"])
    usage = host.history(agent, "agent_usage").first.dig("metadata", "usage")
    equal(tokens, usage.dig("tokens", "input_tokens"))
    if price
      close_amount(usage["cost_usd"], price)
    else
      equal(nil, usage.fetch("cost_usd"))
      unpriced = agent
    end
  end
  tiered = host.terminal(host.create(prompt: "tiered-cost", model: "gpt-6.3-astra"))
  close_amount(host.history(tiered, "agent_usage").first.dig("metadata", "usage", "cost_usd"), 0.02728)
  close_amount(host.history(tiered, "run_summary").first.dig("metadata", "cost_snapshot", "amount_usd"), 0.02728)
  unknown = host.terminal(host.create(prompt: "unknown-cost"))
  equal([], host.history(unknown, "agent_usage"))
  assert(!host.history(unknown, "run_summary").first.fetch("metadata").key?("cost_snapshot"))

  before = [corrected, failed, measured, unpriced, unknown].to_h do |agent|
    [agent, %w[agent_usage validation_retry run_summary].to_h { |kind| [kind, host.history(agent, kind)] }]
  end
  host.stop
  make_recovery_due(host, contested)
  host.start
  before.each { |agent, saved| saved.each { |kind, blocks| equal(blocks, host.history(agent, kind)) } }
  2.times do |pass|
    process_queue(host, marker, pass + 1)
    check_cancelled_recovery(host, contested)
  end

  again = host.terminal(recovery, 2, timeout: 70)
  equal(["Recovered run", recovery["session_id"]], again.values_at("summary", "session_id"))
  input = host.launches.find { |row| row["session"] == recovery["session_id"] && row["resume"] }.fetch("recovery_input")
  command = %(tycho-next agent send #{recovery.fetch("key")} "Continue the work" --delay 60)
  equal(1, input.scan(command).length)
  recoveries = host.history(recovery, "circuit_breaker_recovery")
  equal(1, recoveries.size)
  assert(recoveries.first.dig("metadata", "instruction").include?(marker_text))
  history_html = host.request(fragment, html: true)
  assert(history_html.include?("Recovered from circuit breaker"))
  equal(1, history_html.scan(marker_text).length)
  assert(!history_html.scan(/<li data-read-entry=.*?<\/li>/m).join.include?(marker_text))
  assert(history_html.include?("Automatic recovery"))
  %w[accepted_at not_before resumed_at stopped_at].each { |key| recoveries.first.fetch("metadata").fetch(key) }
  equal(2, host.launches.count { |row| row["session"] == recovery["session_id"] })
  check_order(host, recovery, "Wait output", recoveries.first["content"], "Recovery output")
  check_cancelled_recovery(host, contested)
  if rendered
    {corrected => ["Retrying 1 of 2", "Agent usage metrics"], recovery => ["Recovered from circuit breaker", "60 second recovery"],
      unpriced => ["Unpriced"], measured => ["claude-sonnet-4-6", "toolu_child"]}.each do |agent, phrases|
      html = host.request("/ui/fragments/agents/#{agent['key']}", html: true)
      phrases.each { |phrase| assert(html.include?(phrase), phrase) }
    end
    {unpriced => "Unavailable", unknown => "Unavailable"}.each do |agent, phrase|
      html = host.request("/ui/fragments/agents/#{agent['key']}?summary=#{agent['current_run_id']}", html: true)
      assert(html.include?(phrase), phrase)
    end
  end
  {retry_attempts: 2, exhausted_exit: 65, automatic_recovery_delay: 60, adapters: expected.keys + %w[claude codex],
    same_session_and_no_duplicate_launch: true, saved_cost_and_history_after_restart: true,
    retry_and_breaker_transcript_order: true, recovery_cancelled_after_owner_change: true, rendered: rendered}
end

def exercise_native(host, codex)
  require_relative "../support/responses_server"
  ResponsesServer.open(host.env.fetch("CODEX_HOME")) do |service|
    host.env["TYCHO_CODEX"] = File.realpath(codex)
    host.start
    first = host.terminal(host.create(prompt: "Native parent task", model: "gpt-5.4"))
    host.send_prompt(first, "Continue native provider event proof")
    second = host.terminal(first, 2)
    equal(first["session_id"], second["session_id"])
    equal(2, service.requests.size)
    host.stop
    host.start
    usage = host.history(second, "agent_usage")
    saved = host.history(second, "run_summary")
    equal([50, 50], usage.map { |row| row.dig("metadata", "usage", "tokens", "input_tokens") })
    [0.000875, 0.00175].each_with_index do |amount, i|
      close_amount(saved[i].dig("metadata", "cost_snapshot", "amount_usd"), amount)
    end
    equal(2, service.requests.size)
    {real_codex: true, loopback_requests: 2, same_session: true, saved_input_delta: [50, 50],
      session_estimate: 0.00175, saved_after_restart: true}
  end
end

def lifetime_run(host)
  host.start
  agent = host.create(prompt: "fixture-lifetime")
  dir = host.state / "agent-runs" / agent.fetch("key") / agent.fetch("current_run_id")
  wait_for("writer", timeout: 8) { (dir / "writer.pid").size? }
  pids = %w[provider writer].map { |name| Integer((dir / "#{name}.pid").read) }
  assert((pids - host.owned_processes).empty?)
  [agent, dir, *pids]
end

class ExpectedFailure < StandardError
end

def exercise_lifetime(command)
  root = nil
  Dir.mktmpdir("tnext-provider-lifetime-") do |folder|
    root = Pathname(folder).realpath
    dir = host = nil
    ProviderHost.open(root, command) do |instance|
      host = instance
      agent, dir, provider, writer = lifetime_run(host)
      host.stop
      assert(([writer, provider] - host.owned_processes).empty?)
      host.start
      running = host.request("/agents/#{agent['key']}").fetch("agent")
      equal(agent["current_run_id"], running["current_run_id"])
      assert(running["running"])
      FileUtils.touch(dir / "release-provider")
      equal("succeeded", host.terminal(agent)["status"])
      assert(host.owned_processes.include?(writer))
      assert(!(dir / "writer-finished").exist?)
      (dir / "release-writer.tmp").write(host.host.pid.to_s)
      (dir / "release-writer.tmp").rename(dir / "release-writer")
    end
    assert((dir / "writer-finished").file?)
    equal([], host.owned_processes)
  end
  assert(!root.exist?)
  Dir.mktmpdir("tnext-provider-lifetime-failure-") do |folder|
    root = Pathname(folder).realpath
    host = nil
    begin
      ProviderHost.open(root, command) do |instance|
        host = instance
        lifetime_run(host)
        raise ExpectedFailure
      end
    rescue ExpectedFailure
      equal([], host.owned_processes)
    else
      raise "Intentional failure lost"
    end
  end
  assert(!root.exist?)
  {worker_survived_host_restart: true, terminal_run_seen_before_writer_exit: true,
    writer_finished_before_state_removal: true, failure_process_tree_cleaned: true, success_and_failure_state_removed: true}
end

trap("TERM") { exit 143 }
options = {}
OptionParser.new do |parser|
  parser.on("--rendered") { options[:rendered] = true }
  parser.on("--native-codex PATH") { |path| options[:codex] = path }
  parser.on("--lifetime") { options[:lifetime] = true }
end.order!
abort "Supply a host command" if ARGV.empty?
abort "Choose only one mode" if options[:lifetime] && options[:codex]
proof = if options[:lifetime]
  exercise_lifetime(ARGV)
else
  Dir.mktmpdir("tnext-provider-events-") do |dir|
    ProviderHost.open(dir, ARGV) do |host|
      options[:codex] ? exercise_native(host, options[:codex]) : exercise(host, !!options[:rendered])
    end
  end
end
puts JSON.generate(proof)
