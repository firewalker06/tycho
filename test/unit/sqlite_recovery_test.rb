# frozen_string_literal: true

require "fileutils"
require "rbconfig"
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
log_recovery
worker_relaunch_logs
due_schedules
active_conversation_pages
puts "PASS SQLite attachment, spool, due schedule, and active conversation recovery"
