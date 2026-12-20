# frozen_string_literal: true

if RUBY_ENGINE == "spinel"
  # Spinel's Process.waitpid2 does not accept WNOHANG.
  module TnextGitChildWait
    ffi_source <<~C
      #include <errno.h>
      #include <sys/wait.h>

      int tnext_git_poll_child(int pid) {
        int status;
        pid_t collected;
        do {
          collected = waitpid((pid_t)pid, &status, WNOHANG);
        } while (collected < 0 && errno == EINTR);
        if (collected < 0) return errno == ECHILD ? -1 : -2;
        if (collected == 0) return 0;
        return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 1 : 2;
      }
    C
    ffi_func :tnext_git_poll_child, [:int], :int
  end
end

class TnextProjectGit
  SCOPES = %w[worktree staged all].freeze
  BYTE_LIMIT = 512 * 1024
  FILE_LIMIT = 250
  LINE_LIMIT = 4_000
  UNTRACKED_LIMIT = 64 * 1024
  COMMAND_SECONDS = 4
  GIT_COMMAND = %w[git --no-pager --no-optional-locks -c core.fsmonitor=false -c protocol.allow=never].freeze

  class Error < StandardError
    attr_reader :status

    def initialize(message, status = 409)
      super(message)
      @status = status
    end
  end

  def initialize(project)
    @project = project
    @root = File.realpath(project.fetch("path"))
    raise Error.new("Project workspace is not a directory", 404) unless File.directory?(@root)

    @deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + COMMAND_SECONDS
    @environment = {}
    # Git must discover the selected workspace, even when the host was
    # launched with Git variables from another repository.
    ENV.each_key { |key| @environment[key] = nil if key.start_with?("GIT_") }
    @environment["GIT_CEILING_DIRECTORIES"] = File.dirname(@root)
    @environment["GIT_CONFIG_NOSYSTEM"] = "1"
    @environment["GIT_CONFIG_GLOBAL"] = File::NULL
    @environment["GIT_TERMINAL_PROMPT"] = "0"
    @environment["GIT_NO_LAZY_FETCH"] = "1"
    inside, _, ok = run(4096, "rev-parse", "--is-inside-work-tree")
    unless ok && inside.strip == "true"
      raise Error.new("Project workspace is not a Git worktree")
    end

    disable_filters
  rescue Errno::ENOENT, Errno::ENOTDIR
    raise Error.new("Project workspace is unavailable", 404)
  rescue SystemCallError, ArgumentError
    raise Error.new("Project workspace could not be opened")
  end

  def status
    return @status if @status

    raw, truncated = output(BYTE_LIMIT, "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=normal")
    files = []
    head = branch = nil
    count = 0
    fields = nul_fields(raw, truncated)
    index = 0
    while index < fields.length
      field = fields[index]
      index += 1
      if field.start_with?("# branch.oid ")
        head = field.delete_prefix("# branch.oid ")
        head = nil if head == "(initial)"
      elsif field.start_with?("# branch.head ")
        branch = field.delete_prefix("# branch.head ")
        branch = nil if branch == "(detached)"
      elsif (entry = status_entry(field))
        if field.start_with?("2 ")
          entry["old_path"] = utf8(fields[index])
          index += 1
        end
        count += 1
        files << entry if files.length < FILE_LIMIT
      end
    end
    @status = {
      "project_key" => @project["key"], "root" => @root, "branch" => utf8(branch), "head" => head && head[0, 7],
      "commit_hash" => head, "dirty" => count > 0, "dirty_files" => count,
      "files" => files, "truncated" => truncated || count > files.length
    }
  end

  def diff(scope)
    raise Error.new("Unsupported Git diff scope. Use Worktree, Staged, or All.", 400) unless SCOPES.include?(scope)

    current = status
    args = %w[diff --raw -z --patch --no-color --no-ext-diff --no-textconv --no-relative --no-abbrev --find-renames --unified=3 --diff-algorithm=myers --output-indicator-new=+ --output-indicator-old=- --submodule=short] + ["--output-indicator-context= "]
    # Combined merge diffs can list a conflict in the raw records without a
    # corresponding patch. Worktree compares unmerged files with stage 2 so
    # each raw record retains its boundary and later patches stay aligned.
    args << "--ours" if scope == "worktree"
    args << "--cached" if scope == "staged"
    if scope == "all"
      # With unborn HEAD, comparing to the empty tree includes both the index
      # and worktree without creating an object or touching the index.
      args << (current["commit_hash"] || empty_tree)
    end

    raw, clipped = output(BYTE_LIMIT, *args, "--")
    @lines_left = LINE_LIMIT
    @untracked_left = BYTE_LIMIT - raw.bytesize
    @truncated = clipped
    conflicts = current["files"].select { |file| file["status"] == "conflicted" }.to_h { |file| [file["path"], true] }
    files = patches(raw).to_h do |file|
      path = file.fetch("path")
      conflicts[path] = true if file["status"] == "conflicted"
      file["status"] = "conflicted" if conflicts[path]
      # --ours emits a notice and may follow it with a patch for the same path.
      [path, file]
    end.values
    if scope != "staged"
      current["files"].each do |entry|
        next unless entry["status"] == "untracked"

        if files.length >= FILE_LIMIT
          @truncated = true
          break
        end
        files << untracked(entry["path"])
      end
    end
    @truncated = true if scope != "staged" && current["truncated"]
    current.merge(
      "scope" => scope, "files" => files, "file_count" => files.length,
      "additions" => files.sum { |file| file["additions"] },
      "deletions" => files.sum { |file| file["deletions"] }, "truncated" => @truncated
    )
  end

  private

  def run(limit, *args)
    if RUBY_ENGINE == "spinel"
      run_owned(limit, *args)
    else
      # Do not interrupt the transition from collecting the child to clearing its PID.
      Thread.handle_interrupt(Exception => :never) { run_owned(limit, *args) }
    end
  end

  def run_owned(limit, *args)
    reader, writer = IO.pipe
    pid = Process.spawn(@environment, *GIT_COMMAND, *args, chdir: @root,
                        in: File::NULL, out: writer, err: File::NULL)
    writer.close
    raw = +"".b
    begin
      while raw.bytesize <= limit
        left = @deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise Error.new("Git command timed out") if left <= 0 || !IO.select([reader], nil, nil, left)

        raw << reader.readpartial([16_384, limit + 1 - raw.bytesize].min)
      end
      return [raw.byteslice(0, limit), true, false]
    rescue EOFError
      # EOF can arrive while the child is still running.
    end

    loop do
      success = child_success(pid)
      pid = nil unless success.nil?
      left = @deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Error.new("Git command timed out") if left <= 0
      return [raw, false, success] if pid.nil?

      sleep [left, 0.01].min
    end
  rescue Errno::ECHILD
    # There is no child to signal if the wait reports that it was collected.
    pid = nil
    raise Error.new("Git could not read this workspace")
  rescue SystemCallError, IOError
    raise Error.new("Git could not read this workspace")
  ensure
    reader.close if reader && !reader.closed?
    writer.close if writer && !writer.closed?
    if pid
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH
      end
      Process.waitpid(pid)
    end
  end

  def child_success(pid)
    if RUBY_ENGINE == "spinel"
      result = TnextGitChildWait.tnext_git_poll_child(pid)
      raise Errno::ECHILD if result == -1
      raise IOError if result < 0
      return nil if result == 0

      result == 1
    else
      entry = Process.waitpid2(pid, Process::WNOHANG)
      entry && entry[1].success?
    end
  end

  def output(limit, *args)
    raw, truncated, ok = run(limit, *args)
    raise Error.new("Git could not read this workspace") unless ok || truncated

    [raw, truncated]
  end

  def disable_filters
    keys, truncated, ok = run(16_384, "config", "--null", "--name-only", "--get-regexp", '^filter\..*\.(clean|smudge|process|required)$')
    raise Error.new("Workspace Git filter configuration is too large") if truncated
    return unless ok

    settings = nul_fields(keys, false).map { |key| key.sub(/\.(clean|smudge|process|required)\z/, "") }.uniq
    config_index = 0
    settings.each do |key|
      %w[clean smudge process required].each do |setting|
        @environment["GIT_CONFIG_KEY_#{config_index}"] = "#{key}.#{setting}"
        @environment["GIT_CONFIG_VALUE_#{config_index}"] = setting == "required" ? "false" : ""
        config_index += 1
      end
    end
    @environment["GIT_CONFIG_COUNT"] = config_index.to_s
  end

  def empty_tree
    hash, = output(128, "hash-object", "-t", "tree", "--stdin")
    hash.strip
  end

  def utf8(text)
    text && text.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def nul_fields(text, truncated)
    fields = text.split("\0", -1)
    fields.pop if truncated || fields.last == ""
    fields
  end

  def status_entry(field)
    case field[0]
    when "?"
      code, path = "??", field.byteslice(2, field.bytesize)
    when "1", "2", "u"
      count = { "1" => 9, "2" => 10, "u" => 11 }.fetch(field[0])
      fields = field.split(/ /, count)
      code, path = fields[1], fields[count - 1]
    end
    return unless path && code

    change = if code == "??"
               "untracked"
             elsif field[0] == "u"
               "conflicted"
             else
               label(code.delete(".")[0])
             end
    { "path" => utf8(path), "status" => change, "index_status" => code[0].tr(".", " "),
      "worktree_status" => code[1].tr(".", " ") }
  end

  def label(code)
    { "A" => "added", "C" => "copied", "D" => "deleted", "M" => "modified",
      "R" => "renamed", "T" => "type changed", "U" => "conflicted" }.fetch(code, "changed")
  end

  def file_entry(path, status)
    { "path" => utf8(path), "status" => status, "binary" => false,
      "additions" => 0, "deletions" => 0, "hunks" => [] }
  end

  def patches(raw)
    names, separator, patch = raw.partition("\0\0")
    # The separator consumes the final pathname's NUL.
    fields = nul_fields(names, separator.empty?)
    files = []
    index = 0
    while index + 1 < fields.length && files.length < FILE_LIMIT
      code = fields[index].split(" ").last.to_s[0]
      index += 1
      old_path = fields[index]
      index += 1
      file = file_entry(old_path, label(code))
      if %w[R C].include?(code)
        break unless fields[index]

        file["old_path"] = file["path"]
        file["path"] = utf8(fields[index])
        index += 1
      end
      files << file
    end
    @truncated = true if index < fields.length
    # A type change emits a deleted patch followed by an added patch. For an
    # unmerged file Git may emit a notice in place of a patch.
    pending_type = false
    offset = 0
    file = hunk = nil
    old_number = new_number = 0
    patch.each_line do |raw_line|
      line = utf8(raw_line.delete_suffix("\n"))
      if line.start_with?("diff --git ", "diff --cc ", "diff --combined ", "* Unmerged path ")
        unless pending_type
          file = files[offset]
          offset += 1
        end
        break unless file

        pending_type = !pending_type && file["status"] == "type changed"
        hunk = nil
      elsif file && line.start_with?("Binary files ", "GIT binary patch")
        file["binary"] = true
      elsif file && (start = /\A@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.match(line))
        old_number, new_number = start[1].to_i, start[2].to_i
        if @lines_left <= 0
          @truncated = true
          break
        end
        hunk = add_hunk(file, line)
      elsif hunk
        kind = { "+" => "added", "-" => "removed", " " => "context", "\\" => "meta" }[line[0]]
        next unless kind

        content = kind == "meta" ? line : line[1..-1].to_s
        add_line(file, hunk, kind, content, old_number, new_number)
        old_number += 1 if kind == "removed" || kind == "context"
        new_number += 1 if kind == "added" || kind == "context"
      end
    end
    files
  end

  def add_hunk(file, header)
    @lines_left -= 1
    hunk = { "header" => header, "lines" => [] }
    file["hunks"] << hunk
    hunk
  end

  def add_line(file, hunk, kind, text, old_number, new_number)
    if @lines_left <= 0
      @truncated = true
      return
    end

    @lines_left -= 1
    file["additions"] += 1 if kind == "added"
    file["deletions"] += 1 if kind == "removed"
    hunk["lines"] << {
      "kind" => kind, "content" => text,
      "old_number" => %w[removed context].include?(kind) ? old_number : nil,
      "new_number" => %w[added context].include?(kind) ? new_number : nil
    }
  end

  def untracked(path)
    file = file_entry(path, "untracked")
    absolute = File.join(@root, path)
    unless File.file?(absolute) && File.realpath(absolute) == absolute
      file["message"] = "Untracked directory or special file is not expanded."
      return file
    end

    limit = [UNTRACKED_LIMIT, @untracked_left].min
    data = File.open(absolute, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |io|
      io.binmode
      io.stat.file? ? io.read(limit + 1).to_s : ""
    end
    if data.include?("\0")
      file["binary"] = true
      return file
    end
    @untracked_left -= [data.bytesize, limit].min
    clipped = data.bytesize > limit
    @truncated = true if clipped
    data = utf8(data.byteslice(0, limit))
    lines = data.lines
    if !lines.empty? && @lines_left > 0
      hunk = add_hunk(file, "@@ -0,0 +1,#{lines.length} @@")
      lines.each_with_index do |line, index|
        add_line(file, hunk, "added", line.delete_suffix("\n"), nil, index + 1)
      end
    elsif !lines.empty?
      @truncated = true
    end
    file
  rescue SystemCallError, IOError
    file["message"] = "Untracked file could not be read."
    file
  end
end
