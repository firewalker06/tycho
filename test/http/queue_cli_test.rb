# frozen_string_literal: true

require "set"
require_relative "../support/assertions"
require_relative "../support/isolated_host"
require_relative "../support/local_state"

class QueueCliFixture
  include Assertions

  def initialize(command)
    @command = command
  end

  def run
    verify_arguments
    return if Gem.win_platform?

    Dir.mktmpdir("tnext-queue-cli-") do |root|
      IsolatedHost.open(root, @command) do |host|
        @host = host
        @workspace = host.root / "workspace"
        @workspace.mkdir
        %w[CLAUDE OPENCODE PI AGY DSH TAILSCALE GH_BIN].each do |tool|
          host.env["TYCHO_#{tool}"] = (host.root / "no-external-tools").to_s
        end
        @worker = host.wrapper("queue-codex", File.expand_path("../fixtures/schedule_codex.rb", __dir__))
        host.env["TYCHO_CODEX"] = @worker
        project = { "key" => "atlas", "name" => "Atlas", "path" => @workspace.to_s, "agent" => "codex" }
        TnextStateFixture.open(host.state).write("settings", "catalog", { "projects" => [project] })
        start_host

        verify_claim_and_complete
        verify_selection
        verify_terminal_selection
        verify_recovery("block", "blocked")
        verify_recovery("ask", "awaiting-input")
        verify_discard
        verify_minimal_requests
      end
    end
    puts "Queue CLI claim, completion, selection, replay and discard passed"
  end

  private

  def invoke(*args, env: @env, status: 0)
    out, err, process = Open3.capture3(env, *@command, *args, unsetenv_others: true)
    assert(process.exitstatus == status, "#{args.inspect} exited #{process.exitstatus}, expected #{status}: #{out}#{err}")
    [out, err]
  end

  def json(*args, env: @env, status: 0)
    out, err = invoke(*args, "--json", env: env, status: status)
    equal("", err)
    result = JSON.parse(out)
    equal(false, result["ok"]) if status != 0
    assert(!result.key?("agent"))
    result
  end

  def verify_arguments
    env = ENV.slice("PATH", "SystemRoot", "WINDIR")
    [%w[queue], %w[queue-work], %w[queue-work process], %w[queue-work remove],
     %w[queue-work complete], %w[queue-work discard]].each do |args|
      out, err = invoke(*args, "--help", env: env)
      assert(out.start_with?("Usage: tycho"))
      equal("", err)
    end
    key = "atlas-agent-#{'a' * 24}"
    id = SecureRandom.uuid
    cases = [
      [["queue"], "AGENT_KEY"],
      [["queue", "../other"], "exact Tycho Next agent key"],
      [["queue", key, "--server=../remote"], "connected server key"],
      [["queue-work", "process", key, "--entry-ids", "#{id},#{id}", "--expected-entry-ids", id], "distinct queue entry IDs"],
      [["queue-work", "remove", key, "--entry-ids", id], "--expected-entry-ids"],
      [["queue-work", "complete", key, "bad", "--dispositions-json", "[]"], "batch ID"],
      [["queue-work", "complete", key, id, "--dispositions-json", "{"], "non-empty JSON array"],
      [["queue-work", "complete", key, id, "--dispositions-json", "{}"], "non-empty JSON array"],
      [%w[queue-work cleanup-migrations], "retired"],
      [%w[queue-work cleanup-migrations --apply], "retired"]
    ]
    # Windows converts invalid argument bytes to Unicode before the CLI sees them.
    unless Gem.win_platform?
      cases << [["queue", "bad-\xff".b], "exact Tycho Next agent key"]
      cases << [["queue-work", "discard", key, "--reason=\xff".b], "valid UTF-8"]
    end
    cases.each do |args, error|
      result = json(*args, env: env, status: 64)
      assert(result.fetch("error").downcase.include?(error.downcase), result.inspect)
    end
    invalid_dispositions = [
      "[1e1000]", '[{"reason":1e1000}]', "[" * 100 + "]" * 100,
      '[{"reason":"\uD800"}]', '[{"reason":"\uDC00"}]', '[{"\uD800":"reason"}]'
    ]
    invalid_dispositions.each do |value|
      args = ["queue-work", "complete", key, id, "--dispositions-json", value]
      result = json(*args, env: env, status: 64)
      assert(result.fetch("error").include?("--dispositions-json"), result.inspect)
      out, err = invoke(*args, env: env, status: 64)
      equal("", out)
      equal("#{result.fetch('error')}\n", err)
    end
    out, err = invoke("queue-work", "process", key, env: env, status: 64)
    equal("", out)
    assert(err.include?("--entry-ids"))
  end

  def start_host
    @host.start
    @env = @host.env.merge("TYCHO_PORT" => URI(@host.origin).port.to_s)
  end

  def request(route, body = nil, status: 200)
    code, value = @host.response(route, body)
    assert(code == status, "#{route} returned #{code}, expected #{status}: #{value}")
    value
  end

  def new_agent
    result = request("/agents", { "name" => "Queue CLI fixture", "prompt" => "Saved setup",
                                  "project_key" => "atlas", "start" => false }, status: 201)
    @key = result.dig("agent", "key")
    @agent = "/agents/#{@key}"
    @queue = "#{@agent}/prompt-queue"
  end

  def enqueue(prompt, delay: nil, minimal: false)
    body = { "prompt" => prompt, "start" => false }
    body["delay"] = delay if delay
    body["minimal"] = true if minimal
    request("#{@agent}/messages", body, status: 202).dig("queue_entry", "id")
  end

  def snapshot
    request(@queue).fetch("prompt_queue")
  end

  def visible_ids
    snapshot.fetch("entries").map { |entry| entry.fetch("id") }
  end

  def verify_claim_and_complete
    new_agent
    unknown = @key.sub(/[0-9a-f]{24}\z/, "0" * 24)
    assert(json("queue", unknown, status: 1).fetch("error").include?("HTTP 404"))
    assert(json("queue", @key, status: 1).fetch("error").include?("No eligible"))
    first = enqueue("First fixture instruction")
    second = enqueue("Second fixture instruction")
    future = enqueue("Future fixture instruction", delay: 3600)
    claim = json("queue", @key)
    batch = claim.dig("batch", "batch_id")
    equal([first, second], claim.dig("batch", "entry_ids"))
    equal(2, claim["user_prompt_count"])
    equal(0, claim["delegated_reply_count"])
    equal(false, claim["idempotent"])
    equal([first, second, future], visible_ids)
    assert(json("queue-work", "discard", @key, status: 1).fetch("error").include?("no failed"))

    later = enqueue("Later fixture instruction")
    repeat = json("queue", @key)
    equal([true, claim["read_id"], batch, [first, second]],
          [repeat["idempotent"], repeat["read_id"], repeat.dig("batch", "batch_id"), repeat.dig("batch", "entry_ids")])
    out, err = invoke("queue", @key)
    equal("", err)
    assert(out.include?(batch) && out.index("First fixture instruction") < out.index("Second fixture instruction"))
    blocks = request("#{@agent}/conversation").fetch("conversation")
    equal(1, blocks.count { |block| block.dig("metadata", "read_id") == claim["read_id"] })

    complete = ["queue-work", "complete", @key, batch, "--dispositions-json"]
    verify_completion_rejects_zero_bytes(complete, first, second)
    verify_completion_rejects_duplicate_keys(complete, first)
    decline = { "entry_id" => first, "outcome" => "declined_with_reason", "reason" => 'Café 🚀 literal \u0000 and "entry_id": text' }
    escaped = JSON.generate([decline], ascii_only: true).sub(first) { "\\u%04x%s" % [first.ord, first[1..]] }
    result = json(*complete, escaped)
    equal([second], result["unresolved_entry_ids"])
    equal(decline.reject { |key, _| key == "entry_id" }, result.dig("batch", "dispositions", first))
    equal(true, json(*complete, escaped)["idempotent"])
    @host.stop
    start_host
    reread = json("queue", @key)
    equal([true, claim["read_id"], batch, [first, second], [second]],
          [reread["idempotent"], reread["read_id"], reread.dig("batch", "batch_id"),
           reread.dig("batch", "entry_ids"), reread.dig("batch", "unresolved_entry_ids")])
    out, err = invoke("queue", @key)
    equal("", err)
    assert(out.include?("REQUIRED INSTRUCTION [#{second}]\nSecond fixture instruction"), out)
    assert(!out.include?(first) && !out.include?("First fixture instruction"), out)
    assert(out.include?(reread.fetch("content")), out)
    history = request("#{@agent}/conversation").fetch("conversation").select { |block| block.dig("metadata", "read_id") == claim["read_id"] }
    equal([claim["content"]], history.map { |block| block["content"] })

    deep = json(*complete, "[" * 99 + "]" * 99, status: 1)
    equal("unknown_entry", deep.dig("errors", 0, "code"))
    equal([second], deep["unresolved_entry_ids"])
    completed = { "entry_id" => second, "outcome" => "completed" }
    unknown_entry = { "entry_id" => future, "outcome" => "completed" }
    rejected = json(*complete, JSON.generate([completed, completed, unknown_entry]), status: 1)
    equal([second], rejected["unresolved_entry_ids"])
    equal(%w[duplicate_entry unknown_entry], rejected.fetch("errors").map { |error| error.fetch("code") })
    invalid = { "entry_id" => second, "outcome" => "declined_with_reason" }
    equal("invalid_outcome", json(*complete, JSON.generate([invalid]), status: 1).dig("errors", 0, "code"))
    payload = JSON.generate([decline, completed])
    equal("resolved", json(*complete, payload).dig("batch", "state"))
    @host.stop
    start_host
    equal(true, json(*complete, payload)["idempotent"])
    conflict = JSON.generate([decline.merge("outcome" => "completed")])
    equal("conflicting_outcome", json(*complete, conflict, status: 1).dig("errors", 0, "code"))
    equal([future, later], visible_ids)
    equal([later], json("queue", @key).dig("batch", "entry_ids"))
  end

  def verify_completion_rejects_zero_bytes(complete, first, second)
    unchanged = snapshot
    cases = [
      [{ "entry_id" => "#{first}\0ignored", "outcome" => "completed" }, { "entry_id" => second, "outcome" => "completed" }],
      [{ "entry_id\0ignored" => first, "outcome" => "completed" }],
      [{ "entry_id" => first, "outcome" => "completed\0ignored" }],
      [{ "entry_id" => first, "outcome" => "declined_with_reason", "reason" => "Keep\\\0suffix" }]
    ]
    cases.each do |dispositions|
      payload = JSON.generate(dispositions)
      error = json(*complete, payload, status: 64).fetch("error")
      assert(error.include?("zero byte"), error)
      out, err = invoke(*complete, payload, status: 64)
      equal("", out)
      equal("#{error}\n", err)
      equal(unchanged, snapshot)
    end
  end

  def verify_completion_rejects_duplicate_keys(complete, entry_id)
    unchanged = snapshot
    %w[entry_id entry_\u0069d].each do |key|
      payload = %({"entry_id":"ignored","#{key}":"#{entry_id}","outcome":"completed"})
      error = json(*complete, "[#{payload}]", status: 64).fetch("error")
      assert(error.include?("--dispositions-json"), error)
      equal(unchanged, snapshot)
    end
  end

  def select(action, ids, expected, *options, env: @env, status: 0)
    json("queue-work", action, @key, "--entry-ids", ids.join(","), "--expected-entry-ids", expected.join(","),
         *options, env: env, status: status)
  end

  def verify_selection
    new_agent
    first = enqueue("Process first")
    middle = enqueue("Remove middle")
    last = enqueue("Process last")
    keep = enqueue("Keep for later")
    ids = [first, middle, last, keep]
    stale = select("process", [first], ids.drop(1), status: 1)
    assert(stale.fetch("error").include?("HTTP 409"))
    stale = select("remove", [middle], ids.reverse, status: 1)
    assert(stale.fetch("error").include?("HTTP 409"))
    equal(ids, visible_ids)

    state = @host.root / "cli-state"
    state.mkdir(0o700)
    peer = { "key" => "fixture", "url" => @host.origin, "token_env" => "QUEUE_CLI_TEST_TOKEN" }
    TnextStateFixture.open(state).write("settings", "connected-servers", { "peers" => [peer] })
    named = @env.merge("TYCHO_STATE_DIR" => state.to_s, "TYCHO_PORT" => "0", "LC_ALL" => "C")
    reason = "Superseded by café fixture"
    options = ["--server", "fixture", "--reason", reason]
    wrong_token = "incorrect-fixture-queue-access-token"
    unauthorized = select("remove", [middle], ids, *options, env: named.merge("QUEUE_CLI_TEST_TOKEN" => wrong_token), status: 1)
    assert(unauthorized.fetch("error").include?("HTTP 401"), unauthorized.inspect)
    assert(!unauthorized.fetch("error").include?("incorrect"))
    named["QUEUE_CLI_TEST_TOKEN"] = @host.token
    removed = select("remove", [middle], ids, *options, env: named)
    equal([middle], removed["removed_entry_ids"])
    equal({ "outcome" => "declined_with_reason", "reason" => reason }, removed.dig("dispositions", middle))
    equal([first, last, keep], visible_ids)

    selected = [last, first]
    result = select("process", selected, [first, last, keep], "--server", "fixture", env: named)
    equal([first, last], result["processed_entry_ids"])
    @host.wait_for("one completed queue run") do
      agent = request(@agent).fetch("agent")
      state = agent["status"]
      assert(%w[running succeeded].include?(state), agent.slice("status", "summary", "run_count").inspect)
      state == "succeeded"
    end
    blocks = request("#{@agent}/conversation").fetch("conversation")
    batch = blocks.find { |block| block["kind"] == "queue_read" }
    equal([first, last], batch.dig("metadata", "prompt_queue_entries").map { |entry| entry.fetch("id") })
    @host.stop
    start_host
    equal(true, select("remove", [middle], ids, "--reason", reason)["replayed"])
    replay = select("process", selected.reverse, [first, last, keep])
    equal([true, [first, last]], replay.values_at("replayed", "processed_entry_ids"))
    equal([keep], visible_ids)
    equal(1, request(@agent).dig("agent", "run_count"))
    equal(1, (@workspace / "launches").read.lines.length)
  end

  # A saved message keeps its own reporting mode until the operator processes it.
  def verify_minimal_requests
    new_agent
    launches = @workspace / "schedule-prompts.jsonl"
    process = lambda do |ids, expected, count|
      select("process", ids, expected)
      @host.wait_for("deferred run #{count}") do
        agent = request(@agent).fetch("agent")
        agent["run_count"] == count && agent["status"] == "succeeded"
      end
      JSON.parse(launches.read.lines.last)
    end
    flagged = enqueue("Deferred short request", minimal: true)
    plain = enqueue("Deferred ordinary request")
    ids = [flagged, plain, enqueue("Earlier ordinary request"), enqueue("Newest short request", minimal: true)]
    modes = -> { snapshot.fetch("entries").map { |entry| entry["minimal"] } }
    equal([true, nil, nil, true], modes.call)
    @host.stop
    start_host
    equal([true, nil, nil, true], modes.call)

    input = process.call([flagged], ids, 1)
    assert(input.include?("Deferred short request"), input)
    check_output_guidance(input, minimal: true)
    input = process.call([plain], ids.drop(1), 2)
    assert(input.include?("Deferred ordinary request"), input)
    check_output_guidance(input, minimal: false)
    input = process.call(ids.last(2), ids.last(2), 3)
    assert(input.include?("Earlier ordinary request") && input.include?("Newest short request"), input)
    check_output_guidance(input, minimal: true)

    message = { "prompt" => "Replayed request", "start" => false, "minimal" => true, "client_request_id" => SecureRandom.uuid }
    entry = request("#{@agent}/messages", message, status: 202).fetch("queue_entry")
    equal(entry["id"], request("#{@agent}/messages", message, status: 202).dig("queue_entry", "id"))
    request("#{@agent}/messages", message.reject { |field, _| field == "minimal" }, status: 409)
  end

  def check_output_guidance(input, minimal:)
    assert(input.include?("agent_title_suggestion"), input)
    assert(input.include?("Keep the reply brief.") == minimal, input)
  end

  def verify_terminal_selection
    state = TnextStateFixture.open(@host.state)
    %w[success no_action_needed partial failed blocked stopped input_required].each do |result|
      new_agent
      selected = enqueue("Run this message")
      retained = enqueue("Keep this message")
      record = state.read("agent", @key)
      record.merge!("phase" => "finished", "result" => result, "queue_hold" => true)
      state.save_agent(record)
      equal(nil, snapshot["selection_restriction"])
      equal([selected], select("process", [selected], [selected, retained])["processed_entry_ids"])
      @host.wait_for("selection after #{result}") { request(@agent).dig("agent", "status") == "succeeded" }
      equal([retained], visible_ids)
      equal(1, request(@agent).dig("agent", "run_count"))
    end
  end

  def verify_recovery(trigger, status)
    new_agent
    first = enqueue("[#{trigger}-operator]")
    later = enqueue("Hold fixture")
    keep = enqueue("Keep queued")
    ids = [first, later, keep]
    select("process", [first], ids)
    @host.wait_for(status) { request(@agent).dig("agent", "status") == status }
    held = snapshot
    batch = held.dig("queue_work", "batch_id")
    equal(trigger == "ask", !held["selection_restriction"].nil?)
    equal(false, held["can_resume"])
    options = ["--continue-batch", batch]
    if trigger == "ask"
      inquiry = request(@agent).dig("agent", "latest_inquiry", "id")
      options += ["--continue-inquiry", inquiry]
    end
    assert(select("process", [later], ids, status: 1)["error"].include?("HTTP 409"))
    stale = options.dup
    stale[-1] = SecureRandom.uuid
    assert(select("process", [later], ids, *stale, status: 1)["error"].include?("HTTP 409"))
    result = select("process", [later], ids, *options)
    equal([first, later], result["processed_entry_ids"])
    @host.wait_for("active recovery") do
      JSON.parse((@workspace / "schedule-prompts.jsonl").read.lines.last).include?(later)
    end
    assert(select("process", [keep], ids, *options, status: 1)["error"].include?("HTTP 409"))
    equal("Wait for the agent to finish.", snapshot["selection_restriction"])
    prompt = JSON.parse((@workspace / "schedule-prompts.jsonl").read.lines.last)
    assert(prompt.include?("Which fixture option?")) if trigger == "ask"
    assert(prompt.index(first) < prompt.index(later))
    (@workspace / "release-all").write("")
    @host.wait_for("recovery") { request(@agent).dig("agent", "status") == "succeeded" }
    equal([keep], visible_ids)
    equal(true, select("process", [later], ids, *options)["replayed"])
    equal(2, request(@agent).dig("agent", "run_count"))
    (@workspace / "release-all").delete
  end

  def verify_discard
    new_agent
    entry = enqueue("Failed fixture instruction")
    File.rename(@worker, "#{@worker}.absent")
    begin
      select("process", [entry], [entry])
      failed = @host.wait_for("queue launch failure") do
        state = snapshot
        state if state.dig("queue_work", "state") == "failed"
      end
      later = enqueue("Later fixture instruction", delay: 3600)
      equal(nil, snapshot["selection_restriction"])
      request("#{@queue}/discard", { "reason" => "Stale fixture",
                                     "expected_revision" => failed["revision"],
                                     "expected_batch_id" => failed.dig("queue_work", "batch_id") }, status: 409)
      claim = json("queue", @key)
      equal(failed.dig("queue_work", "batch_id"), claim.dig("batch", "batch_id"))
      equal(true, select("process", [entry], [entry])["replayed"])
      mismatch = json("queue-work", "discard", @key, "--expected-batch-id", SecureRandom.uuid, status: 1)
      assert(mismatch.fetch("error").include?("batch changed"))
      discarded = json("queue-work", "discard", @key, "--reason", "Failed fixture superseded",
                       "--expected-batch-id", claim.dig("batch", "batch_id"))
      equal(true, discarded["discarded"])
      equal(claim.dig("batch", "batch_id"), discarded.dig("batch", "batch_id"))
      equal({ "outcome" => "declined_with_reason", "reason" => "Failed fixture superseded" },
            discarded.dig("batch", "dispositions", entry))
      assert(json("queue-work", "discard", @key, status: 1).fetch("error").include?("no failed"))
      equal([later], visible_ids)
    ensure
      File.rename("#{@worker}.absent", @worker)
    end
  end
end

command = case ARGV
          when [] then [RbConfig.ruby, File.expand_path("../../app/server.rb", __dir__)]
          else
            abort "Usage: ruby test/http/queue_cli_test.rb [--binary PATH]" unless ARGV.length == 2 && ARGV[0] == "--binary"
            [File.realpath(ARGV[1])]
          end
QueueCliFixture.new(command).run
