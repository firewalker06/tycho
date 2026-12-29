#!/usr/bin/env ruby
# frozen_string_literal: true

# Local Codex protocol fixture. Only exec counts as a run. The original also
# checks harness availability during setup.
require "json"
require "rbconfig"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Unexpected Codex invocation" unless ARGV.first == "exec" && ARGV.include?("--json") &&
                                            ARGV.include?("--skip-git-repo-check") && ARGV.last(2) == ["--", "-"]

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

session = "daily-proof-thread"
if ARGV[1] == "resume"
  abort "Wrong native session" unless ARGV[-3] == session
else
  abort "Wrong workspace" unless File.identical?(option("-C"), Dir.pwd)
end
prompt = File.read("expected-prompt")
input = STDIN.read
# The original adds project and system context to the submitted prompt.
abort "Missing submitted prompt" unless input.include?(prompt)
schema = JSON.parse(File.read(option("--output-schema")))
result = schema.fetch("required").to_h { |key| [key, nil] }
outcome = File.file?("outcome") ? File.read("outcome").strip : "success"
result.merge!("status" => outcome, "summary" => "Workspace result #{File.read("proof")}")
File.open("launches.jsonl", "a") do |log|
  log.puts JSON.generate(pid: Process.pid, prompt: prompt, exact_input: input == prompt)
end
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
if File.file?("hold")
  begin
    if File.file?("hold-child")
      child = Process.spawn(RbConfig.ruby, "-e", "sleep 45")
      File.write("hold-worker.pid", Process.ppid.to_s)
      File.write("hold-child.pid", child.to_s)
    end
    $stdout.flush
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 45
    until File.file?("release")
      abort "Fixture gate timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.02
    end
  ensure
    if child
      begin
        Process.kill("KILL", child)
      rescue Errno::ESRCH
      end
      Process.wait(child)
    end
  end
end
File.write(option("-o"), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
