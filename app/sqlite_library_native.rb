# frozen_string_literal: true

module TnextSQLiteLibrary
  ffi_lib "sqlite3"

  ffi_func :sqlite3_open_v2, [:str, :ptr, :int, :ptr], :int
  ffi_func :sqlite3_close, [:ptr], :int
  ffi_func :sqlite3_busy_timeout, [:ptr, :int], :int
  ffi_func :sqlite3_errmsg, [:ptr], :str
  ffi_func :sqlite3_prepare_v2, [:ptr, :str, :int, :ptr, :ptr], :int
  ffi_func :sqlite3_bind_text, [:ptr, :int, :str, :int, :ptr], :int
  ffi_func :sqlite3_step, [:ptr], :int
  ffi_func :sqlite3_finalize, [:ptr], :int
  ffi_func :sqlite3_column_count, [:ptr], :int
  ffi_func :sqlite3_column_text, [:ptr, :int], :str

  ffi_buffer :database_output, 8
  ffi_buffer :statement_output, 8
  ffi_read_ptr :read_pointer, 0

  OUTPUT_LOCK = Mutex.new

  def self.open(path, flags)
    OUTPUT_LOCK.synchronize do
      code = TnextSQLiteLibrary.sqlite3_open_v2(path, TnextSQLiteLibrary.database_output, flags, nil)
      [code, TnextSQLiteLibrary.read_pointer(TnextSQLiteLibrary.database_output)]
    end
  end

  def self.prepare(database, sql)
    OUTPUT_LOCK.synchronize do
      code = TnextSQLiteLibrary.sqlite3_prepare_v2(database, sql, -1, TnextSQLiteLibrary.statement_output, nil)
      [code, TnextSQLiteLibrary.read_pointer(TnextSQLiteLibrary.statement_output)]
    end
  end

  def self.text(value)
    value.to_s
  end
end
