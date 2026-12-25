#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

if ARGV[0, 2] == %w[debug models]
  options = { "fixture-model" => %w[low high], "fixture-model-small" => %w[low] }
  models = options.map do |slug, efforts|
    { "slug" => slug, "default_reasoning_level" => "low",
      "supported_reasoning_levels" => efforts.map { |effort| { "effort" => effort } } }
  end
  puts JSON.generate("models" => models)
  exit
end
exit(puts("codex-fixture 1.0")) if ARGV.include?("--version")
abort unless ARGV.first == "exec"
prompt = STDIN.read.force_encoding(Encoding::UTF_8)
File.open("launches", "a") { |log| log.puts Process.pid }
File.open("schedule-arguments.jsonl", "a") { |log| log.puts JSON.generate(ARGV) }
File.open("schedule-prompts.jsonl", "a") { |log| log.puts JSON.generate(prompt) }
$stdout.sync = true
session = ARGV[1] == "resume" ? ARGV[-3] : "schedule-fixture-#{Process.pid}"
puts JSON.generate(type: "thread.started", thread_id: session)
puts JSON.generate(type: "turn.started")
deadline = Time.now + 100
if prompt.include?("Hold fixture")
  sleep 0.04 until File.exist?("release-#{Process.pid}") || File.exist?("release-all") || Time.now > deadline
else
  sleep 0.45
end
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
result = schema.fetch("required").to_h { |key| [key, nil] }
result.merge!("status" => "success", "summary" => "Schedule fixture released")
if prompt.include?("[ask-operator]") && !File.exist?("inquiry-issued")
  File.write("inquiry-issued", "")
  result.merge!("status" => "input_required", "summary" => "Fixture needs an answer.",
    "inquiry" => {"message" => "Which fixture option?", "fields" => [{"key" => "answer", "label" => "Fixture option", "input_type" => "text", "required" => true, "description" => nil, "options" => nil}]})
elsif prompt.include?("[block-operator]") && !File.exist?("blocked-issued")
  File.write("blocked-issued", "")
  result.merge!("status" => "blocked", "summary" => "Fixture cannot continue.")
end
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: {type: "agent_message", text: JSON.generate(result)})
puts JSON.generate(type: "turn.completed", usage: {})
