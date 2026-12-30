# frozen_string_literal: true

require_relative "../support/provider_host"
require_relative "../support/assertions"
include Assertions
include TestWait

def child_run(host, parent, prompt)
  child = host.request("/agents", {project_key: "fixture", agent: "codex", name: "Child", start: true,
    model: "fixture-model", sandbox_mode: "read-only", prompt: prompt, parent_agent_key: parent.fetch("key"),
    client_request_id: SecureRandom.uuid}).fetch("agent")
  host.terminal(child)
end

def parent_report(store, parent, child)
  wait_for("parent callback for #{child.fetch('current_run_id')}") do
    entries = store.read("agent", parent.fetch("key")).fetch("queue_entries", [])
    entry = entries.find do |item|
      item["source"] == "delegation_callback" && item.dig("structured_payload", "run_id") == child.fetch("current_run_id")
    end
    entry && entry.fetch("structured_payload")
  end
end

def recovery_fields(child)
  {"type" => "sleep_circuit_breaker", "incident_id" => child.fetch("current_run_id"),
    "expected_safety_behavior" => true, "cancels_on" => %w[manual_prompt ownership_change]}
end

Dir.mktmpdir("tnext-delegated-wait-") do |dir|
  ProviderHost.open(dir, ARGV) do |host|
    host.env["PROVIDER_WAIT_AGAIN"] = "1"
    host.start
    store = TnextStateFixture.open(host.state)
    parent = host.create(start: false)
    child = child_run(host, parent, "wait-recovery")
    equal("stopped", child["status"])
    report = parent_report(store, parent, child)
    host.stop
    record = store.read("agent", child.fetch("key"))
    retry_entry = record.fetch("queue_entries").find { |item| item["source"] == "sleep_circuit_breaker_recovery" }
    equal(recovery_fields(child).merge("state" => "scheduled", "parent_action" => "none",
      "scheduled_at" => retry_entry.fetch("accepted_at"), "not_before" => retry_entry.fetch("not_before"),
      "delay_seconds" => 60), report.fetch("recovery"))
    retry_entry["not_before"] = Time.now.utc.iso8601(6)
    store.save_agent(record)
    host.start

    repeated = host.terminal(child, 2)
    equal("stopped", repeated["status"])
    equal(recovery_fields(repeated).merge("state" => "suppressed", "parent_action" => "required",
      "reason" => "recovery_loop"), parent_report(store, parent, repeated).fetch("recovery"))
    entries = store.read("agent", child.fetch("key")).fetch("queue_entries")
    equal(1, entries.count { |item| item["source"] == "sleep_circuit_breaker_recovery" })

    blocked = child_run(host, parent, "wait-recovery missing-session")
    equal("stopped", blocked["status"])
    equal(recovery_fields(blocked).merge("state" => "not_scheduled", "parent_action" => "required",
      "reason" => "session_unavailable"), parent_report(store, parent, blocked).fetch("recovery"))

    ordinary = child_run(host, parent, "Finish normally")
    equal("succeeded", ordinary["status"])
    assert(!parent_report(store, parent, ordinary).key?("recovery"))
  end
end
puts "PASS parent queue reports for scheduled, repeated, blocked and ordinary runs"
