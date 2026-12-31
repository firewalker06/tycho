# frozen_string_literal: true

require "digest"
require "securerandom"

class TnextWorkspaceFiles
  TEXT_LIMIT = 256 * 1024
  IMAGE_LIMIT = 20 * 1024 * 1024
  DIRECTORY_LIMIT = 5_000
  SEARCH_LIMIT = 10_000
  PATH_LIMIT = 4_096
  DEPTH_LIMIT = 128
  IMAGE_TYPES = {
    ".avif" => "image/avif", ".gif" => "image/gif", ".heic" => "image/heic",
    ".jpeg" => "image/jpeg", ".jpg" => "image/jpeg", ".png" => "image/png",
    ".svg" => "image/svg+xml", ".webp" => "image/webp"
  }.freeze
  EXCLUDED = %w[.bundle .cache .git .hg .svn .terraform .yardoc build coverage dist log logs node_modules pkg tmp vendor].freeze
  PRIVATE_NAMES = %w[.aws .env .envrc .gnupg .netrc .npmrc .pypirc .ssh id_dsa id_ecdsa id_ed25519 id_rsa known_hosts].freeze
  EXAMPLES = %w[.env.example .env.sample credentials.example credentials.sample].freeze
  SECRET_KEY = /api[_-]?key|access[_-]?token|auth[_-]?token|client[_-]?secret|database[_-]?url|db[_-]?url|password|private[_-]?key|secret(?:[_-]?key(?:[_-]?base)?)?|signing[_-]?key|token/i
  SECRET_VALUE = [
    /-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----/,
    /\b(?:AKIA|ASIA)[A-Z0-9]{16}\b|\bAIza[0-9A-Za-z_-]{30,}\b/,
    /\bgh[pousr]_[A-Za-z0-9_]{20,}\b|\b(?:glpat|pypi)-[A-Za-z0-9_-]{16,}\b/,
    /\b(?:npm|hf)_[A-Za-z0-9_-]{16,}\b|\bsk-[A-Za-z0-9_-]{20,}\b|\bsk_live_[A-Za-z0-9]{16,}\b|\bxox[baprs]-[A-Za-z0-9-]{10,}\b/,
    /\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis|rediss|amqp|amqps):\/\/[^\s"']+/i,
    /(?:\A|[\r\n{,])[ \t]*(?:(?:export|const|let|var)[ \t]+)?["']?(?:#{SECRET_KEY})["']?[ \t]*[:=][ \t]*(?:"[^"\r\n]{8,}"|'[^'\r\n]{8,}'|(?!example\b|placeholder\b|redacted\b|changeme\b|null\b|nil\b|false\b|true\b)[A-Za-z0-9_+\/=.-]{8,}(?=[ \t]*(?:[#;,}]|\z|[\r\n])))/i
  ].freeze
  BAD_NAME = /[\x00-\x1f\x7f\\:\/]/

  class Error < StandardError
    attr_reader :status, :code

    def initialize(status, code, message)
      @status = status
      @code = code
      super(message)
    end
  end

  def initialize(configured_path)
    begin
      if configured_path.start_with?("/") || File::ALT_SEPARATOR == "\\" && configured_path.match?(/\A[A-Za-z]:[\\\/]/)
        @root = File.realpath(configured_path)
        @prefix = @root.end_with?(File::SEPARATOR) ? @root : @root + File::SEPARATOR
        return if File.directory?(@root)
      end
    rescue SystemCallError, ArgumentError
      # Use one public error for an unavailable configured root.
    end
    fail_with(404, "workspace_unavailable", "Project workspace is unavailable")
  end

  def list(path, offset, limit)
    relative = clean_path(path)
    entries, = directory_entries(relative, resolve(relative, true), SEARCH_LIMIT)
    parent = relative.empty? ? nil : parent_path(relative)
    page(entries, offset, limit).merge("path" => relative, "parent" => parent)
  end

  def search(query, offset, limit)
    term = query.to_s.strip
    if term.empty? || term.length > 200
      fail_with(400, "invalid_search", "Enter a search query of 1 to 200 characters")
    end

    needle = sort_name(term)
    visited = {}
    pending = [""]
    matches = []
    count = 0
    until pending.empty?
      relative = pending.pop
      directory = resolve(relative, true)
      next if visited[directory]

      visited[directory] = true
      entries, scanned = directory_entries(relative, directory, SEARCH_LIMIT - count)
      count += scanned
      entries.each do |entry|
        score = search_score(needle, entry["path"])
        matches << entry.merge("score" => score) if score
        pending << entry["path"] if entry["kind"] == "directory" && !entry["symlink"]
      end
    end
    matches.sort_by! { |entry| [-entry["score"], sort_name(entry["path"]), entry["path"]] }
    page(matches, offset, limit).merge("query" => term)
  end

  def preview(path)
    relative = clean_path(path, true)
    file = resolve(relative, false)
    mime = image_type(relative, file)
    if mime
      size = File.size(file)
      check_size(size, true)
      svg_text(read_file(relative, file, IMAGE_LIMIT)[0]) if mime == "image/svg+xml"
      return metadata(relative, size, "image", false).merge("mime_type" => mime)
    end

    bytes, = read_file(relative, file, TEXT_LIMIT)
    text_preview(relative, file, bytes)
  end

  def image(path)
    relative = clean_path(path, true)
    file = resolve(relative, false)
    mime = image_type(relative, file)
    fail_with(415, "wrong_type", "Workspace file is not an image") unless mime

    bytes, = read_file(relative, file, IMAGE_LIMIT)
    svg_text(bytes) if mime == "image/svg+xml"
    [mime, bytes]
  end

  def attachment(path, limit, prefix, full = false)
    relative = clean_path(path, true)
    file = resolve(relative, false)
    bytes, observed = read_file(relative, file, limit, prefix, full)
    reject_secret(bytes.dup.force_encoding(Encoding::UTF_8).scrub) unless binary?(bytes)
    [bytes, observed["size"]]
  end

  def downloadable_size(path, limit, eligibility)
    relative = clean_path(path, true)
    file = resolve(relative, false)
    # Reopen the file on every lookup to enforce path, permission and identity checks.
    key = [file, limit]
    check_content = download_digest_required?
    cached = eligibility[key]
    if cached
      bytes, current = read_file(relative, file, 0, true, check_content)
      if cached.first == current && (!check_content || cached[1] == Digest::SHA256.hexdigest(bytes))
        return cached.last
      end
    end

    prefix, observed = read_file(relative, file, limit, true)
    size = observed["size"]
    return size if binary?(prefix)

    reject_secret(prefix.dup.force_encoding(Encoding::UTF_8).scrub)
    return size if size <= limit

    # Only retain the decision for long text. Blob requests always check the bytes again.
    bytes, current = read_file(relative, file, 0, false, true)
    fail_with(409, "stale", "Workspace file changed while reading") unless current == observed
    begin
      reject_secret(bytes.force_encoding(Encoding::UTF_8).scrub) unless binary?(bytes)
    rescue Error => error
      raise unless error.code == "sensitive"

      size = nil
    end
    eligibility.clear if eligibility.size >= 256
    digest = Digest::SHA256.hexdigest(bytes) if check_content
    eligibility[key] = [observed, digest, size]
    size
  end

  # Only the same document resolved under workspace rules can include
  # neighboring assets. A workspace link alone does not grant access.
  def attachment_target?(path, digest)
    file = resolve(clean_path(path, true), false)
    Digest::SHA256.hexdigest(file) == digest
  rescue Error, SystemCallError
    false
  end

  def attachment_size(path)
    relative = clean_path(path, true)
    _, observed = read_file(relative, resolve(relative, false), 0, true)
    observed["size"]
  end

  def mutate(path, version, replacement, deleting)
    relative = clean_path(path, true)
    file = resolve(relative, false)
    if linked?(relative) || file != File.join(@root, relative)
      fail_with(409, "not_editable", "Linked files cannot be changed")
    end
    fail_with(415, "not_editable", "Only plain-text files can be changed") if image_type(relative, file)

    bytes, stat = read_file(relative, file, TEXT_LIMIT)
    edit_text(bytes)
    stale unless version == Digest::SHA256.hexdigest(bytes)
    edit_text(replacement.b) unless deleting

    parent = File.dirname(file)
    base = File.basename(file)
    Dir.chdir(parent) do
      assert_current(relative, file, stat, bytes, parent)
      if deleting
        File.unlink(base)
      else
        replace(relative, file, stat, bytes, parent, base, replacement)
      end
    end
    return { "path" => relative } if deleting

    text_preview(relative, file, replacement.b)
  end

  def self.status_error(error)
    case error
    when Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP
      Error.new(404, "not_found", "Workspace path is no longer available")
    when Errno::EACCES, Errno::EPERM, Errno::EROFS
      Error.new(403, "permission_denied", "Workspace access was denied")
    else
      Error.new(500, "io_error", "Could not access the workspace file system")
    end
  end

  private

  def fail_with(status, code, message)
    raise Error.new(status, code, message)
  end

  def clean_path(path, required = false)
    raw = path.to_s
    if !raw.valid_encoding? || raw.bytesize > PATH_LIMIT || raw.start_with?("/", "\\") || raw.include?("\0")
      fail_with(400, "invalid_path", "Workspace path is invalid")
    end

    parts = raw.tr("\\", "/").split("/").reject { |part| part.empty? || part == "." }
    if parts.length > DEPTH_LIMIT || parts.any? { |part| part == ".." || !safe_name?(part) } || required && parts.empty?
      fail_with(400, "invalid_path", "Workspace path is invalid")
    end
    parts.join("/")
  end

  def safe_name?(name)
    name.valid_encoding? && name.bytesize <= 1_024 && !name.match?(BAD_NAME)
  end

  def visible_path?(relative)
    relative.split("/").all? do |part|
      name = part.downcase
      safe_name?(part) && !EXCLUDED.include?(name) && !name.end_with?(".cache") &&
        !name.start_with?(".tnext-workspace-") && (EXAMPLES.include?(name) || !private_name?(name))
    end
  end

  def private_name?(name)
    PRIVATE_NAMES.include?(name) || name.start_with?(".env.") ||
      name.include?("credential") || name.include?("private-key") || name.include?("private_key") ||
      name.end_with?(".key", ".p12", ".pfx", ".pem") ||
      name.match?(/\A(?:passwords?|secrets?|tokens?)(?:\.(?:conf|ini|json|toml|txt|ya?ml))?\z/)
  end

  def resolve(relative, directory)
    unless visible_path?(relative)
      fail_with(404, "not_found", "Workspace path is no longer available")
    end

    candidate = relative.empty? ? @root : File.join(@root, relative)
    file = File.realpath(candidate)
    unless file == @root || file.start_with?(@prefix)
      fail_with(400, "invalid_path", "Workspace path is invalid")
    end
    unless file == @root || visible_path?(file.delete_prefix(@prefix))
      fail_with(404, "not_found", "Workspace path is no longer available")
    end
    valid = directory ? File.directory?(file) : File.file?(file)
    fail_with(409, "wrong_type", "Workspace path has the wrong type") unless valid

    file
  end

  def directory_entries(relative, directory, remaining)
    entries = []
    count = 0
    Dir.chdir(directory) do
      fail_with(409, "stale", "Workspace directory changed") unless Dir.pwd == directory && resolve(relative, true) == directory
      Dir.each_child(".") do |name|
        count += 1
        fail_with(413, "directory_too_large", "Directory has too many entries to browse") if count > DIRECTORY_LIMIT
        fail_with(413, "search_too_large", "Workspace has too many files to search") if count > remaining
        next unless safe_name?(name)

        path = relative.empty? ? name : "#{relative}/#{name}"
        next if path.bytesize > PATH_LIMIT || path.count("/") >= DEPTH_LIMIT

        entry = directory_entry(path, name)
        entries << entry if entry
      end
    end
    entries.sort_by! { |entry| [entry["kind"] == "directory" ? 0 : 1, sort_name(entry["name"]), entry["name"]] }
    [entries, count]
  end

  def directory_entry(path, name)
    canonical = resolve(path, File.directory?(name))
    stat = File.stat(canonical)
    entry = { "name" => name, "path" => path, "kind" => stat.directory? ? "directory" : "file", "symlink" => File.symlink?(name) }
    entry["size_bytes"] = stat.size if stat.file?
    entry
  rescue Error, Errno::ENOENT, Errno::EACCES, Errno::EPERM, Errno::ELOOP, Errno::ENOTDIR
    nil
  end

  def sort_name(value)
    value.downcase
  end

  def search_score(needle, path)
    value = sort_name(path)
    name = sort_name(File.basename(path))
    stem = name.sub(/\.[^.]+\z/, "")
    cursor = 0
    first = nil
    score = 1_000
    needle.each_char do |character|
      index = value.index(character, cursor)
      return nil unless index

      score += 120 if first && index == cursor
      score += 60 if index.zero? || "/_-. ".include?(value[index - 1])
      first ||= index
      cursor = index + 1
    end
    score -= cursor - 1
    score += 6_000 if name == needle || stem == needle
    score += 4_000 if name.start_with?(needle)
    score += 2_000 if value.start_with?(needle)
    score
  end

  def page(entries, offset_value, limit_value)
    offset = number(offset_value, 0, 999_999_999)
    limit = number(limit_value, 100, 200)
    fail_with(400, "invalid_pagination", "Workspace limit is invalid") if limit.zero?

    rows = entries[offset...(offset + limit)] || []
    following = offset + rows.length
    { "entries" => rows, "offset" => offset, "limit" => limit, "total" => entries.length,
      "next_offset" => following < entries.length ? following : nil, "truncated" => false }
  end

  def number(value, default, maximum)
    return default if value.nil?
    unless value.match?(/\A[0-9]{1,9}\z/) && value.to_i <= maximum
      fail_with(400, "invalid_pagination", "Workspace pagination is invalid")
    end
    value.to_i
  end

  def parent_path(relative)
    parent = File.dirname(relative)
    parent == "." ? "" : parent
  end

  def linked?(relative)
    path = @root
    relative.split("/").any? do |part|
      path = File.join(path, part)
      File.symlink?(path)
    end
  end

  def image_type(relative, canonical)
    IMAGE_TYPES[File.extname(relative).downcase] || IMAGE_TYPES[File.extname(canonical).downcase]
  end

  def check_size(size, image)
    if image && size > IMAGE_LIMIT
      fail_with(413, "image_too_large", "Image is too large to preview")
    elsif !image && size > TEXT_LIMIT
      fail_with(413, "too_large", "File is too large to preview")
    end
  end

  def read_file(relative, file, limit, prefix = false, full = false)
    parent = File.dirname(file)
    bytes = "".b
    observed = {}
    Dir.chdir(parent) do
      basename = File.basename(file)
      unless Dir.pwd == parent && resolve(relative, false) == file && File.file?(basename)
        fail_with(409, "stale", "Workspace path changed")
      end
      flags = File::RDONLY
      flags |= File::NONBLOCK | File::NOFOLLOW unless File::ALT_SEPARATOR == "\\"
      File.open(basename, flags) do |input|
        input.binmode
        stat = input.stat
        observed = file_snapshot(stat)
        path_stat = File.lstat(basename)
        unless stat.file? && path_stat.file? && same_open_file?(observed, file_snapshot(path_stat))
          fail_with(409, "stale", "Workspace path changed")
        end
        if full
          bytes = input.read.to_s.b
        else
          check_size(observed["size"], limit == IMAGE_LIMIT) unless prefix
          bytes = input.read(prefix ? limit : limit + 1).to_s.b
          check_size(bytes.bytesize, limit == IMAGE_LIMIT) unless prefix
        end
        unless observed == file_snapshot(input.stat)
          fail_with(409, "stale", "Workspace file changed while reading")
        end
      end
    end
    [bytes, observed]
  end

  def same_open_file?(opened, path)
    return true if opened == path
    return false unless File::ALT_SEPARATOR == "\\" && opened["device"] == 0 && opened["inode"] != 0

    # Windows CRuby reports device 0 for an open regular file and a drive
    # number for its path. The two calls also synthesize mode bits differently.
    # Compare the file ID, timestamps, size and owner read/write bits.
    path["device"] = 0
    path["mode"] &= 0o600
    opened.merge("mode" => opened["mode"] & 0o600) == path
  end

  # Windows ctime can be creation time, so a same-size edit can keep every timestamp.
  def download_digest_required?
    File::ALT_SEPARATOR == "\\"
  end

  def file_snapshot(stat)
    # Copy the fields while the file and directory are still open. Spinel
    # can resolve the stat handle's relative path when a field is read.
    modified = stat.mtime
    changed = stat.ctime
    {
      "device" => stat.dev, "inode" => stat.ino, "size" => stat.size, "mode" => stat.mode,
      "mtime_seconds" => modified.to_i, "mtime_nsec" => modified.nsec,
      "ctime_seconds" => changed.to_i, "ctime_nsec" => changed.nsec
    }
  end

  def assert_current(relative, file, stat, bytes, parent)
    stale unless Dir.pwd == parent && !linked?(relative) && resolve(relative, false) == file
    latest, observed = read_file(relative, file, TEXT_LIMIT)
    stale unless stat == observed && latest == bytes
  end

  def replace(relative, file, stat, bytes, parent, base, replacement)
    staged = ".tnext-workspace-#{SecureRandom.hex(12)}.tmp"
    created = false
    File.open(staged, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |output|
      created = true
      output.binmode
      output.write(replacement)
      output.flush
      File.chmod(stat["mode"] & 0o777, staged)
      output.fsync
    end
    assert_current(relative, file, stat, bytes, parent)
    File.rename(staged, base)
    created = false
  ensure
    File.unlink(staged) if created
  end

  def stale
    fail_with(409, "stale", "This file changed. Reload it before you continue.")
  end

  def metadata(relative, size, format, editable)
    { "path" => relative, "name" => File.basename(relative), "size_bytes" => size,
      "format" => format, "editable" => editable, "truncated" => false }
  end

  def text_preview(relative, file, bytes)
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    clean = text.valid_encoding?
    scrubbed = clean ? text : text.scrub
    if binary?(bytes) || !clean && text.scrub("").bytesize * 100 < bytes.bytesize * 85
      fail_with(415, "binary", "Binary files cannot be previewed")
    end

    reject_secret(scrubbed)
    format = [".md", ".markdown"].include?(File.extname(relative).downcase) ? "markdown" : "text"
    editable = clean && !linked?(relative) && file == File.join(@root, relative)
    metadata(relative, bytes.bytesize, format, editable)
      .merge("content" => scrubbed, "version" => Digest::SHA256.hexdigest(bytes))
  end

  def binary?(bytes)
    bytes.match?(/[\x00-\x08\x0e-\x1f\x7f]/n)
  end

  def edit_text(bytes)
    check_size(bytes.bytesize, false)
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    unless text.valid_encoding? && !binary?(bytes)
      fail_with(415, "not_editable", "Only valid UTF-8 text files can be changed")
    end
    reject_secret(text)
  end

  def svg_text(bytes)
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    fail_with(415, "binary", "This image is unavailable") unless text.valid_encoding? && !binary?(bytes)

    reject_secret(text)
  end

  def reject_secret(text)
    if SECRET_VALUE.any? { |pattern| text.match?(pattern) }
      fail_with(403, "sensitive", "Workspace file appears to contain private credentials")
    end
  end
end

# Only for explicit result files. Workspace routes and implicit preview assets
# keep the normal workspace resolver. read_file calls resolve again at open.
class TnextResultFile < TnextWorkspaceFiles
  attr_reader :target_digest

  def initialize(path, workspace, expected)
    @path = path
    @target = File.realpath(path)
    @target_digest = Digest::SHA256.hexdigest(@target)
    if expected && expected != @target_digest
      fail_with(409, "changed", "Attachment target changed")
    end
    check_path(path, workspace)
    root = canonical_workspace(workspace)
    check_path(@target, root) if @target != path || root != workspace
  end

  private

  def canonical_workspace(workspace)
    File.realpath(workspace)
  rescue SystemCallError
    workspace
  end

  def check_path(path, workspace)
    prefix = workspace.end_with?("/") ? workspace : workspace + "/"
    if !workspace.empty? && path.start_with?(prefix)
      allowed = visible_path?(path.delete_prefix(prefix))
    else
      # System temp directories can contain generated files. Continue to
      # exclude private names in every component, including symlink targets.
      allowed = path.split("/").all? do |part|
        name = part.downcase
        !%w[.git .hg .svn].include?(name) && (EXAMPLES.include?(name) || !private_name?(name))
      end
    end
    fail_with(404, "restricted", "Attachment path is restricted") unless allowed
  end

  def resolve(relative, directory)
    if directory || relative != File.basename(@path) || File.realpath(@path) != @target
      fail_with(409, "changed", "Attachment target changed")
    end
    fail_with(409, "wrong_type", "Attachment is not a regular file") unless File.stat(@target).file?

    @target
  end
end
