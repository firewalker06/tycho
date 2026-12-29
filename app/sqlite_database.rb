# frozen_string_literal: true

if RUBY_ENGINE == "spinel"
  require_relative "sqlite_library_native"
else
  require_relative "sqlite_library_ruby"
end

class TnextSQLiteDatabase
  class Error < IOError; end

  OK = 0
  ROW = 100
  DONE = 101
  READ_WRITE = 2
  READ_WRITE_CREATE = 6

  def initialize(path, create: false)
    flags = create ? READ_WRITE_CREATE : READ_WRITE
    code, @handle = TnextSQLiteLibrary.open(path, flags)
    raise Error, "Cannot open SQLite database (#{code})." unless code == OK

    check(TnextSQLiteLibrary.sqlite3_busy_timeout(@handle, 5000))
  rescue Error
    close
    raise
  end

  def close
    TnextSQLiteLibrary.sqlite3_close(@handle) if @handle
  end

  def statement_rows(sql, values = [])
    code, statement = TnextSQLiteLibrary.prepare(@handle, sql)
    check(code)
    values.each_with_index do |value, index|
      text = value.to_s
      check(TnextSQLiteLibrary.sqlite3_bind_text(statement, index + 1, text, text.bytesize, -1))
    end

    rows = []
    columns = TnextSQLiteLibrary.sqlite3_column_count(statement)
    loop do
      status = TnextSQLiteLibrary.sqlite3_step(statement)
      return rows if status == DONE

      check(status, ROW)
      rows << Array.new(columns) do |column|
        TnextSQLiteLibrary.text(TnextSQLiteLibrary.sqlite3_column_text(statement, column))
      end
    end
  ensure
    TnextSQLiteLibrary.sqlite3_finalize(statement) if statement
  end

  private

  def check(code, expected = OK)
    return if code == expected

    message = TnextSQLiteLibrary.text(TnextSQLiteLibrary.sqlite3_errmsg(@handle))
    raise Error, "SQLite (#{code}): #{message}"
  end
end
