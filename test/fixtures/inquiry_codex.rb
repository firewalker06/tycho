#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
File.open("inquiry-attempts.jsonl", "a") { |log| log.puts JSON.generate(args: ARGV) }
separator = ARGV.index("--")
abort "Expected Codex exec protocol" unless ARGV.first == "exec" && ARGV.include?("--json") && separator == ARGV.length - 2

def option(name)
  ARGV.fetch(ARGV.index(name) + 1)
end

session = "inquiry-proof-thread"
resume = ARGV[1] == "resume"
abort "Wrong native session" if resume && !ARGV[2...separator].include?(session)
input = begin
  ARGV.last == "-" ? STDIN.read : ARGV.last
rescue SystemCallError, IOError => error
  File.write("inquiry-input-error.txt", error.message)
  raise
end
input = input.dup.force_encoding(Encoding::UTF_8)
abort "Expected UTF-8 prompt bytes" unless input.valid_encoding?
File.open("inquiry-launches.jsonl", "a") do |log|
  log.puts JSON.generate(pid: Process.pid, resume: resume, session: session, input: input)
end
result = if ARGV.include?("--output-schema")
           JSON.parse(File.read(option("--output-schema"))).fetch("required").to_h { |key| [key, nil] }
         else
           {}
         end
if resume
  result.merge!("status" => "success", "summary" => "Inquiry resume received.")
else
  fields = [
    ["title", "Project title", "text", true, nil],
    ["notes", "Extra notes", "multiline", false, nil],
    ["ratio", "Ratio", "number", true, nil],
    ["count", "Item count", "integer", true, nil],
    ["allowed", "Allowed", "boolean", true, nil],
    ["city", "City", "select", true, ["Jakarta", "Tokyo"]],
    ["regions", "Regions", "multi_select", true, ["Jakarta, Indonesia", "Tokyo"]]
  ].map do |key, label, type, required, options|
    { "key" => key, "label" => label, "input_type" => type, "required" => required,
      "options" => options, "description" => key == "title" ? "Use the public project name." : nil }
  end
  result.merge!("status" => "input_required", "summary" => "Choose the next project step.",
                "inquiry" => { "message" => "Which settings should the next run use?", "fields" => fields })
end
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
if resume && File.file?("hold-inquiry-resume")
  $stdout.flush
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 35
  until File.file?("release-inquiry-resume")
    abort "Fixture gate timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

    sleep 0.02
  end
end
File.write(option("-o"), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
