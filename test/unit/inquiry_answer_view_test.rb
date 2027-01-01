# frozen_string_literal: true

require_relative "../../app/result_views"

agent = { "key" => "fixture", "project_key" => "fixture" }
answer = {
  "kind" => "message", "role" => "user", "created_at" => "2026-01-01T00:00:00Z",
  "metadata" => { "inquiry_id" => "first", "client_request_id" => "reply" }
}
render = lambda do |text, metadata = answer["metadata"]|
  block = answer.merge("content" => text, "metadata" => metadata)
  TnextResultViews.new(agent, [block], "Fixture", nil, nil).render
end

text = JSON.generate("extra_notes" => "<b>Keep</b>\nNext", "item_count" => 0, "enabled" => false,
                     "missing" => nil, "empty" => [], "user_feedback" => nil)
html = render.call(text)
abort "Missing legacy labels" unless html.include?("<dt>Extra Notes</dt>") && html.include?("<dt>Item Count</dt>")
abort "Missing answer values" unless html.include?("&lt;b&gt;Keep&lt;/b&gt;\nNext") && html.include?("<dd>0</dd>") &&
                                     html.include?("<dd>No</dd>")
abort "Empty fields shown" if html.match?(/<dt>(Missing|Empty|User Feedback)<\/dt>/)

agent["inquiry_fields_by_id"] = {
  "other" => [{ "key" => "item_count", "label" => "Wrong run" }],
  "first" => [{ "key" => "item_count", "label" => "Items < 5" }, { "key" => "extra_notes", "label" => "Notes" }]
}
html = render.call(text)
grid = html[/<dl class="task-settings-grid inquiry-answer-grid">.*?<\/dl>/m]
abort "Incorrect field order or labels" unless grid.scan(/<dt>(.*?)<\/dt>/).flatten == ["Items &lt; 5", "Notes", "Enabled"]
abort "Ordinary JSON formatted as an answer" if render.call(text, {}).include?("inquiry-answer")

["Plain <text>\nNext", "{broken", "[1, 2]", "false"].each do |plain|
  expected = %(<pre class="inquiry-answer-text">#{TnextResultHTML.escape(plain)}</pre>)
  abort "Changed plain answer" unless render.call(plain).include?(expected)
end
puts "PASS labeled inquiry answers and plain text fallback"
