# frozen_string_literal: true

require "tmpdir"
require_relative "../../app/result_views"
require_relative "../../app/agent_runs"

agent = { "key" => "fixture-parent", "name" => "Fixture parent", "project_key" => "fixture" }
block = {
  "kind" => "delegation_callback",
  "created_at" => "2026-01-01T00:00:00Z",
  "metadata" => {
    "agent_reference" => { "key" => "fixture-child", "name" => "Fixture child", "state" => "active" },
    "delegation_report" => {
      "run_number" => 2, "status" => "partial", "summary" => "Synthetic callback result",
      "summary_sections" => [
        { "type" => "text", "text" => "## Callback details" },
        { "type" => "link", "text" => "Inline evidence", "url" => "https://example.test/inline" },
        { "type" => "link", "text" => "Second inline label", "url" => "https://example.test/inline" },
        { "type" => "link", "text" => "Removed inline evidence", "url" => "https://example.test/removed" }
      ],
      "attachments" => [
        { "type" => "link", "title" => "Saved evidence", "url" => "https://example.test/saved" },
        { "type" => "link", "title" => "Saved copy of inline evidence", "url" => "https://example.test/inline" },
        { "type" => "link", "title" => "Removed saved evidence", "url" => "https://example.test/removed",
          "id" => "fixture-removed", "agent_key" => "fixture-child", "removed" => true }
      ]
    }
  }
}

def expect_callback(html, expected)
  expected.each do |text|
    abort "Delegation callback omitted #{text.inspect}" unless html.include?(text)
  end
end

common = [
  'data-delegation-event="delegation_callback"',
  'href="#agent/fixture-child" aria-label="Open subagent Fixture child"',
  "<strong>Fixture child</strong>",
  "Synthetic callback result",
  'href="https://example.test/saved"'
]
render = -> { TnextResultViews.new(agent, [block], "Fixture project", nil, nil).render }
html = render.call
abort "Callback repeated the run status" if html.include?("partial · Run #2")
expect_callback(html, common + [
  "<h4>Callback details</h4>",
  ">Inline evidence</a>",
  ">Second inline label</a>",
  "Removed inline evidence (unavailable)"
])
abort "Delegation callback linked to removed evidence" if html.include?('href="https://example.test/removed"')
abort "Delegation callback repeated a rendered target" if
  html.include?("Saved copy of inline evidence") || html.include?("Removed saved evidence")

block.dig("metadata", "delegation_report").delete("summary_sections")
html = render.call
expect_callback(html, common + [">Saved copy of inline evidence</a>", "Removed saved evidence (unavailable)"])
abort "Delegation callback rendered a section that was absent" if html.include?("Callback details")
puts "PASS delegation callback with structured sections, removed links or no sections"

saved = { "child_key" => "gone", "report_id" => "fixture-report", "summary" => "Saved result",
          "delivery_state" => "parent_archived", "finished_at" => "2026-01-01T00:00:00Z" }
history = TnextAgentRuns.allocate.send(:delegation_history, agent.merge("delegation_reports" => [saved]), [], [])
html = TnextResultViews.new(agent, history, "Fixture project", nil, nil).render
expect_callback(html, ["Saved result", "Parent archived. Tycho kept this report in history.", "Unavailable agent is unavailable"])
puts "PASS saved result and archive notice for a missing child"

file = { "type" => "file", "title" => "Saved notes", "path" => "/child/notes.txt",
         "id" => "saved-file", "agent_key" => "gone", "blob_path" => "/attachments/saved-file/blob" }
saved["attachments"] = [file]
saved["summary_sections"] = [{ "type" => "attachment", "attachment" => file }]
history = TnextAgentRuns.allocate.send(:delegation_history, agent.merge("delegation_reports" => [saved]), [], [])
html = TnextResultViews.new(agent, history, "Fixture project", nil, nil).render
expect_callback(html, ["Saved result", "Saved notes (unavailable)"])
abort "Missing owner retained file actions" if html.include?("saved-file") || html.include?("/child/notes.txt")
abort "Saved file repeated" unless html.scan("Saved notes").length == 1
puts "PASS missing child keeps one inactive saved file label"

Dir.mktmpdir("legacy-report") do |root|
  TnextLocalState.new(root).prepare
  runs = TnextAgentRuns.allocate
  runs.instance_variable_set(:@attachments, TnextAttachments.new(root))
  workspace = File.join(root, "project")
  Dir.mkdir(workspace)
  path = File.join(root, "report.txt")
  File.write(path, "older result")
  old = { "current_run_id" => "old", "result_details" => { "attachments" => [{ "type" => "file", "path" => path }] } }
  child = { "key" => "child", "workspace" => workspace, "current_run_id" => "new", "history" => [old] }
  label = { "type" => "file", "title" => "Report", "id" => "outside-#{'a' * 32}", "outside_workspace" => true }
  report = { "run_id" => "old", "attachments" => [label] }
  recovered = runs.send(:child_report, child, report)
  abort "Missing callback file" unless recovered["attachments"].first["path"] == path
  child["history"].clear
  lost = runs.send(:child_report, child, report)["attachments"].first
  expect_callback(TnextAttachmentViews.row(lost), ["Report (unavailable)", "attach the file again with its full path"])
end
puts "PASS old callback files use the original run or explain how to attach again"
