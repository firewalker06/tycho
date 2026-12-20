#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

case ARGV
when ["--version"]
  puts "codex-cli fixture 1.2.3"
  exit
when %w[login status], %w[auth status] # The pinned Tycho reference uses auth status.
  exit
when %w[debug models]
  puts JSON.generate("models" => [
    { "slug" => "fixture-model", "display_name" => "Fixture model", "default_reasoning_level" => "medium",
      "supported_reasoning_levels" => [{ "effort" => "low" }, { "effort" => "medium" }] },
    { "slug" => "hidden-fixture-model", "visibility" => "hide" }
  ])
  exit
end

abort "Unexpected harness invocation" unless ARGV.first == "exec" && ARGV.include?("--json") && ARGV.last(2) == ["--", "-"]

def option(name)
  index = ARGV.index(name)
  index ? ARGV.fetch(index + 1) : nil
end

abort "Wrong workspace" unless File.read("README.md").start_with?("# Welcome to Tycho") && File.file?("notes.md")
session = "welcome-fixture-thread"
resumed = ARGV[1] == "resume"
abort "Wrong session" if resumed && ARGV[-3] != session
input = STDIN.read
prompt = resumed ? "Inspect the Welcome notes again" : "Inspect the Welcome notes"
abort "Wrong prompt" unless input.include?(prompt)
schema = JSON.parse(File.read(option("--output-schema")))
result = schema.fetch("required").to_h { |name| [name, nil] }
result.merge!("status" => "success", "summary" => "Verified Welcome notes#{resumed ? ' again' : ''}.")
File.open("launches.jsonl", "a") do |log|
  log.puts JSON.generate(resumed: resumed, model: option("--model"), effort: option("-c"), fixture: ENV["WELCOME_WRAPPER"])
end
puts JSON.generate("type" => "thread.started", "thread_id" => session)
puts JSON.generate("type" => "turn.started")
File.write(option("-o"), JSON.generate(result))
puts JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => JSON.generate(result) })
puts JSON.generate("type" => "turn.completed", "usage" => {})
