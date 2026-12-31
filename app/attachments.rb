# frozen_string_literal: true

require "digest"
require "json"
require "uri"
require "time"
require_relative "local_state"
require_relative "agent_run_platform"
require_relative "result_markdown"
require_relative "workspace_files"

# A result names a source. The catalog gives it a stable ID and records
# removals independently of the immutable run history and the source file.
class TnextAttachments
  PREVIEW_LIMIT = 512 * 1024
  HTML_LIMIT = 5_000_000
  HTML_ASSET_LIMIT = 2 * 1024 * 1024
  HTML_ASSET_TYPES = {
    ".css" => "text/css", ".js" => "application/javascript", ".mjs" => "application/javascript",
    ".gif" => "image/gif", ".jpg" => "image/jpeg", ".jpeg" => "image/jpeg", ".png" => "image/png",
    ".svg" => "image/svg+xml", ".webp" => "image/webp", ".woff" => "font/woff", ".woff2" => "font/woff2"
  }.freeze
  HTML_ASSET_PATTERN = /\b(?:href|src)\s*=\s*(["'])(.*?)\1/i
  MIME_TYPES = TnextWorkspaceFiles::IMAGE_TYPES.merge(
    ".md" => "text/markdown", ".markdown" => "text/markdown", ".txt" => "text/plain",
    ".html" => "text/html", ".htm" => "text/html", ".json" => "application/json",
    ".jsonl" => "application/x-ndjson", ".csv" => "text/csv", ".pdf" => "application/pdf"
  ).freeze

  def initialize(state_dir)
    @state = TnextLocalState.new(state_dir)
    @download_eligibility = {}
    @uploads = File.join(File.expand_path(state_dir), "message-attachments")
  end

  def index(record, runs)
    items = {}
    runs.each do |run|
      details = run["result_details"] || run
      sources(details).each do |item|
        entry = reference(record, item, run["finished_at"])
        items[entry["id"]] ||= entry if entry && !entry["removed"]
      end
    end
    array(record["queue_entries"]).each do |entry|
      files = if entry["source"] == "inquiry_answer"
                inquiry_references(record, entry)
              else
                uploads(record, entry)
              end
      files.each { |item| items[item["id"]] = item unless item["removed"] }
    end
    items.values
  end

  def project_agent_uploads(key)
    File.join(@uploads, key)
  end

  def inquiry_references(record, entry)
    array(entry["inquiry_attachments"]).each_with_index.map do |file, index|
      key = record["key"]
      id = inquiry_attachment_id(key, entry["id"], index)
      title = file["title"]
      extension = File.extname(title).downcase
      mime = MIME_TYPES[extension]
      format = if TnextWorkspaceFiles::IMAGE_TYPES[extension]
                 "image"
               elsif mime == "text/markdown"
                 "markdown"
               else
                 "text"
               end
      {
        "id" => id, "agent_key" => key, "type" => "file", "title" => title, "path" => title,
        "mime_type" => mime, "format" => format, "size_bytes" => file["size_bytes"],
        "inquiry_upload" => true, "archived" => record["archived"] == true,
        "read_only" => record["archived"] == true || !record["archive_requested_at"].nil?,
        "removed" => !!@state.read("removed-attachment", id), "blob_path" => "/attachments/#{id}/blob"
      }
    end
  end

  def store_uploads(record, entry_id, files)
    return [] if files.empty?

    make_upload_directory(@uploads)
    make_upload_directory(File.join(@uploads, record["key"]))
    files.each_with_index.map do |(title, bytes), index|
      id = Digest::SHA256.hexdigest(JSON.generate([record["key"], entry_id, index]))[0, 32]
      TnextAgentRunPlatform.replace(upload_path(record["key"], id), bytes)
      { "id" => id, "agent_key" => record["key"], "filename" => title, "title" => title,
        "type" => "file", "size_bytes" => bytes.bytesize }
    end
  end

  def uploads(record, entry)
    return [] if entry["source"] != "user" || %w[discarded removed].include?(entry["state"])

    array(entry["message_uploads"]).select { |asset| asset["id"].to_s.match?(/\A[0-9a-f]{32}\z/) }.map do |asset|
      id = asset["id"]
      name = asset["filename"].to_s
      path = upload_path(record["key"], id)
      kind = workspace_file(name)
      asset.merge(kind).merge(
        "type" => "file", "title" => name, "path" => path, "agent_key" => record["key"],
        "source" => "remote_upload", "blob_path" => "/attachments/#{id}/blob",
        "archived" => record["archived"] == true,
        "read_only" => record["archived"] == true || !record["archive_requested_at"].nil?,
        "removed" => !!@state.read("removed-attachment", id)
      )
    end
  end

  # Keep the original reference in private history so a missing source can
  # return. Bind the result to the target observed before publishing the run.
  def register_files(record, details)
    workspace = record["workspace"].to_s
    checks = {}
    failures = []
    each_result_file(details) do |item, field|
      path = expanded_path(item["path"], workspace)
      checks[path] ||= path ? check_file(path, workspace, nil) : { "file_error" => "invalid" }
      item.merge!(checks[path])
      failures << [field, item["file_error"]] if item["file_error"] && failures.length < 30
    end
    failures
  end

  # Match the registered path and resolved target across both attachment lists.
  # A correction may omit unavailable files or change the order of the rest.
  def working_file_references(record, details)
    references = []
    each_result_file(details) do |item, _field|
      next if item["file_error"]

      references << [expanded_path(item["path"], record["workspace"].to_s), item["target_digest"]]
    end
    references
  end

  def references(record, metadata, finished_at)
    links = section_links(metadata)
    entries = (array(metadata["attachments"]) + links).filter_map { |item| result_reference(record, item, finished_at) }
    sections = array(metadata["summary_sections"]).map do |section|
      if section["type"] == "attachment"
        section.merge("attachment" => result_reference(record, section["attachment"], finished_at))
      else
        section
      end
    end
    result = metadata.dup
    result["attachments"] = entries if metadata["attachments"].is_a?(Array) || !links.empty?
    result["summary_sections"] = sections if metadata["summary_sections"].is_a?(Array)
    result
  end

  def reference(record, item, finished_at)
    return nil unless item.is_a?(Hash)

    type = item["type"]
    workspace = record["workspace"].to_s
    target = case type
             when "link" then TnextResultHTML.external_url(item["url"])
             when "file"
               return lost_reference(item) if !item["path"] && (item["outside_workspace"] || item["unavailable"])

               candidate = expanded_path(item["path"], workspace)
               return unavailable_file(record, item, item["path"], "invalid") unless candidate

               candidate
             end
    return nil unless target

    key = record["key"]
    id = Digest::SHA256.hexdigest(JSON.generate([key, type, target]))[0, 32]
    if type == "file"
      expected = item["target_digest"] || recovered_target(id, finished_at, target)
    end
    id, removed = registration(id, finished_at)
    if type == "file"
      checked = check_file(target, workspace, expected)
      # Honor existing removals before assigning a target-specific URL to a link.
      digest = checked["target_digest"]
      if !removed && digest != Digest::SHA256.hexdigest(target)
        id = Digest::SHA256.hexdigest(JSON.generate([id, digest]))[0, 32]
        id, removed = registration(id, finished_at)
      end
      if checked["file_error"]
        return unavailable_file(record, item, target, checked["file_error"]).merge("removed" => removed)
      end
    end

    title = item["title"].is_a?(String) ? item["title"].strip : ""
    title = type == "link" ? target : File.basename(target) if title.empty?
    entry = {
      "id" => id, "agent_key" => key, "type" => type, "title" => title,
      "description" => item["description"].is_a?(String) ? item["description"] : nil,
      "archived" => record["archived"] == true,
      "read_only" => record["archived"] == true || !record["archive_requested_at"].nil?,
      "removed" => removed
    }
    return entry.merge("url" => target, "format" => "link") if type == "link"

    entry.merge!(workspace_file(target))
    entry.merge!(checked)
    entry.merge("path" => target, "blob_path" => "/attachments/#{id}/blob")
  end

  def detail(item, workspace, record = nil)
    return item unless item["type"] == "file"

    if item["inquiry_upload"]
      bytes = inquiry_upload(item, record)
      return item.merge("content_error" => "Attachment file is not readable.") unless bytes
      return item if item["format"] == "image"

      text = bytes.dup.force_encoding(Encoding::UTF_8)
      return item.merge("format" => "binary") if bytes.include?("\0") || !text.valid_encoding?

      return item.merge("content" => text, "content_truncated" => false)
    end

    limit = item["format"] == "html" ? HTML_LIMIT : PREVIEW_LIMIT
    files, relative = attachment_source(item, workspace)
    if item["format"] == "image"
      return item.merge("size_bytes" => files.attachment_size(relative))
    end

    bytes, size = files.attachment(relative, limit, true)
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    if bytes.include?("\0") || (!text.valid_encoding? && size <= limit)
      return item.merge("format" => "binary", "size_bytes" => size)
    end

    result = item.merge("content" => text.scrub, "size_bytes" => size, "content_truncated" => size > limit)
    if item["format"] == "html" && size <= limit
      result["preview_assets"] = html_assets(result["content"], item, workspace)
    end
    result
  rescue Errno::ENOENT, Errno::ENOTDIR
    item.merge("content_error" => "Attachment file is not readable.", "source_missing" => true)
  rescue TnextWorkspaceFiles::Error, SystemCallError, IOError
    item.merge("content_error" => "Attachment file is not readable.")
  end

  def blob(item, workspace, record = nil)
    return nil unless item["type"] == "file"

    if item["inquiry_upload"]
      bytes = inquiry_upload(item, record)
      return bytes && [item["mime_type"] || "application/octet-stream", bytes]
    end

    files, relative = attachment_source(item, workspace)
    bytes, = files.attachment(relative, 0, false, true)
    [item["mime_type"] || "application/octet-stream", bytes]
  rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES, Errno::ELOOP
    nil
  end

  def add_file_sizes(items, workspace)
    items.each do |item|
      item["size_bytes"] ||= file_size(item, workspace) if item["type"] == "file" && item["path"]
    end
  end

  def file_size(item, workspace)
    return item["size_bytes"] if item["inquiry_upload"]

    files, relative = attachment_source(item, workspace)
    files.attachment_size(relative)
  rescue TnextWorkspaceFiles::Error, SystemCallError, IOError
    nil
  end

  def remove(item)
    id = item.fetch("id")
    @state.write("removed-attachment", id, Time.now.utc.iso8601(6))
    return unless item["source"] == "remote_upload"

    @state.write("attachment-cleanup", id, { "id" => id, "agent_key" => item.fetch("agent_key") })
  end

  def finish_removal(intent)
    return if @state.write_transaction_open?

    id = intent.fetch("id")
    path = upload_path(intent.fetch("agent_key"), id)
    begin
      File.unlink(path)
    rescue Errno::ENOENT
      # Another cleanup attempt already deleted the upload.
    end
    @state.delete("attachment-cleanup", id)
  rescue SystemCallError, IOError
    nil
  end

  def recover_removals
    @state.all("attachment-cleanup").each { |intent| finish_removal(intent) }
  end

  def local_path(value, base, workspace)
    candidate = expanded_path(value, base)
    candidate if candidate && !workspace.to_s.empty? && relative_path(candidate, workspace)
  end

  private def expanded_path(value, base)
    return nil unless value.is_a?(String) && !value.empty?
    return nil if value.start_with?("//", "\\")
    return nil if value.match?(/[\x00-\x1f\x7f]/)

    if value.match?(/\Afile:/i)
      uri = URI.parse(value)
      return nil unless ["", "localhost"].include?(uri.host.to_s)
      return nil if uri.query || uri.fragment

      value = self.class.decode_path(uri.path.to_s)
      return nil unless value && value.valid_encoding?
      return nil if value.start_with?("//", "\\")
    elsif value.match?(/\A[A-Za-z]:[\\\/]/)
      return nil unless File::ALT_SEPARATOR == "\\"
    elsif value.match?(/\A[a-z][a-z0-9+.-]*:/i)
      return nil
    end
    return nil if value.empty? || value.match?(/[\x00-\x1f\x7f]/)
    return nil if base.to_s.empty? && !value.start_with?("/")

    File.expand_path(value, base)
  rescue URI::InvalidURIError, ArgumentError
    nil
  end

  def self.decode_path(value)
    URI.decode_www_form_component(value.gsub("+", "%2B"))
  rescue ArgumentError
    nil
  end

  def relative_path(path, workspace)
    root = File.expand_path(workspace)
    prefix = root.end_with?(File::SEPARATOR) ? root : root + File::SEPARATOR
    path.delete_prefix(prefix) if path.start_with?(prefix) && path != prefix
  end

  private

  # Old results have no recorded target. Bind each publication once, before
  # deriving its link ID, so a retarget cannot bypass a previous removal.
  def recovered_target(id, finished_at, path)
    key = Digest::SHA256.hexdigest(JSON.generate([id, finished_at]))
    saved = @state.read("attachment-target", key)
    return saved if saved

    target = begin
      File.realpath(path)
    rescue SystemCallError
      unresolved_target(path)
    end
    transaction = @state.begin_write
    saved = @state.read("attachment-target", key)
    saved ||= @state.write("attachment-target", key, Digest::SHA256.hexdigest(target))
    @state.commit_write(transaction)
    saved
  ensure
    @state.finish_write(transaction)
  end

  def check_file(path, workspace, expected)
    files = TnextResultFile.new(path, workspace, expected)
    limit = workspace_file(path)["format"] == "html" ? HTML_LIMIT : PREVIEW_LIMIT
    size = files.downloadable_size(File.basename(path), limit, @download_eligibility)
    result = { "target_digest" => files.target_digest }
    size ? result.merge("size_bytes" => size) : result.merge("file_error" => "restricted")
  rescue TnextWorkspaceFiles::Error, SystemCallError, IOError => error
    digest = expected || files&.target_digest || Digest::SHA256.hexdigest(unresolved_target(path))
    { "target_digest" => digest, "file_error" => file_error(error, path) }
  end

  # Bind the existing directory, including links such as /tmp on macOS.
  # A missing file may return at its own name but cannot point elsewhere.
  def unresolved_target(path)
    File.join(File.realpath(File.dirname(path)), File.basename(path))
  rescue SystemCallError
    path
  end

  def file_error(error, path)
    case error
    when Errno::ENOENT, Errno::ENOTDIR then File.symlink?(path) ? "broken_link" : "missing"
    when Errno::ELOOP then "broken_link"
    when Errno::EACCES, Errno::EPERM then "permission"
    when TnextWorkspaceFiles::Error then error.code
    else "unreadable"
    end
  end

  def lost_reference(item)
    return unless item["id"].to_s.match?(/\A(?:outside|unavailable)-[0-9a-f]{32}\z/)

    item.slice("type", "title", "id").merge("unavailable" => true, "file_error" => item["file_error"] || "lost")
  end

  def unavailable_file(record, item, candidate, error)
    # The prefix keeps display-only entries out of attachment resource routes.
    digest = Digest::SHA256.hexdigest(JSON.generate([record["key"], candidate]))[0, 32]
    title = item["title"].to_s.strip
    title = "Result file" if title.empty? || title.match?(%r{[/\\:%\x00-\x1f\x7f]})
    if candidate.is_a?(String) && !candidate.include?("\0") && title.downcase.include?(File.basename(candidate).downcase)
      title = "Result file"
    end
    { "type" => "file", "title" => title, "id" => "unavailable-#{digest}", "unavailable" => true, "file_error" => error }
  end

  def inquiry_attachment_id(key, entry_id, index)
    Digest::SHA256.hexdigest(JSON.generate([key, "inquiry-upload", entry_id, index]))[0, 32]
  end

  def inquiry_upload(item, record)
    return nil unless record && record["key"] == item["agent_key"]

    array(record["queue_entries"]).each do |entry|
      next unless entry["source"] == "inquiry_answer"

      array(entry["inquiry_attachments"]).each_with_index do |file, index|
        if inquiry_attachment_id(record["key"], entry["id"], index) == item["id"]
          return file.fetch("content_base64").unpack1("m0")
        end
      end
    end
    nil
  end

  def attachment_source(item, workspace)
    path = item.fetch("path")
    if item["source"] == "remote_upload"
      root = File.join(@uploads, item["agent_key"])
      return [TnextWorkspaceFiles.new(root), relative_path(path, root)]
    end

    [TnextResultFile.new(path, workspace, item["target_digest"]), File.basename(path)]
  end

  def upload_path(owner, id)
    File.join(@uploads, owner, id)
  end

  def make_upload_directory(path)
    Dir.mkdir(path, 0o700)
  rescue Errno::EEXIST
    raise unless File.directory?(path) && !File.symlink?(path)
  end

  def workspace_file(path)
    extension = File.extname(path).downcase
    mime = MIME_TYPES[extension]
    format = if TnextWorkspaceFiles::IMAGE_TYPES[extension]
               "image"
             elsif mime == "text/html"
               "html"
             elsif mime == "text/markdown"
               "markdown"
             else
               "text"
             end
    { "mime_type" => mime, "format" => format }
  end

  def registration(id, finished_at)
    published = finished_at && Time.iso8601(finished_at)
    marker = @state.read("removed-attachment", id)
    while marker
      removed_at = Time.iso8601(marker)
      return [id, true] unless published && published > removed_at

      id = Digest::SHA256.hexdigest(JSON.generate([id, removed_at.iso8601(6)]))[0, 32]
      marker = @state.read("removed-attachment", id)
    end
    [id, false]
  rescue ArgumentError
    [id, !marker.nil?]
  end

  def html_assets(text, item, workspace)
    document = item["path"]
    relative = relative_path(document, workspace)
    return {} unless relative && item["target_digest"]

    files = TnextWorkspaceFiles.new(workspace)
    return {} unless files.attachment_target?(relative, item["target_digest"])

    remaining = HTML_ASSET_LIMIT
    assets = {}
    text.scan(HTML_ASSET_PATTERN).map(&:last).uniq.each do |ref|
      break if remaining == 0

      next if ref.empty? || ref.start_with?("/", "#") || ref.match?(/\A[a-z][a-z0-9+.-]*:/i)

      value = self.class.decode_path(ref.split(/[?#]/, 2).first.to_s)
      path = local_path(value, File.dirname(document), workspace)
      next unless path

      mime = HTML_ASSET_TYPES[File.extname(path).downcase]
      next unless mime

      relative = relative_path(path, workspace)
      bytes, size = files.attachment(relative, remaining, true)
      next if size > remaining

      remaining -= size
      assets[ref] = "data:#{mime};base64,#{[bytes].pack("m0")}"
    rescue TnextWorkspaceFiles::Error, SystemCallError, IOError
      next
    end
    assets
  end

  def result_reference(record, item, finished_at)
    return nil unless item.is_a?(Hash)

    # Keep legacy labels in run history. Only the registry assigns IDs and owners.
    reference(record, item, finished_at) || item.slice("type", "title", "path", "url", "description", "mime_type")
  end

  # Keep the original indexes, including nullable entries, for correction feedback.
  def each_result_file(details)
    Array(details["attachments"]).each_with_index do |item, index|
      yield item, "$.attachments[#{index}].path" if item.is_a?(Hash) && item["type"] == "file"
    end
    Array(details["summary_sections"]).each_with_index do |section, index|
      next unless section.is_a?(Hash) && section["type"] == "attachment"

      item = section["attachment"]
      yield item, "$.summary_sections[#{index}].attachment.path" if item.is_a?(Hash) && item["type"] == "file"
    end
  end

  def sources(details)
    embedded = array(details["summary_sections"]).select { |section| section["type"] == "attachment" }
    array(details["attachments"]) + array(embedded.map { |section| section["attachment"] }) + section_links(details)
  end

  def section_links(details)
    array(details["summary_sections"]).filter_map do |section|
      next unless section["type"] == "link"

      url = TnextResultHTML.external_url(section["url"])
      { "type" => "link", "title" => section["text"], "url" => url } if url
    end
  end

  def array(value)
    value.is_a?(Array) ? value.select { |item| item.is_a?(Hash) } : []
  end
end
