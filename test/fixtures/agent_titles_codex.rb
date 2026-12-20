#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require "securerandom"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Unexpected Codex invocation" unless ARGV.first == "exec" && ARGV.last(2) == ["--", "-"]

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

prompt = STDIN.read
label = prompt[/\[title-case ([a-z-]+)\]/, 1]
abort "Missing title fixture prompt" unless label
fixture = JSON.parse(File.read("cases.json")).fetch(label)
File.open("provider-launches", "a") { |file| file.puts(label) }
schema = JSON.parse(File.read(option("--output-schema")))
resume = ARGV[1] == "resume"
session = resume ? ARGV[-3] : SecureRandom.uuid
File.write("#{label}.launch", JSON.generate(
  "first_guidance" => prompt.include?("For this first prompt only, you may return agent_title_suggestion"),
  "later_guidance" => prompt.include?("Return agent_title_suggestion only if the user asks"),
  "title_type" => schema.dig("properties", "agent_title_suggestion", "type"),
  "strict_schema" => schema.fetch("required").sort == schema.fetch("properties").keys.sort,
  "resume" => resume, "session" => session
))

$stdout.sync = true
puts JSON.generate("type" => "thread.started", "thread_id" => session)
puts JSON.generate("type" => "turn.started")
# An intermediate message must never rename the current agent.
early = JSON.generate("status" => "success", "summary" => "Still working", "agent_title_suggestion" => "Interim Title")
puts JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => early })
deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 25
until File.file?("#{label}.release")
  abort "Title fixture release timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

  sleep 0.02
end

payload = schema.fetch("required").to_h { |key| [key, nil] }
payload.merge!("status" => "success", "summary" => "Finished title case #{label}.")
if fixture.key?("suggestion")
  payload["agent_title_suggestion"] = fixture["suggestion"]
else
  payload.delete("agent_title_suggestion")
end
result = JSON.generate(payload)
File.write(option("-o"), result) unless fixture["event_only"]
puts JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => result })
puts JSON.generate("type" => "turn.completed", "usage" => {})
