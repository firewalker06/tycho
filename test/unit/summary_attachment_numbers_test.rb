# frozen_string_literal: true

require_relative "../../app/result_views"

agent = { "key" => "fixture", "name" => "Fixture" }
file = { "type" => "file", "title" => "Old file", "path" => "/old/note.md", "size_bytes" => 30 }
removed = { "type" => "link", "title" => "Removed link", "url" => "https://example.test/gone",
            "id" => "removed", "removed" => true, "agent_key" => "fixture" }
block = {
  "kind" => "run_summary",
  "metadata" => {
    "summary_id" => "first",
    "summary_sections" => [{ "type" => "text", "text" => "Details" }, { "type" => "attachment", "attachment" => file }],
    "attachments" => [removed, { "type" => "link", "title" => "Old link", "url" => "https://example.test/old" }]
  }
}
html = TnextResultViews.new(agent, [block], "Project", "first", nil).render
["#1 / file / 30 B / /old/note.md", "#2 / link / example.test/gone", "#3 / link / example.test/old",
 "Attachment unavailable.", "Removed link (unavailable)", 'href="https://example.test/old"'].each do |label|
  abort "Missing Summary attachment detail #{label.inspect}" unless html.include?(label)
end
abort "Expected link blocks in Conversation and Summary" unless html.scan('data-attachment-kind="links"').length == 2
abort "Removed Summary link opened" if html.include?('href="https://example.test/gone"')
block["metadata"]["summary_sections"] << {
  "type" => "attachment",
  "attachment" => { "type" => "link", "title" => "Archived section", "url" => removed.fetch("url") }
}
html = TnextResultViews.new(agent, [block], "Project", "first", nil).render
abort "Removed section lost its title or number" unless
  html.include?("Archived section (unavailable)") && html.include?("#2 / link / example.test/gone")
abort "Old section restored a removed link" if html.include?('href="https://example.test/gone"')
puts "PASS Sequential Summary attachment numbers and details for removed files and old attachments"
