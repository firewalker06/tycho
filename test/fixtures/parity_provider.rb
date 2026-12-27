# frozen_string_literal: true

require "json"
require "securerandom"

module ParityProvider
  # These strings are tool records. Never execute them.
  COMPOUND_WAITS = ['if sleep 60; then echo ready; fi', 'echo "$(printf %s "$(sleep 60)")"',
    "cat <<EOF\n'$(sleep 60)'\nEOF"].freeze
  DATA_ONLY = ["pause() { sleep 60; }", "case x in sleep) echo ready;; esac",
    "cat <<'EOF'\n$(sleep 60)\nEOF", 'echo "ready | sleep 60"', "time -f elapsed sleep 60"].freeze

  def self.option(name)
    index = ARGV.index(name)
    ARGV.fetch(index + 1) if index
  end

  def self.emit(**event)
    puts JSON.generate(event)
  end

  def self.run(adapter)
    $stdout.sync = true
    prompt = $stdin.read
    resumed = ARGV.include?("resume") || ARGV.include?("--resume")
    session = if adapter == "codex" && resumed
      ARGV.fetch(ARGV.index("--") - 1)
    else
      option("--resume") || option("--session-id") || SecureRandom.uuid
    end
    path = option("--output-schema")
    schema = JSON.parse(path ? File.read(path) : option("--json-schema"))
    result = schema.fetch("required").to_h { |key| [key, nil] }
    result["status"] = "success"
    result["summary"] = resumed ? "Provider parity resumed result" : "Provider parity initial result"
    if adapter == "claude"
      models = {
        "claude-sonnet-4-5" => {inputTokens: resumed ? 230 : 200, outputTokens: resumed ? 45 : 40, costUSD: 1.0},
        "claude-haiku-4-5" => {inputTokens: resumed ? 120 : 100, outputTokens: resumed ? 22 : 20, costUSD: 0.5}
      }
      cost = 1.5
      if prompt.include?("large-estimate")
        cost = 1000.0
        models = {"claude-sonnet-4-5" => {inputTokens: 300, outputTokens: 60, costUSD: cost}}
      end
      emit(type: "system", subtype: "init", claude_code_version: "2.1.311", session_id: session)
      emit(type: "assistant", session_id: session, message: {role: "assistant", id: "native-agent-call",
        content: [{type: "tool_use", id: "toolu_subagent", name: "Agent", input: {prompt: "Fixture"}}]})
      emit(type: "result", subtype: "success", is_error: false, session_id: session, total_cost_usd: cost,
        usage: {input_tokens: resumed ? 50 : 300, output_tokens: resumed ? 7 : 60,
          cache_creation_input_tokens: 20, cache_read_input_tokens: 100}, modelUsage: models, structured_output: result)
      return
    end

    emit(type: "thread.started", thread_id: session)
    emit(type: "turn.started")
    compound = prompt.include?("compound-waits")
    if compound || prompt.include?("data-only")
      emit(type: "item.completed", item: {id: "before-tools", type: "agent_message", text: "Before fixture tools"})
      (DATA_ONLY + (compound ? COMPOUND_WAITS : [])).each_with_index do |command, index|
        item = {id: "fixture-tool-#{index}", type: "command_execution", command: command}
        emit(type: "item.started", item: item)
        emit(type: "item.started", item: item) if index == 5
        emit(type: "item.completed", item: item.merge(aggregated_output: "Inert tool output #{index}", exit_code: 0))
      end
      if compound
        sleep 8
        abort "Circuit breaker did not stop the fixture"
      end
    end
    tokens = {input_tokens: 1000, cached_input_tokens: 100, output_tokens: 100, reasoning_output_tokens: 10}
    tier = "priority"
    telemetry = {}
    rate_case = prompt.lines.first.to_s.chomp
    if rate_case.start_with?("rate-only ")
      tier = "standard"
      tokens = {input_tokens: 0, cached_input_tokens: 0, output_tokens: 0}
      case rate_case
      when "rate-only input" then tokens[:input_tokens] = 1_000_000
      when "rate-only cached-input" then tokens[:input_tokens] = tokens[:cached_input_tokens] = 1_000_000
      when "rate-only output" then tokens[:output_tokens] = 1_000_000
      else raise "Unknown rate fixture #{rate_case}"
      end
    end
    if prompt.include?("unpriced-retention")
      telemetry[:prompt_cache_retention] = "12h"
      tier = "standard"
    end
    if prompt.include?("known-zero")
      tokens.transform_values! { 0 }
      tier = "standard"
    end
    if prompt.include?("zero-resume")
      tokens.merge!(input_tokens: 2000, cached_input_tokens: 220, output_tokens: 170,
        reasoning_output_tokens: 3, cache_creation_input_tokens: 40)
      tier = "standard"
    end
    emit(type: "item.completed", item: {id: "out", type: "agent_message", text: result.to_json})
    if prompt.include?("without-provider-measurement")
      emit(type: "turn.completed")
    else
      emit(type: "turn.completed", usage: tokens, service_tier: tier, **telemetry)
    end
    File.write(option("-o"), result.to_json)
  end
end

ParityProvider.run(ARGV.shift) if $PROGRAM_NAME == __FILE__
