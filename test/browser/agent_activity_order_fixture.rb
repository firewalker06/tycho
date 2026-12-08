# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "../../lib/hq/remote_server"

registry = HQ::Registry.new
store = HQ::AgentStore.new(registry.projects)
case ARGV.fetch(0)
when "serve"
  HQ::RemoteServer.new(token: "", registry:, port: Integer(ARGV.fetch(1))).start
when "start"
  pid = Process.spawn(RbConfig.ruby, "-e", "sleep 120", pgroup: true, out: File::NULL, err: File::NULL)
  now = Time.now
  agents, = store.read_snapshot
  previous = agents.find { |agent| agent.key == "runner" }
  workspace = registry.projects.first.path
  FileUtils.mkdir_p(workspace)
  FileUtils.mkdir_p(HQ::AGENT_LOGS_DIR)
  log_path = File.join(HQ::AGENT_LOGS_DIR, "runner.raw.log")
  run = HQ::ManagedAgent::AgentRun.new(started_at: now, status: "running", log_path:)
  runner = HQ::ManagedAgent.new(
    key: "runner", name: "Runner fixture", project_key: "web", template_key: "custom", workspace:,
    agent: "codex", prompt: "Detail-only fixture prompt", pid:, started_at: now, log_path:,
    runs: Array(previous&.runs) + [run]
  )
  store.save([runner])
  puts JSON.generate(pid:)
when "stop"
  agent = store.stop_agent!("runner")
  abort "Fixture runner is still active" if agent.running?
end
