# frozen_string_literal: true

require "tmpdir"
require_relative "../support/assertions"
require_relative "../../app/local_state"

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
      equal(2, version)
      assert(indexes.include?(["documents_kind"]))
      equal(original.last, data)
      upgraded = File.binread(@path)
      state.prepare
      equal(upgraded, File.binread(@path))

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
