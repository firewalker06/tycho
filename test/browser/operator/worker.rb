#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Expected local fixture protocol" unless ARGV.first == "exec" && ARGV.include?("--json")

$stdout.sync = true
input = ARGV.last == "-" ? STDIN.read : ARGV.last
test_mode = input.lines.first.to_s.strip
session = "operator-fixture-session"
resume = ARGV[1] == "resume"
abort "Wrong fixture session" if resume && !ARGV.include?(session)
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")

def message(id, text, type = "agent_message")
  item = { type: type, id: id }
  if type == "agent_message"
    item[:text] = text
  else
    item.merge!(command: "printf synthetic", aggregated_output: text)
  end
  puts JSON.generate(type: "item.completed", item: item)
end

result = { status: "success", summary: resume ? "Saved resume" : "Saved fixture result" }
if test_mode == "History fixture"
  115.times { |i| message("operator-#{i}", "Audit line #{i}. Readable **history**.") }
  message("operator-tool", "x" * 5700 + " OPERATOR FULL TAIL", "command_execution")
  result[:summary_sections] = [{ type: "text", text: "## Operator history result\n\n| Count |\n| --- |\n| 115 |", url: nil, attachment: nil }]
  filename = "operator-note.txt"
  File.write(filename, "Operator fixture attachment.\n")
  result[:attachments] = [{ type: "file", title: "Operator note", path: File.expand_path(filename),
                            url: nil, description: nil, mime_type: "text/plain" }]
elsif test_mode == "Inquiry fixture"
  fields = [
    ["title", "Project title", "text", true, nil],
    ["notes", "Extra notes", "multiline", false, nil],
    ["ratio", "Ratio", "number", true, nil],
    ["count", "Item count", "integer", true, nil],
    ["allowed", "Allowed", "boolean", true, nil],
    ["city", "City", "select", true, ["Jakarta", "Tokyo"]],
    ["regions", "Regions", "multi_select", true, ["Jakarta", "Tokyo"]]
  ].map do |key, label, input_type, required, options|
    { key: key, label: label, input_type: input_type, required: required, options: options,
      description: key == "title" ? "Use the public project name." : nil }
  end
  result = { status: "input_required", summary: "Choose the next step",
             inquiry: { message: "Which settings should the next run use?", fields: fields } }
end
if test_mode == "Queue busy fixture" || input.include?("Operator live follow-up")
  queue = test_mode == "Queue busy fixture"
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 25
  until File.exist?(queue ? "release-queue" : "release-history")
    abort "Fixture release timeout" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

    sleep 0.025
  end
  message("operator-live", "Operator live result") unless queue
end
File.write(File.join(Dir.pwd, "operator-inputs.jsonl"), JSON.generate({ resume: resume, input: input }) + "\n", mode: "a")
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "turn.completed", usage: { input_tokens: 8, output_tokens: 2 })
