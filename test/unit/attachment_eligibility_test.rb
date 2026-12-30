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
  File.binwrite(path, safe)
  reads = 0
  scans = 0
  trace = TracePoint.new(:call) do |event|
    next unless event.defined_class == TnextWorkspaceFiles

    if event.method_id == :read_file && event.binding.local_variable_get(:full)
      reads += 1
    elsif event.method_id == :reject_secret && event.binding.local_variable_get(:text).bytesize > TnextAttachments::PREVIEW_LIMIT
      scans += 1
    end
  end
  resolve = -> { catalog.reference(record, item, nil) }
  trace.enable do
    allowed = resolve.call
    abort "Missing download" unless allowed["size_bytes"] == safe.bytesize
    3.times { abort "Eligibility changed" unless resolve.call == allowed }
    abort "Expected one full scan, got #{scans}" unless scans == 1
    abort "Unchanged file read repeatedly" unless File::ALT_SEPARATOR || reads == 1

    # Keep the size and mtime unchanged to exercise change-time invalidation.
    timestamp = File.mtime(path)
    File.binwrite(path, restricted)
    File.utime(timestamp, timestamp, path)
    2.times { abort "Late credential allowed" unless resolve.call["unavailable"] }
    abort "Repeated restricted scan" unless scans == 2
    begin
      catalog.blob(allowed, root)
      abort "Stale download allowed"
    rescue TnextWorkspaceFiles::Error => error
      raise unless error.code == "sensitive"
    end

    File.binwrite(path + ".new", safe)
    File.rename(path + ".new", path)
    abort "Replacement still rejected" unless resolve.call == allowed
    File.unlink(path)
    abort "Deleted file allowed" unless resolve.call["unavailable"]
  end
end
puts "PASS unchanged attachments reuse eligibility, changes and downloads recheck it"

# Model NTFS creation time on hosts where ctime changes on writes.
class WindowsAttachmentFiles < TnextWorkspaceFiles
  private

  def download_digest_required?
    true
  end

  def file_snapshot(stat)
    super.merge("ctime_seconds" => 0, "ctime_nsec" => 0)
  end
end

Dir.mktmpdir("attachment-ntfs") do |root|
  files = WindowsAttachmentFiles.new(root)
  cache = {}
  path = File.join(root, "report.txt")
  prefix = "ordinary report line\n" * 30_000
  timestamp = Time.at(1_700_000_000)
  %w[ordinary password ordinary].each do |key|
    content = prefix + "#{key}=synthetic-fixture-value\n"
    File.binwrite(path, content)
    File.utime(timestamp, timestamp, path)
    expected = key == "password" ? nil : content.bytesize
    2.times do
      size = files.downloadable_size("report.txt", TnextAttachments::PREVIEW_LIMIT, cache)
      abort "Stale decision for unchanged Windows timestamps and size" unless size == expected
    end
  end
end
puts "PASS Windows eligibility follows content when timestamps and size match"
