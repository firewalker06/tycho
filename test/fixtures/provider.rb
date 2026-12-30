# frozen_string_literal: true

require_relative "../support/isolated_host"
include TestWait
$stdout.sync = true

def emit(**event)
  puts JSON.generate(event)
end

def option(name)
  index = ARGV.index(name)
  ARGV.fetch(index + 1) if index
end

adapter = ARGV.shift
if adapter == "--writer"
  dir = Pathname(ARGV.fetch(0))
  (dir / "writer.pid").write("#{Process.pid}\n")
  release = dir / "release-writer"
  wait_for("writer release", timeout: 15) { release.file? }
  pid = Integer(release.read)
  wait_for("host exit", timeout: 8) do
    Process.getsid(pid)
    false
  rescue Errno::ESRCH
    true
  end
  (dir / "writer-finished").write("Saved after the terminal run and HTTP host exit\n")
  exit
end

prompt = $stdin.read
resume = option("--resume")
session = resume || option("--session-id") || option("--session") || option("--conversation")
session = resume = ARGV.fetch(ARGV.index("--") - 1) if ARGV.include?("resume")
resume = session if adapter == "dsh" && ARGV.include?("--session-id")
session ||= "fixture-#{SecureRandom.hex(16)}"
correction = prompt.include?('"type":"structured_output_validation_error"')
recovery = prompt.include?("Continue without blocking waits")
busy = prompt.include?("wait-recovery") || (ENV["PROVIDER_WAIT_AGAIN"] && recovery)
label = correction ? "Saved correction" : (recovery ? "Recovered run" : "Saved #{adapter}")
result = {status: "success", summary: label, inquiry: nil, attachments: nil, summary_sections: nil}
File.open("provider-launches.jsonl", "a") do |file|
  file.puts JSON.generate(adapter: adapter, session: session, resume: !!resume, correction: correction,
                          recovery_input: recovery ? prompt : nil)
end

case adapter
when "codex"
  emit(type: "thread.started", thread_id: session) unless prompt.include?("wait-recovery missing-session")
  emit(type: "turn.started")
  output = Pathname(option("-o"))
  if prompt.include?("fixture-lifetime")
    dir = output.dirname
    (dir / "provider.pid").write("#{Process.pid}\n")
    spawn(RbConfig.ruby, __FILE__, "--writer", dir.to_s, [:in, :out, :err] => File::NULL)
    wait_for("provider release", timeout: 15) { (dir / "release-provider").file? }
  end
  marker = if correction
    "Correction output"
  elsif busy
    "Wait output"
  elsif recovery
    "Recovery output"
  elsif prompt.include?("correct-me")
    "First attempt output"
  end
  emit(type: "item.completed", item: {type: "agent_message", id: "attempt-marker", text: marker}) if marker
  if busy
    # Only three distinct waits count. Ignore quoted data and the duplicate start.
    [['echo "sleep 600"', "quoted"], ["sleep 2", "one"], ["sleep 2", "one"],
      ["/bin/sh -c 'sleep 3'", "two"], ["wait", "three"]].each do |command, id|
      emit(type: "item.started", item: {type: "command_execution", id: id, command: command})
    end
    sleep 12
  end
  if prompt.include?("unknown-cost")
    emit(type: "turn.completed")
  elsif prompt.include?("tiered-cost")
    emit(type: "turn.completed", service_tier: "fast", prompt_cache_retention: "12h",
      usage: {input_tokens: 1_000, cached_input_tokens: 100, cache_write_tokens: 200, output_tokens: 100})
  else
    units = resume ? 2 : 1
    emit(type: "turn.completed", usage: {input_tokens: 100 * units, cached_input_tokens: 40 * units,
      output_tokens: 20 * units, reasoning_output_tokens: 8 * units})
  end
  result.delete(:summary) if File.read("case").include?("unfixed") || (prompt.include?("correct-me") && !correction)
  emit(type: "item.completed", item: {type: "agent_message", id: "answer", text: result.to_json})
  output.write(result.to_json)
when "claude"
  emit(type: "system", subtype: "init", claude_code_version: "2.1.311", session_id: session)
  emit(type: "rate_limit_event", session_id: session, rate_limit_info: {status: "allowed", resetsAt: 2_000_000_000})
  child = {id: "child-msg", content: [], usage: {input_tokens: 3, output_tokens: 9}}
  2.times { emit(type: "assistant", session_id: session, parent_tool_use_id: "toolu_child", message: child) }
  cost = resume ? 0.012 : 0.009
  emit(type: "result", subtype: "success", is_error: false, session_id: session, total_cost_usd: cost,
    usage: {input_tokens: 22, output_tokens: 8, cache_read_input_tokens: 90},
    modelUsage: {"claude-sonnet-4-6" => {inputTokens: 22, outputTokens: 8, costUSD: cost}}, structured_output: result)
when "opencode"
  [1, 1, 2].each do |step|
    emit(type: "step_finish", sessionID: session, part: {id: "step-#{step}", reason: "tool-calls", cost: 0.001,
      tokens: {input: 11, output: 2, reasoning: 1, cache: {read: 5, write: 3}}})
  end
  emit(type: "text", sessionID: session, part: {type: "text", text: result.to_json})
  emit(type: "step_finish", sessionID: session, part: {id: "finish", reason: "stop", cost: 0.002,
    tokens: {input: 12, output: 6, reasoning: 1, cache: {read: 5, write: 3}}})
when "pi"
  emit(type: "session", id: session)
  [1, 1, 2].each do |id|
    emit(type: "message_end", message: {id: "message-#{id}", role: "assistant", model: "fixture-model",
      content: [{type: "text", text: result.to_json}],
      usage: {input: 10, output: 4, cacheRead: 5, cacheWrite: 3, totalTokens: 22, cost: {total: 0.002}}})
  end
  emit(type: "agent_end")
when "dsh"
  emit(type: "session", sessionId: session)
  emit(type: "status", phase: "step_end", usage: {inputTokens: 44, outputTokens: 7, cacheReadTokens: 5, cacheWriteTokens: 4})
  emit(type: "final", sessionId: session, reason: {kind: "completed"}, text: result.to_json)
when "agy"
  emit(event: "init", conversation_id: session)
  emit(event: "step_update", step_update: {step_type: "finish", state: "DONE"})
  emit(event: "result", result: {status: "SUCCESS", conversation_id: session, structured_output: result,
    usage: {input_tokens: 37, output_tokens: 8, cache_read_tokens: 6}})
else
  abort "Unknown adapter #{adapter}"
end
