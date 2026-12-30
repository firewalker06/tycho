# frozen_string_literal: true

require "tmpdir"
require_relative "../../app/agent_runs"
require_relative "../support/assertions"
require_relative "../support/local_state"

include Assertions

Dir.mktmpdir("tnext-disconnect-") do |root|
  ENV.update("HOME" => root, "TYCHO_CONFIG_PATH" => File.join(root, "hq.yml"),
             "TYCHO_HOOKS_PATH" => File.join(root, "hooks.yml"))
  state = TnextStateFixture.open(root)
  runs = TnextAgentRuns.new(root, "", [])
  projects = [{ "key" => "fixture", "name" => "Fixture", "path" => root }]
  request = lambda do |method, path, body|
    status, response = runs.dispatch(method, path, body, projects, {})
    assert((200..299).cover?(status), "#{method} #{path}: #{response.inspect}")
    response
  end
  create = lambda do |name, parent = nil|
    request.call("POST", "/agents", { "project_key" => "fixture", "name" => name, "prompt" => name,
      "start" => false, "parent_agent_key" => parent }).fetch("agent").fetch("key")
  end
  parent = create.call("Parent")
  child = create.call("Child", parent)
  sibling = create.call("Sibling", parent)
  report = lambda do |key, id|
    record = state.read("agent", key)
    edge = record.fetch("delegation_edge")
    payload = edge.slice("ownership_generation", "connection_generation", "parent_key").merge(
      "relationship_id" => edge.fetch("id"), "child_key" => key, "report_id" => id,
      "summary" => id, "finished_at" => Time.now.utc.iso8601)
    (record["delegation_outbox"] ||= []) << payload
    state.save_agent(record)
  end
  connect = lambda do |connected, changed, suppressed, cancelled|
    reply = request.call("PATCH", "/agents/#{child}/delegation", { "connected" => connected })
    equal([changed, suppressed, cancelled], [reply.dig("relationship", "changed"),
      reply.fetch("suppressed_reports"), reply.fetch("cancelled_resumes")])
  end

  # Keep a busy parent while the dispatcher moves reports from child to parent.
  busy = state.read("agent", parent)
  busy["phase"] = "running"
  state.save_agent(busy)
  lock = File.join(root, "agent-runs", parent, "run.lock")
  Dir.mkdir(File.dirname(lock))
  File.open(lock, "w") do |worker_lock|
    worker_lock.flock(File::LOCK_EX)
    report.call(child, "before-delivery")
    connect.call(false, true, 1, 0)
    equal([], state.read("agent", child).fetch("delegation_outbox"))
    connect.call(false, false, 0, 0)
    connect.call(true, true, 0, 0)

    report.call(child, "after-delivery")
    runs.dispatch_delegated_reports(projects)
    connect.call(false, true, 0, 1)
    connect.call(true, true, 0, 0)

    idle = state.read("agent", parent)
    idle["phase"] = "idle"
    state.save_agent(idle)
    runs.dispatch_delegated_reports(projects)
    runs.dispatch_ready_queues(projects)
    equal(0, state.read("agent", parent).fetch("run_count"))
    idle["phase"] = "running"
    state.save_agent(idle)

    report.call(child, "mixed-queued")
    report.call(sibling, "sibling-queued")
    runs.dispatch_delegated_reports(projects)
    # Simulate an earlier ownership change that the queue clock has yet to prune.
    stale = state.read("agent", sibling)
    stale.fetch("delegation_edge")["ownership_generation"] += 1
    state.save_agent(stale)
    request.call("POST", "/agents/#{parent}/messages", { "prompt" => "Unrelated", "start" => false,
      "client_request_id" => "client-unrelated-prompt" })
    report.call(child, "mixed-outbox-1")
    report.call(child, "mixed-outbox-2")
    connect.call(false, true, 2, 1)
    connect.call(false, false, 0, 0)
    connect.call(true, true, 0, 0)
    runs.dispatch_delegated_reports(projects)
    report.call(child, "fresh-after-reconnect")
    runs.dispatch_delegated_reports(projects)
    entries = state.read("agent", parent).fetch("queue_entries")
    equal({ "after-delivery" => "removed", "mixed-queued" => "removed", "sibling-queued" => "queued",
            "client-unrelated-prompt" => "queued", "fresh-after-reconnect" => "queued" },
          entries.to_h { |entry| entry.values_at("client_request_id", "state") })
  end
end

puts "PASS disconnect counts outbox reports and pending parent resumes separately"
