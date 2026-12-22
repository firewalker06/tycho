# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require "shellwords"
require "tmpdir"
require_relative "../../app/agent_runs"
require_relative "../../app/schedule_daemon"
require_relative "../support/assertions"
require_relative "../support/local_state"

include Assertions

AGENT_KEY = "fixture-agent-0123456789abcdef01234567"
RUN_ID = "01234567-89ab-4def-8123-456789abcdef"

class InterruptedWrite < StandardError; end

def interrupt_write
  yield
  raise "The operation did not reach the interruption point"
rescue InterruptedWrite
  nil
end

def attachment_recovery
  Dir.mktmpdir("tnext-upload-recovery-") do |root|
    state = TnextStateFixture.open(root)
    runs = TnextAgentRuns.new(root, "", [])
    projects = [{ "key" => "fixture", "path" => root }]
    agent = { "key" => AGENT_KEY, "project_key" => "fixture", "workspace" => root,
              "phase" => "idle", "revision" => 1 }
    entry = { "id" => "fixture-entry", "source" => "user", "state" => "completed" }
    entry["message_uploads"] = runs.attachments.store_uploads(agent, entry["id"], [["proof.txt", "proof"], ["retry.txt", "retry"]])
    agent["queue_entries"] = [entry]
    state.save_agent(agent)
    first, second = runs.attachments.uploads(agent, entry)
    first_id = first.fetch("id")
    second_id = second.fetch("id")

    runs.instance_variable_get(:@state).define_singleton_method(:commit_write) do |transaction|
      raise InterruptedWrite if transaction

      super(transaction)
    end
    interrupt_write { runs.remove_attachment(first_id, projects) }
    reopened = TnextAgentRuns.new(root, "", [])
    assert(reopened.attachment_data(first_id, projects), "The uncommitted removal must roll back")
    equal("proof", File.binread(first.fetch("path")))
    equal(nil, state.read("attachment-cleanup", first_id))

    reopened.attachments.define_singleton_method(:finish_removal) do |_intent|
      raise InterruptedWrite
    end
    interrupt_write { reopened.remove_attachment(first_id, projects) }
    interrupt_write { reopened.remove_attachment(second_id, projects) }
    equal(nil, reopened.attachment_data(first_id, projects))
    equal("proof", File.binread(first.fetch("path")))
    File.unlink(second.fetch("path"))

    restarted = TnextAgentRuns.new(root, "", [])
    2.times { restarted.resume_pending }
    assert(!File.exist?(first.fetch("path")), "Startup must finish the committed removal")
    equal(nil, restarted.attachment_data(first_id, projects))
    equal([], state.all("attachment-cleanup"))
  end
end

# The inquiry fixture asks a question on the first run and accepts the answer when it resumes.
class InquiryStore
  attr_reader :key, :runs

  def initialize(root)
    @root = root
    @workspace = File.join(root, "workspace")
    Dir.mkdir(@workspace)
    @projects = [{ "key" => "fixture", "name" => "Fixture", "path" => @workspace }]
    @state = TnextStateFixture.open(root)
    @state.write("settings", "catalog", { "projects" => @projects })
    @codex = File.join(root, "codex")
    provider = File.expand_path("../fixtures/inquiry_codex.rb", __dir__)
    File.write(@codex, "#!/bin/sh\nexec #{Shellwords.join([RbConfig.ruby, provider])} \"$@\"\n")
    File.chmod(0o700, @codex)
    @worker = [RbConfig.ruby, File.expand_path("../../app/server.rb", __dir__)]
    ENV.update("TNEXT_STATE_DIR" => root, "TNEXT_CODEX" => @codex)
    reopen
    created = request("POST", "/agents", { "project_key" => "fixture", "name" => "Inquiry fixture", "agent" => "codex",
                                           "prompt" => "Ask the fixture question", "start" => true }, 201)
    @key = created.fetch("agent").fetch("key")
    settle(1)
  end

  # Follow the host startup order.
  def reopen
    @runs = TnextAgentRuns.new(@root, @codex, @worker)
    @runs.result_schema.prepare
    @runs.resume_pending
  end

  def request(method, path, body = {}, expected = 200)
    status, payload = @runs.dispatch(method, path, body, @projects, {})
    assert(status == expected, "#{method} #{path} returned #{status}: #{payload['error']}")
    payload
  end

  def agent
    request("GET", "/agents/#{@key}").fetch("agent")
  end

  def record
    @state.read("agent", @key)
  end

  def answers
    record.fetch("queue_entries").select { |entry| entry["source"] == "inquiry_answer" }
  end

  def launches
    File.readlines(File.join(@workspace, "inquiry-launches.jsonl")).map { |line| JSON.parse(line) }
  end

  def imported_files
    Dir.glob(File.join(@root, "agent-runs", "**", "inquiry-files", "*"))
  end

  # The worker holds the run lock until it has saved the result and its log.
  def settle(count)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    lock = File.join(@root, "agent-runs", @key, "run.lock")
    until agent.values_at("run_count", "running") == [count, false] &&
          TnextAgentRunPlatform.lock(lock, File::LOCK_EX | File::LOCK_NB) { true }
      assert(Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline, "Run #{count} did not finish")
      sleep 0.05
    end
  end
end

def inquiry_answer_recovery
  saved_env = ENV.to_h.slice("TNEXT_STATE_DIR", "TNEXT_CODEX")
  Dir.mktmpdir("tnext-inquiry-recovery-") do |root|
    store = InquiryStore.new(File.realpath(root))
    path = "/agents/#{store.key}"
    opened = store.agent
    inquiry = opened.fetch("latest_inquiry")
    queued = ["First queued instruction", "Second queued instruction"].map do |prompt|
      store.request("POST", "#{path}/messages", { "prompt" => prompt, "start" => false }, 202).dig("queue_entry", "id")
    end
    answer = { "title" => "Atlas", "notes" => "Synthetic notes", "ratio" => 1.25, "count" => 1, "allowed" => false,
               "city" => "Jakarta", "regions" => ["Tokyo"] }
    body = { "client_request_id" => SecureRandom.uuid, "response_mode" => "answer_receipt", "start" => true,
             "expected_server_id" => opened.fetch("inquiry_server_id"), "intent_created_at" => Time.now.utc.iso8601,
             "answer" => JSON.generate(answer),
             "attachments" => [{ "filename" => "proof.txt", "content_base64" => ["Synthetic proof"].pack("m0") }] }
    answer_path = "#{path}/inquiries/#{inquiry.fetch('id')}/answer"
    before = store.record

    staged = nil
    store.runs.instance_variable_get(:@state).define_singleton_method(:commit_write) do |transaction|
      staged = read("agent", store.key).fetch("queue_entries").last if transaction
      raise InterruptedWrite if staged && staged["source"] == "inquiry_answer"

      super(transaction)
    end
    interrupt_write { store.request("POST", answer_path, body) }
    equal([body["client_request_id"], 1], [staged["client_request_id"], staged["inquiry_attachments"].length])

    store.reopen
    equal(before, store.record)
    equal(inquiry, store.agent["latest_inquiry"])
    equal(queued, store.record.fetch("queue_entries").map { |entry| entry["id"] })
    equal([1, []], [store.launches.length, store.imported_files])

    accepted = store.request("POST", answer_path, body).fetch("answer_receipt")
    equal([true, false, "started"], accepted.values_at("accepted", "replayed", "start_result"))
    store.settle(2)
    check_delivery = lambda do
      equal([accepted["run_id"]], store.answers.map { |entry| entry["run_id"] })
      equal(2, store.launches.length)
      equal(["Synthetic proof"], store.imported_files.map { |file| File.read(file) })
    end
    check_delivery.call
    resumed = store.launches.last
    equal([true, 1], [resumed["resume"], resumed["input"].scan("Synthetic notes").length])
    positions = ["First queued instruction", "Second queued instruction"].map { |prompt| resumed["input"].index(prompt) }
    assert(positions.all? && positions == positions.sort, "The queued messages must keep their order: #{positions}")

    delivered = store.record
    replay = store.request("POST", answer_path, body).fetch("answer_receipt")
    equal(accepted.merge("replayed" => true), replay)
    changed = body.merge("answer" => JSON.generate(answer.merge("title" => "Other")))
    conflict = store.request("POST", answer_path, changed, 409)
    equal("This request ID belongs to a different answer", conflict["error"])
    check_delivery.call
    equal(delivered, store.record)
  end
ensure
  %w[TNEXT_STATE_DIR TNEXT_CODEX].each { |name| ENV[name] = saved_env[name] }
end

def log_recovery
  Dir.mktmpdir("tnext-log-recovery-") do |root|
    state = TnextStateFixture.open(root)
    record = { "key" => AGENT_KEY, "phase" => "finished", "current_run_id" => RUN_ID, "revision" => 1 }
    state.save_agent(record)
    worker = File.join(root, "agent-runs", AGENT_KEY, "#{RUN_ID}-worker.log")
    FileUtils.mkdir_p(File.dirname(worker))
    File.write(worker, "Terminal worker output\n")
    logs = TnextStateLogs.new(root)
    runs = TnextAgentRuns.new(root, "", [])
    2.times { runs.resume_pending }
    equal(["Terminal worker output\n"], log_contents(logs, worker))
    assert(!File.exist?(worker), "The committed worker spool can be deleted")

    daemon = TnextScheduleDaemon.new(root, [])
    generation = "a" * 32
    scheduler = File.join(root, "scheduler-#{generation}.log")
    daemon_state = { "generation" => generation, "requested" => true, "pid" => nil }
    state.write("scheduler", "daemon", daemon_state)
    first_offset = nil
    File.open(scheduler, "wb") do |output|
      output.write("Before PID publication\n")
      output.flush
      daemon.recover_logs
      assert(File.exist?(scheduler), "Startup must retain an open spool before the PID is published")
      first_offset = logs.offset(scheduler)
      state.write("scheduler", "daemon", daemon_state.merge("pid" => Process.pid))
      output.write("Before worker lock\n")
      output.flush
      daemon.recover_logs
      assert(File.exist?(scheduler), "Startup must retain the live worker's spool")
      output.write("After worker lock\n")
    end
    child = Process.spawn(RbConfig.ruby, "-e", "exit 0")
    Process.wait(child)
    state.write("scheduler", "daemon", daemon_state.merge("pid" => child))
    2.times { daemon.recover_logs }
    equal("Before PID publication\nBefore worker lock\nAfter worker lock\n", log_contents(logs, scheduler).join)
    captured = []
    logs.each_chunk(scheduler, first_offset) { |chunk| captured << chunk }
    equal(["Before PID publication\n"], captured)
    assert(!File.exist?(scheduler), "Startup can delete a confirmed exited worker's spool")
  end
end

def log_contents(logs, path)
  chunks = []
  logs.each_chunk(path) { |chunk| chunks << chunk }
  chunks
end

def worker_relaunch_logs
  %w[pending claimed].each do |phase|
    Dir.mktmpdir("tnext-worker-relaunch-") do |root|
      state = TnextStateFixture.open(root)
      state.save_agent({ "key" => AGENT_KEY, "project_key" => "fixture", "phase" => phase,
                         "current_run_id" => RUN_ID, "revision" => 1, "workspace" => root })
      path = File.join(root, "agent-runs", AGENT_KEY, "#{RUN_ID}-worker.log")
      FileUtils.mkdir_p(File.dirname(path))
      logs = TnextStateLogs.new(root)
      File.binwrite(path, "Earlier output\n")
      logs.capture(path) if phase == "claimed"
      File.open(path, "ab") { |file| file.write("After the last capture\n") }
      child = <<~'RUBY'
        STDOUT.binmode
        STDERR.binmode
        STDOUT.sync = true
        puts "New stdout"
        warn "New stderr"
      RUBY
      command = [RbConfig.ruby, "-e", child, "--"]
      runs = TnextAgentRuns.new(root, "", command)
      runs.resume_pending
      projects = [{ "key" => "fixture", "path" => root }]
      2.times { runs.dispatch_ready_queues(projects) } if phase == "claimed"

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      until File.binread(path).end_with?("New stderr\n")
        assert(Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline, "Worker did not relaunch from #{phase}")
        sleep 0.01
      end

      earlier = "Earlier output\nAfter the last capture\n"
      equal(RUN_ID, state.read("agent", AGENT_KEY).fetch("current_run_id"))
      equal(earlier, log_contents(logs, path).join)
      logs.capture(path, finished: true)
      equal(earlier + "New stdout\nNew stderr\n", log_contents(logs, path).join)
    end
  end
end

def due_schedules
  Dir.mktmpdir("tnext-due-schedules-") do |root|
    state = TnextStateFixture.open(root)
    future = { "next_due_at" => "2026-12-18T12:00:00Z", "last_status" => "succeeded" }
    state.save_schedule(future.merge("key" => "plain"))
    state.save_schedule(future.merge("key" => "settled", "active_dispatches" => []))
    state.save_schedule(future.merge("key" => "active", "active_dispatches" => [{ "run_id" => RUN_ID }]))
    equal(["active"], state.due_schedules("2026-12-18T11:59:59.999999Z").map { |item| item.fetch("key") })
    equal(%w[active plain settled], state.due_schedules("2026-12-18T12:00:00.000000Z").map { |item| item.fetch("key") })
  end
end

def active_conversation_pages
  Dir.mktmpdir("tnext-live-pages-") do |root|
    state = TnextStateFixture.open(root)
    runs = TnextAgentRuns.new(root, "", [])
    history = Array.new(2_000) do |index|
      { "kind" => "message", "role" => "assistant", "content" => "Saved output #{index}" }
    end
    record = {
      "key" => AGENT_KEY, "project_key" => "fixture", "phase" => "running", "revision" => 1,
      "current_run_id" => RUN_ID, "run_prompt" => "Live input",
      "history" => [{ "current_run_id" => "old", "finished_at" => "2026-12-17T09:00:00Z", "transcript" => history }]
    }
    state.save_agent(record)
    events = File.join(root, "agent-runs", AGENT_KEY, RUN_ID, "events.jsonl")
    FileUtils.mkdir_p(File.dirname(events))
    append_event(events, "First live output")
    projections = []
    runs.define_singleton_method(:run_blocks) do |*arguments|
      projections << :built
      super(*arguments)
    end

    newest = runs.send(:conversation, record, { "limit" => "10" })
    old_query = { "before" => "1000", "limit" => "10" }
    older = runs.send(:conversation, record, old_query)
    equal(10, older.fetch("conversation").length)
    equal(newest.fetch("conversation_digest"), older.fetch("conversation_digest"))
    equal([:built], projections)
    equal("First live output", newest.fetch("conversation").last.fetch("content"))

    append_event(events, "Another live output")
    updated = runs.send(:conversation, record, { "limit" => "10" })
    equal(newest.fetch("conversation_block_count") + 1, updated.fetch("conversation_block_count"))
    equal("Another live output", updated.fetch("conversation").last.fetch("content"))
    assert(updated.fetch("conversation_digest") != newest.fetch("conversation_digest"), "New output must change the digest")
    later = runs.send(:conversation, record, old_query)
    equal(updated.fetch("conversation_digest"), later.fetch("conversation_digest"))
    equal(older.fetch("conversation_window_start") + 1, later.fetch("conversation_window_start"))
    equal(%i[built built], projections)
  end
end

def append_event(path, content)
  File.open(path, "ab") do |file|
    file.puts(JSON.generate("type" => "item.completed", "item" => { "id" => content, "type" => "agent_message", "text" => content }))
  end
end

attachment_recovery
inquiry_answer_recovery
log_recovery
worker_relaunch_logs
due_schedules
active_conversation_pages
puts "PASS SQLite attachment, inquiry answer, spool, due schedule, and active conversation recovery"
