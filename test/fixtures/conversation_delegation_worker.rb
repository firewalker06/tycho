#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Unexpected fixture command" unless ARGV.first == "exec"
$stdout.sync = true
prompt = STDIN.read
child = prompt.include?("Verify the release checklist.")
puts JSON.generate(type: "thread.started", thread_id: child ? "child-fixture" : "parent-fixture")
puts JSON.generate(type: "turn.started")
if child
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30
  until File.exist?("release-child")
    abort "Child release timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.025
  end
end
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
result = schema.fetch("required").to_h { |key| [key, nil] }
result.merge!("status" => "success", "summary" => child ? "All checks passed. The review is complete." : "Review recorded.")
File.write("fixture-launch", "ready")
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
