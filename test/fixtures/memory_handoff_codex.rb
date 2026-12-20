#!/usr/bin/env ruby
# frozen_string_literal: true

# Local Codex protocol fixture for the memory handoff export. A `control.json`
# file in the run's workspace selects the structured result for that run,
# including an optional `memory_handoff` value exercising the export filters.
require "json"
require "securerandom"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Unexpected worker command" unless ARGV.first == "exec" && ARGV.last(2) == ["--", "-"]

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

STDIN.read
control = JSON.parse(File.read("control.json"))
result = { "status" => control.fetch("status"), "summary" => control.fetch("summary"),
           "inquiry" => nil, "attachments" => nil, "summary_sections" => nil, "agent_title_suggestion" => nil }
result["memory_handoff"] = control["memory_handoff"]
output = JSON.generate(result)
puts JSON.generate(type: "thread.started", thread_id: SecureRandom.uuid)
puts JSON.generate(type: "turn.started")
File.write(option("-o"), output)
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: output })
puts JSON.generate(type: "turn.completed", usage: {})
