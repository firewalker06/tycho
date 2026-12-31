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

Dir.mktmpdir("attachment-source") do |root|
  TnextLocalState.new(root).prepare
  catalog = TnextAttachments.new(root)
  workspace = File.join(root, "project")
  Dir.mkdir(workspace)
  record = { "key" => "agent", "workspace" => workspace }
  path = File.join(root, "report.txt")
  File.write(path, "external")
  item = { "type" => "file", "title" => "Report", "path" => "../report.txt" }
  allowed = catalog.reference(record, item, nil)
  abort "Relative external result missing" unless allowed["path"] == path && catalog.blob(allowed, workspace).last == "external"
  old = item.merge("id" => "outside-#{'a' * 32}", "outside_workspace" => true)
  lost = old.reject { |field, _| field == "path" }
  details = { "attachments" => [old, lost] }
  recovered, unavailable = catalog.references(record, details, nil)["attachments"]
  abort "Old file not recovered" unless recovered == allowed && catalog.index(record, [details]) == [allowed, unavailable]
  abort "Lost path has actions" if unavailable["blob_path"] || unavailable["path"]
  File.write(File.join(root, "other.js"), "unregistered")
  File.write(File.join(root, "report.html"), '<script src="other.js"></script>')
  html = catalog.reference(record, item.merge("path" => "../report.html"), nil)
  abort "Unregistered external asset included" unless catalog.detail(html, workspace)["preview_assets"].empty?
end
puts "PASS external results, legacy records and isolated HTML assets"

Dir.mktmpdir("attachment-registration") do |root|
  TnextLocalState.new(root).prepare
  catalog = TnextAttachments.new(root)
  workspace = File.join(root, "workspace")
  Dir.mkdir(workspace)
  record = { "key" => "agent", "workspace" => workspace }
  file = ->(path) { { "type" => "file", "path" => path } }
  path = File.join(root, "report.txt")
  File.write(path, "report")
  other = File.join(root, "other.txt")
  File.write(other, "other")
  secret = File.join(root, ".env")
  File.write(secret, "private")
  items = [file.call(File::ALT_SEPARATOR ? path : "file://#{path}"), file.call("."), file.call("absent"), file.call(secret)]
  expected = [nil, "wrong_type", "missing", "restricted"]
  unless File::ALT_SEPARATOR
    File.symlink(path, File.join(workspace, "linked"))
    File.symlink(secret, File.join(workspace, "private"))
    File.symlink("absent", File.join(workspace, "broken"))
    items.push(file.call("broken"), file.call("private"))
    expected.push("broken_link", "restricted")
    unless Process.uid.zero?
      File.chmod(0, other)
      items << file.call(other)
      expected << "permission"
    end
  end
  embedded = file.call(File::ALT_SEPARATOR ? path : "linked")
  details = { "attachments" => items, "summary_sections" => [{ "type" => "attachment", "attachment" => embedded }] }
  catalog.register_files(record, details)
  abort "Incorrect creation errors" unless items.map { |item| item["file_error"] } == expected
  abort "Did not check both sources at creation" unless items.first["size_bytes"] == 6 && embedded["size_bytes"] == 6
  next if File::ALT_SEPARATOR

  # A temporary folder may be a link, as with /tmp on macOS.
  File.symlink(workspace, File.join(root, "alias"))
  restored = file.call(File.join(root, "alias", "restored.txt"))
  errors = catalog.register_files(record, { "attachments" => [nil, restored] })
  abort "Wrong missing field" unless errors == [["$.attachments[1].path", "missing"]]
  File.write(File.join(workspace, "restored.txt"), "restored")
  abort "Restored file rejected" unless catalog.reference(record, restored, nil)["blob_path"]
  File.unlink(File.join(root, "alias"))
  Dir.mkdir(File.join(root, "replacement"))
  File.symlink("replacement", File.join(root, "alias"))
  File.write(File.join(root, "replacement", "restored.txt"), "different")
  abort "Changed parent allowed" unless catalog.reference(record, restored, nil)["file_error"] == "changed"

  File.chmod(0o600, other)
  original = catalog.reference(record, embedded, nil)
  abort "Linked result unreadable" unless catalog.detail(original, workspace)["content"] == "report"
  unless Process.uid.zero?
    File.chmod(0, path)
    abort "Revoked permission ignored" unless catalog.reference(record, embedded, nil)["file_error"] == "permission"
    abort "Revoked download allowed" if catalog.blob(original, workspace)
    File.chmod(0o600, path)
  end
  File.unlink(File.join(workspace, "linked"))
  File.symlink(other, File.join(workspace, "linked"))
  File.symlink(other, File.join(workspace, "absent"))
  [embedded, items[2], items[4]].each do |item|
    abort "Substituted link allowed" unless catalog.reference(record, item, nil)["file_error"] == "changed"
  end
  abort "Old preview followed new link" if catalog.detail(original, workspace)["content"]
  replacement = catalog.reference(record, file.call("linked"), nil)
  abort "New link reused old URL" if original["id"] == replacement["id"]
end
puts "PASS registration checks regular files, permissions, missing files and link targets"
