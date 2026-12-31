# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require_relative "../../app/agent_runs"
require_relative "../../app/notification_records"
require_relative "../../app/push_routes"
require_relative "../../app/remote_ui"
require_relative "../support/local_state"
require_relative "../support/assertions"

include Assertions
Dir.mktmpdir do |root|
  state = TnextStateFixture.open(root)
  path = File.join(root, "catalog.json")
  projects = [{ "key" => "fixture", "path" => root }]
  TnextProjectCatalog.write(path, { "projects" => projects })
  runs = TnextAgentRuns.new(root, "", [])
  notifications = TnextNotificationRecords.new(root, runs, path)
  agent = { "key" => "fixture-agent-#{SecureRandom.hex(12)}", "project_key" => "fixture",
            "workspace" => root, "name" => "Fixture", "agent" => "codex", "run_count" => 1,
            "current_run_id" => SecureRandom.uuid, "phase" => "finished", "result" => "input_required",
            "run_queue_batch_id" => "batch" }
  agent["inquiry"] = { "id" => agent["current_run_id"], "message" => "Continue?", "fields" => [] }
  state.save_agent(agent)
  poll = -> { notifications.automatic_messages.map(&:first) }
  equal([["Input needed", false]], poll.call.map { |p| p.values_at("title", "silent") })
  equal([], poll.call)
  agent.delete("inquiry")
  agent.merge!("result" => "success", "current_run_id" => SecureRandom.uuid)
  edge = runs.send(:new_delegation, "parent", "agent_created", Time.now.utc.iso8601)
  agent.merge!("delegation_edge" => edge.dup, "run_delegation" => edge)
  state.save_agent(agent)
  equal(0, notifications.unread_count)
  equal([], poll.call)
  agent["delegation_edge"]["ownership_generation"] += 1
  state.save_agent(agent)
  equal(1, notifications.unread_count)
  agent["delegation_edge"]["owner"] = "user"
  state.save_agent(agent)
  equal(1, notifications.unread_count)
  equal([["Done", true]], poll.call.map { |p| p.values_at("title", "silent") })
  agent["result"] = "no_action_needed"
  state.save_agent(agent)
  equal(0, notifications.unread_count)
  equal([], poll.call)

  # Finishing the first batch while the next is ready must keep the intermediate turn quiet.
  agent["current_run_id"] = SecureRandom.uuid
  agent["run_count"] += 1
  agent["queue_entries"] = %w[first last].map { |id| { "id" => id, "state" => "queued", "prompt" => "Continue" } }
  runs.send(:finish, agent, "success", "Part one")
  equal(0, notifications.unread_count)
  equal([], poll.call)

  runs.send(:change_queue_entry, agent, "DELETE", "first", {})
  state.save_agent(agent)
  equal(0, notifications.unread_count)
  equal([], poll.call)
  runs.send(:change_queue_entry, agent, "DELETE", "last", {})
  state.save_agent(agent)
  equal(1, notifications.unread_count)
  equal([["Done", true, 1]], poll.call.map { |p| p.values_at("title", "silent", "badge_count") })
  notifications = TnextNotificationRecords.new(root, runs, path)
  equal([], poll.call)

  entry = { "id" => "entry", "batch_id" => "batch", "state" => "failed", "prompt" => "Run", "source" => "user" }
  agent.merge!("result" => "failed", "queue_entries" => [entry], "queue_batches" => [{ "id" => "batch", "entry_ids" => ["entry"] }])
  agent.delete("queue_resume_pending")
  second = entry.merge("id" => "second")
  agent["queue_entries"] << second
  agent["queue_batches"].first["entry_ids"] << second["id"]
  2.times do |attempt|
    agent["run_count"] += 1
    entry["run_id"] = agent["current_run_id"] = SecureRandom.uuid
    state.save_agent(agent)
    equal(["Queue processing failed"], poll.call.map { |p| p["title"] })
    if attempt.zero?
      # A host upgrade must preserve the destination from the older ID format.
      rows = notifications.rows
      saved = rows.values.find { |row| row["kind"] == "queue_process_failed" }
      legacy_id = Digest::SHA256.hexdigest(["queue-failure", agent["key"], "batch", "entry", "second", entry["run_id"]].join(":"))
      rows.delete(saved.fetch("id"))
      saved.merge!("id" => legacy_id, "url" => "/#notification/#{legacy_id}")
      notifications.write(rows.merge(legacy_id => saved))
      runs.send(:set_queue_disposition, agent, second, "completed")
      state.save_agent(agent)
    end
    notifications = TnextNotificationRecords.new(root, runs, path)
    equal([], poll.call)
  end
  retained = notifications.list.select { |row| row["kind"] == "queue_process_failed" }
  equal(2, retained.size)
  assert(retained.any? { |row| row["queue_entry_ids"].sort == %w[entry second] })
  equal(1, retained.count { |row| row["resolved_at"] })
  runs.send(:recover_queue_entry, agent, "discard", { "reason" => "Handled" })
  state.save_agent(agent)
  equal([], poll.call)
  assert(notifications.list.select { |row| row["kind"] == "queue_process_failed" }.all? { |row| row["resolved_at"] && row["detail"] })
end
puts "PASS operator notification eligibility and queue failure history"

Dir.mktmpdir("notification-attachments") do |root|
  state = TnextStateFixture.open(root)
  path = File.join(root, "catalog.json")
  TnextProjectCatalog.write(path, { "projects" => [{ "key" => "fixture", "path" => root }] })
  File.write(File.join(root, "report.txt"), "Retained report\n")
  details = { "attachments" => [{ "type" => "file", "path" => "report.txt" }] }
  agent = { "key" => "fixture-agent-#{SecureRandom.hex(12)}", "project_key" => "fixture",
            "workspace" => root, "name" => "Report", "agent" => "codex", "run_count" => 2,
            "current_run_id" => SecureRandom.uuid, "session_id" => "current-session",
            "phase" => "finished", "result" => "success", "summary" => "Report ready",
            "result_details" => details,
            "history" => [{ "current_run_id" => SecureRandom.uuid, "session_id" => "old-session",
                            "result_details" => details }] }
  state.save_agent(agent)
  archived = agent.merge("key" => "fixture-agent-#{SecureRandom.hex(12)}", "archived" => true,
                         "session_id" => "archived-session", "history" => [])
  state.save_agent(archived)
  state.save_agent(agent.merge("key" => "fixture-agent-#{SecureRandom.hex(12)}", "project_key" => "hidden"))
  native = agent.merge("key" => "fixture-agent-#{SecureRandom.hex(12)}", "phase" => "running",
                       "current_run_id" => SecureRandom.uuid, "session_id" => nil, "history" => [])
  state.save_agent(native)
  events = File.join(root, "agent-runs", native["key"], native["current_run_id"], "events.jsonl")
  FileUtils.mkdir_p(File.dirname(events))
  File.write(events, JSON.generate({ "type" => "thread.started", "thread_id" => "native-session" }) + "\n")
  calls = []
  trace = TracePoint.new(:call) do |event|
    if (event.defined_class == TnextAttachments && event.method_id == :index) ||
        (event.defined_class == TnextWorkspaceFiles && %i[read_file reject_secret].include?(event.method_id))
      calls << event.method_id
    end
  end
  trace.enable do
    2.times do |restart|
      runs = TnextAgentRuns.new(root, "", [])
      notifications = TnextNotificationRecords.new(root, runs, path)
      messages = notifications.automatic_messages.map(&:first)
      equal(restart.zero? ? ["Done"] : [], messages.map { |message| message["title"] })
      equal([], notifications.automatic_messages)
      equal(1, notifications.unread_count)
      equal(["active"], notifications.list.map { |record| record["target_state"] })
      preview = notifications.preview({ "session_id" => native["key"], "type" => "succeeded" })
      equal("native-session", preview.dig("agent", "session_id"))
      %w[current-session old-session archived-session].each do |session|
        preview = notifications.preview({ "session_id" => session, "type" => "succeeded" })
        expected = session == "archived-session" ? archived : agent
        equal(expected["key"], preview.dig("agent", "key"))
        equal(session == "archived-session" ? "archived" : "active", preview.dig("agent", "target_state"))
      end
    end
  end
  equal(0, calls.length)
end
puts "PASS notification polling, listing and preview skip attachment indexing across restarts"
