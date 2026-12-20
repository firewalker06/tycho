# frozen_string_literal: true

# Compiled and run directly by the pinned Spinel compiler, with the same
# flags as the compiled host (--require-gate --no-inline-hot -O 0). See the
# spinel-search-build and spinel-search-smoke steps in
# test/runners/host_checks.rb. This proves TnextConversationSearch's rebuild
# and search both run correctly as Spinel-compiled native code, not only
# under CRuby (see test/unit/conversation_search_test.rb for the full CRuby
# demonstration this mirrors).

require "fileutils"
require "json"
require "tmpdir"
require_relative "../../app/conversation_search"
require_relative "../../app/local_state"

def fail!(message)
  warn "FAIL #{message}"
  exit 1
end

Dir.mktmpdir("tnext-search-smoke-") do |root|
  state = TnextLocalState.new(root)
  state.prepare
  blocks = [
    { "kind" => "message", "role" => "user", "content" => "Please review the quarterly budget numbers", "metadata" => nil },
    { "kind" => "run_summary", "content" => "Finished the quarterly review", "metadata" => { "attachments" => [
      { "type" => "link", "title" => "Budget report", "description" => "Signed quarterly totals",
        "url" => "https://files.example.test/budget-report.pdf" }
    ] } }
  ]
  state.index_conversation("agent-smoke", "v1", blocks, [], "digest-smoke")

  search = TnextConversationSearch.new(root)
  indexed = search.rebuild
  fail!("rebuild indexed #{indexed}, expected 2") unless indexed == 2

  by_content = search.search("quarterly")
  fail!("content search found #{by_content.length}, expected 2") unless by_content.length == 2

  by_attachment = search.search("Budget report")
  fail!("attachment search found #{by_attachment.length}, expected 1") unless by_attachment.length == 1
  fail!("attachment search missed agent-smoke") unless by_attachment.first.fetch("agent_key") == "agent-smoke"
end

puts "PASS native Spinel build: SQLite conversation full-text search rebuild and search"
