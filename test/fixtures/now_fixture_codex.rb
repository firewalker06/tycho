#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Expected the fixture Codex protocol" unless ARGV.first == "exec" && ARGV.include?("--json")
input = ARGV.last == "-" ? STDIN.read : ARGV.last
result = if ARGV.include?("--output-schema")
           JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1))).fetch("required").to_h { |key| [key, nil] }
         else
           {}
         end
resume = ARGV[1] == "resume"
outcome = input[/Now fixture outcome: (\w+)/, 1] unless resume
status = outcome || "success"
session = resume ? ARGV[2...ARGV.index("--")].find { |arg| arg.start_with?("now-fixture-") } : "now-fixture-#{outcome}"
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
if outcome == "running"
  $stdout.flush
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 180
  until File.file?("release-now-fixture")
    abort "Fixture gate timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.05
  end
  status = "no_action_needed"
end
result.merge!("status" => status, "summary" => "Now fixture finished with #{status}.")
if outcome == "input_required"
  result["inquiry"] = { "message" => "Which region should receive the deployment?", "fields" => [
    { "key" => "region", "label" => "Region", "input_type" => "text", "required" => true, "description" => nil, "options" => nil }
  ] }
end
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
