# frozen_string_literal: true

# Executed outside Tycho. The launch wrappers pass their provider explicitly.
require "json"

provider, *args = ARGV
root = File.dirname(File.expand_path($0))
raise "Wrong HOME" unless ENV["HOME"] == File.join(root, "home")
raise "Wrong workspace" unless File.identical?(Dir.pwd, File.join(root, "workspace"))
raise "Server environment leak" if ENV["TYCHO_REMOTE_TOKEN"] || ENV["TYCHO_GITHUB_TOKEN"]

def emit(event)
  puts JSON.generate(event)
end

def receive(id, type)
  request = JSON.parse(STDIN.readline)
  raise "Wrong Pi RPC command: #{request}" unless [request["id"], request["type"]] == [id, type]

  request
end

def response(id, data = nil)
  emit("type" => "response", "id" => id, "success" => true, "data" => data)
end

def check_schema(value)
  raise "Wrong result schema" unless JSON.parse(value).fetch("required").sort ==
    %w[agent_title_suggestion attachments inquiry status summary summary_sections]
end

def pop_option(args, flag)
  index = args.index(flag)
  return nil unless index

  args.slice!(index, 2)[1]
end

$stdout.sync = true
profile = ENV.fetch("FIXTURE_PROFILE", provider)
transport = profile == provider ? "native" : profile.split("-").last
model = provider == "agy" ? "gemini-3.8-flash-medium" : "fixture/#{provider}"
effort = "high"
expected_id = "session-#{profile}-#{Process.pid}"

model_option = pop_option(args, "--model")
raise "Wrong model" unless model_option == (provider == "dsh" ? nil : model)
option = { "codex" => "-c", "claude" => "--effort", "opencode" => "--variant", "pi" => "--thinking" }[provider]
if option
  value = provider == "codex" ? 'model_reasoning_effort="high"' : effort
  raise "Wrong effort" unless pop_option(args, option) == value
end

prompt_path = pop_option(args, "--tycho-prompt-file")
prompt = case transport
when "file"
  raise "Prompt file permissions" unless File.stat(prompt_path).mode & 0o777 == 0o600 && STDIN.read.empty?
  File.read(prompt_path)
when "argv"
  raise "Unexpected stdin or file" unless STDIN.read.empty? && !prompt_path
  args.pop
end

full = case provider
       when "codex" then args.delete("--dangerously-bypass-approvals-and-sandbox")
       when "claude" then args.delete("--dangerously-skip-permissions")
       when "opencode" then args.delete("--auto")
       when "pi" then !args.include?("--tools")
       when "dsh" then args.include?("danger-full-access")
       end
case provider
when "claude"
  native_id = pop_option(args, "--resume")
  unless native_id
    expected_id = pop_option(args, "--session-id")
    raise "Cold Claude needs a UUID" unless expected_id.to_s.match?(/\A[0-9a-f-]{36}\z/)
  end
  check_schema(pop_option(args, "--json-schema"))
  expected = %w[--print --output-format stream-json --verbose]
when "opencode"
  native_id = pop_option(args, "--session")
  expected = %w[run --format json --dir] + [Dir.pwd]
  args[args.index("--dir") + 1] = Dir.pwd if File.identical?(args[args.index("--dir") + 1], Dir.pwd)
when "pi"
  native_id = pop_option(args, "--session")
  expected = %w[--mode] + [transport == "native" ? "rpc" : "json"]
  expected.concat(%w[--tools read,grep,find,ls]) unless full
when "agy"
  native_id = pop_option(args, "--conversation")
  check_schema(File.read(pop_option(args, "--json-schema")))
  expected = %w[--mode plan --sandbox --output-format stream-json --print-timeout 120s --input-format text --print]
when "dsh"
  native_id = pop_option(args, "--session-id")
  patch_path = pop_option(args, "--patch")
  raise "Patch permissions" unless File.stat(patch_path).mode & 0o777 == 0o600
  config = JSON.parse(File.read(patch_path))
  raise "Wrong native profile overlay" unless config == [
    { "id" => "agent-default-model", "config" => { "provider" => "deepseek-official", "model" => model, "reasoningEffort" => effort } }
  ]
  expected = %w[--profile headless --json --permission-mode] + [full ? "danger-full-access" : "read-only"] + %w[--approval-policy never -- -]
when "codex"
  check_schema(File.read(pop_option(args, "--output-schema")))
  last_message = pop_option(args, "-o")
  expected = ["exec"]
  if args[1] == "resume"
    expected << "resume"
    raise "Wrong resume sandbox" unless full || pop_option(args, "-c") == 'sandbox_mode="read-only"'
    native_id = args.delete_at(args.index("--") - 1)
  else
    raise "Wrong sandbox" unless full || pop_option(args, "--sandbox") == "read-only"
    raise "Wrong Codex workspace" unless File.identical?(pop_option(args, "-C"), Dir.pwd)
  end
  expected.concat(%w[--json --skip-git-repo-check --])
  expected << "-" if %w[native stdin].include?(transport)
end

raise "Unexpected #{provider} argv #{args.inspect}" unless args == expected
if native_id
  raise "Invalid resume identity" unless native_id.match?(/\A[a-zA-Z0-9._-]+\z/)
  expected_id = native_id
end

if provider == "pi" && transport == "native"
  receive("tycho-state", "get_state")
  response("tycho-state", "sessionId" => expected_id)
  prompt = receive("tycho-prompt", "prompt").fetch("message")
  response("tycho-prompt")
  receive("tycho-completion", "get_state")
  emit("type" => "agent_start")
  response("tycho-completion", "isStreaming" => true, "isCompacting" => false, "pendingMessageCount" => 0)
else
  prompt ||= STDIN.read
end
prompt = String.new(prompt).force_encoding(Encoding::UTF_8)
if %w[pi dsh opencode].include?(provider) && !native_id
  guidance, separator, prompt = prompt.partition("\n\n")
  raise "Wrong schema guidance" if separator.empty? || !guidance.start_with?("TYCHO STRUCTURED OUTPUT:\n")
  check_schema(guidance.lines.last)
end

prompt = prompt.split(/\n\n(?:Project:|Tycho managed-agent context|For this first prompt only, |Return agent_title_suggestion only if )/, 2).first
instruction, marker = prompt.split(" | ", 2)
raise "Wrong access for #{provider}" unless provider == "agy" || !!full == marker.include?("\nfull-")
raise "Wrong prompt bytes" unless %w[Start Resume Authenticate Stale Drift].include?(instruction) &&
  marker && marker.start_with?("café\n") && marker.end_with?("\n--literal 'test'")
raise "Wrong start/resume action" unless (instruction == "Resume" || instruction == "Drift") == !native_id.nil?
File.open("#{profile}.launches", "a") { |file| file.puts(JSON.generate(pid: Process.pid, prompt: prompt, session: native_id)) }
if instruction == "Authenticate"
  diagnostic = "Authentication failed: fixture-private-detail"
  case provider
  when "claude" then emit("type" => "result", "is_error" => true, "errors" => [diagnostic])
  when "opencode" then emit("type" => "error", "error" => { "name" => "ProviderAuthError", "data" => { "message" => diagnostic } })
  when "pi"
    emit("type" => "message_end", "message" => { "role" => "assistant", "stopReason" => "error", "errorMessage" => diagnostic })
    emit("type" => "agent_end")
    emit("type" => "agent_settled")
  when "agy" then emit("event" => "result", "result" => { "status" => "ERROR", "response" => diagnostic })
  when "dsh" then emit("type" => "error", "message" => diagnostic)
  end
  exit 7
end

id_path = File.join(Dir.pwd, "#{profile}-#{expected_id}.session")
if native_id
  raise "Wrong resume binding for #{profile}" unless File.read(id_path) == marker
else
  File.write(id_path, marker)
end
reported_id = instruction == "Drift" ? "unrelated-provider-session" : expected_id
summary = "Saved #{profile} #{instruction} #{marker.lines[1].strip} café"
result = { "status" => "success", "summary" => summary, "inquiry" => nil, "attachments" => nil, "summary_sections" => nil }
text = JSON.generate(result)
case provider
when "claude"
  emit("type" => "system", "subtype" => "init", "session_id" => reported_id)
  emit("type" => "result", "subtype" => "success", "is_error" => false,
       "session_id" => reported_id, "structured_output" => result, "result" => "")
when "opencode"
  emit("type" => "step_start", "sessionID" => reported_id, "part" => { "type" => "step-start" })
  emit("type" => "text", "sessionID" => reported_id, "part" => { "type" => "text", "text" => text })
  emit("type" => "step_finish", "sessionID" => reported_id, "part" => { "type" => "step-finish", "reason" => "stop" })
when "pi"
  message = { "role" => "assistant", "content" => [{ "type" => "text", "text" => text }], "stopReason" => "stop" }
  emit("type" => "session", "id" => reported_id) if transport != "native"
  emit("type" => "message_end", "message" => message)
  emit("type" => "agent_end", "messages" => [message])
  if transport == "native"
    emit("type" => "agent_settled")
    raise "Pi shutdown was not EOF" unless STDIN.read.empty?
  end
when "agy"
  emit("event" => "init", "conversation_id" => reported_id)
  emit("event" => "step_update", "step_update" => { "step_type" => "finish", "state" => "DONE" }) unless instruction == "Stale"
  emit("event" => "result", "result" => { "status" => "SUCCESS", "conversation_id" => reported_id, "structured_output" => result })
when "dsh"
  emit("type" => "session", "sessionId" => expected_id)
  emit("type" => "text", "text" => "intermediate")
  emit("type" => "final", "sessionId" => reported_id, "reason" => { "kind" => "completed" }, "text" => text)
when "codex"
  emit("type" => "thread.started", "thread_id" => reported_id)
  File.write(last_message, text)
  emit("type" => "turn.completed")
end
