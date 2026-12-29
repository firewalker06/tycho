# frozen_string_literal: true

require_relative "../support/local_state"

require "tmpdir"
require_relative "../../app/agent_runs"

# Exercise the Start dispatcher in process with saved records. No host or worker starts.
class InertStartFixture < TnextAgentRuns
  private

  def launch(_record)
    abort "A Start retry must not launch a worker"
  end
end

Dir.mktmpdir("tnext-start-retry-") do |state|
  runs = InertStartFixture.new(state, nil, [])
  store = TnextStateFixture.open(state)
  local_server = "fixture-server-a"
  foreign_server = "fixture-server-b"
  store.write("settings", "delegation-server", local_server)

  key = "fixture-agent-000000000000000000000001"
  parent = "fixture-agent-000000000000000000000002"
  projects = [{ "key" => "fixture", "path" => state }]
  store.save_agent({ "key" => parent, "project_key" => "fixture", "phase" => "idle" })
  saved = JSON.generate(
    "key" => key, "project_key" => "fixture", "phase" => "finished", "result" => "success",
    "prompt" => "Fixture prompt", "current_run_id" => "fixture-current-run", "run_count" => 2,
    "delegation_edge" => { "id" => "fixture-delegation", "parent_key" => parent, "owner" => "parent", "connected" => true },
    "history" => [{
      "current_run_id" => "fixture-start-run", "run_request_id" => "client-fixture-start",
      "run_prompt" => "Fixture prompt",
      "run_request_fingerprint" => Digest::SHA256.hexdigest(JSON.generate([true, "Fixture prompt", parent]))
    }]
  )
  store.save_agent(JSON.parse(saved))

  start = ->(body) { runs.dispatch("POST", "/agents/#{key}/start", body, projects, {}) }
  delegated = { "parent_agent_key" => parent, "parent_server_id" => local_server }
  [
    ["saved receipt", { "client_request_id" => "client-fixture-start" }, "fixture-start-run"],
    ["completed session", {}, "fixture-current-run"]
  ].each do |name, request, expected_run|
    valid = delegated.merge(request)
    status, reply = start.call(valid.merge("parent_server_id" => foreign_server))
    abort "#{name}: expected an identity conflict" unless
      [status, reply["error"]] == [409, "Delegation must stay on the same server"]
    abort "#{name}: identity conflict changed the saved record" unless JSON.generate(store.read("agent", key)) == saved
    puts "PASS #{name}: mismatched identity returns 409 and preserves state"

    status, reply = start.call(valid)
    abort "#{name}: expected the existing start result" unless
      [status, reply["run_id"], reply.dig("agent", "run_count")] == [200, expected_run, 2]
    abort "#{name}: valid retry changed the saved record" unless JSON.generate(store.read("agent", key)) == saved
    puts "PASS #{name}: valid retry returns 200 and preserves the run and state"
  end
end
