# frozen_string_literal: true

require "json"
require_relative "local_state"
require_relative "sqlite_database"

# Prototype: an optional, local full-text search index over the SQLite-backed
# conversation pages that TnextLocalState already builds and serves (see
# local_state.rb, TnextLocalState#index_conversation and #conversation_page,
# and TnextAgentRuns#conversation in agent_runs.rb).
#
# This index lives in its own sidecar database file next to state.sqlite3. It
# never writes to state.sqlite3 and never changes its schema or SCHEMA_VERSION
# gate, so a host can rebuild, discard, or skip it without risk to the shipped
# conversation index. Search text comes only from conversation_pages, which
# already carries each block's content and attachment-reference metadata, so
# a search match can point back to saved attachments without any separate
# metadata store.
class TnextConversationSearch
  DATABASE_NAME = "conversation-search.sqlite3"
  SCHEMA = "CREATE VIRTUAL TABLE conversation_search USING fts5(agent_key UNINDEXED, position UNINDEXED, kind UNINDEXED, text)"

  def initialize(state_dir)
    @root = File.expand_path(state_dir)
    @state_path = File.join(@root, TnextLocalState::DATABASE_NAME)
    @path = File.join(@root, DATABASE_NAME)
  end

  # Rebuilds the search index from the conversation_pages table in the main
  # state database. Returns the number of indexed rows.
  def rebuild
    rows = read_source_rows
    File.delete(@path) if File.file?(@path)
    File.open(@path, File::WRONLY | File::CREAT | File::EXCL, 0o600).close
    db = TnextSQLiteDatabase.new(@path, create: false)
    db.statement_rows("BEGIN IMMEDIATE")
    db.statement_rows(SCHEMA)
    indexed = 0
    rows.each do |agent_key, position, block_json|
      block = JSON.parse(block_json)
      text = searchable_text(block)
      next if text.empty?

      db.statement_rows("INSERT INTO conversation_search (agent_key, position, kind, text) VALUES (?, ?, ?, ?)",
                         [agent_key, position, block["kind"].to_s, text])
      indexed += 1
    end
    db.statement_rows("COMMIT")
    indexed
  ensure
    db.close if db
  end

  # Returns matches ordered by relevance. Each match identifies the agent and
  # the block position in conversation_pages, plus a highlighted snippet of
  # the matched text (which can come from message content, a tool result, a
  # run summary, or an attachment reference's title, description, path, or
  # URL).
  def search(term, agent_key: nil, limit: 20)
    return [] if term.to_s.strip.empty? || !File.file?(@path)

    db = TnextSQLiteDatabase.new(@path)
    sql = +"SELECT agent_key, position, kind, snippet(conversation_search, 3, '[', ']', '...', 12) " \
          "FROM conversation_search WHERE conversation_search MATCH ?"
    values = [phrase_query(term)]
    if agent_key
      sql << " AND agent_key = ?"
      values << agent_key
    end
    sql << " ORDER BY rank LIMIT #{Integer(limit)}"
    db.statement_rows(sql, values).map do |row|
      { "agent_key" => row[0], "position" => row[1].to_i, "kind" => row[2], "snippet" => row[3] }
    end
  ensure
    db.close if db
  end

  private

  def read_source_rows
    source = TnextSQLiteDatabase.new(@state_path)
    source.statement_rows("SELECT agent_key, position, block FROM conversation_pages ORDER BY agent_key, position")
  ensure
    source.close if source
  end

  def searchable_text(block)
    parts = [block["content"], block["tool_name"]]
    metadata = block["metadata"]
    parts.concat(attachment_texts(metadata)) if metadata.is_a?(Hash)
    parts.compact.map(&:to_s).reject(&:empty?).join("\n")
  end

  def attachment_texts(metadata)
    Array(metadata["attachments"]).filter_map do |item|
      next unless item.is_a?(Hash)

      [item["title"], item["description"], item["path"], item["url"]].compact.join(" ")
    end
  end

  def phrase_query(term)
    %("#{term.to_s.gsub('"', '""')}")
  end
end
