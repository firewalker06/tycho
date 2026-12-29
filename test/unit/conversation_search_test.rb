# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "../../app/conversation_search"
require_relative "../support/assertions"
require_relative "../support/local_state"

include Assertions

# Demonstrates the optional SQLite full-text search prototype against the
# already-shipped conversation_pages table (see local_state.rb). It seeds two
# agents' conversation pages directly, the same way TnextAgentRuns#conversation
# already does in production, then rebuilds and queries the search index.
def demonstrates_full_text_search
  Dir.mktmpdir("tnext-conversation-search-") do |root|
    state = TnextStateFixture.open(root)
    budget_blocks = [
      { "kind" => "message", "role" => "user", "content" => "Please review the quarterly budget numbers", "metadata" => nil },
      { "kind" => "run_summary", "content" => "Finished the quarterly review", "metadata" => { "attachments" => [
        { "type" => "link", "title" => "Budget report", "description" => "Signed quarterly totals",
          "url" => "https://files.example.test/budget-report.pdf" }
      ] } }
    ]
    lunch_blocks = [
      { "kind" => "message", "role" => "assistant", "content" => "Let's get lunch after the meeting", "metadata" => nil }
    ]
    state.index_conversation("agent-budget", "v1", budget_blocks, [], "digest-budget")
    state.index_conversation("agent-lunch", "v1", lunch_blocks, [], "digest-lunch")

    empty_dir = File.join(root, "never-built")
    Dir.mkdir(empty_dir)
    equal([], TnextConversationSearch.new(empty_dir).search("anything"))

    search = TnextConversationSearch.new(root)
    equal(3, search.rebuild)

    by_content = search.search("quarterly")
    equal(%w[agent-budget agent-budget], by_content.map { |hit| hit.fetch("agent_key") }.sort)
    equal(%w[message run_summary], by_content.map { |hit| hit.fetch("kind") }.sort)

    by_attachment = search.search("Budget report")
    equal(1, by_attachment.length)
    equal("agent-budget", by_attachment.first.fetch("agent_key"))
    equal(1, by_attachment.first.fetch("position"))
    assert(by_attachment.first.fetch("snippet").include?("["), "The snippet must highlight the matched attachment text")

    equal([], search.search("lunch", agent_key: "agent-budget"))
    equal(1, search.search("lunch").length)
    equal([], search.search("   "))
  end
end

demonstrates_full_text_search
puts "PASS SQLite-backed conversation full-text search"
