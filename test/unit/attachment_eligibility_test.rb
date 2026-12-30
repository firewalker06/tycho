# frozen_string_literal: true

require "tmpdir"
require_relative "../../app/attachments"

Dir.mktmpdir("attachment-eligibility") do |root|
  TnextLocalState.new(root).prepare
  catalog = TnextAttachments.new(root)
  record = { "key" => "agent", "workspace" => root }
  item = { "type" => "file", "title" => "Report", "path" => "report.txt" }
  path = File.join(root, item["path"])
  text = "ordinary report line\n" * 30_000
  safe = text + "ordinary=synthetic-fixture-value\n"
  restricted = text + "password=synthetic-fixture-value\n"
  File.write(path, safe)
  reads = 0
  trace = TracePoint.new(:call) do |event|
    next unless event.defined_class == TnextWorkspaceFiles && event.method_id == :read_file

    reads += 1 if event.binding.local_variable_get(:full)
  end
  resolve = -> { catalog.reference(record, item, nil) }
  trace.enable do
    allowed = resolve.call
    abort "Missing download" unless allowed["size_bytes"] == safe.bytesize
    3.times { abort "Eligibility changed" unless resolve.call == allowed }
    abort "Expected one full scan, got #{reads}" unless reads == 1

    # Keep the size and mtime unchanged to exercise change-time invalidation.
    timestamp = File.mtime(path)
    File.write(path, restricted)
    File.utime(timestamp, timestamp, path)
    2.times { abort "Late credential allowed" unless resolve.call["unavailable"] }
    abort "Repeated restricted scan" unless reads == 2
    begin
      catalog.blob(allowed, root)
      abort "Stale download allowed"
    rescue TnextWorkspaceFiles::Error => error
      raise unless error.code == "sensitive"
    end

    File.write(path + ".new", safe)
    File.rename(path + ".new", path)
    abort "Replacement still rejected" unless resolve.call == allowed
    File.unlink(path)
    abort "Deleted file allowed" unless resolve.call["unavailable"]
  end
end
puts "PASS unchanged attachments reuse eligibility, changes and downloads recheck it"
