#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require "securerandom"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
if ARGV[0, 2] == %w[debug models]
  puts JSON.generate("models" => [{ "slug" => "fixture-model", "default_reasoning_level" => "low",
                                    "supported_reasoning_levels" => %w[low high].map { |effort| { "effort" => effort } } }])
  exit
end
abort "Unexpected worker command" unless ARGV.first == "exec" && ARGV.last(2) == ["--", "-"]

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

input = STDIN.read.force_encoding(Encoding::UTF_8)
resume = ARGV[1] == "resume"
session = resume ? ARGV[-3] : SecureRandom.uuid
trace = File.join(Dir.pwd, "trace.jsonl")
if resume && !File.readlines(trace).any? { |line| JSON.parse(line)["session"] == session }
  abort "Native session was not in this workspace"
end
callback = input.match?(/DELEGATED REPORT|DELEGATED AGENT REPORT|delegated agent report|Delegated agent .* reported/i)
label = if callback
          "Parent continued from a delegated report"
        elsif input.include?("Lifecycle child task")
          "Child delivered a structured result"
        elsif input.include?("Lifecycle worker held")
          "Held result"
        else
          "Parent finished its local task"
        end
schema_fields = if ARGV.include?("--output-schema")
                  JSON.parse(File.read(option("--output-schema"))).fetch("required")
                else
                  []
                end
result = schema_fields.to_h { |key| [key, nil] }
attachment = { "type" => "link", "title" => "Fixture result link", "url" => "https://example.test/result",
               "path" => nil, "description" => nil, "mime_type" => nil }
result.merge!("status" => "success", "summary" => label, "attachments" => [attachment],
  "summary_sections" => [{ "type" => "text", "text" => "## Structured fixture output", "url" => nil, "attachment" => nil }])
if !resume && input.split(/\n\n(?:Project:|For this first prompt only, )/, 2).first.strip == "Lifecycle inquiry task"
  File.write("prior-result.txt", "Saved prior result fixture
")
  result["attachments"] << attachment.merge("type" => "file", "title" => "Prior result file",
                                            "url" => nil, "path" => "prior-result.txt")
  result["status"] = "input_required"
  result["summary"] = "Saved prior result needs a decision."
  result["inquiry"] = { "message" => "Confirm the archive proof.", "fields" => [
    { "key" => "decision", "label" => "Decision", "input_type" => "text", "required" => true,
      "description" => nil, "options" => nil }
  ] }
end
File.open(trace, "a") do |log|
  log.puts JSON.generate("session" => session, "resume" => resume, "label" => label,
                         "schema" => !schema_fields.empty?, "wrapper" => ENV["LIFECYCLE_WRAPPER"],
                         "style_marker" => input.include?("LIFECYCLE-STYLE-FIXTURE"),
                         "structured_report" => input.include?("report_id") && input.include?("Fixture result link"))
end
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
$stdout.flush
if label == "Held result"
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 22
  until File.file?("release")
    abort "Held worker timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
    sleep 0.02
  end
end
output = schema_fields.empty? ? label : JSON.generate(result)
File.write(option("-o"), output)
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: output })
puts JSON.generate(type: "turn.completed", usage: {})
