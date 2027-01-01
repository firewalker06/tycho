# frozen_string_literal: true

require_relative "../support/isolated_host"
include TestWait
$stdout.sync = true

def option(name)
  index = ARGV.index(name)
  ARGV.fetch(index + 1) if index
end

def gate(name)
  wait_for(name, timeout: 90, interval: 0.02) { File.exist?(name) }
end

if ARGV == ["--version"]
  puts "codex-fixture 1.0"
  exit
end
abort "Invalid worker arguments" unless ARGV.first == "exec" && ARGV.last(2) == ["--", "-"]
prompt = $stdin.read
resumed = ARGV[1] == "resume"
session = resumed ? ARGV[-3] : SecureRandom.uuid
schema = option("--output-schema")
output = option("-o")
File.open("launches.jsonl", "a") do |log|
  log.puts JSON.generate(prompt: prompt, resumed: resumed, session: session, workspace: File.basename(Dir.pwd),
    sandbox: option("--sandbox"), full_access: ARGV.include?("--dangerously-bypass-approvals-and-sandbox"),
    config: ARGV.select { |value| value.start_with?("sandbox_mode=") },
    model: option("--model"), effort: option("-c"), schema: schema, output: output)
end
gate("allow-session") if prompt.include?("Continue from a fresh context.") && File.exist?("hold-handoff")
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
if prompt.include?("[profile-stream]")
  600.times do |index|
    break if File.exist?("release")

    puts JSON.generate(type: "item.completed", item: {type: "agent_message", id: index.to_s, text: "Fixture output"})
    sleep 0.05
  end
end
if prompt.include?("[hold]")
  puts JSON.generate(type: "item.completed", item: {type: "agent_message", id: "live", text: "Fixture live output"})
  gate("release")
end
gate("never-release") if prompt.include?("[stop]")

result = JSON.parse(File.read(schema)).fetch("required").to_h { |key| [key, nil] }
result.update("status" => "success", "summary" => "Fixture result #{prompt.lines.first.chomp}")
File.write(output, result.to_json)
puts JSON.generate(type: "item.completed", item: {type: "agent_message", id: "final", text: result.to_json})
usage = {input_tokens: 1000, cached_input_tokens: 100, output_tokens: 100, reasoning_output_tokens: 10}
event = {type: "turn.completed", model: "unpriced-fixture-event-model", usage: usage, service_tier: "priority"}
if prompt.include?("[delta]")
  usage.update(input_tokens: 2000, cached_input_tokens: 220, output_tokens: 170,
    reasoning_output_tokens: 3, cache_creation_input_tokens: 40)
  event[:service_tier] = "standard"
end
event.update(usage: usage.transform_values { 0 }, service_tier: "standard") if prompt.include?("[zero]")
event.update(prompt_cache_retention: "12h", service_tier: "standard") if prompt.include?("[unpriced]")
event.delete(:usage) if prompt.include?("[missing]")
puts JSON.generate(event)
