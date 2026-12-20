# frozen_string_literal: true

require "json"
$stdout.sync = true
if ARGV.first != "exec"
  File.open("../discovery.jsonl", "a") { |file| file.puts JSON.generate(args: ARGV, pid: Process.pid, parent: Process.ppid) }
  puts "Synthetic Codex"
  exit
end
prompt = $stdin.read
resume = ARGV.include?("resume")
output = ARGV.fetch(ARGV.index("-o") + 1)
session = resume ? ARGV.fetch(ARGV.index("--") - 1) : "fixture-worker-#{File.basename(File.dirname(output))}"
File.open("provider-launches.jsonl", "a") do |receipt|
  receipt.puts JSON.generate(args: ARGV, prompt: prompt, session: session, resumed: resume,
    pid: Process.pid, parent: Process.ppid, group: Process.getpgrp)
end
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
if prompt.include?("Hold provider after claim")
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 6
  until File.file?("release-provider")
    abort "Provider gate timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.1
  end
end
File.write(output, JSON.generate(status: "success", summary: "Fixture finished"))
puts JSON.generate(type: "turn.completed")
