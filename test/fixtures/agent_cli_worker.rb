# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Expected Codex exec" unless ARGV.first == "exec" && ARGV.include?("-o")

$stdout.sync = true
prompt = STDIN.read.force_encoding(Encoding::UTF_8)
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
File.open("worker-inputs.jsonl", "a") do |file|
  file.puts JSON.generate("agent_key" => ENV.fetch("TYCHO_AGENT_KEY"), "prompt" => prompt, "result_fields" => schema.fetch("required"))
end
puts JSON.generate(type: "thread.started", thread_id: "fixture-agent-cli")
puts JSON.generate(type: "turn.started")
if prompt.start_with?("Child prompt", "Delegated continuation")
  restriction = ARGV[1] == "resume" ? ['sandbox_mode="read-only"'] : %w[--sandbox read-only]
  abort "Missing delegated restriction" unless (restriction - ARGV).empty? && !ARGV.include?("--dangerously-bypass-approvals-and-sandbox")
end
if prompt.start_with?("Hold child for self-send")
  sandbox_flag = ARGV.index("--sandbox")
  abort "Expected workspace-write sandbox" unless sandbox_flag && ARGV[sandbox_flag + 1] == "workspace-write"

  key = ENV.fetch("TYCHO_AGENT_KEY")
  command = JSON.parse(ENV.fetch("TYCHO_FIXTURE_CLI"))
  sandbox = if ENV["TYCHO_FIXTURE_SANDBOX"]
              [ENV.fetch("TYCHO_FIXTURE_SANDBOX"), "sandbox", "-P", ":workspace", "-C", Dir.pwd, "--"]
            elsif RUBY_PLATFORM.include?("darwin")
              state = File.realpath(ENV.fetch("TYCHO_STATE_DIR"))
              profile = "(version 1)(allow default)(deny network*)(deny file-write* (subpath #{state.to_json}))"
              ["/usr/bin/sandbox-exec", "-p", profile]
            else
              []
            end
  unless sandbox.empty?
    lock = File.join(ENV.fetch("TYCHO_STATE_DIR"), "agent-runs/lifecycle.lock")
    _, err, status = Open3.capture3(*sandbox, RbConfig.ruby, "-e", "File.open(ARGV.fetch(0), 'r+') {}", lock)
    abort "The sandbox can write the host lock" if status.success? || !err.match?(/Operation not permitted|Permission denied/)
  end

  send_prompt = lambda do |env, target, delay, expected_status, *flags|
    out, err, status = Open3.capture3(env, *sandbox, *command, "agent", "send", target, "Worker continuation",
                                     "--delay", delay, *flags, "--server=local", "--json")
    abort "#{out}#{err}" unless status.exitstatus == expected_status

    JSON.parse(out)
  end
  delayed = send_prompt.call({}, key, "3600", 0)
  other = File.read("worker-other-key")
  cross_target = send_prompt.call({ "TYCHO_AGENT_KEY" => other }, other, "3600", 1)
  incomplete = send_prompt.call({ "TYCHO_CONTINUATION_PROOF" => nil }, key, "3600", 1)
  forged = send_prompt.call({ "TYCHO_CONTINUATION_PROOF" => "0" * 64 }, key, "3600", 1)
  File.write("worker-self-queue.tmp", JSON.generate([delayed, cross_target, incomplete, forged]))
  File.rename("worker-self-queue.tmp", "worker-self-queue")
  sleep 0.05 until File.exist?("worker-self-release")

  File.write("worker-self-due", JSON.generate(send_prompt.call({}, key, "0", 0, "--minimal")))
elsif prompt.start_with?("Hold ")
  File.write("worker-started", "")
  sleep 0.05 until File.exist?("worker-release")
end
if prompt.lines.any? { |line| line.strip == "--json" }
  55.times do |index|
    puts JSON.generate(type: "item.completed", item: { id: "message-#{index}", type: "agent_message", text: "Fixture message #{index + 1}" })
  end
  puts JSON.generate(type: "item.completed", item: { id: "command", type: "command_execution", command: "fixture command", aggregated_output: "fixture output" })
end
summary = prompt[/\[reply ([^\]]+)\]/, 1] || "Fixture run finished"
result = { "status" => "success", "summary" => summary }
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "turn.completed", usage: {})
