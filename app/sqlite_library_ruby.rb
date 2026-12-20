# frozen_string_literal: true

require "fiddle/import"

module TnextSQLiteLibrary
  extend Fiddle::Importer

  library = ENV["TNEXT_SQLITE_LIBRARY"]
  library ||= case RUBY_PLATFORM
              when /darwin/ then "/usr/lib/libsqlite3.dylib"
              when /mingw|mswin/ then "sqlite3.dll"
              else "libsqlite3.so.0"
              end
  dlload library

  extern "int sqlite3_open_v2(const char *, void *, int, void *)"
  extern "int sqlite3_close(void *)"
  extern "int sqlite3_busy_timeout(void *, int)"
  extern "char *sqlite3_errmsg(void *)"
  extern "int sqlite3_prepare_v2(void *, const char *, int, void *, void *)"
  extern "int sqlite3_bind_text(void *, int, const char *, int, void *)"
  extern "int sqlite3_step(void *)"
  extern "int sqlite3_finalize(void *)"
  extern "int sqlite3_column_count(void *)"
  extern "char *sqlite3_column_text(void *, int)"

  def self.open(path, flags)
    output = pointer_output
    code = sqlite3_open_v2(path, output, flags, nil)
    [code, output.ptr]
  end

  def self.prepare(database, sql)
    output = pointer_output
    code = sqlite3_prepare_v2(database, sql, -1, output, nil)
    [code, output.ptr]
  end

  def self.pointer_output
    output = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP, Fiddle::RUBY_FREE)
    output[0, Fiddle::SIZEOF_VOIDP] = "\0" * Fiddle::SIZEOF_VOIDP
    output
  end

  def self.text(pointer)
    pointer.null? ? "" : pointer.to_s.force_encoding(Encoding::UTF_8)
  end
end
