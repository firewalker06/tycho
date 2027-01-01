# frozen_string_literal: true

require_relative "../support/local_state"

require "set"
require "time"
require_relative "../support/assertions"
require_relative "../support/isolated_host"
require_relative "../../app/agent_runs"

include Assertions

class AgentCliFixture
  include Assertions

  ROOT = File.expand_path("../..", __dir__)
  MISSING_AGENT = "fixture-agent-#{'0' * 24}"
  PR = "https://github.com/fixture/project/pull/12"
  TITLE_GUIDANCE = "agent_title_suggestion"
  MINIMAL_GUIDANCE = "Keep the reply brief."

  def initialize(command, host = nil)
    @command = command
    @host = host
    @workspace = host.root / "workspace" if host
    @env = host ? host.env.merge("TYCHO_PORT" => URI(host.origin).port.to_s) : ENV.slice("PATH", "SystemRoot", "WINDIR")
  end

  def invoke(*args, status: 0, input: "", env: @env)
    out, err, process = Open3.capture3(env, *@command, "agent", *args, stdin_data: input, unsetenv_others: true)
    assert(process.exitstatus == status, "#{args.inspect} exited #{process.exitstatus}, expected #{status}: #{out}#{err}")
    [out, err]
  end

  def json(*args, status: 0, input: "", env: @env)
    out, err = invoke(*args, status: status, input: input, env: env)
    equal("", err)
    result = JSON.parse(out)
    equal(false, result.fetch("ok")) unless status == 0
    result
  end

  def arguments
    ([""] + %w[create list status focus run stop logs send archive clone] + ["pr-diff", "pr-diff add", "pr-diff remove"]).each do |name|
      out, err = invoke(*name.split, "--help")
      assert(out.start_with?("Usage:"))
      equal("", err)
    end
    %w[create send].each { |name| assert(invoke(name, "--help").first.include?(" [--minimal] ")) }
    assert(!invoke("run", "--help").first.include?("--minimal"))
    invalid = [
      ["run", MISSING_AGENT, "--minimal"], ["send", MISSING_AGENT, "hi", "--minimal=true"],
      ["create", "fixture"], ["create", "fixture", "prompt", "--harness"],
      ["create", "fixture", "prompt", "--root", "--parent-agent", MISSING_AGENT],
      ["create", "fixture", "prompt", "--run=true"], ["list", "a", "b"],
      ["list", "--archived", "--include-archived"], ["status", "../agent"],
      ["status", MISSING_AGENT, "--server=../host"],
      ["focus", MISSING_AGENT, "--revision", "0"], ["focus", MISSING_AGENT, "--file", "-"],
      ["focus", MISSING_AGENT, "--file", "-", "--revision", "1.2"],
      ["run", MISSING_AGENT, "--parent-agent", "missing"], ["stop", MISSING_AGENT, "extra"],
      ["logs", MISSING_AGENT, "--type", "random"], ["logs", MISSING_AGENT, "--type", "raw"],
      ["logs", MISSING_AGENT, "--follow"], ["send", MISSING_AGENT],
      ["send", MISSING_AGENT, "hi", "--delay=-1"], ["send", MISSING_AGENT, "hi", "--delay", "0x10"],
      ["archive"], ["clone", MISSING_AGENT, "--archive"],
      ["pr-diff", "add", MISSING_AGENT], ["pr-diff", "remove", MISSING_AGENT],
      ["finalize", MISSING_AGENT], ["store", "backups"], ["store", "restore", "snapshot.json"]
    ]
    # Windows converts invalid argument bytes to Unicode before the CLI sees them.
    unless Gem.win_platform?
      invalid << ["status", "bad-\xff".b]
      invalid << ["send", MISSING_AGENT, "invalid-\xff".b]
    end
    invalid.each { |args| assert(!json(*args, "--json", status: 64).fetch("error").empty?) }
    out, err = invoke("status", "bad", status: 64)
    equal("", out)
    assert(err.include?("agent key"))
    assert(json("focus", "bad", status: 64).fetch("error").include?("agent key"))
    assert(json("focus", MISSING_AGENT, "--file=-", "--revision", "0", input: "{}", status: 64).fetch("error").include?("array"))
    assert(json("focus", MISSING_AGENT, "--file=-", "--revision", "0", input: "[", status: 64).fetch("error").include?("JSON"))
  end

  def named_target
    state = @host.root / "client"
    state.mkdir(0o700)
    peers = [{ "key" => "fixture-host", "url" => @host.origin, "token_env" => "TYCHO_FIXTURE_TOKEN" }]
    TnextStateFixture.open(state).write("settings", "connected-servers", { "peers" => peers })
    @remote = @env.merge("TYCHO_STATE_DIR" => state.to_s, "TYCHO_PORT" => nil, "TYCHO_FIXTURE_TOKEN" => @host.token)
    equal([], remote("list").fetch("agents"))
    wrong = @remote.merge("TYCHO_FIXTURE_TOKEN" => "wrong-token")
    error = json("list", "--server", "fixture-host", "--json", env: wrong, status: 1).fetch("error")
    assert(error.include?("HTTP 401") && !error.include?("wrong-token"))
    assert(remote("list", status: 1, server: "missing").fetch("error").include?("Unknown connected server"))
  end

  def remote(*args, status: 0, server: "fixture-host")
    json(*args, "--server", server, "--json", env: @remote, status: status)
  end

  def wait_agent(key, field, value)
    @host.wait_for("#{key} #{field}=#{value}", timeout: 12) do
      code, body = @host.response("/agents/#{key}")
      equal(200, code)
      agent = body.fetch("agent")
      agent if agent[field] == value
    end
  end

  def status_reads
    state = TnextStateFixture.open(@host.state)
    runs = TnextAgentRuns.new(@host.state.to_s, "codex", [])
    projects = TnextProjectCatalog.read(@host.state / "catalog.json").fetch("projects")
    parent = json("create", "fixture", "Parent", "--json").dig("agent", "key")
    child = json("create", "fixture", "Child", "--parent-agent", parent, "--json").dig("agent", "key")
    standalone = json("create", "fixture", "Standalone", "--json").dig("agent", "key")
    linked = state.read("agent", child)
    archived = "fixture-agent-#{'a' * 24}"
    hidden = "fixture-agent-#{'b' * 24}"
    orphan = "fixture-agent-#{'c' * 24}"
    state.save_agent(linked.merge("key" => archived, "archived" => true))
    state.save_agent(linked.merge("key" => hidden, "archived" => true, "project_hidden_at_archive" => true))
    state.save_agent(linked.merge("key" => orphan, "delegation_edge" => linked["delegation_edge"].merge("parent_key" => MISSING_AGENT)))

    targets = { parent: parent, child: child, standalone: standalone, archived: archived,
                orphan: orphan, hidden: hidden, missing: MISSING_AGENT }
    before = measure_status(runs, projects, targets, 0)
    300.times do |index|
      key = "fixture-agent-#{(index + 1).to_s.rjust(24, '0')}"
      state.save_agent("key" => key, "project_key" => "fixture", "name" => "Unrelated", "phase" => "idle",
                       "archived" => index >= 10, "history" => Array.new(64, { "prompt" => "x" * 1024 }))
    end
    after = measure_status(runs, projects, targets, 300)
    equal(before, after)
    targets.each do |name, key|
      code, body = @host.response("/agents/#{key}")
      equal(after.fetch(name).first, [code, body])
      if code == 200
        equal(body, json("status", key, "--json"))
      else
        equal(404, code)
        assert(json("status", key, "--json", status: 1).fetch("error").include?("HTTP 404"))
      end
    end
    children = after.fetch(:parent).first.last.dig("agent", "delegation", "children")
    equal(%w[active archived hidden], children.map { |ref| ref["state"] })
    equal("missing", after.fetch(:orphan).first.last.dig("agent", "delegation", "parent", "state"))
    equal([1, 1, 1, 1, 1, 1, 0], after.values.map(&:last))
    check_inquiry_status(state, parent, linked)
  end

  def check_inquiry_status(state, parent, child)
    finished = child.merge("phase" => "finished", "result" => "input_required", "current_run_id" => "new")
    [["old", []], ["new", {}]].each do |id, fields|
      state.save_agent(finished.merge("inquiry" => { "id" => id, "fields" => fields }))
      equal(503, @host.response("/agents/#{parent}").first)
      assert(json("status", parent, "--json", status: 1).fetch("error").include?("HTTP 503"))
    end
    valid = finished.merge("inquiry" => { "id" => "new", "fields" => [] })
    state.save_agent(valid)
    check_child_status(parent, "awaiting-input")

    state.save_agent(state.read("agent", parent).merge("archived" => true))
    pending = valid.merge("pending_inquiry_answer_id" => "answer")
    state.save_agent(pending.merge("queue_entries" => []))
    check_child_status(parent, "input_required")
    state.save_agent(pending.merge("queue_entries" => [{ "id" => "other", "state" => "saved" }]))
    check_child_status(parent, "input_required")
    state.save_agent(pending.merge("queue_entries" => [{ "id" => "answer", "state" => "saved" }]))
    check_child_status(parent, "awaiting-input")
  end

  def check_child_status(parent, expected)
    code, body = @host.response("/agents/#{parent}")
    equal(200, code)
    equal(expected, body.dig("agent", "delegation", "children", 0, "status"))
    equal(body, json("status", parent, "--json"))
    return unless body.dig("agent", "archived")

    ["/agents/archived", "/agents/archived?page=1"].each do |path|
      code, listing = @host.response(path)
      equal(200, code)
      archived = listing.fetch("agents").find { |agent| agent["key"] == parent }
      equal("awaiting-input", archived.dig("delegation", "children", 0, "status"))
    end
  end

  def measure_status(runs, projects, targets, unrelated)
    documents = 0
    reads = TracePoint.new(:return) do |event|
      next unless event.method_id == :statement_rows
      sql = event.binding.local_variable_get(:sql)
      next unless sql.start_with?("SELECT body FROM documents")
      values = event.binding.local_variable_get(:values)
      documents += event.return_value.size if sql.include?("kind = 'agent'") || values.first == "agent"
    end
    # Exercise the literal agent kind used by catalog_records as well as bound kinds.
    state = TnextStateFixture.open(@host.state)
    archived = reads.enable { state.catalog_records(true) }
    equal(archived.size, documents)
    targets.to_h do |name, key|
      documents = 0
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      response = reads.enable { runs.dispatch("GET", "/agents/#{key}", nil, projects, {}) }
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      puts "Status #{name} with #{unrelated} unrelated agents: #{documents} documents, #{(elapsed * 1000).round(2)} ms"
      [name, [response, documents]]
    end
  end

  def lifecycle
    named_target
    equal(["No agents.\n", ""], invoke("list"))
    assert(remote("create", "unknown", "Prompt", status: 1).fetch("error").include?("Unknown project"))
    assert(remote("create", "fixture", "Prompt", "--template", "bad", status: 1).fetch("error").include?("template"))
    assert(remote("create", "fixture", "Prompt", "--sandbox", "bad", status: 1).fetch("error").include?("sandbox"))
    assert(remote("create", "fixture", "Prompt", "--harness", "bad", status: 1).fetch("error").include?("harness"))
    assert(remote("create", "fixture", "Prompt", "--reasoning-effort", "invalid", status: 1).fetch("error").include?("effort"))
    assert(remote("status", MISSING_AGENT, status: 1).fetch("error").include?("HTTP 404"))

    agent = remote("create", "fixture", "Hold initial turn", "--harness", "codex", "--model", "test-model",
                   "--name", "Café fixture", "--template", "custom", "--reasoning-effort", "high", "--root").fetch("agent")
    equal("high", agent.fetch("reasoning_effort"))
    key = agent.fetch("key")
    equal("danger-full-access", agent.fetch("sandbox_mode"))
    assert(invoke("status", key).first.include?("Sandbox\tdanger-full-access"))
    equal(["Café fixture", "codex", "test-model", "custom", "idle"], agent.values_at("name", "agent", "model", "template_key", "status"))
    equal([key], remote("list", "fixture").fetch("agents").map { |row| row.fetch("key") })
    equal([], remote("list", "unknown").fetch("agents"))
    assert(invoke("status", key).first.include?("Harness\tcodex"))
    assert(remote("stop", key, status: 1).fetch("error").include?("not running"))
    assert(remote("run", key).fetch("run_id"))
    @host.wait_for("stub running") { (@workspace / "worker-started").exist? }
    error = remote("run", key, status: 1).fetch("error")
    assert(error.include?("already running"), error)
    assert(remote("archive", key, status: 1).fetch("error").include?("HTTP 409"))
    assert(remote("stop", key).fetch("agent"))
    wait_agent(key, "status", "stopped")
    assert(remote("run", key, status: 1).fetch("error").include?("agent send"))

    # The literal prompt after -- must not switch the CLI to JSON.
    out, err = invoke("send", key, "--", "--json")
    equal(["Message accepted for #{key}.\n", ""], [out, err])
    wait_agent(key, "status", "succeeded")
    assert(remote("send", key, " ", status: 1).fetch("error").include?("prompt"))
    assert(remote("send", key, "Bad parent", "--parent-agent", MISSING_AGENT, status: 1).fetch("error").include?("HTTP 404"))

    focus(key)
    logs(key)
    review(key)
    clones(key)

    archived = remote("archive", key)
    equal([true, key], archived.values_at("archived", "agent_key"))
    assert(remote("status", key).dig("agent", "archived"))
    assert(!remote("list").fetch("agents").any? { |row| row["key"] == key })
    equal([key], remote("list", "fixture", "--archived").fetch("agents").map { |row| row["key"] })
    assert(remote("list", "--include-archived").fetch("agents").any? { |row| row["key"] == key })
    assert(remote("logs", key).fetch("blocks").any? { |block| block["content"] == "--json" })
    assert(remote("focus", key).fetch("revision").positive?)
    assert(json("focus", key, "--file=-", "--revision=2", input: "[]", status: 1).fetch("error").include?("HTTP 409"))
    assert(remote("send", key, "Archived message", status: 1).fetch("error").include?("HTTP 409"))
    %w[run stop clone].each { |action| assert(remote(action, key, status: 1).fetch("error").downcase.include?("archived")) }
    assert(remote("clone", key, "--handoff", status: 1).fetch("error").include?("archived"))
  end

  def queue_and_finalize
    agent = remote("create", "fixture", "Hold queue", "--run").fetch("agent")
    equal(nil, agent["reasoning_effort"])
    key = agent.fetch("key")
    equal(1, agent.fetch("run_count"))
    queued = remote("send", key, "Send behind current run")
    equal([true, true, false], queued.values_at("accepted", "queued", "started"))
    equal(nil, queued.dig("queue_entry", "not_before"))
    delayed = remote("send", key, "Send after delay", "--delay", "3600").fetch("queue_entry")
    assert(delayed.fetch("id") != queued.dig("queue_entry", "id"))
    equal(3600, Time.iso8601(delayed.fetch("not_before")) - Time.iso8601(delayed.fetch("accepted_at")))
    (@workspace / "worker-release").write("")
    @host.wait_for("queued prompt processed", timeout: 12) do
      _, agent = @host.response("/agents/#{key}")
      agent.dig("agent", "status") == "succeeded" && agent.dig("agent", "run_count") == 2
    end
    assert(remote("archive", key, status: 1).fetch("error").include?("queued prompts"))

    parent = remote("create", "fixture", "Receive report").dig("agent", "key")
    child_agent = remote("create", "fixture", "Child prompt", "--parent-agent", parent, "--sandbox", "read-only").fetch("agent")
    equal("read-only", child_agent.fetch("sandbox_mode"))
    child = child_agent.fetch("key")
    equal(parent, child_agent.dig("delegation", "parent", "key"))
    assert(remote("run", child, "--parent-agent", parent).fetch("run_id"))
    wait_agent(child, "status", "succeeded")
    @host.wait_for("automatic callback", timeout: 12) do
      _, result = @host.response("/agents/#{parent}/conversation")
      result.fetch("conversation").any? { |block| block["kind"] == "delegation_callback" }
    end
    assert(remote("send", child, "Delegated continuation", "--parent-agent", parent).fetch("accepted"))
    wait_agent(child, "status", "succeeded")
    wait_agent(parent, "status", "succeeded")
  end

  def local_continuation
    parent = remote("create", "fixture", "Receive continuation reports").dig("agent", "key")
    delegated_child = ->(prompt) { remote("create", "fixture", prompt, "--parent-agent", parent, "--sandbox", "workspace-write").dig("agent", "key") }
    child = delegated_child.call("Hold child for self-send")
    other = delegated_child.call("Other child")
    (@workspace / "worker-other-key").write(other)
    ownership = ->(key) { remote("status", key).dig("agent", "delegation", "parent").values_at("owner", "ownership_generation") }
    run_id = remote("run", child, "--parent-agent", parent).fetch("run_id")
    wait_agent(child, "status", "running")
    equal(["parent", 1], ownership.call(child))
    child_env = @env.merge("TYCHO_AGENT_KEY" => child)
    results = @workspace / "worker-self-queue"
    @host.wait_for("sandboxed send and rejected authority", timeout: 30) { results.exist? }
    delayed, cross_target, incomplete, forged = JSON.parse(results.read)
    equal([true, "internal_continuation"], [delayed["queued"], delayed.dig("queue_entry", "source")])
    entry = delayed.fetch("queue_entry")
    equal(3600, Time.iso8601(entry.fetch("not_before")) - Time.iso8601(entry.fetch("accepted_at")))
    equal(["parent", 1], ownership.call(child))
    assert(cross_target.fetch("error").include?("must target its own agent"))
    assert(incomplete.fetch("error").include?("authority is incomplete"))
    assert(forged.fetch("error").include?("did not confirm the continuation"))
    equal(["parent", 1], ownership.call(other))
    _, queue = @host.response("/agents/#{other}/prompt-queue")
    equal([], queue.dig("prompt_queue", "entries"))
    _, queue = @host.response("/agents/#{child}/prompt-queue")
    equal([entry.fetch("id")], queue.dig("prompt_queue", "entries").map { |item| item.fetch("id") })
    (@workspace / "worker-self-release").write("")

    callback = lambda do |id|
      @host.wait_for("callback for #{id}", timeout: 12) do
        _, result = @host.response("/agents/#{parent}/conversation")
        result.fetch("conversation").any? do |block|
          block["kind"] == "delegation_callback" && block.dig("metadata", "delegation_report", "run_id") == id
        end
      end
    end
    callback.call(run_id)
    due = JSON.parse((@workspace / "worker-self-due").read)
    equal([true, "internal_continuation"], [due["queued"], due.dig("queue_entry", "source")])
    next_id = @host.wait_for("zero-delay self-send completed", timeout: 12) do
      _, result = @host.response("/agents/#{child}")
      next_run = result.fetch("agent")
      next_run.fetch("current_run_id") if next_run["run_count"] == 2 && next_run["status"] == "succeeded"
    end
    callback.call(next_id)
    check_input(child, "Worker continuation", minimal: true)
    equal(["parent", 1], ownership.call(child))

    explicit = json("send", child, "Parent send", "--delay=3600", "--parent-agent", parent, "--json", env: child_env)
    equal("user", explicit.dig("queue_entry", "source"))
    equal(["parent", 1], ownership.call(child))

    other = delegated_child.call("Remote target")
    named = json("send", other, "Named send", "--delay=3600", "--server=fixture-host", "--json",
                 env: @remote.merge("TYCHO_AGENT_KEY" => other))
    equal("user", named.dig("queue_entry", "source"))
    equal(["user", 2], ownership.call(other))

    other = delegated_child.call("Agent environment only")
    ordinary = json("send", other, "Send with only an agent key", "--delay=3600", "--json",
                    env: @env.merge("TYCHO_AGENT_KEY" => other))
    equal("user", ordinary.dig("queue_entry", "source"))
    equal(["user", 2], ownership.call(other))

    other = delegated_child.call("Operator target")
    operator = json("send", other, "Operator send", "--delay=3600", "--json", env: child_env)
    equal("user", operator.dig("queue_entry", "source"))
    equal(["user", 2], ownership.call(other))

    other = delegated_child.call("API target")
    code, api = @host.response("/agents/#{other}/messages", {
      "prompt" => "Client send", "start" => true, "delay" => 3600, "source" => "internal_continuation"
    })
    equal(202, code)
    equal("user", api.dig("queue_entry", "source"))
    equal(["user", 2], ownership.call(other))
  end

  def minimal_requests
    local = json("create", "fixture", "Local [reply Local.]", "--reasoning-effort", "medium", "--run", "--json").fetch("agent")
    equal("medium", local.fetch("reasoning_effort"))
    check_reply(local.fetch("key"), 1, "Local.", minimal: false)
    json("archive", local.fetch("key"), "--json")
    skill = @workspace / ".agents" / "skills" / "tycho"
    skill.mkpath
    (skill / "SKILL.md").write("Use Tycho for this task.")
    [->(*args) { json(*args, "--json") }, ->(*args) { remote(*args) }].each do |command|
      key = command.call("create", "fixture", "Saved [reply Saved.]", "--minimal").dig("agent", "key")
      focus = json("focus", key, "--file=-", "--revision=0", input: '[{"title":"Keep this Focus","items":[]}]')
      assert(command.call("run", key).fetch("run_id"))
      check_reply(key, 1, "Saved.", minimal: true)
      equal(1, inputs(key).last.fetch("prompt").scan("This agent has no delegating parent.").length)

      # Each request sets its own mode, so a flagged one never changes the next.
      requests = [[], ["--minimal"], ["--delay=0"], ["--minimal", "--delay=0"], []]
      requests.each_with_index do |flags, index|
        reply = "Reply #{index + 1}."
        entry = command.call("send", key, "Next [reply #{reply}]", *flags).fetch("queue_entry")
        minimal = flags.include?("--minimal")
        equal(minimal ? true : nil, entry["minimal"])
        check_reply(key, index + 2, reply, minimal: minimal)
        prompt = inputs(key).last.fetch("prompt")
        previous_reply = index.zero? ? "Saved." : "Reply #{index}."
        assert(!prompt.include?("[reply #{previous_reply}]"), prompt)
        if flags.include?("--delay=0")
          equal(1, prompt.scan("You own this entire batch.").length)
          protocol = JSON.parse(prompt.lines.find { |line| line.start_with?('{"protocol":') })
          equal([entry.fetch("id")], protocol.fetch("entry_ids"))
          equal("tycho queue-work complete #{key} #{protocol.fetch('batch_id')} --dispositions-json '<JSON_ARRAY>'",
                protocol.fetch("completion_command"))
        end
      end
      equal(focus, command.call("focus", key))
      queued_modes(command)
      delegated_reply(command)
    end
  end

  # The newest message sets the mode when one run takes several messages.
  def queued_modes(command)
    [true, false].each do |minimal|
      %w[worker-started worker-release].each { |name| (@workspace / name).delete if (@workspace / name).exist? }
      key = command.call("create", "fixture", "Hold minimal queue", "--minimal", "--run").dig("agent", "key")
      @host.wait_for("stub running") { (@workspace / "worker-started").exist? }
      check_input(key, "Hold minimal queue", minimal: true)
      [!minimal, minimal].each do |flagged|
        queued = command.call("send", key, "Queued [reply Queued.]", *(flagged ? ["--minimal"] : []))
        equal(true, queued.fetch("queued"))
      end
      (@workspace / "worker-release").write("")
      check_reply(key, 2, "Queued.", minimal: minimal)
    end
  end

  def delegated_reply(command)
    _, saved = @host.response("/settings/managed-prompts")
    original = saved.dig("managed_prompts", "prompts", "delegated_reports")
    _, updated = @host.response("/settings/managed-prompts", {
      "prompts" => { "delegated_reports" => "Child results" }, "revision" => saved.dig("managed_prompts", "revision")
    }, method: "PATCH")
    equal("Child results", updated.dig("managed_prompts", "prompts", "delegated_reports"))
    parent = command.call("create", "fixture", "Receive short report").dig("agent", "key")
    child = command.call("create", "fixture", "Child [reply Short report.]", "--minimal", "--parent-agent", parent, "--run").fetch("agent")
    check_reply(child.fetch("key"), 1, "Short report.", minimal: true)
    equal(1, inputs(child.fetch("key")).last.fetch("prompt").scan("Your delegating parent agent key: #{parent}").length)
    current = command.call("status", child.fetch("key")).dig("agent", "delegation", "parent")
    equal([parent, "parent", 1], current.values_at("key", "owner", "ownership_generation"))
    wait_agent(parent, "status", "succeeded")
    _, result = @host.response("/agents/#{parent}/conversation")
    reports = result.fetch("conversation").select { |block| block["kind"] == "delegation_callback" }
    equal([child.fetch("current_run_id")], reports.map { |block| block.dig("metadata", "delegation_report", "run_id") })
    delivered = inputs(parent).map { |input| input.fetch("prompt") }
    equal(1, delivered.length)
    assert(delivered.first.include?("Short report.") && delivered.first.include?(TITLE_GUIDANCE), delivered.first)
    equal(1, delivered.first.scan("Child results").length)
    equal(1, delivered.first.scan("You own this entire batch").length)
    report = delivered.first.lines.find { |line| line.start_with?('{"report_id":') }
    equal(child.fetch("current_run_id"), JSON.parse(report).fetch("run_id"))
    @host.response("/settings/managed-prompts", {
      "prompts" => { "delegated_reports" => original }, "revision" => updated.dig("managed_prompts", "revision")
    }, method: "PATCH")
  end

  def check_reply(key, count, reply, minimal:)
    agent = @host.wait_for("#{key} run #{count}", timeout: 12) do
      _, body = @host.response("/agents/#{key}")
      agent = body.fetch("agent")
      agent if agent["run_count"] == count && agent["status"] == "succeeded"
    end
    equal(reply, agent.fetch("summary"))
    equal(count, inputs(key).length)
    check_input(key, "[reply #{reply}]", minimal: minimal)
  end

  def check_input(key, text, minimal:)
    input = inputs(key).last
    prompt = input.fetch("prompt")
    assert(prompt.include?(text), prompt)
    assert(prompt.include?(TITLE_GUIDANCE), prompt)
    assert(prompt.include?(MINIMAL_GUIDANCE) == minimal, "Expected minimal=#{minimal}: #{prompt}")
    equal(1, prompt.scan("Your agent key: #{key}").length)
    skill = @workspace / ".agents" / "skills" / "tycho" / "SKILL.md"
    equal(skill.file? ? 1 : 0, prompt.scan("The Tycho skill is installed and usable").length)
    ["Focus is durable", "For Summary,", "Use `status: success`", "Before final structured output, check"].each do |guidance|
      equal(minimal ? 0 : 1, prompt.scan(guidance).length)
    end
    equal(inputs(key).length == 1 ? 1 : 0, prompt.scan("Project:\n- Key: fixture").length)
    assert((%w[status summary inquiry attachments agent_title_suggestion] - input.fetch("result_fields")).empty?, input.inspect)
  end

  def inputs(key)
    rows = (@workspace / "worker-inputs.jsonl").read.lines.map { |line| JSON.parse(line) }
    rows.select { |row| row.fetch("agent_key") == key }
  end

  def focus(key)
    equal({ "revision" => 0, "updated_at" => nil, "sections" => [] }, json("focus", key))
    file = @host.root / "focus.json"
    file.write(JSON.generate([{ "title" => "First state", "items" => [] }]))
    first = remote("focus", key, "--file", file.to_s, "--revision", "0")
    equal(1, first.fetch("revision"))
    equal(first, remote("focus", key, "--file", file.to_s, "--revision", "0"))
    current = json("focus", key, "--file", "-", "--revision", "1", input: '[{"title":"Current state","items":[]}]')
    equal(2, current.fetch("revision"))
    assert(remote("focus", key, "--file", file.to_s, "--revision", "0", status: 1).fetch("error").include?("HTTP 409"))
    equal(current, remote("focus", key))
    invalid = json("focus", key, "--file=-", "--revision=2", input: "[{}]", status: 1)
    assert(invalid.fetch("error").include?("HTTP 422"))
    equal(current, json("focus", key))
  end

  def logs(key)
    log = remote("logs", key).fetch("blocks")
    equal("Hold initial turn", log.first.fetch("content"))
    equal((1..55).map { |n| "Fixture message #{n}" }, log.filter_map do |block|
      block["content"] if block["content"].to_s.start_with?("Fixture message ")
    end)
    system = remote("logs", key, "--type", "system").fetch("blocks")
    assert(system.any? { |block| block["kind"] == "tool_result" && block["content"].include?("fixture command") })
    assert(system.none? { |block| block["role"] == "user" || block["role"] == "assistant" })
    assert(invoke("logs", key, "--type", "conversation").first.include?("[user] --json"))
    assert(remote("logs", MISSING_AGENT, status: 1).fetch("error").include?("HTTP 404"))
  end

  def review(key)
    assert(remote("pr-diff", "add", key, "https://example.test/pull/12", status: 64).fetch("error").include?("GitHub"))
    add = remote("pr-diff", "add", key, PR + "/files")
    id = add.fetch("pull_request_id")
    equal(PR, add.fetch("pull_requests").first.fetch("url"))
    assert(remote("pr-diff", "remove", key, "0" * 20, status: 1).fetch("error").include?("HTTP 404"))
    removed = remote("pr-diff", "remove", key, PR.upcase)
    equal([true, id, []], removed.values_at("removed", "pull_request_id", "pull_requests"))
    equal(id, remote("pr-diff", "add", key, PR).fetch("pull_request_id"))
    equal(true, remote("pr-diff", "remove", key, id).fetch("removed"))
  end

  def clones(key)
    saved = remote("clone", key).fetch("agent")
    equal(["Hold initial turn", "test-model", 0, false], saved.values_at("prompt", "model", "run_count", "archived"))
    assert(saved.fetch("key") != key)
    equal(0, remote("focus", saved.fetch("key")).fetch("revision"))
    equal([], remote("logs", saved.fetch("key")).fetch("blocks"))
    handoff = remote("clone", key, "--handoff", "--run").fetch("agent")
    assert(handoff.fetch("prompt").include?("Fixture run finished"))
    assert(handoff.fetch("key") != saved.fetch("key"))
    equal(1, handoff.fetch("run_count"))
    wait_agent(handoff.fetch("key"), "status", "succeeded")
    equal(false, remote("status", key).dig("agent", "archived"))
  end
end

if ARGV.empty?
  command = [RbConfig.ruby, File.join(AgentCliFixture::ROOT, "app/server.rb")]
else
  abort "Usage: ruby test/http/agent_cli_test.rb [--binary PATH]" unless ARGV.length == 2 && ARGV[0] == "--binary"

  command = [File.realpath(ARGV[1])]
end
AgentCliFixture.new(command).arguments
unless Gem.win_platform?
  codex_sandbox = ENV["TYCHO_TEST_CODEX_SANDBOX"]
  Dir.mktmpdir("tnext-agent-cli-", codex_sandbox && Dir.home) do |root|
    IsolatedHost.open(root, command) do |host|
      workspace = host.root / "workspace"
      workspace.mkdir(0o700)
      host.env["TYCHO_CODEX"] = host.wrapper("codex-stub", File.join(AgentCliFixture::ROOT, "test/fixtures/agent_cli_worker.rb"))
      host.env["TYCHO_CODEX_BIN"] = host.env["TNEXT_CODEX"] = (host.root / "missing-codex").to_s
      host.env["TNEXT_STATE_DIR"] = (host.root / "missing-state").to_s
      host.env["TYCHO_FIXTURE_CLI"] = JSON.generate(command)
      host.env["TYCHO_FIXTURE_SANDBOX"] = File.realpath(codex_sandbox) if codex_sandbox
      github = host.root / "gh"
      github.write("#!/bin/sh\n[ \"$*\" = 'auth token --hostname github.com' ] && printf 'fixture-token\\n'\n")
      github.chmod(0o700)
      host.env["TYCHO_GH_BIN"] = github.to_s
      host.env["TYCHO_GITHUB_API_URL"] = "http://127.0.0.1:1"
      projects = [{ "key" => "fixture", "name" => "CLI Fixture", "path" => workspace.to_s }]
      TnextStateFixture.open(host.state).write("settings", "catalog", { "projects" => projects })
      host.start
      fixture = AgentCliFixture.new(command, host)
      fixture.lifecycle
      fixture.local_continuation
      fixture.queue_and_finalize
      fixture.minimal_requests
      fixture.status_reads
    end
  end
end
puts "PASS agent CLI"
