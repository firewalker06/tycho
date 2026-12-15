# frozen_string_literal: true
require_relative "../../lib/hq/domain/agent_store"
require_relative "../../lib/hq/registry"
registry = HQ::Registry.new(path: ENV.fetch("TYCHO_CONFIG_PATH"), system_prompts_path: ENV.fetch("TYCHO_SYSTEM_PROMPTS_PATH"))
store = HQ::AgentStore.new(registry.projects)
raise "Temporary smoke store required" unless HQ::AGENTS_FILE.include?("tycho-remote-ui-smoke")
store.mutate(dispatch_prompt_queues: false) do |agents, _events|
  agent = agents.find { |a| a.key == ARGV.fetch(0) } || raise("Synthetic parent missing")
  agent.instance_variable_set(:@agent, "synthetic-claude")
  agent.instance_variable_set(:@model, "synthetic-model")
  agent.instance_variable_set(:@reasoning_effort, "medium")
  run = HQ::ManagedAgent::AgentRun.new(started_at: Time.now - 2, finished_at: Time.now - 1, status: "input_required", log_path: agent.raw_log_path)
  agent.runs << run
  question = { "message" => "Synthetic pending question", "fields" => [{ "key" => "choice", "label" => "Choice", "input_type" => "text", "required" => true }] }
  agent.structured_result = { "status" => "input_required", "summary" => "Synthetic inquiry", "inquiry" => question }
  id = agent.send(:inquiry_identity, question, run:)
  HQ::AgentMemory.new(agent).append_inquiry_request!(question, created_at: run.finished_at, inquiry_id: id)
  2.times { |i| agent.enqueue_prompt!(prompt: "Synthetic callback #{i}", source: "delegation_callback") }
end
