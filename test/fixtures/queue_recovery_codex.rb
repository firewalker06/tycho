#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require "securerandom"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Unexpected worker command" unless ARGV.first == "exec" && ARGV.last(2) == ["--", "-"]

def gate(name)
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 60
  until File.file?(name)
    abort "Fixture gate timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.03
  end
end

input = STDIN.read
resumed = ARGV[1] == "resume"
session = resumed ? ARGV[-3] : SecureRandom.uuid
tag = if input.include?("Hold queue fixture")
        "seed"
      elsif input.include?("Delegated fixture task")
        "child"
      else
        "delivery"
      end
receipt_held = tag == "delivery" && File.file?("interrupt")
report = input.include?("Child fixture result")
instruction = input.include?("Queue recovery instruction")
File.open("launches.jsonl", "a") do |file|
  file.puts JSON.generate(pid: Process.pid, tag:, session:, resumed:, report:, instruction:, receipt_held:)
end
gate("release-receipt") if receipt_held

$stdout.sync = true
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
gate("release-seed") if tag == "seed"
gate("release-retry") if tag == "delivery" && File.file?("hold-retry")

summary = { "seed" => "Seed fixture result", "child" => "Child fixture result", "delivery" => "Queue fixture result" }.fetch(tag)
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
result = schema.fetch("required").to_h { |key| [key, nil] }
result.merge!("status" => tag == "delivery" ? "partial" : "success", "summary" => summary)
output = JSON.generate(result)
File.write(ARGV.fetch(ARGV.index("-o") + 1), output)
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: output })
puts JSON.generate(type: "turn.completed", usage: {})
