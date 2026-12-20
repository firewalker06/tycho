#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Expected the local harness protocol" unless ARGV.first == "exec" && ARGV.include?("--output-schema")

prompt = STDIN.read
report = prompt.include?("Audit Atlas totals") ? "Atlas audit report" : "Atlas delivery report"
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
result = schema.fetch("required").to_h { |key| [key, nil] }
file = File.expand_path("shipping-checklist.txt")
File.write(file, "Atlas shipping checklist\nCompare the export totals.\n")
attachment = {
  "type" => "file", "title" => "Shipping checklist", "path" => file,
  "url" => nil, "description" => nil, "mime_type" => "text/plain"
}
attachments = [attachment]
if prompt.include?("Save the shipping guide as an attachment.")
  attachments << { "type" => "link", "title" => "Shipping guide", "url" => "https://example.test/atlas-shipping",
                   "path" => nil, "description" => nil, "mime_type" => nil }
end
result.merge!(
  "status" => "success", "summary" => report,
  "attachments" => attachments,
  "summary_sections" => [
    { "type" => "text", "text" => (["# #{report}"] + 44.times.map { |index| "Shipping note #{index + 1} compares the Atlas export totals." }).join("\n\n"),
      "url" => nil, "attachment" => nil },
    { "type" => "link", "text" => "Shipping guide", "url" => "https://example.test/atlas-shipping", "attachment" => nil }
  ]
)
puts JSON.generate(type: "thread.started", thread_id: "atlas-shipping")
puts JSON.generate(type: "turn.started")
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "item.completed", item: { type: "agent_message", text: JSON.generate(result) })
puts JSON.generate(type: "turn.completed", usage: {})
