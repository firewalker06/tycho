# frozen_string_literal: true

require_relative "../support/local_state"

require "json"
require "net/http"
require "rbconfig"
require "securerandom"
require "shellwords"
require "socket"
require "tmpdir"
require "timeout"

# This test always starts its own host and fake Codex executable. It takes the
# integrated host command as argv. It has no option to use an existing service.
FIXTURE = <<~'RUBY_FIXTURE'
  require "json"

  args = ARGV
  def option(args, name)
    i = args.index(name)
    abort "Missing #{name}" unless i && args[i + 1]
    args[i + 1]
  end

  abort "Wrong Codex protocol" unless args.first == "exec" && args.include?("--json") && args.last(2) == ["--", "-"]
  abort "Missing repository override" unless args.include?("--skip-git-repo-check")
  resume_session = args[1] == "resume" ? args[-3] : nil
  abort "Wrong workspace" unless resume_session || File.identical?(option(args, "-C"), Dir.pwd)
  abort "Wrong Codex home" unless File.identical?(ENV.fetch("CODEX_HOME"), File.join(File.dirname(Dir.pwd), "authorized profile"))
  prompt = STDIN.read.force_encoding(Encoding::UTF_8).split(/\n\n(?:Project:|Tycho managed-agent context)/, 2).first
  if prompt.start_with?("Quick Agent")
    abort "Wrong default sandbox" unless args.include?("--dangerously-bypass-approvals-and-sandbox") && !args.include?("--sandbox")
    abort "Unexpected model or effort" if args.include?("--model") || args.include?("-c")
  else
    abort "Unexpected full access" if args.include?("--dangerously-bypass-approvals-and-sandbox")
    if resume_session
      abort "Wrong resume sandbox" unless args.include?('sandbox_mode="read-only"')
    else
      abort "Wrong sandbox" unless option(args, "--sandbox") == "read-only"
    end
    abort "Wrong model" unless option(args, "--model") == "fixture-model"
    abort "Wrong effort" unless args.include?('model_reasoning_effort="low"')
  end
  schema = JSON.parse(File.read(option(args, "--output-schema")))
  abort "Wrong result schema" unless schema.fetch("required").sort == %w[agent_title_suggestion attachments inquiry status summary summary_sections]

  report_ids = prompt.lines.filter_map do |line|
    JSON.parse(line)["report_id"] if line.start_with?('{"report_id":')
  end
  File.open("launches.jsonl", "a") do |file|
    file.puts(JSON.generate("pid" => Process.pid, "prompt" => prompt,
                            "resume_session" => resume_session, "report_ids" => report_ids))
  end
  session = resume_session || (prompt == "Receive callback evidence" ? "callback-parent-session" : "fixture-thread")
  $stdout.sync = true
  puts JSON.generate("type" => "thread.started", "thread_id" => session)
  puts JSON.generate("type" => "turn.started")
  if prompt.start_with?("Hold")
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 75
    until File.exist?("release")
      abort "Fixture timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.02
    end
  end

  proof = File.read("proof").strip
  case prompt
  when "Fail after output"
    File.write(option(args, "-o"), JSON.generate("status" => "success", "summary" => "Stale success #{proof}"))
    puts JSON.generate("type" => "turn.failed", "error" => { "message" => "Fixture failure #{proof}" })
    exit 7
  when "No result"
    exit 0
  when "Events only"
    answer = JSON.generate("status" => "success", "summary" => "Events report #{proof}")
    puts JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => answer })
  when "Send structured callback evidence"
    File.write("callback-evidence.txt", "Distinct saved callback file\n")
    result = {
      "status" => "success", "summary" => "Structured callback evidence",
      "summary_sections" => [
        { "type" => "text", "text" => "## Callback details", "url" => nil, "attachment" => nil },
        { "type" => "link", "text" => "Active inline evidence", "url" => "https://example.test/callback-active", "attachment" => nil },
        { "type" => "link", "text" => "Removed inline evidence", "url" => "https://example.test/callback-removed", "attachment" => nil }
      ],
      "attachments" => [
        { "type" => "link", "title" => "Distinct saved evidence", "url" => "https://example.test/callback-saved",
          "path" => nil, "description" => nil, "mime_type" => nil },
        { "type" => "file", "title" => "Distinct saved file", "path" => "callback-evidence.txt",
          "url" => nil, "description" => nil, "mime_type" => nil }
      ]
    }
    File.write(option(args, "-o"), JSON.generate(result))
  when "Send plain callback evidence"
    result = { "status" => "success", "summary" => "Plain callback evidence", "attachments" => [
      { "type" => "link", "title" => "Plain saved evidence", "url" => "https://example.test/callback-plain",
        "path" => nil, "description" => nil, "mime_type" => nil }
    ] }
    File.write(option(args, "-o"), JSON.generate(result))
  else
    puts JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => "Earlier message" })
    label = prompt.start_with?("Quick Agent") ? "Fixture report café" : "Fixture report"
    File.write(option(args, "-o"), JSON.generate("status" => "success", "summary" => "#{label} #{proof}"))
  end
  puts JSON.generate("type" => "turn.completed", "usage" => {})
RUBY_FIXTURE

class AgentRunsHttpTest
  def initialize(command, root)
    @command = command
    @root = root
    @state = File.join(root, "state")
    @workspace = File.join(root, "workspace with spaces")
    @home = File.join(root, "home")
    @codex = File.join(root, "fixture codex")
    @profile = File.join(root, "authorized profile")
    [@state, @workspace, @home].each { |path| Dir.mkdir(path, 0o700) }
    File.write(@codex, "#!/bin/sh\nexec #{Shellwords.escape(RbConfig.ruby)} --disable-gems -x \"$0\" \"$@\"\n#!/usr/bin/env ruby\n#{FIXTURE}")
    File.chmod(0o700, @codex)
    @token = SecureRandom.hex(32)
    @proof = SecureRandom.hex(8)
    File.write(File.join(@state, "remote-token"), @token, perm: 0o600)
    catalog = { "projects" => [
      { "key" => "hidden", "name" => "Hidden", "path" => @workspace, "hidden" => true },
      { "key" => "unavailable", "name" => "Unavailable", "path" => File.join(root, "missing") },
      { "key" => "atlas", "name" => "Atlas", "path" => @workspace }
    ] }
    @local = TnextStateFixture.open(@state)
    @local.write("settings", "catalog", catalog)
    File.write(File.join(@workspace, "proof"), @proof)
  end

  def run
    start_host(@codex + ".absent")
    input = {
      "project_key" => "atlas", "template_key" => "custom", "name" => "Atlas test",
      "prompt" => "Hold until released.\nPass argv-like text: --help 'fixture'",
      "agent" => "codex", "model" => "fixture-model", "reasoning_effort" => "low", "sandbox_mode" => "read-only",
      "start" => true, "client_request_id" => "client-run-fixture"
    }
    missing_codex = request(:post, "/agents", 400, input)
    assert(missing_codex["error"].include?("TYCHO_CODEX"), "missing executable error")
    assert(missing_codex.dig("details", "creation_rejected") == true, "start preflight rejection is certain")
    assert(request(:get, "/agents", 200)["agents"].empty?, "failed preflight has no receipt")

    stop_host
    start_host(@codex)
    missing_home = request(:post, "/agents", 400, input)
    assert(missing_home["error"].include?("CODEX_HOME"), "missing Codex home error")
    assert(!File.exist?(File.join(@root, "authorized profile")), "preflight must not create a profile")
    prepare_codex_home
    restart_host
    request(:get, "/projects", 401, nil, false)
    assert(request(:get, "/projects", 200)["projects"].map { |project| project["key"] } == %w[unavailable atlas], "host catalog still works")
    check_shell
    check_json_framing
    check_schedule_before_first_run
    request(:post, "/agents", 401, input, false)
    assert(request(:get, "/agents", 200)["agents"].empty?, "unauthorized write has no receipt")
    assert(request(:post, "/agents", 404, input.merge("project_key" => "missing"))["error"] == "Unknown project: missing", "unknown project error")
    invalid = request(:post, "/agents", 400, input.merge("prompt" => " "))
    assert(invalid == { "error" => "Prompt is required", "details" => { "creation_rejected" => true } }, "visible validation error")
    request(:post, "/agents", 400, input.merge("workspace" => @home))
    request(:post, "/agents", 400, input.merge("client_request_id" => "invalid"))
    assert(request(:get, "/agents/unknown", 404)["error"] == "Unknown agent: unknown", "unknown agent error")

    create_without_reading_response(input)
    wait_for_fixture_launch(1)
    created = wait_for("agent accepted before retry") do
      request(:get, "/agents", 200).fetch("agents").first
    end
    key = created.fetch("key")
    path = "/agents/#{key}"
    assert(created["running"] && created["run_count"] == 1, "create with start")
    result_id = created.fetch("current_run_id")
    assert(result_id.match?(/\A[0-9a-f-]{36}\z/), "creation returns a result ID")
    running = wait_for("running process") do
      latest = request(:get, path, 200).fetch("agent")
      latest if latest["pid"] && launches.size == 1
    end
    assert(running["status"] == "running" && running["pid"] == launches.first["pid"], "public PID is the real fixture PID")
    assert(launches.first["prompt"] == input["prompt"], "Codex receives exact stdin")
    assert(request(:get, "/agents", 200)["agents"].map { |agent| agent["key"] } == [key], "list includes the created agent")
    check_counts(1, 0, 1)
    request(:put, "#{path}/reading", 409, { "run_id" => result_id })
    assert(request(:post, "/agents", 201, input.to_a.reverse.to_h).dig("agent", "key") == key, "retry reuses the receipt")
    request(:post, "/agents", 409, input.merge("prompt" => "Changed"))

    restart_host
    latest = request(:get, path, 200).fetch("agent")
    assert(latest["running"] && latest["pid"] == running["pid"], "worker survives a server restart")
    File.write(File.join(@workspace, "release"), "release")
    completed = terminal(path)
    assert(completed.values_at("status", "running", "last_exit_code", "summary", "session_id") ==
           ["succeeded", false, 0, "Fixture report #{@proof}", "fixture-thread"], "terminal result comes from the fixture")
    assert(completed["finished_at"] && completed["pid"].nil?, "terminal timestamps and cleared PID")
    transcript = request(:get, "#{path}/conversation", 200)
    assert(transcript["conversation"].map { |m| [m["role"], m["content"]] } ==
           [["system", "Project:\n- Key: atlas\n- Name: Atlas\n- Path: #{@workspace}"],
            ["user", input["prompt"]], ["assistant", "Fixture report #{@proof}"], [nil, "turn.completed"]],
           "conversation preserves project context, authored input, and provider output")
    tail = request(:get, "#{path}/conversation?limit=1", 200)
    older = request(:get, "#{path}/conversation?limit=1&%62efore=2", 200)
    oldest = request(:get, "#{path}/conversation?limit=1&before=3", 200)
    assert(tail["conversation_has_older"] && tail["conversation_window_start"] == 3, "conversation tail")
    assert(older["conversation"].first["role"] == "user" && older["conversation_has_older"], "conversation older input")
    assert(oldest["conversation"].first["role"] == "system" && !oldest["conversation_has_older"], "conversation oldest context")

    restart_host
    restored = request(:get, path, 200).fetch("agent")
    assert(restored == completed && restored["current_run_id"] == result_id, "same result ID and completed agent after restart")
    assert(request(:get, "#{path}/conversation", 200) == transcript, "same conversation after restart")
    provider_log = "agent-runs/#{key}/#{result_id}/events.jsonl"
    captured = @local.log_chunks(provider_log).map { |chunk| chunk.unpack1("m0") }.join
    assert(captured.include?("turn.completed"), "provider events remain in SQLite after restart")
    assert(!File.exist?(File.join(@state, provider_log)), "completed provider output was collected from the spool")
    saved_record = @local.read("agent", key)
    legacy_record = saved_record.dup
    legacy_record.delete("project_context")
    legacy_record.delete("provider_turn_completed")
    @local.save_agent(legacy_record)
    assert(request(:get, "#{path}/conversation", 200) == transcript, "legacy conversation uses the saved provider log")
    @local.save_agent(saved_record)
    assert(request(:post, "/agents", 201, input).fetch("agent") == completed, "terminal retry does not start again")
    assert(launches.length == 1, "one actual fixture launch across retries and restarts")
    assert(restored["unread"], "completion remains unread after restart")
    check_counts(1, 1, 0)
    request(:put, "#{path}/reading", 401, { "run_id" => result_id }, false)
    request(:put, "#{path}/reading", 400, {})
    request(:put, "#{path}/reading", 409, { "run_id" => SecureRandom.uuid })
    check_counts(1, 1, 0)
    2.times do
      read = request(:put, "#{path}/reading", 200, { "run_id" => result_id }).fetch("agent")
      assert(read == completed.merge("unread" => false), "acknowledgement changes only reading state")
    end
    restart_host
    check_counts(1, 0, 0)
    assert(request(:get, path, 200).dig("agent", "unread") == false, "acknowledgement survives restart")
    assert(request(:get, "/agents", 200).dig("agents", 0, "unread") == false, "list shows the same acknowledgement")

    failure = create_and_wait(input, "Fail after output", "client-fail")
    assert(failure.values_at("status", "last_exit_code", "summary") == ["failed", 7, "Fixture failure #{@proof}"], "nonzero exit supersedes a success message")
    missing = create_and_wait(input, "No result", "client-no-result")
    assert(missing.values_at("status", "last_exit_code", "summary") == ["failed", 0, "Codex exited without a completed result"], "empty zero exit is visible")
    events = create_and_wait(input, "Events only", "client-events")
    assert(events.values_at("status", "summary") == ["succeeded", "Events report #{@proof}"], "final JSONL event supplies the result")
    check_quick_agent
    check_sandbox_modes
    puts "PASS: shipped shell, framing, real fixture workers, durable catalog counts and read, stable result ID, retry and recovery"
  ensure
    File.write(File.join(@workspace, "release"), "release")
    stop_host
  end

  def run_delegation
    prepare_codex_home
    start_host(@codex)
    parent, initial = callback_run("Receive callback evidence", 1)
    parent_path = "/agents/#{parent.fetch('key')}"
    child, structured_run = callback_run("Send structured callback evidence", 2, parent)
    assert(terminal(parent_path, launch_count: 3)["status"] == "succeeded", "parent processes the structured callback")
    plain_child, plain_run = callback_run("Send plain callback evidence", 4, parent)
    assert(terminal(parent_path, launch_count: 5)["status"] == "succeeded", "parent processes the plain callback")

    active_url = "https://example.test/callback-active"
    removed_url = "https://example.test/callback-removed"
    saved_url = "https://example.test/callback-saved"
    child_key = child.fetch("key")
    assets = request(:get, "/agents/#{child_key}", 200).dig("agent", "attachments")
    assert(assets.size == 4 && assets.all? { |asset| asset["agent_key"] == child_key }, "child owns four saved assets")
    removed = assets.find { |asset| asset["url"] == removed_url }.fetch("id")
    distinct_link = assets.find { |asset| asset["url"] == saved_url }.fetch("id")
    distinct_file = assets.find { |asset| asset["type"] == "file" }.fetch("id")
    assert(request(:get, "/attachments/#{distinct_file}", 200).dig("attachment", "content") ==
           "Distinct saved callback file\n", "distinct file opens through the public attachment API")
    before_removal = callback_cards(parent.fetch("key"))
    assert(request(:delete, "/attachments/#{removed}", 200)["attachment_id"] == removed,
           "public removal uses the child asset ID")
    request(:get, "/attachments/#{removed}", 404)
    history = callback_metadata(parent_path)
    restart_host
    restored = callback_metadata(parent_path)
    assert(restored == history && restored.length == 2, "restart keeps exactly two callback blocks")
    assert(restored.map { |entry| entry.dig("agent_reference", "agent_key") } == [child_key, plain_child.fetch("key")],
           "both callbacks keep the correct child reference")
    reports = restored.map { |entry| entry.fetch("delegation_report") }
    expected = [structured_run, plain_run].map do |run|
      ["delegation:#{run.fetch('current_run_id')}", run["current_run_id"], run["session_id"], "incorporated"]
    end
    assert(reports.map { |report| report.values_at("report_id", "run_id", "native_session_id", "delivery_state") } == expected,
           "saved reports keep the run and native session identities")
    saved_assets = reports.first.fetch("attachments").uniq { |asset| asset.fetch("id") }
    assert(saved_assets.map { |asset| asset.fetch("id") }.sort == assets.map { |asset| asset.fetch("id") }.sort &&
           saved_assets.select { |asset| asset["removed"] }.map { |asset| asset.fetch("id") } == [removed],
           "history keeps each child asset ID and the removed state")
    resumed = launches.select { |entry| entry["resume_session"] }
    assert(resumed.map { |entry| entry.values_at("resume_session", "report_ids") } ==
           expected.map { |report_id, *| [initial["session_id"], [report_id]] },
           "each callback resumes the same parent session once")
    assert(request(:get, parent_path, 200).dig("agent", "run_count") == 3 && launches.length == 5,
           "restart does not launch another worker")

    structured_before, plain_before = before_removal
    structured_after, plain_after = callback_cards(parent.fetch("key"))
    counts = [
      callback_rows(structured_before), callback_rows(structured_after), callback_rows(plain_after),
      structured_after.scan(%(href="#{active_url}")).length,
      structured_after.scan("Removed inline evidence (unavailable)").length,
      structured_after.scan(%(href="#{removed_url}")).length,
      structured_after.scan(%(href="#{saved_url}")).length
    ]
    assert(counts == [4, 4, 1, 1, 1, 0, 1],
           "Callback row counts (structured before/after, plain, active link, removed label/link, saved link): #{counts.inspect}")
    assert(structured_before.scan(%(href="#{removed_url}")).length == 1 &&
           structured_after.scan("<h4>Callback details</h4>").length == 1,
           "the original inline link and structured text render once")
    [structured_before, structured_after].each do |card|
      rows = card.split('<div class="task-attachment attachment-row"')
      link = rows.find { |row| row.include?(%(data-refresh-key="attachment-#{distinct_link}")) }
      assert(link && link.include?('data-attachment-kind="links"') &&
             link.scan(/<(?:a|button)\b/).length == 1 &&
             link.include?(%(<div class="attachment-copy"><a href="#{saved_url}")) &&
             link.include?(">Distinct saved evidence</a>"),
             "the saved link row has one full-block action for its original destination")
      assert(!card.include?("#agent/#{child_key}/attachment/#{distinct_link}"),
             "the saved link has no child preview route")
      file_route = "#agent/#{child_key}/attachment/#{distinct_file}"
      assert(card.scan(%(href="#{file_route}")).length == 1 &&
             card.include?(%(<a href="#{file_route}" data-saved-file>Distinct saved file</a>)),
             "the saved file opens its own child viewer once")
    end
    assert(plain_before == plain_after && plain_after.include?('href="https://example.test/callback-plain"'),
           "plain callback retains its one saved link after restart")
    check_delegation_origin
    puts "PASS callback rows before removal, after restart, and without sections #{counts.inspect}"
  ensure
    stop_host
  end

  private

  def check_delegation_origin
    input = { "project_key" => "atlas", "template_key" => "custom", "agent" => "codex",
              "sandbox_mode" => "read-only", "model" => "fixture-model", "reasoning_effort" => "low" }
    create = ->(prompt, options = {}) { request(:post, "/agents", 201, input.merge("prompt" => prompt).merge(options)).fetch("agent") }
    sent = create.call("Existing send target")
    started = create.call("Existing start target")
    parent_launch = launches.length + 1
    parent = create.call("Hold while delegating", "start" => true)
    parent_path = "/agents/#{parent.fetch('key')}"
    wait_for_fixture_launch(parent_launch)
    actor = { "parent_agent_key" => parent.fetch("key") }
    created = create.call("Created by parent", actor)
    send_path = "/agents/#{sent.fetch('key')}/messages"
    send_body = actor.merge("prompt" => "Work later", "delay" => 3600, "client_request_id" => SecureRandom.uuid)
    now = -> { Time.now.utc.iso8601(6) }
    before_send = now.call
    request(:post, send_path, 202, send_body)
    before_start = now.call
    request(:post, "/agents/#{started.fetch('key')}/start", 200, actor)
    times = { sent.fetch("key") => before_send..before_start, started.fetch("key") => before_start..now.call }
    history = -> { request(:get, "#{parent_path}/conversation", 200) }
    origins = lambda do
      history.call.fetch("conversation").filter_map do |block|
        event = block.dig("metadata", "event")
        [block.dig("metadata", "agent_reference", "key"), event, block["created_at"]] if %w[agent_created agent_delegated].include?(event)
      end
    end
    terminal("/agents/#{started.fetch('key')}", launch_count: parent_launch + 1)
    first = origins.call
    creations, attachments = first.partition { |_, event, _| event == "agent_created" }
    assert(creations == [[created["key"], "agent_created", created["created_at"]]], "Conversation keeps the original creation")
    assert(attachments.map(&:first).sort == times.keys.sort && attachments.all? { |key, _, at| times.fetch(key).cover?(at) },
           "Conversation must show each attachment once at acceptance time: #{first.inspect}")
    request(:post, send_path, 202, send_body)
    [false, true].each { |value| request(:patch, "/agents/#{sent.fetch('key')}/delegation", 200, { "connected" => value }) }
    File.write(File.join(@workspace, "release"), "release")
    terminal(parent_path, launch_count: parent_launch + 2)
    restart_host
    request(:post, send_path, 202, send_body.merge("client_request_id" => SecureRandom.uuid))
    assert(origins.call == first, "retry, reconnect, restart and a later send preserve both attachment events")

    summary = history.call.fetch("run_summaries").find { |block| block.dig("metadata", "run_id") == parent["current_run_id"] }
    actions = summary.dig("metadata", "delegated_actions").map { |row| [row.dig("agent_reference", "key"), row["action"]] }
    assert(actions.sort == [[created["key"], "agent_created"], [sent["key"], "agent_message_sent"], [started["key"], "agent_started"]].sort,
           "Summary attributes each operation to the running parent: #{actions.inspect}")
    [sent, created].each do |child|
      legacy = @local.read("agent", child.fetch("key"))
      legacy.fetch("delegation_edge").delete("origin")
      legacy.fetch("delegation_edge").delete("origin_at")
      @local.save_agent(legacy)
    end
    restart_host
    assert(origins.call == first.reject { |key, _, _| [sent["key"], created["key"]].include?(key) }, "old edges without attachment time add no event")
    restored = history.call.fetch("run_summaries").find { |block| block.dig("metadata", "run_id") == parent["current_run_id"] }
    assert(restored == summary, "old edges preserve the original Summary attribution")
  ensure
    File.write(File.join(@workspace, "release"), "release")
  end

  def callback_run(prompt, launch_count, parent = nil)
    input = { "project_key" => "atlas", "template_key" => "custom", "prompt" => prompt, "agent" => "codex",
              "sandbox_mode" => "read-only", "model" => "fixture-model", "reasoning_effort" => "low" }
    parent_key = parent&.fetch("key")
    input["parent_agent_key"] = parent_key if parent_key
    agent = request(:post, "/agents", 201, input).fetch("agent")
    path = "/agents/#{agent.fetch('key')}"
    message = { "prompt" => prompt, "start" => true, "client_request_id" => SecureRandom.uuid }
    message["parent_agent_key"] = parent_key if parent_key
    request(:post, "#{path}/messages", 200, message)
    completed = terminal(path, launch_count: launch_count)
    assert(completed["status"] == "succeeded", "#{prompt} failed: #{completed['summary']}")
    [agent, completed]
  end

  def callback_metadata(path)
    request(:get, "#{path}/conversation", 200).fetch("conversation")
      .select { |block| block["kind"] == "delegation_callback" }.map { |block| block.fetch("metadata") }
  end

  def callback_cards(key)
    connection = Net::HTTP.new("127.0.0.1", @port, nil)
    connection.read_timeout = 5
    fragment = connection.get("/ui/fragments/agents/#{key}", { "Authorization" => "Bearer #{@token}" })
    assert(fragment.code == "200", "Conversation fragment returns HTTP 200")
    cards = fragment.body.scan(%r{data-delegation-event="delegation_callback".*?</li>}m)
    assert(cards.length == 2, "Conversation renders both callback blocks")
    cards
  end

  def callback_rows(card)
    card.scan(/class="task-attachment\b/).length
  end

  def check_schedule_before_first_run
    path = "/schedules/first-run"
    request(:post, "/schedules", 201, { "key" => "first-run", "name" => "First run", "project_key" => "atlas",
                                       "cron" => "0 9 * * 1-5", "timezone" => "UTC", "message" => "Check the project." })
    request(:post, "#{path}/pause", 200, {})
    request(:post, "#{path}/resume", 200, {})
    saved = request(:get, path, 200).fetch("schedule")
    assert(saved.values_at("status", "session_run_count", "last_target_key") == ["scheduled", 0, nil],
           "resuming before the first run keeps the schedule active with no session")
  end

  def check_counts(total, unread, running)
    project = request(:get, "/projects", 200).fetch("projects").find { |item| item["key"] == "atlas" }
    assert(project.values_at("agent_count", "unread_agent_count", "running_agent_count") == [total, unread, running],
           "catalog counts match the saved runs")
    assert(request(:get, "/projects/atlas", 200).fetch("project") == project, "project detail has the same counts")
  end

  def check_shell
    response = Net::HTTP.new("127.0.0.1", @port, nil).get("/ui?saved=1")
    assert(response.code == "200" && response.body.include?("<title>Tycho - Factorio for Agents</title>") &&
           response.body.include?('id="project-details"'), "shipped Remote UI shell is public")
  end

  def check_json_framing
    raw_post(["Content-Length: 9999999"], "", 401, authorized: false)
    raw_post(["Content-Length: 9999999"], "", 413)
    raw_post(["Transfer-Encoding: chunked", "Content-Length: 2"], "{}", 400)
    raw_post([], "{}", 400)
    raw_post(["Content-Length: 20"], "{}", 400)
    raw_post(["Content-Length: 1"], "{", 400)
    raw_post(["Content-Length: 8"], "", 408, close_write: false)
  end

  def check_sandbox_modes
    body = { "project_key" => "backup", "prompt" => "Check access", "start" => false }
    create = lambda do |fields|
      request(:post, "/agents", 201, body.merge(fields).merge("client_request_id" => SecureRandom.uuid)).fetch("agent")
    end
    default = create.call({})
    assert(default["sandbox_mode"] == "danger-full-access", "default access")
    %w[read-only workspace-write danger-full-access].each do |mode|
      saved = create.call("sandbox_mode" => mode)
      assert(request(:get, "/agents/#{saved['key']}", 200).dig("agent", "sandbox_mode") == mode, "saved #{mode}")
    end
    request(:post, "/agents", 400, body.merge("sandbox_mode" => "invalid", "client_request_id" => SecureRandom.uuid))
    catalog = @local.read("settings", "catalog")
    catalog["projects"].last["agent_templates"] = [{ "key" => "custom", "sandbox_mode" => "read-only" }]
    @local.write("settings", "catalog", catalog)
    assert(create.call({})["sandbox_mode"] == "read-only", "explicit template restriction")
    assert(create.call("sandbox_mode" => "workspace-write")["sandbox_mode"] == "workspace-write", "explicit override")
    legacy = @local.read("agent", default.fetch("key"))
    legacy.delete("sandbox_mode")
    @local.save_agent(legacy)
    path = "/agents/#{default['key']}"
    assert(request(:get, path, 200).dig("agent", "sandbox_mode") == "workspace-write", "legacy access")
    assert(request(:post, "#{path}/clone", 200, {}).dig("agent", "sandbox_mode") == "workspace-write", "legacy clone")
  end

  def check_quick_agent
    # Bravo's form sends the selected project key, an optional name, and a UUID receipt.
    quick = { "project_key" => "atlas", "prompt" => "Quick Agent café\n#{"x" * 5000}", "agent" => "codex", "start" => true,
              "client_request_id" => SecureRandom.uuid }
    launch_count = launches.length + 1
    created = request(:post, "/agents", 201, quick).fetch("agent")
    path = "/agents/#{created.fetch("key")}"
    completed = terminal(path, launch_count: launch_count)
    assert(completed.values_at("project_key", "workspace", "status", "summary") ==
           ["atlas", @workspace, "succeeded", "Fixture report café #{@proof}"], "Quick Agent uses the selected catalog project and actual outcome")
    assert(launches.last["prompt"] == quick["prompt"], "complete UTF-8 body reaches fixture stdin")
    restart_host
    reopened = request(:get, path, 200).fetch("agent")
    assert(reopened == completed && reopened["current_run_id"] == created["current_run_id"], "Quick Agent result ID survives restart")

    flagged = quick.merge("quick_agent" => true, "start" => false, "client_request_id" => SecureRandom.uuid)
    rejected = request(:post, "/agents", 400, flagged.merge("project_key" => "hidden"))
    assert(rejected["error"] == "Choose a visible project with an available workspace", "hidden Quick Agent project is rejected")
    request(:post, "/agents", 400, flagged.merge("project_key" => "unavailable"))
    fallback = flagged.reject { |key, _| key == "project_key" }
    idle = request(:post, "/agents", 201, fallback).fetch("agent")
    assert(idle.values_at("project_key", "status", "running", "run_count") == ["atlas", "idle", false, 0] && launches.length == 5,
           "Quick Agent fallback uses an available configured project and create without start stays idle")

    resume_pending_agent(idle)
    catalog = @local.read("settings", "catalog")
    catalog["projects"].find { |project| project["key"] == "atlas" }["hidden"] = true
    catalog["projects"] << { "key" => "backup", "name" => "Backup", "path" => @workspace }
    @local.write("settings", "catalog", catalog)
    assert(request(:post, "/agents", 404, fallback)["error"] == "Creation request is unavailable" && launches.length == 6,
           "a Quick Agent retry keeps the original project and its visibility rules")
  end

  def resume_pending_agent(idle)
    # The worker committed its queue claim before it could commit launch intent.
    stop_host
    key = idle.fetch("key")
    root = File.join(@state, "agent-runs")
    pending = @local.read("agent", key)
    run_id = SecureRandom.uuid
    pending.merge!("phase" => "claimed", "run_count" => 1, "current_run_id" => run_id, "started_at" => pending["created_at"])
    Dir.mkdir(File.join(root, key), 0o700)
    @local.save_agent(pending)

    start_host(@codex)
    recovered = terminal("/agents/#{key}", launch_count: 6)
    assert(recovered.values_at("current_run_id", "status", "summary") == [run_id, "succeeded", "Fixture report café #{@proof}"] &&
           launches.length == 6, "startup reclaims the run once and saves its outcome")
  end

  def raw_post(headers, body, expected, authorized: true, close_write: true)
    response = TCPSocket.open("127.0.0.1", @port) do |socket|
      lines = ["POST /agents HTTP/1.1", "Host: localhost", "Connection: close"]
      lines << "Authorization: Bearer #{@token}" if authorized
      socket.write((lines + headers).join("\r\n") + "\r\n\r\n" + body)
      socket.close_write if close_write
      Timeout.timeout(5) { socket.read }
    end
    head, payload = response.split("\r\n\r\n", 2)
    assert(head.to_s.start_with?("HTTP/1.1 #{expected} ") && JSON.parse(payload)["error"],
           "Expected JSON framing error #{expected}, got #{head.to_s.lines.first.to_s.strip}")
  end

  def request(method, path, status, data = nil, authorized = true)
    headers = authorized ? { "Authorization" => "Bearer #{@token}" } : {}
    connection = Net::HTTP.new("127.0.0.1", @port, nil)
    connection.open_timeout = 2
    connection.read_timeout = 3
    connection.max_retries = 0
    response = if %i[get delete].include?(method)
                 connection.public_send(method, path, headers)
               else
                 connection.public_send(method, path, JSON.generate(data), headers.merge("Content-Type" => "application/json"))
               end
    assert(response.code.to_i == status, "#{method} #{path} expected #{status}, got #{response.code}: #{response.body}")
    JSON.parse(response.body)
  rescue EOFError, Errno::ECONNRESET => error
    raise "#{method} #{path} lost the response (#{error.class})\n#{File.read(@errors)}"
  end

  def create_and_wait(input, prompt, receipt)
    launch_count = launches.length + 1
    key = request(:post, "/agents", 201, input.merge("prompt" => prompt, "client_request_id" => receipt)).dig("agent", "key")
    terminal("/agents/#{key}", launch_count: launch_count)
  end

  def create_without_reading_response(input)
    body = JSON.generate(input)
    TCPSocket.open("127.0.0.1", @port) do |socket|
      socket.write("POST /agents HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer #{@token}\r\n" \
                   "Content-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      socket.close_write
    end
  end

  def terminal(path, launch_count: nil)
    wait_for_fixture_launch(launch_count) if launch_count
    wait_for("terminal result for #{path}") do
      latest = request(:get, path, 200).fetch("agent")
      latest unless latest["running"]
    end
  end

  def wait_for_fixture_launch(count)
    # A pending-agent read can start recovery. Wait for the fixture process
    # before polling so the test observes the worker launched by the action.
    path = File.join(@workspace, "launches.jsonl")
    wait_for("provider fixture launch #{count}") do
      File.file?(path) && File.readlines(path).count { |line| line.end_with?("\n") } >= count
    end
  end

  def launches
    path = File.join(@workspace, "launches.jsonl")
    File.file?(path) ? File.readlines(path).map { |line| JSON.parse(line) } : []
  end

  def prepare_codex_home
    Dir.mkdir(@profile, 0o700)
    return if File::ALT_SEPARATOR

    sub = File.join(@profile, "sub")
    Dir.mkdir(sub, 0o700)
    File.symlink(sub, File.join(@root, "link"))
    @profile = File.join(@root, "link", "..")
  end

  def start_host(codex)
    @output = File.join(@root, "host.log")
    @errors = File.join(@root, "host-errors.log")
    env = { "HOME" => @home, "PATH" => "/usr/bin:/bin", "TYCHO_STATE_DIR" => @state, "TYCHO_PORT" => "0", "TYCHO_CODEX" => codex }
    env["CODEX_HOME"] = @profile
    @pid = Process.spawn(env, *@command, unsetenv_others: true, in: File::NULL, out: @output, err: @errors)
    @port = wait_for("host startup") do
      match = File.read(@output).match(%r{http://127\.0\.0\.1:(\d+)})
      match[1].to_i if match
    end
  end

  def stop_host
    return unless @pid

    Process.kill("TERM", @pid)
    Timeout.timeout(5) { Process.wait(@pid) }
  rescue Timeout::Error
    Process.kill("KILL", @pid)
    Process.wait(@pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    @pid = nil
  end

  def restart_host
    stop_host
    start_host(@codex)
  end

  def wait_for(label)
    # Allow the server and its worker to start on emulated or shared runners.
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 25
    loop do
      value = yield
      return value if value
      break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.03
    end
    raise "Timed out waiting for #{label}\n#{File.read(@errors)}"
  end

  def assert(condition, label)
    raise label unless condition
  end
end

command = ARGV.dup
delegation_only = command.first == "--delegation-only"
command.shift if delegation_only
command.shift if command.first == "--"
abort "Usage: ruby test/http/agent_runs_http_test.rb [--delegation-only] -- /absolute/host [args]" if command.empty?
command[0] = File.expand_path(command[0])
Dir.mktmpdir("tnext-agent-http-") { |root| AgentRunsHttpTest.new(command, root).run } unless delegation_only
Dir.mktmpdir("tnext-delegation-http-") { |root| AgentRunsHttpTest.new(command, root).run_delegation }
