#!/usr/bin/env ruby
# frozen_string_literal: true

# A local provider process records exactly what Tycho passes through its Codex adapter.
require "json"
require "securerandom"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Expected Codex exec with stdin" unless ARGV[0] == "exec" && ARGV.last(2) == ["--", "-"]

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

resumed = ARGV[1] == "resume"
session = resumed ? ARGV[-3] : SecureRandom.uuid
input = STDIN.read
marker = input[/CONFIGURATION-TURN-[A-Z0-9-]+/]
abort "Missing turn marker" unless marker

schema = JSON.parse(File.read(option("--output-schema")))
required = schema.fetch("required")
abort "Structured result schema missing" unless %w[status summary].all? { |field| required.include?(field) }

result = required.to_h { |field| [field, nil] }
result.merge!("status" => "success", "summary" => "Result for #{marker}")
File.open("configuration-launches.jsonl", "a") do |log|
  log.puts JSON.generate({ "prompt" => input, "session" => session, "resumed" => resumed,
                           "required" => required, "result" => result })
end
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
File.write(option("-o"), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
