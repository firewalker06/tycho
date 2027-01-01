# frozen_string_literal: true

require "json"
require "time"
require_relative "sqlite_database"

class TnextLocalState
  DATABASE_NAME = "state.sqlite3"
  # Invalid documents must remain readable by backup verification and recovery.
  AGENT_JSON = "CASE WHEN json_valid(body) THEN body END"
  ARCHIVE_SCOPE = "kind = 'agent' AND json_extract(#{AGENT_JSON}, '$.archived') = 1 AND " \
                  "coalesce(json_extract(#{AGENT_JSON}, '$.clone_pending'), 0) = 0 AND coalesce(json_extract(#{AGENT_JSON}, '$.project_hidden_at_archive'), 0) = 0"
  ARCHIVE_PROJECT = "json_extract(#{AGENT_JSON}, '$.project_key')"
  ARCHIVE_NAME = "coalesce(json_extract(#{AGENT_JSON}, '$.name'), key)"
  ARCHIVE_ACTIVITY = "coalesce(json_extract(#{AGENT_JSON}, '$.archived_at'), json_extract(#{AGENT_JSON}, '$.updated_at'), " \
                     "json_extract(#{AGENT_JSON}, '$.finished_at'), json_extract(#{AGENT_JSON}, '$.started_at'), json_extract(#{AGENT_JSON}, '$.created_at'), '')"
  MIGRATIONS = [[
    "CREATE TABLE documents (kind TEXT NOT NULL, key TEXT NOT NULL, body TEXT NOT NULL, PRIMARY KEY (kind, key))",
    "CREATE TABLE revisions (kind TEXT PRIMARY KEY, revision INTEGER NOT NULL)",
    "CREATE TABLE logs (key TEXT PRIMARY KEY, length INTEGER NOT NULL)",
    "CREATE TABLE log_chunks (log_key TEXT NOT NULL, offset INTEGER NOT NULL, body TEXT NOT NULL, PRIMARY KEY (log_key, offset)) WITHOUT ROWID",
    "CREATE TABLE agent_work (agent_key TEXT PRIMARY KEY, due_at TEXT NOT NULL)",
    "CREATE INDEX agent_work_due ON agent_work (due_at, agent_key)",
    "CREATE TABLE delegation_work (agent_key TEXT PRIMARY KEY)",
    "CREATE TABLE schedule_work (schedule_key TEXT PRIMARY KEY, due_at TEXT NOT NULL)",
    "CREATE INDEX schedule_work_due ON schedule_work (due_at, schedule_key)",
    "CREATE TABLE conversation_pages (agent_key TEXT NOT NULL, position INTEGER NOT NULL, block TEXT NOT NULL, PRIMARY KEY (agent_key, position)) WITHOUT ROWID",
    "CREATE TABLE conversation_versions (agent_key TEXT PRIMARY KEY, version TEXT NOT NULL, size INTEGER NOT NULL, digest TEXT NOT NULL, summaries TEXT NOT NULL)"
  ], [
    # Support document scans in insertion order within each kind.
    "CREATE INDEX documents_kind ON documents (kind)"
  ], [
    "CREATE INDEX catalog_agents ON documents (coalesce(json_extract(#{AGENT_JSON}, '$.archived'), 0)) WHERE kind = 'agent'",
    "CREATE INDEX catalog_children ON documents (json_extract(#{AGENT_JSON}, '$.delegation_edge.parent_key')) WHERE kind = 'agent'",
    "CREATE INDEX archive_order ON documents (#{ARCHIVE_ACTIVITY} DESC, key, #{ARCHIVE_PROJECT}, #{ARCHIVE_NAME}, " \
      "json_extract(#{AGENT_JSON}, '$.result')) WHERE #{ARCHIVE_SCOPE}",
  ], [
    "CREATE TABLE archive_names (key TEXT PRIMARY KEY, name TEXT NOT NULL)",
    "CREATE INDEX archive_names_order ON archive_names (name, key)",
    *%w[INSERT UPDATE DELETE].map { |operation| "DROP TRIGGER IF EXISTS archive_#{operation.downcase}" },
    *%w[INSERT UPDATE DELETE].map do |operation|
      row = operation == "DELETE" ? "OLD" : "NEW"
      condition = "#{row}.kind = 'agent' AND json_extract(CASE WHEN json_valid(#{row}.body) THEN #{row}.body END, '$.archived') = 1"
      relevant = "#{row}.kind = 'settings' AND #{row}.key IN ('catalog', 'connected-servers')"
      "CREATE TRIGGER archive_#{operation.downcase} AFTER #{operation} ON documents " \
        "WHEN (#{condition}) OR (#{relevant}) BEGIN " \
        "INSERT INTO revisions (kind, revision) VALUES ('archive', 1) ON CONFLICT (kind) DO UPDATE SET revision = revision + 1; END"
    end
  ]].freeze
  SCHEMA_VERSION = MIGRATIONS.length

  def initialize(root)
    @path = File.join(File.expand_path(root), DATABASE_NAME)
  end

  def prepare
    raise IOError, "State database must be a regular, private file." if File.symlink?(@path)

    begin
      File.open(@path, File::WRONLY | File::CREAT | File::EXCL, 0o600) {}
    rescue Errno::EEXIST
      private_mode = File::ALT_SEPARATOR == "\\" || (File.stat(@path).mode & 0o077).zero?
      raise IOError, "State database must be a regular, private file." unless File.file?(@path) && private_mode
    end
    db = TnextSQLiteDatabase.new(@path, create: true)
    loop do
      db.statement_rows("BEGIN IMMEDIATE")
      version = db.statement_rows("PRAGMA user_version").first.first.to_i
      if version.negative? || version > SCHEMA_VERSION
        raise IOError, "Unsupported state database schema version #{version}."
      end
      if version == SCHEMA_VERSION
        db.statement_rows("COMMIT")
        break
      end
      migrate(db, version)
      db.statement_rows("COMMIT")
    end
    nil
  ensure
    db.close if db
  end

  def database_diagnostics
    version = query("PRAGMA user_version").first.first.to_i
    { "path" => File.realpath(@path), "user_version" => version }
  end

  def migrate(db, version)
    MIGRATIONS[version].each { |statement| db.statement_rows(statement) }
    if version == 3
      db.statement_rows("SELECT key, #{ARCHIVE_NAME} FROM documents WHERE #{ARCHIVE_SCOPE}").each do |key, name|
        db.statement_rows("INSERT INTO archive_names VALUES (?, ?)", [key, name.downcase])
      end
    end
    db.statement_rows("PRAGMA user_version = #{version + 1}")
  end
  private :migrate

  def read(kind, key)
    value = nil
    query("SELECT body FROM documents WHERE kind = ? AND key = ?", [kind, key]).each do |row|
      body = row[0].force_encoding(Encoding::UTF_8)
      raise JSON::ParserError, "Invalid UTF-8 in SQLite document" unless body.valid_encoding?

      value = JSON.parse(body)
    end
    value
  end

  def all(kind)
    query("SELECT body FROM documents WHERE kind = ? ORDER BY rowid", [kind]).map { |row| JSON.parse(row.first) }
  end

  def agent_exists?(key)
    !query("SELECT 1 FROM documents WHERE kind = 'agent' AND key = ?", [key]).empty?
  end

  def catalog_records(archived)
    flag = archived ? 1 : 0
    query("SELECT body FROM documents WHERE kind = 'agent' AND coalesce(json_extract(#{AGENT_JSON}, '$.archived'), 0) = #{flag} ORDER BY rowid")
      .map { |row| JSON.parse(row.first) }
  end

  # The archive index holds the fields needed for ranking. Only the
  # selected keys are used to read full documents.
  def archive_keys(projects, query, size, offset, include_total: true)
    return [[], 0, false] if projects.empty?

    keys = projects.map { |project| project["key"] }
    slots = keys.map { "?" }.join(", ")
    scope = "#{ARCHIVE_SCOPE} AND #{ARCHIVE_PROJECT} IN (#{slots})"
    rank = ""
    search = query["q"].to_s.strip.downcase
    unless search.empty?
      matches = projects.filter_map do |project|
        priority = %w[name group key].index { |field| project[field].to_s.downcase.include?(search) }
        [project["key"], priority + 1] if priority
      end
      project_rank = matches.map { |_, priority| "WHEN ? THEN #{priority}" }.join(" ")
      fallback = matches.empty? ? "4" : "CASE #{ARCHIVE_PROJECT} #{project_rank} ELSE 4 END"
      rank = "CASE WHEN instr(folded.name, ?) > 0 THEN 0 ELSE #{fallback} END"
      keys = [search] + matches.map(&:first) + keys
    end
    order = case query["sort"]
            when "agent_name_asc", "alphabetical" then "name, key"
            when "agent_name_desc" then "name DESC, key DESC"
            when "agent_updated_asc", "updated_asc" then "activity, key"
            when "relevancy" then "result IS 'no_action_needed', activity DESC, key"
            else "activity DESC, key"
            end
    by_name = order.start_with?("name")
    names = by_name || !rank.empty?
    name = names ? "folded.name" : "NULL"
    tables = if by_name && rank.empty?
               "archive_names folded INDEXED BY archive_names_order CROSS JOIN documents USING (key)"
             elsif names
               "documents INDEXED BY archive_order JOIN archive_names folded USING (key)"
             else
               "documents INDEXED BY archive_order"
             end
    source = "FROM (SELECT key, #{ARCHIVE_ACTIVITY} AS activity, #{name} AS name, " \
             "json_extract(#{AGENT_JSON}, '$.result') AS result, #{rank.empty? ? '0' : rank} AS priority " \
             "FROM #{tables} WHERE #{scope})"
    unless rank.empty?
      source += " WHERE priority < 4"
      order = "priority, #{order}"
    end
    total = query("SELECT count(*) #{source}", keys).first.first.to_i if include_total
    rows = query("SELECT key #{source} ORDER BY #{order} LIMIT ? OFFSET ?", keys + [size + 1, offset])
    [rows.first(size).map(&:first), total, rows.size > size]
  end

  def catalog_children(keys, status: false)
    return [] if keys.empty?

    slots = keys.map { "?" }.join(", ")
    catalog_references("json_extract(#{AGENT_JSON}, '$.delegation_edge.parent_key') IN (#{slots})", keys, status)
  end

  def catalog_parent(key, status: false)
    catalog_references("key = ?", [key], status).first
  end

  def catalog_references(condition, keys, status)
    fields = %w[project_key name phase result delegation_edge pending_inquiry_answer_id]
    columns = fields.map { |field| "'#{field}', json_extract(#{AGENT_JSON}, '$.#{field}')" }
    flags = %w[archived clone_pending project_hidden_at_archive archive_requested_at]
    columns += flags.map { |field| "'#{field}', nullif(json_extract(#{AGENT_JSON}, '$.#{field}'), 0)" }
    columns << "'inquiry_dismissed', json_extract(#{AGENT_JSON}, '$.inquiry.dismissed')"
    columns << "'has_inquiry', json_type(#{AGENT_JSON}, '$.inquiry') = 'object'"
    if status
      answer_id = "json_extract(#{AGENT_JSON}, '$.pending_inquiry_answer_id')"
      columns << "'has_pending_answer', CASE WHEN #{answer_id} IS NOT NULL THEN EXISTS (" \
                 "SELECT 1 FROM json_each(#{AGENT_JSON}, '$.queue_entries') AS entry " \
                 "WHERE entry.type = 'object' AND json_extract(entry.value, '$.id') = #{answer_id}) ELSE 0 END"
      columns << "'invalid_inquiry', json_type(#{AGENT_JSON}, '$.inquiry') NOT IN ('null', 'false') AND (" \
                 "json_type(#{AGENT_JSON}, '$.inquiry') != 'object' OR " \
                 "json_type(#{AGENT_JSON}, '$.inquiry.fields') IS NOT 'array' OR " \
                 "json_extract(#{AGENT_JSON}, '$.inquiry.id') IS NOT json_extract(#{AGENT_JSON}, '$.current_run_id'))"
    end
    sql = "SELECT json_object('key', key, #{columns.join(', ')}) FROM documents WHERE kind = 'agent' AND #{condition} ORDER BY rowid"
    query(sql, keys).map { |row| JSON.parse(row.first) }
  end
  private :catalog_references

  def write(kind, key, value)
    transaction = begin_write
    query("INSERT INTO documents (kind, key, body) VALUES (?, ?, ?) ON CONFLICT (kind, key) DO UPDATE SET body = excluded.body", [kind, key, JSON.generate(value)])
    if kind == "agent" && value["archived"]
      query("REPLACE INTO archive_names (key, name) VALUES (?, ?)", [key, (value["name"] || key).downcase])
    end
    increment_revision(kind)
    commit_write(transaction)
    value
  ensure
    finish_write(transaction)
  end

  def delete(kind, key)
    transaction = begin_write
    query("DELETE FROM documents WHERE kind = ? AND key = ?", [kind, key])
    query("DELETE FROM archive_names WHERE key = ?", [key]) if kind == "agent"
    increment_revision(kind)
    commit_write(transaction)
  ensure
    finish_write(transaction)
  end

  def save_agent(record)
    key = record.fetch("key")
    transaction = begin_write
    write("agent", key, record)
    delegated = self.class.delegation_work?(record)
    if delegated
      query("INSERT OR IGNORE INTO delegation_work (agent_key) VALUES (?)", [key])
    else
      query("DELETE FROM delegation_work WHERE agent_key = ?", [key])
    end
    due_at = self.class.next_agent_work(record)
    save_recovery_checkpoint(record, due_at || delegated || record["archive_intent"] || record["clone_pending"])
    if due_at
      query("INSERT INTO agent_work (agent_key, due_at) VALUES (?, ?) ON CONFLICT (agent_key) DO UPDATE SET due_at = excluded.due_at", [key, due_at])
    else
      query("DELETE FROM agent_work WHERE agent_key = ?", [key])
    end
    commit_write(transaction)
  ensure
    finish_write(transaction)
  end

  def delete_agent(key)
    transaction = begin_write
    delete("agent", key)
    delete("agent-recovery", key)
    query("DELETE FROM delegation_work WHERE agent_key = ?", [key])
    query("DELETE FROM agent_work WHERE agent_key = ?", [key])
    query("DELETE FROM conversation_pages WHERE agent_key = ?", [key])
    query("DELETE FROM conversation_versions WHERE agent_key = ?", [key])
    commit_write(transaction)
  ensure
    finish_write(transaction)
  end

  def agent_recovery_holds
    transaction = begin_write
    holds = query("SELECT key, body FROM documents WHERE kind = 'agent-recovery' ORDER BY key").filter_map do |key, body|
      reason = recovery_reason(key, JSON.parse(body), read("agent", key))
      { "agent_key" => key, "reason" => reason } if reason
    rescue JSON::ParserError
      { "agent_key" => key, "reason" => "Invalid recovery checkpoint" }
    end
    commit_write(transaction)
    holds
  ensure
    finish_write(transaction)
  end

  def agent_recovery_reason(record)
    key = record.fetch("key")
    checkpoint = read("agent-recovery", key)
    recovery_reason(key, checkpoint, record) if checkpoint
  rescue JSON::ParserError
    "Invalid recovery checkpoint"
  end

  # Drive these joins from the work tables so SQLite can bound the due-time scan.
  def due_agents(now)
    query("SELECT d.body FROM agent_work w CROSS JOIN documents d WHERE w.due_at <= ? AND d.kind = 'agent' AND d.key = w.agent_key ORDER BY w.due_at, w.agent_key", [now]).map do |row|
      JSON.parse(row[0])
    end
  end

  def delegation_agents
    query("SELECT d.body FROM delegation_work w CROSS JOIN documents d WHERE d.kind = 'agent' AND d.key = w.agent_key").map do |row|
      JSON.parse(row[0])
    end
  end

  def save_schedules(schedules, metadata)
    transaction = begin_write
    previous = all("schedule").to_h { |record| [record.fetch("key"), record] }
    schedules.each do |record|
      key = record.fetch("key")
      next if previous.delete(key) == record

      save_schedule(record)
    end
    previous.each_key do |key|
      delete("schedule", key)
      query("DELETE FROM schedule_work WHERE schedule_key = ?", [key])
    end
    write("scheduler", "definitions", metadata) unless (read("scheduler", "definitions") || {}) == metadata
    commit_write(transaction)
  ensure
    finish_write(transaction)
  end

  def save_schedule(record)
    key = record.fetch("key")
    transaction = begin_write
    write("schedule", key, record)
    due_at = self.class.next_schedule_work(record)
    if due_at
      query("INSERT INTO schedule_work (schedule_key, due_at) VALUES (?, ?) ON CONFLICT (schedule_key) DO UPDATE SET due_at = excluded.due_at", [key, due_at])
    else
      query("DELETE FROM schedule_work WHERE schedule_key = ?", [key])
    end
    commit_write(transaction)
  ensure
    finish_write(transaction)
  end

  def due_schedules(now)
    query("SELECT d.body FROM schedule_work w CROSS JOIN documents d WHERE w.due_at <= ? AND d.kind = 'schedule' AND d.key = w.schedule_key ORDER BY w.due_at, w.schedule_key", [now]).map do |row|
      JSON.parse(row[0])
    end
  end

  def log_offset(key)
    offset = 0
    query("SELECT length FROM logs WHERE key = ?", [key]).each { |row| offset = row[0].to_i }
    offset
  end

  def append_log_chunk(key, offset, data, bytes)
    query("INSERT INTO log_chunks (log_key, offset, body) VALUES (?, ?, ?)", [key, offset, data])
    query("REPLACE INTO logs (key, length) VALUES (?, ?)", [key, offset + bytes])
  end

  def log_chunks(key, offset = nil)
    if offset
      query("SELECT body FROM log_chunks WHERE log_key = ? AND offset < ? ORDER BY offset", [key, offset]).map(&:first)
    else
      query("SELECT body FROM log_chunks WHERE log_key = ? ORDER BY offset", [key]).map(&:first)
    end
  end

  def log_keys(prefix)
    query("SELECT key FROM logs WHERE key >= ? AND key < ?", [prefix, prefix.delete_suffix("/") + "0"]).map(&:first)
  end

  def remove_logs(prefix)
    transaction = begin_write
    log_keys(prefix).each do |key|
      query("DELETE FROM log_chunks WHERE log_key = ?", [key])
      query("DELETE FROM logs WHERE key = ?", [key])
    end
    commit_write(transaction)
  ensure
    finish_write(transaction)
  end

  def conversation_page(agent_key, version, before, limit)
    total = nil
    digest = nil
    summary_text = nil
    query("SELECT size, digest, summaries FROM conversation_versions WHERE agent_key = ? AND version = ?", [agent_key, version]).each do |row|
      total = row[0].to_i
      digest = row[1]
      summary_text = row[2]
    end
    return nil unless total

    ending = [total - before, 0].max
    first = [ending - limit, 0].max
    # The version predicate also protects the read if another process replaced the index.
    blocks = query("SELECT p.block FROM conversation_pages p JOIN conversation_versions v ON p.agent_key = v.agent_key WHERE p.agent_key = ? AND v.version = ? AND p.position >= ? AND p.position < ? ORDER BY p.position",
                   [agent_key, version, first, ending]).map { |row| JSON.parse(row[0]) }
    return nil unless blocks.length == ending - first

    { "conversation" => blocks, "conversation_block_count" => total, "conversation_digest" => digest,
      "conversation_window_start" => first, "conversation_has_older" => first > 0, "run_summaries" => JSON.parse(summary_text) }
  end

  def index_conversation(agent_key, version, blocks, summaries, digest)
    transaction = begin_write
    query("DELETE FROM conversation_pages WHERE agent_key = ?", [agent_key])
    blocks.each_with_index do |block, position|
      query("INSERT INTO conversation_pages (agent_key, position, block) VALUES (?, ?, ?)", [agent_key, position, JSON.generate(block)])
    end
    query("REPLACE INTO conversation_versions (agent_key, version, size, digest, summaries) VALUES (?, ?, ?, ?, ?)",
          [agent_key, version, blocks.length, digest, JSON.generate(summaries)])
    commit_write(transaction)
  ensure
    finish_write(transaction)
  end

  def revisions(kinds)
    saved = query("SELECT kind, revision FROM revisions").to_h
    kinds.map { |kind| saved[kind] }
  end

  def begin_write
    return nil if write_transaction_open?

    previous = Thread.current[:tnext_local_state]
    database = TnextSQLiteDatabase.new(@path)
    database.statement_rows("BEGIN IMMEDIATE")
    transaction = [@path, database, previous]
    Thread.current[:tnext_local_state] = transaction
    transaction
  rescue IOError
    database.close if database
    raise
  end

  def commit_write(transaction)
    return unless transaction

    _, database = transaction
    database.statement_rows("COMMIT")
  end

  def finish_write(transaction)
    return unless transaction

    _, database, previous = transaction
    Thread.current[:tnext_local_state] = previous
    database.close
  end

  def write_transaction_open?
    !active_database.nil?
  end

  def self.delegation_work?(record)
    !Array(record["delegation_outbox"]).empty?
  end

  def self.next_agent_work(record)
    return nil if record["archived"] || record["clone_pending"]
    return "" if record["context_pending_at"] || %w[pending claimed running].include?(record["phase"])

    Array(record["queue_entries"]).filter_map do |entry|
      state = entry["state"]
      next if entry["source"] == "inquiry_answer" || %w[completed removed discarded].include?(state)
      next if %w[dispatching in_progress].include?(state) && !entry["accepted_queued"] && !%w[schedule delegation_callback].include?(entry["source"])

      entry["not_before"].to_s
    end.min
  end

  def self.next_schedule_work(record)
    return nil if record["archived"]
    return "" if record["pending_context_replacement"] || record["pending_dispatch"] || record["archiving_target"] ||
                 !Array(record["active_dispatches"]).empty? ||
                 record["last_status"] == "started" || record["last_status"] == "queued" || record["last_status"] == "stopped"

    due = record["next_due_at"].to_s
    finish = record["ends_at"].to_s
    return "" if due.empty?

    next_due = Time.iso8601(due)
    next_due = [next_due, Time.iso8601(finish)].min unless finish.empty?
    next_due.utc.iso8601(6)
  end

  private

  # Save the expected revisions in the transaction that publishes resumable work.
  def save_recovery_checkpoint(record, pending)
    key = record.fetch("key")
    if pending
      write("agent-recovery", key, {
        "agent_revision" => record["revision"], "queue_revision" => record["queue_revision"] || 0,
        "focus_revision" => focus_revision(key)
      })
    elsif read("agent-recovery", key)
      delete("agent-recovery", key)
    end
  end

  def focus_revision(key)
    focus = read("focus", key)
    return 0 unless focus

    revision = focus["revision"] if focus.is_a?(Hash)
    revision if revision.is_a?(Integer) && revision >= 0
  rescue JSON::ParserError
    nil
  end

  def recovery_reason(key, checkpoint, record)
    return "Invalid recovery checkpoint" unless checkpoint.is_a?(Hash)
    return "Missing agent record" unless record
    return "Invalid agent record" unless record.is_a?(Hash) && record["key"] == key
    return "Agent revision mismatch" unless revision_matches?(record["revision"], checkpoint["agent_revision"])
    return "Queue revision mismatch" unless revision_matches?(record.fetch("queue_revision", 0), checkpoint["queue_revision"])

    # A separate Focus edit may advance the document after this operation committed.
    revision = focus_revision(key)
    expected = checkpoint["focus_revision"]
    return "Invalid Focus revision" unless revision && expected.is_a?(Integer) && expected >= 0
    return "Focus revision moved back" if revision < expected

    nil
  end

  def revision_matches?(actual, expected)
    actual.is_a?(Integer) && actual >= 0 && actual.eql?(expected)
  end

  def increment_revision(kind)
    query("INSERT INTO revisions (kind, revision) VALUES (?, 1) ON CONFLICT (kind) DO UPDATE SET revision = revision + 1", [kind])
  end

  def active_database
    current = Thread.current[:tnext_local_state]
    return nil unless current

    path, database = current
    database if path == @path
  end

  def query(sql, values = [])
    database = active_database
    if database
      database.statement_rows(sql, values)
    else
      connection = TnextSQLiteDatabase.new(@path)
      connection.statement_rows(sql, values)
    end
  ensure
    connection.close if connection
  end
end
