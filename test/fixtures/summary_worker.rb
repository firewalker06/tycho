#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
$stdout.sync = true
prompt = STDIN.read
names = { "Plan the field report." => "first", "Review the field report." => "second",
          "Return an invalid result." => "invalid", "Check the field notes." => "child",
          "Ask which notes to use." => "inquiry", "Use the field notes." => "resumed" }
key = names.find { |text, _| prompt.include?(text) }&.last
key ||= "invalid" if File.exist?("invalid-correction")
abort "Unexpected fixture prompt" unless key

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

schema = JSON.parse(File.read(option("--output-schema")))
result = schema.fetch("required").to_h { |field| [field, nil] }
summary = { "first" => "The field report is ready for review.", "second" => "The field report review is complete.",
            "child" => "The field notes are ready.", "inquiry" => "Waiting for a choice.",
            "resumed" => "Used the field notes." }.fetch(key, "")
items = []
sections = []
if %w[first second].include?(key)
  items << { "type" => "file", "title" => "Field notes (#{key})", "path" => File.expand_path("field-notes.md"),
             "url" => nil, "description" => nil, "mime_type" => "text/markdown" }
  sections = [
    { "type" => "text", "text" => summary, "url" => nil, "attachment" => nil },
    { "type" => "link", "text" => "Report reference (#{key})", "url" => "https://example.invalid/#{key}", "attachment" => nil },
    { "type" => "attachment", "text" => nil, "url" => nil, "attachment" => items.first },
    { "type" => "text", "text" => "End of the #{key} report.", "url" => nil, "attachment" => nil },
  ]
end
result.merge!("status" => "success", "summary" => summary, "summary_sections" => sections, "attachments" => items)
if key == "invalid"
  result["status"] = "unknown_fixture_status"
  File.write("invalid-correction", "")
elsif key == "inquiry"
  result.merge!("status" => "input_required", "inquiry" => { "message" => "Which notes should I use?", "fields" => [] })
end
File.write("fixture-launch", Process.pid.to_s)
File.write("launched-#{key}", "")
puts JSON.generate(type: "thread.started", thread_id: "summary-fixture-session")
puts JSON.generate(type: "turn.started")
if %w[first second child inquiry resumed].include?(key)
  puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: "Working on the #{key} report." })
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 55
  until File.exist?("release-#{key}")
    abort "Fixture release timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

    sleep 0.025
  end
end
File.write(option("-o"), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
