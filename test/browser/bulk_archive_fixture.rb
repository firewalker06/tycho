# frozen_string_literal: true

require_relative "../../lib/hq/domain/agent_store"
require_relative "../../lib/hq/registry"

raise "Temporary smoke store required" unless HQ::AGENTS_FILE.include?("tycho-remote-ui-smoke")
registry = HQ::Registry.new(path: ENV.fetch("TYCHO_CONFIG_PATH"), system_prompts_path: ENV.fetch("TYCHO_SYSTEM_PROMPTS_PATH"))
store = HQ::AgentStore.new(registry.projects)
store.mutate(dispatch_prompt_queues: false) do |agents, _events|
  agent = agents.find { |candidate| candidate.key == ARGV.fetch(0) } || raise("Fixture agent missing")
  run = HQ::ManagedAgent::AgentRun.new(started_at: Time.now - 2, finished_at: Time.now - 1,
                                     status: "input_required", log_path: agent.raw_log_path)
  agent.runs << run
  agent.structured_result = {
    "status" => "input_required", "summary" => "Synthetic archive question",
    "inquiry" => { "message" => "Keep this question?", "fields" => [{ "key" => "answer", "label" => "Answer", "input_type" => "text" }] }
  }
end
