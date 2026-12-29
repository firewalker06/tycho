#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Unexpected fixture harness command" unless ARGV.first == "exec" && ARGV.include?("--output-schema")

input = STDIN.read
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
result = schema.fetch("required").to_h { |key| [key, nil] }
result.merge!(
  "status" => "success", "summary" => "Found a pull request.",
  "attachments" => [{ "type" => "link", "title" => "Attached fixture pull request",
                      "url" => "https://github.com/example/fixture/pull/12#issuecomment-91",
                      "path" => nil, "description" => nil, "mime_type" => nil }]
)
if input.include?("Inspect the staged review and files.")
  context = input[/\[TYCHO_PR_DIFF_CONTEXT\]\n([^\n]+)\n\[\/TYCHO_PR_DIFF_CONTEXT\]/, 1]
  abort "Missing private pull request context" unless context

  files = input.each_line.filter_map do |line|
    next unless line.start_with?("- file ")

    name, path = line.delete_prefix("- file ").chomp.split(": ", 2)
    [name, { "path" => path, "bytes" => File.binread(path).bytes }]
  end.to_h
  File.write("review-composer-input.json", JSON.generate({ "context" => context, "files" => files }))
  result.merge!("summary" => "Read the staged review context and both files.", "attachments" => [])
end

puts JSON.generate(type: "thread.started", thread_id: "synthetic-pr-review-session")
puts JSON.generate(type: "turn.started")
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
