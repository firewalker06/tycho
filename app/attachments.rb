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
               path = item["path"]
               candidate = expanded_path(path, workspace, network: :network)
               return unavailable_file(record, item, path, outside: true) if candidate == :network
               return nil if candidate == File.expand_path(workspace)
               return unavailable_file(record, item, candidate, outside: true) if candidate && !relative_path(candidate, workspace)

               candidate
             end
    return nil unless target

    key = record["key"]
    id = Digest::SHA256.hexdigest(JSON.generate([key, type, target]))[0, 32]
    id, removed = registration(id, finished_at)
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
    entry["path"] = target
    size = result_file_size(entry, workspace)
    return unavailable_file(record, item, target).merge("removed" => removed) unless size

    entry.merge("size_bytes" => size, "blob_path" => "/attachments/#{id}/blob")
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
    root = attachment_root(item, workspace)
    relative = relative_path(item["path"], root)
    files = TnextWorkspaceFiles.new(root)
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
      result["preview_assets"] = html_assets(result["content"], item["path"], workspace, files)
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

    root = attachment_root(item, workspace)
    files = TnextWorkspaceFiles.new(root)
    relative = relative_path(item["path"], root)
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

    root = attachment_root(item, workspace)
    relative = relative_path(item["path"], root)
    TnextWorkspaceFiles.new(root).attachment_size(relative)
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

  private def expanded_path(value, base, network: nil)
    return nil unless value.is_a?(String) && !value.empty?
    return network if value.start_with?("//", "\\")
    return nil if base.to_s.empty? || value.match?(/[\x00-\x1f\x7f]/)

    if value.match?(/\Afile:/i)
      uri = URI.parse(value)
      return network unless ["", "localhost"].include?(uri.host.to_s)
      return nil if uri.query || uri.fragment

      value = self.class.decode_path(uri.path.to_s)
      return nil unless value && value.valid_encoding?
      return network if value.start_with?("//", "\\")
    elsif value.match?(/\A[a-z][a-z0-9+.-]*:/i) && !(File::ALT_SEPARATOR == "\\" && value.match?(/\A[A-Za-z]:[\\\/]/))
      return nil
    end
    return nil if value.empty? || value.match?(/[\x00-\x1f\x7f]/)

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

  # Apply the reader's access and secret checks without loading a whole download.
  def result_file_size(item, workspace)
    limit = item["format"] == "html" ? HTML_LIMIT : PREVIEW_LIMIT
    relative = relative_path(item["path"], workspace)
    TnextWorkspaceFiles.new(workspace).attachment(relative, limit, true).last
  rescue TnextWorkspaceFiles::Error, SystemCallError, IOError
    nil
  end

  def unavailable_file(record, item, candidate, outside: false)
    # The prefix keeps display-only entries out of attachment resource routes.
    digest = Digest::SHA256.hexdigest(JSON.generate([record["key"], candidate]))[0, 32]
    title = item["title"].to_s.strip
    title = "Result file" if title.empty? || title.match?(%r{[/\\:%\x00-\x1f\x7f]})
    title = "Result file" if !outside && title.downcase.include?(File.basename(candidate).downcase)
    prefix = outside ? "outside" : "unavailable"
    flag = outside ? "outside_workspace" : "unavailable"
    { "type" => "file", "title" => title, "id" => "#{prefix}-#{digest}", flag => true }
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

  def attachment_root(item, workspace)
    return workspace unless item["source"] == "remote_upload"

    File.join(@uploads, item["agent_key"])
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

  def html_assets(text, document, workspace, files)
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

    # Delegated reports can already contain the display-only entry.
    if item["outside_workspace"] && item["id"].to_s.match?(/\Aoutside-[0-9a-f]{32}\z/)
      return item.slice("type", "title", "id", "outside_workspace")
    end

    if item["unavailable"] && item["id"].to_s.match?(/\Aunavailable-[0-9a-f]{32}\z/)
      return item.slice("type", "title", "id", "unavailable")
    end

    # Keep legacy labels in run history. Only the registry assigns IDs and owners.
    reference(record, item, finished_at) || item.slice("type", "title", "path", "url", "description", "mime_type")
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
