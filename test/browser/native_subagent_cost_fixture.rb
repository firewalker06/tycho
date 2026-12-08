# frozen_string_literal: true

require_relative "../../lib/hq/domain/managed_agent"

module NativeSubagentCostFixture
  module_function

  def build(root, workspace)
    FileUtils.mkdir_p(File.join(root, "agents"))
    log_path = File.join(root, "agents", "native-cost.raw.log")
    agent = HQ::ManagedAgent.new(
      key: "web-agent-native-cost", name: "Native subagent cost", project_key: "web", template_key: "custom",
      workspace:, prompt: "Synthetic fixture", agent: "claude", log_path:
    )
    HQ::AgentMemory.new(agent).append_run_summary!(
      summary: "Historical saved estimate.", status: "success", created_at: Time.utc(2026, 10, 27),
      metadata: { "summary_id" => "legacy-native-cost", "run_id" => "legacy-native-cost", "run_number" => 0,
                  "cost_snapshot" => { "amount_usd" => 458.58, "coverage" => "partial" } }
    )
    cases = [
      ["native", true, 1.25], ["ordinary", false, 1.25], ["managed", false, 1.25],
      ["native-missing", true, nil], ["native-zero", true, 0.0], ["ordinary-missing", false, nil]
    ]
    cases.each_with_index do |(name, native, cost), index|
      started_at = Time.utc(2026, 10, 28, 10, index * 5)
      offset = File.exist?(log_path) ? File.size(log_path) : 0
      tool = native ? "Agent" : "Bash"
      input = native ? { "subagent_type" => "Explore", "description" => "Check tests" } :
                       { "command" => name == "managed" ? "tycho agent create web --parent-agent fixture-parent" : "echo ordinary" }
      events = [
        { "type" => "system", "subtype" => "init", "claude_code_version" => "2.1.276" },
        { "type" => "assistant", "message" => { "content" => [
          { "type" => "tool_use", "name" => tool, "id" => "tool-#{index}", "input" => input }
        ] } },
        { "type" => "result", "usage" => { "input_tokens" => 100, "output_tokens" => 20 }, "total_cost_usd" => cost }
      ]
      File.open(log_path, "a") do |file|
        file.puts "=== [#{started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ==="
        events.each { |event| file.puts JSON.generate(event) }
      end
      run = HQ::ManagedAgent::AgentRun.new(
        run_id: "native-cost-#{name}", started_at:, finished_at: started_at + 10, status: "success", exit_code: 0,
        agent: "claude", log_path:, log_start_offset: offset, session_id: "session-#{name}", command: "claude -p",
        delegation_owner: name == "managed" ? "parent" : nil
      )
      data = agent.to_hash.merge("started_at" => started_at.iso8601, "finished_at" => run.finished_at.iso8601,
                                 "session_id" => run.session_id, "last_exit_code" => 0)
      agent = HQ::ManagedAgent.from_hash(JSON.parse(JSON.generate(data)))
      agent.summary = native ? "The run used a built-in subagent to check the tests." : "The run completed its checks."
      agent.structured_result = { "status" => "success", "summary" => agent.summary, "summary_id" => "native-cost-#{name}",
                                  "native_subagents_detected" => !native }
      agent.runs << run
      agent.send(:capture_run_memory!, run)
    end
    agent
  end
end

if $PROGRAM_NAME == __FILE__
  root = ENV.fetch("TYCHO_LOGS_ROOT")
  agent = NativeSubagentCostFixture.build(root, ARGV.fetch(0))
  File.write(File.join(root, "managed_agents.json"), JSON.generate([agent.to_hash]))
end
