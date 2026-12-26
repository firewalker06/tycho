# frozen_string_literal: true

require_relative "../support/local_state"

require "optparse"
require_relative "../support/lifecycle_host"

class Lifecycle
  include TestWait
  CASES = %w[create_and_continue archive provider scheduled].freeze

  def initialize(observe)
    @observe = observe
    @checks = {}
    @failures = []
    @gaps = []
  end

  def record(**details)
    puts JSON.generate(details)
  end

  def wrong(value)
    case value
    when true, false then !value
    when Array then value.empty? ? {"wrong" => true} : [wrong(value.first), *value.drop(1)]
    when Numeric then value + 1
    when String then value + " (wrong)"
    else {"wrong" => true}
    end
  end

  def see(name, actual, expected = true, gap: false)
    check = "#{@current}.#{name}"
    raise "Duplicate observation #{check}" if @checks.key?(check)
    # Keep the comparison fixed and change only the observed input.
    bad = wrong(actual)
    passed = actual.eql?(expected) && !bad.eql?(expected)
    @checks[check] = passed
    if @observe || !passed
      record(check: check, observed: actual, expected: expected, negative: passed ? "rejected" : nil,
        negative_observed: passed ? bad : nil, status: passed ? "pass" : (gap ? "gap" : "fail"))
    end
    (gap ? @gaps : @failures) << check unless passed
  end

  def output(*command)
    value, status = Open3.capture2(*command, chdir: File.expand_path("../..", __dir__))
    raise "Command failed #{command}" unless status.success?
    value.strip
  end

  def run(ruby, selected, strict)
    record(product_commit: output("git", "rev-parse", "HEAD"), app_tree: output("git", "rev-parse", "HEAD:app"),
      host: RUBY_PLATFORM, runtime: output(ruby, "-v"))
    CASES.each do |name|
      next if selected && name != selected
      @current = name
      Dir.mktmpdir("tnext-lifecycle-") do |dir|
        LifecycleHost.open(dir, ruby) do |host|
          host.start
          public_send(name, host)
        ensure
          host.receipts.each { |key, data| record(receipt: key, **data) }
        end
      end
    rescue StandardError => error
      record(case: name, status: "fail", error: "#{error.class}: #{error} at #{error.backtrace.first}")
      @failures << name
    end
    record(status: @failures.empty? ? "pass" : "fail", checks: @checks.size, passed: @checks.values.count(true),
      failures: @failures, gaps: @gaps)
    @failures.empty? && (!strict || @gaps.empty?)
  end

  def nonempty?(value)
    value.is_a?(String) && !value.empty?
  end

  def selected?(html, id)
    html.include?(%Q(data-selected-run="#{id}"))
  end

  def summary_ids(history)
    history.fetch("run_summaries").map { |row| row.dig("metadata", "summary_id") }
  end

  def create_and_continue(h)
    see("list_envelope", h.request("/agents"), [200, {"agents" => []}])
    codes = %w[/agents /agents/archived].product([nil, "wrong"]).map { |route, token| h.request(route, token: token).first }
    see("authorization", codes, [401] * 4)
    missing = [h.request("/agents/missing-fixture"), h.request("/agents", {project_key: "missing", prompt: "Does not exist", start: false})]
    see("missing_lookup", missing.map(&:first), [404, 404])
    see("error_field", missing.map { |_, body| nonempty?(body["error"]) }, [true, true])

    initial = {project_key: "boreal", prompt: "Initial [hold]", start: false, client_request_id: "client-create-1",
      name: "Audited creation", model: "gpt-6.2-sol", reasoning_effort: "low", sandbox_mode: "read-only"}
    saved = h.api("/agents", initial, status: 201).fetch("agent")
    key = saved.fetch("key")
    route = "/agents/#{key}"
    code, read = h.request(route)
    see("agent_envelope", [code, read.keys.sort, read.dig("agent", "key") == key], [200, ["agent"], true])
    see("idle_zero", [saved["run_count"], saved["status"], h.launches], [0, "idle", []])
    quick = h.create("Quick fixture", quick_agent: true, sandbox_mode: "workspace-write")
    see("quick_flag", quick.values_at("project_key", "status"), ["atlas", "idle"])

    started = h.api(route + "/start", method: "POST").fetch("agent")
    first_id = started.fetch("current_run_id")
    launch = wait_for("launch") { h.launches.first }
    see("start_saved", [started["running"], launch["prompt"].lines.first.chomp], [true, initial[:prompt]])
    live = wait_for("live output") do
      h.api(route + "/conversation")["conversation"].any? { |row| row["content"].include?("Fixture live output") }
    end
    active = h.api("/agents")["agents"].find { |item| item["key"] == key }
    see("running_output", [active["running"], live], [true, true])
    see("start_replay_live", [h.api(route + "/start", {}).dig("agent", "current_run_id") == first_id, h.launches.size], [true, 1])

    h.stop
    h.touch("release")
    state = TnextStateFixture.open(h.state)
    outcome = wait_for("worker outcome while host stopped") do
      row = state.read("agent", key)
      row if row["phase"] == "finished"
    end
    h.start
    first = h.terminal(key)
    see("worker_survives_host", [outcome["current_run_id"] == first_id, first["current_run_id"] == first_id,
      first["run_count"], first["summary"]], [true, true, 1, "Fixture result Initial [hold]"])
    see("terminal_fields", [first["summary"], first["last_exit_code"], first["session_id"] == h.launches.first["session"]],
      ["Fixture result Initial [hold]", 0, true])
    see("start_replay", [h.api(route + "/start", {}).dig("agent", "current_run_id") == first_id, h.launches.size], [true, 1])
    see("create_receipt", [h.api("/agents", initial, status: 201).dig("agent", "key") == key,
      h.request("/agents", initial.merge(prompt: "changed")).first, h.launches.size], [true, 409, 1])
    seen = h.api("/agents")["agents"].find { |item| item["key"] == key }
    see("active_flags", [active["unread"], active["running"], seen["unread"], seen["running"]], [false, true, true, false])

    prompt = {prompt: "Continuation [delta]", start: true, client_request_id: "client-message-1"}
    second_id = h.api(route + "/messages", prompt).fetch("run_id")
    h.terminal(key, 2)
    before = h.api(route + "/conversation")
    h.stop
    h.start
    after = h.api(route + "/conversation")
    replay = h.api(route + "/messages", prompt)
    receipt = h.api(route + "/message-receipts/client-message-1")
    h.receipts["create_and_continue"] = {agent_key: key, creation_request_id: initial[:client_request_id],
      start_run_id: first_id, accepted_run_id: second_id, retry_run_id: replay["run_id"],
      message_receipt: receipt.slice("client_request_id", "run_id", "replayed")}
    see("message_accept", [nonempty?(second_id), second_id != first_id, h.launches[1]["prompt"].lines.first.chomp],
      [true, true, prompt[:prompt]])
    see("message_receipt", [replay["run_id"] == second_id, replay["replayed"], receipt["run_id"] == second_id,
      h.request(route + "/messages", prompt.merge(prompt: "changed")).first, h.launches.size], [true, true, true, 409, 2])
    launches = h.launches
    see("native_resume", [launches[0]["resumed"], launches[1]["resumed"], launches[0]["session"] == launches[1]["session"]],
      [false, true, true])
    ids = summary_ids(after)
    see("run_receipts_and_results", [after == before, ids == [first_id, second_id],
      h.summary(key, first_id).include?("Fixture result Initial [hold]"),
      h.summary(key, second_id).include?("Fixture result Continuation [delta]")], [true] * 4)
    stored = state.read("agent", key)
    previous = stored["history"].first
    entry = stored["queue_entries"].find { |row| row["client_request_id"] == prompt[:client_request_id] }
    see("agent_record_receipt", [receipt["run_id"] == second_id && entry["first_run_id"] == second_id,
      previous["current_run_id"] == first_id, previous["summary"], stored["current_run_id"] == second_id, stored["summary"]],
      [true, true, "Fixture result Initial [hold]", true, "Fixture result Continuation [delta]"])
    fragment = "/ui/fragments/agents/#{key}"
    view = h.api(fragment, html: true)
    see("protected_conversation_fragment", [h.request(fragment, token: nil, html: true).first,
      view.include?("Fixture result Initial [hold]"), view.include?("Audited creation")], [401, true, true])
    see("public_summary", [selected?(h.summary(key, first_id), first_id),
      h.summary(key, first_id).include?("Fixture result Initial [hold]")], [true, true])
    see("unknown_summary", h.summary(key, "missing-fixture").include?("Summary not found"))
    see("summary_conversation_id", selected?(h.summary(key, second_id), ids.last))

    defaults = h.terminal(h.create("Default fields", start: true)["key"])
    h.terminal(h.agent(quick["key"])["key"], 0, "idle")
    h.api("/agents/#{quick['key']}/start", {})
    h.terminal(quick["key"])
    launches = h.launches
    see("create_project", [saved["project_key"], launches.first["workspace"], quick["project_key"], launches.last["workspace"]],
      %w[boreal boreal atlas atlas])
    see("optional_fields", [defaults["run_count"], saved.values_at("name", "model", "reasoning_effort", "sandbox_mode"),
      launches.first["model"], launches.first["effort"]],
      [1, ["Audited creation", "gpt-6.2-sol", "low", "read-only"], "gpt-6.2-sol", 'model_reasoning_effort="low"'])
    see("sandboxes", [launches.first["sandbox"], launches.last["sandbox"]], %w[read-only workspace-write])

    stopped_id = h.api(route + "/messages", {prompt: "Third [stop]", start: true, client_request_id: "client-stop-3"})["run_id"]
    wait_for("third native process") { h.launches.size == 5 }
    h.stop("KILL")
    h.start
    running = h.agent(key)
    h.api(route + "/stop", {run_id: first_id})
    same = h.agent(key)
    h.api(route + "/stop", {run_id: stopped_id})
    stopped = h.terminal(key, 3, "stopped")
    h.api(route + "/stop", {run_id: stopped_id})
    unchanged = h.agent(key)
    see("owned_stop", [running["running"], same["running"], stopped["status"], stopped["current_run_id"] == stopped_id],
      [true, true, "stopped", true])
    see("repeat_stop", [unchanged["status"], unchanged["current_run_id"] == stopped_id, unchanged["run_count"], h.launches.size],
      ["stopped", true, 3, 5])
    failed = h.create("Preflight fixture")
    h.worker.unlink
    code, error = h.request("/agents/#{failed['key']}/start", {})
    see("launch_failure", [code, error["error"], h.agent(failed["key"])["run_count"]],
      [400, "Configure TYCHO_CODEX with the path to an executable Codex CLI", 0])
  end

  def archive(h)
    source = h.terminal(h.create("Archive history", start: true)["key"])
    key, first_id, session = source.values_at("key", "current_run_id", "session_id")
    route = "/agents/#{key}"
    h.api(route + "/messages", {prompt: "Second saved result", start: true, client_request_id: "client-archive-history"})
    second = h.terminal(key, 2)
    before = h.api(route + "/conversation")["run_summaries"]
    edited = h.api(route, {name: "Edited fixture"}, method: "PATCH")["agent"]
    history = h.api(route + "/conversation")
    ids = [first_id, second["current_run_id"]]
    see("edit_keeps_session", [edited["name"], edited["current_run_id"] == ids.last, edited["session_id"] == session,
      history["run_summaries"] == before], ["Edited fixture", true, true, true])
    see("history_prior_current", [summary_ids(history) == ids, history["run_summaries"].map { |row| row["content"] }],
      [true, ["Fixture result Archive history", "Fixture result Second saved result"]])

    owner = h.agent(key).dig("delegation", "server_id")
    foreign = {project_key: "atlas", prompt: "Foreign delegation", start: false, parent_agent_key: key, parent_server_id: "different-server"}
    see("foreign_server_completed_start", h.request(route + "/start", foreign).first, 409, gap: true)
    child = h.create("Child fixture", parent_agent_key: key, parent_server_id: owner)["key"]
    child_route = "/agents/#{child}"
    see("foreign_server_new_launch", ["/agents", child_route + "/start", child_route + "/messages"].map { |path|
      h.request(path, foreign).first
    }, [409] * 3)
    edge = h.agent(child).dig("delegation", "parent")
    parent = h.agent(key)["delegation"]
    ref = parent["children"].first
    see("delegation_fields", [parent["server_id"] == owner, parent.fetch("parent"), ref["agent_key"] == child,
      edge["agent_key"] == key], [true, nil, true, true])
    see("relationship_reference", [edge["agent_key"] == key, edge["relationship_id"] == ref["relationship_id"],
      nonempty?(edge["relationship_id"]), edge["connected"], edge["owner"], edge["ownership_generation"]],
      [true, true, true, true, "parent", 1])
    changes = [false, true].map do |connected|
      reply = h.api(child_route + "/delegation", {connected: connected}, method: "PATCH")
      [reply.dig("agent", "key") == child, reply.dig("agent", "delegation", "parent", "connected"),
        reply.dig("relationship", "id") == edge["relationship_id"], reply.dig("relationship", "connected"),
        reply.dig("relationship", "changed")]
    end
    see("delegation_changes", changes, [[true, false, true, false, true], [true] * 5])
    h.api(child_route + "/messages", {prompt: "Direct takeover", start: true, client_request_id: "client-takeover",
      attachments: [{filename: "archived.txt", mime_type: "text/plain", content_base64: "QXJjaGl2ZWQgZml4dHVyZVxu"}]})
    h.terminal(child)
    child_agent = h.agent(child)
    file_id = child_agent.dig("attachments", 0, "id")
    attachment = "/attachments/#{file_id}"
    file_before = h.api(attachment)["attachment"]
    taken = child_agent.dig("delegation", "parent")
    see("direct_takeover", [taken["owner"], taken["ownership_generation"], taken["relationship_id"] == edge["relationship_id"]],
      ["user", 2, true])

    keys = [key, child]
    preview = -> { h.api("/agents/archive/preview", {keys: [key]}) }
    confirmation = lambda do |data|
      agents = data["agents"].select { |item| keys.include?(item["key"]) }
      {keys: keys, expected_descendant_scope: data["scope"],
        expected_work_states: agents.to_h { |item| [item["key"], item["archive_work_token"]] }}
    end
    old = preview.call
    see("archive_preview", [old.dig("scope", "root_keys") == [key], old.dig("scope", "member_keys").to_set == keys.to_set,
      old["agents"].map { |item| item["key"] }.to_set == keys.to_set], [true] * 3)
    added = h.create("Added descendant", parent_agent_key: key, parent_server_id: owner)["key"]
    stale_code, stale_scope = h.request("/agents/archive", confirmation.call(old))
    fresh = preview.call
    work = confirmation.call(fresh)
    h.api(child_route + "/messages", {prompt: "Queue only for stale preview", start: false, delay: 3600}, status: 202)
    partial = h.api("/agents/archive", work)
    see("archive_stale_guard", [stale_code, stale_scope.dig("details", "scope_changed"),
      fresh.dig("scope", "member_keys").include?(added), h.agent(child)["archived"]], [409, true, true, false])
    see("archive_result", [partial["archived"].map { |item| item["agent_key"] == key },
      partial["failed"].map { |item| item["agent_key"] == child && item["error"].include?("changed") }], [[true], [true]])
    child_preview = h.api("/agents/archive/preview", {keys: [child]})
    confirmed = h.api("/agents/archive", {keys: [child], expected_descendant_scope: child_preview["scope"],
      expected_work_states: {child => child_preview.dig("agents", 0, "archive_work_token")}})
    see("archive_confirm", [confirmed["archive_count"], confirmed["failed"], h.agent(child)["archived"]], [1, [], true])
    active = h.api("/agents")
    archived = h.api("/agents/archived")
    see("both_list_envelopes", [active.keys.sort, archived.keys.sort, active["agents"].is_a?(Array), archived["agents"].is_a?(Array)],
      [["agents"], ["agents"], true, true])
    see("archived_keys", [archived["agents"].all? { |agent| agent["archived"] },
      archived["agents"].map { |agent| agent["key"] }.to_set == keys.to_set,
      active["agents"].map { |agent| agent["key"] } == [added]], [true] * 3)
    see("archive_blocks_delegation", h.request(child_route + "/delegation", {connected: false}, method: "PATCH").first, 409)
    see("archived_writes", [h.request(route, {name: "Blocked"}, method: "PATCH").first, h.request(route + "/start", {}).first,
      h.request(route + "/messages", {prompt: "Blocked", start: true}).first], [409] * 3)
    ids = summary_ids(h.api(route + "/conversation"))
    see("archived_reads", [ids == summary_ids(history), ids.all? { |id| selected?(h.summary(key, id), id) },
      h.summary(key, first_id).include?("Fixture result Archive history")], [true] * 3)
    file_after = h.api(attachment)["attachment"]
    child_history = h.api(child_route + "/conversation")
    see("archived_attachment", [file_before["id"] == file_id && file_after["id"] == file_id, file_after["agent_key"] == child,
      child_history["conversation"].to_json.include?(file_id), h.api(attachment + "/blob", html: true)],
      [true, true, true, "Archived fixture\\n"])
    see("attachment_archive_auth", [h.request(attachment, token: nil).first, h.request(attachment + "/blob", token: "wrong").first,
      h.request(attachment, method: "DELETE").first], [401, 401, 403])

    clone_route = "/agents/#{added}/clone"
    clone = h.api(clone_route, {start: false, client_request_id: "client-standalone-clone"})
    see("standalone_clone", [clone.dig("agent", "key") != added, clone["source_agent_key"] == added,
      h.agent(added)["archived"], clone.dig("agent", "run_count")], [true, true, false, 0])
    options = {start: false, archive_source: true, client_request_id: "client-replacement-clone", name: "Replacement fixture"}
    h.discard_reply(clone_route, options)
    replaced = wait_for("replacement visible after discarded reply") do
      h.api("/agents")["agents"].find { |agent| agent["name"] == options[:name] }
    end
    h.stop
    h.start
    replay = h.api(clone_route, options)["agent"]
    h.receipts["clone"] = {client_request_id: options[:client_request_id], source: added,
      committed_agent: replaced["key"], replay_agent: replay["key"]}
    see("clone_replay", [replaced["key"] == replay["key"], replay["name"], h.agent(added)["archived"],
      h.agent(replaced["key"])["archived"], h.request(clone_route, options.merge(name: "Changed")).first],
      [true, "Replacement fixture", true, false, 409])
  end

  def provider(h)
    create = ->(prompt, model = "gpt-6.2-sol") { h.terminal(h.create(prompt, start: true, model: model)["key"]) }
    history = ->(agent) { h.api("/agents/#{agent['key']}/conversation") }
    costs = ->(agent) { history.call(agent)["run_summaries"].map { |row| row.dig("metadata", "cost_snapshot") } }

    first = create.call("Priced first")
    before = costs.call(first).first
    route = "/agents/#{first['key']}"
    h.api(route + "/messages", {prompt: "Resume [delta]", start: true})
    h.terminal(first["key"], 2)
    initial, resumed = costs.call(first)
    tokens = {"input_tokens" => 1000, "cached_input_tokens" => 100, "output_tokens" => 100, "reasoning_output_tokens" => 10}
    totals = {"input_tokens" => 2000, "cached_input_tokens" => 220, "output_tokens" => 170,
      "reasoning_output_tokens" => 3, "cache_creation_input_tokens" => 40}
    delta = {"input_tokens" => 1000, "cached_input_tokens" => 120, "output_tokens" => 70,
      "reasoning_output_tokens" => 0, "cache_creation_input_tokens" => 40}
    see("token_snapshots", [initial["token_snapshot"], initial["run_tokens"], resumed["token_snapshot"], resumed["run_tokens"]],
      [tokens, tokens, totals, delta])
    see("counter_decrease", [resumed.dig("token_snapshot", "reasoning_output_tokens"),
      resumed.dig("run_tokens", "reasoning_output_tokens")], [3, 0])
    see("other_counters", resumed["run_tokens"].values_at("input_tokens", "cached_input_tokens", "output_tokens"), [1000, 120, 70])
    see("new_counter", [initial.dig("token_snapshot", "cache_creation_input_tokens"),
      resumed.dig("run_tokens", "cache_creation_input_tokens")], [nil, 40])
    unknown = create.call("Unknown model", "unpriced-configured-model")
    see("configured_model", [initial["amount_usd"].round(6), costs.call(unknown).first["amount_usd"]], [0.00562, nil])
    unpriced = costs.call(create.call("Unsupported cache [unpriced]", "gpt-5.4")).first
    see("unsupported_cache", [unpriced["amount_usd"], unpriced.dig("token_snapshot", "cache_creation_input_tokens")], [nil, nil])
    amount = costs.call(create.call("Measured zero [zero]")).first["amount_usd"]
    numeric = amount.is_a?(Numeric)
    see("numeric_zero", [numeric, numeric ? amount.to_f : amount], [true, 0.0])
    h.api(route + "/messages", {prompt: "Missing measurement [missing]", start: true})
    missing = h.terminal(first["key"], 3)
    cost = costs.call(first)[2]
    matching = history.call(first)["conversation"].select do |row|
      row["kind"] == "agent_usage" && row.dig("metadata", "run_id") == missing["current_run_id"]
    end
    see("missing_usage", [matching, cost["run_amount_usd"], cost["coverage"], cost["amount_usd"].round(6)], [[], nil, "partial", 0.008112])
    h.stop
    h.start
    summary = h.summary(first["key"], first["current_run_id"])
    see("historic_cost", [costs.call(first).first == before, selected?(summary, first["current_run_id"]),
      summary.match?(%r{<dt>Est\. total cost</dt>\s*<dd>\$0\.0056</dd>})], [true] * 3)
  end

  def scheduled(h)
    key = "audit-replacement"
    route = "/schedules/#{key}"
    h.api("/schedules", {key: key, name: "Replacement audit", project_key: "atlas", agent: "codex",
      cron: "0 9 * * *", timezone: "UTC", message: "Scheduled fixture", system_message: "Fixture system contract"}, status: 201)
    dispatch = {client_request_id: "client-dispatch-original"}
    original = h.api(route + "/run", dispatch)
    source = original.dig("agent", "key")
    original_id = h.terminal(source)["current_run_id"]
    h.api(route, {agent_key: source}, method: "PATCH")
    before = h.api(route)["schedule"]
    clone_route = "/agents/#{source}/clone"
    options = {archive_source: true, context_handoff: true, start: true, replace_schedule_target: true,
      expected_schedule_key: key, client_request_id: "client-schedule-handoff"}
    h.touch("hold-handoff")
    candidate = h.api(clone_route, options, status: 201).dig("agent", "key")
    launch = wait_for("blocked handoff worker") { h.launches.last if h.launches.size == 2 }
    old = h.api(route)["schedule"]
    pending = h.agent(candidate)["session_id"]
    see("schedule_stage", [old["last_target_key"] == source, old["agent_key"] == source, h.agent(source)["archived"], pending,
      launch["prompt"].include?("Continue from a fresh context."), launch["prompt"].include?("Fixture result")],
      [true, true, false, nil, true, true])
    h.stop("KILL")
    see("schedule_host_interruption", [-h.host.value.termsig, pending, h.launches.size], [-9, nil, 2])
    h.start
    replay = h.api(clone_route, options, status: 201)
    see("schedule_candidate_receipt", [replay.dig("agent", "key") == candidate, h.launches.size,
      h.api(route).dig("schedule", "last_target_key") == source], [true, 2, true])
    h.touch("allow-session")
    ready = h.terminal(candidate)
    cutover = wait_for("schedule cutover") do
      row = h.api(route)["schedule"]
      row if row["last_target_key"] == candidate
    end
    see("schedule_cutover", [cutover["agent_key"] == candidate, cutover["previous_target_key"] == source,
      h.agent(source)["archived"], ready["session_id"] == launch["session"],
      %w[status next_due_at run_count skip_count].all? { |field| cutover[field] == before[field] }], [true] * 5)
    h.stop
    h.start
    previous = h.api(route + "/run", dispatch)
    h.receipts["scheduled"] = {client_request_id: dispatch[:client_request_id], original_agent: source, original_run_id: original_id,
      replay_agent: previous.dig("agent", "key"), replay_run_id: previous["run_id"], handoff_client_request_id: options[:client_request_id],
      handoff_candidate: candidate, replay_candidate: replay.dig("agent", "key")}
    see("schedule_dispatch_receipt", [previous.dig("agent", "key") == source, original["run_id"] == original_id,
      previous["run_id"] == original_id, h.launches.size], [true, true, true, 2])
    summary = h.summary(source, original_id)
    see("schedule_source_history", [h.agent(source)["archived"], selected?(summary, original_id),
      summary.include?("Fixture result")], [true] * 3)
    begin
      fresh = h.api(route + "/run", {client_request_id: "client-dispatch-next"})
      continued = h.terminal(candidate, 2, timeout: 30)
    rescue RuntimeError => error
      dir = h.state / "agent-runs" / candidate
      latest = TnextStateFixture.open(h.state).read("agent", candidate)
      newest = dir.glob("**/stderr.log").max_by(&:mtime)
      see("schedule_resume", {error: error.message, launch_count: h.launches.size, phase: latest["phase"],
        provider_stderr: newest&.read&.chars&.last(1000)&.join}, [true, true, true, 3], gap: true)
    else
      see("schedule_resume", [fresh.dig("agent", "key") == candidate, continued["session_id"] == ready["session_id"],
        h.launches.last["resumed"], h.launches.size], [true, true, true, 3])
    end
  end
end

$stdout.sync = true
ruby = RbConfig.ruby
selected = nil
strict = observe = false
OptionParser.new do |parser|
  parser.on("--ruby PATH") { |path| ruby = path }
  parser.on("--case NAME", Lifecycle::CASES) { |name| selected = name }
  parser.on("--strict", "Fail on product gaps") { strict = true }
  parser.on("--observe", "Print all observations") { observe = true }
end.parse!
abort "Unexpected arguments" unless ARGV.empty?
exit Lifecycle.new(observe).run(ruby, selected, strict)
