# frozen_string_literal: true

require "tmpdir"
require_relative "../support/assertions"
require_relative "../../app/local_state"
require_relative "../../app/agent_runs"
require_relative "../../app/agent_catalog"

class LocalStateMigrationTest
  include Assertions

  class InterruptedState < TnextLocalState
    private

    def migrate(db, version)
      super
      raise IOError, "Interrupted before commit"
    end
  end

  def run
    Dir.mktmpdir do |root|
      @path = File.join(root, TnextLocalState::DATABASE_NAME)
      File.open(@path, "w", 0o600) {}
      database do |db|
        TnextLocalState::MIGRATIONS.first.each { |sql| db.statement_rows(sql) }
        db.statement_rows("INSERT INTO documents VALUES ('agent', 'saved', '{}')")
        db.statement_rows("PRAGMA user_version = 1")
      end
      original = snapshot
      begin
        InterruptedState.new(root).prepare
        raise "Expected interruption"
      rescue IOError => error
        equal("Interrupted before commit", error.message)
      end
      equal(original, snapshot)

      state = TnextLocalState.new(root)
      state.prepare
      version, indexes, data = snapshot
      equal(4, version)
      assert(indexes.include?(["documents_kind"]))
      equal(original.last, data)
      upgraded = File.binread(@path)
      state.prepare
      equal(upgraded, File.binread(@path))

      archive_pages(root, state)
      database { |db| db.statement_rows("PRAGMA user_version = 999") }
      newer = File.binread(@path)
      begin
        state.prepare
        raise "Expected rejection"
      rescue IOError => error
        equal("Unsupported state database schema version 999.", error.message)
      end
      equal(newer, File.binread(@path))
    end
  end

  private

  def archive_pages(root, state)
    path = File.join(root, "catalog.json")
    state.write("settings", "catalog", { "projects" => [{ "key" => "atlas", "path" => root }] })
    projects = TnextProjectCatalog.read(path).fetch("projects")
    runs = TnextAgentRuns.new(root, "codex", [])
    count = 0
    reads = TracePoint.new(:call) { |event| count += 1 if event.method_id == :public_agent }
    page = lambda do |number, search = ""|
      count = 0
      reply = reads.enable do
        runs.dispatch("GET", "/agents/archived", nil, projects, { "page" => number, "per_page" => 100, "q" => search }).last
      end
      equal(reply.fetch("agents").size, count)
      reply
    end
    equal([], page.call(1)["agents"])
    parent = runs.dispatch("POST", "/agents", { "name" => "Coordinator", "project_key" => "atlas", "prompt" => "Review",
                                               "start" => false }, projects, {}).last.fetch("agent")
    27.times do |index|
      key = "atlas-agent-#{index.to_s.rjust(24, '0')}"
      state.save_agent("key" => key, "project_key" => "atlas", "name" => index == 26 ? "Éclair" : "Tied",
                       "delegation_edge" => { "id" => index.to_s, "parent_key" => parent["key"] },
                       "archived" => true, "archived_at" => "2026-01-01T00:00:00Z", "phase" => "idle")
      equal(nil, page.call(1).dig("pagination", "next_page")) if index == 24
    end
    # Count actual full documents returned by SQLite, including the rows
    # fetched to construct delegation references.
    documents = []
    queries = []
    database_reads = TracePoint.new(:return) do |event|
      next unless event.method_id == :statement_rows
      sql = event.binding.local_variable_get(:sql)
      queries << sql
      next unless sql.start_with?("SELECT body FROM documents")
      event.return_value.each do |row|
        record = JSON.parse(row.first)
        documents << record["key"] if record["archived"]
      end
    end
    catalog = database_reads.enable { TnextAgentCatalog.new(path, runs) }
    equal([], documents)
    children = catalog.agents.first.dig("delegation", "children")
    equal(27, children.size)
    equal(["archived"], children.map { |child| child["state"] }.uniq)
    equal("Éclair", children.last["name"])
    equal(1, queries.count { |sql| sql.include?("delegation_edge.parent_key") })
    queries.clear
    database_reads.enable { runs.archive_page(projects, { "page" => 2, "include_total" => "false" }) }
    equal(2, documents.size)
    assert(queries.none? { |sql| sql.include?("count(*)") })
    first = page.call(1)
    second = page.call(2)
    equal([25, 2], [first["agents"].size, second["agents"].size])
    equal([2, nil], [first.dig("pagination", "next_page"), second.dig("pagination", "next_page")])
    keys = (first["agents"] + second["agents"]).map { |agent| agent["key"] }
    equal(keys.sort, keys)
    equal(27, keys.uniq.length)
    equal(["Éclair"], page.call(1, "écl")["agents"].map { |agent| agent["name"] })
    equal(parent["key"], second["agents"].last.dig("delegation", "parent", "key"))
    revision = runs.archive_revision
    state.write("settings", "managed-prompts", { "run_output" => "Custom output" })
    equal(revision, runs.archive_revision)
    state.write("settings", "catalog", { "projects" => projects })
    assert(runs.archive_revision > revision)
    state.save_agent(state.read("agent", keys.last).merge("archived_at" => "2026-01-02T00:00:00Z"))
    newest = [keys.last] + keys.first(26)
    orders = { "agent_name_asc" => keys, "agent_name_desc" => keys.reverse, "agent_updated_desc" => newest,
               "agent_updated_asc" => keys, "relevancy" => newest }
    orders.each do |sort, expected|
      ordered = [1, 2].flat_map do |number|
        runs.archive_page(projects, { "sort" => sort, "page" => number })["agents"]
      end
      equal(expected, ordered.map { |agent| agent["key"] })
    end
    equal(25, page.call(1, "atlas")["agents"].size)
    puts "Active catalog read zero full archived documents for 27 child references."
    puts "Archived projections for active, page 1, page 2, search = 0, 25, 2, 1"
  end

  def database
    db = TnextSQLiteDatabase.new(@path)
    yield db
  ensure
    db.close if db
  end

  def snapshot
    database do |db|
      [db.statement_rows("PRAGMA user_version").first.first.to_i,
       db.statement_rows("SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name"),
       db.statement_rows("SELECT * FROM documents")]
    end
  end
end

LocalStateMigrationTest.new.run
