# frozen_string_literal: true

class TnextReviewPatch
  HUNK = /\A@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/
  KINDS = { "+" => "added", "-" => "removed", " " => "context", "\\" => "meta" }.freeze

  def self.files(patch)
    new.parse(patch)
  end

  def parse(patch)
    @files = []
    patch.each_line { |line| read(line.delete_suffix("\n")) }
    @files
  end

  private

  def read(line)
    if line.start_with?("diff --git ")
      start_file(line.delete_prefix("diff --git "))
    elsif @file && (match = HUNK.match(line))
      @hunk = { "header" => line, "lines" => [] }
      @file["hunks"] << @hunk
      @left = match[1].to_i
      @right = match[2].to_i
    elsif @hunk
      source_line(line)
    elsif @file
      file_header(line)
    end
  end

  def start_file(header)
    left, right = paths(header)
    @file = { "path" => right, "old_path" => left, "status" => "modified",
              "binary" => false, "additions" => 0, "deletions" => 0, "hunks" => [] }
    @files << @file
    @hunk = nil
  end

  def paths(header)
    if header.start_with?('"')
      token = /\A("(?:[^"\\]|\\.)*") (.*)\z/.match(header)
      return [path(token[1], "a/"), path(token[2], "b/")] if token
    end
    boundary = header.index(' "b/')
    return [path(header[0...boundary], "a/"), path(header[(boundary + 1)..-1], "b/")] if boundary

    boundary = header.index(" b/")
    while boundary
      left = header[0...boundary].delete_prefix("a/")
      right = header[(boundary + 1)..-1].delete_prefix("b/")
      return [left, right] if left == right

      next_boundary = header.index(" b/", boundary + 1)
      return [left, right] unless next_boundary

      boundary = next_boundary
    end
    [header, header]
  end

  def path(value, prefix = "")
    return value.delete_prefix(prefix) unless value.start_with?('"') && value.end_with?('"')

    raw = value[1...-1].b
    unescaped = raw.gsub(/\\([0-7]{3}|.)/m) do
      token = Regexp.last_match(1)
      if token.length == 3
        token.to_i(8).chr(Encoding::BINARY)
      else
        { "a" => "\a", "b" => "\b", "t" => "\t", "n" => "\n", "v" => "\v", "f" => "\f", "r" => "\r" }.fetch(token, token)
      end
    end
    unescaped.force_encoding(Encoding::UTF_8).scrub.delete_prefix(prefix)
  end

  def file_header(line)
    if line.start_with?("rename from ", "copy from ")
      @file["old_path"] = path(line.split(" from ", 2)[1])
    elsif line.start_with?("rename to ")
      @file["path"] = path(line.delete_prefix("rename to "))
      @file["status"] = "renamed"
    elsif line.start_with?("copy to ")
      @file["path"] = path(line.delete_prefix("copy to "))
      @file["status"] = "copied"
    elsif line.start_with?("new file mode ")
      @file["status"] = "added"
    elsif line.start_with?("deleted file mode ")
      @file["status"] = "removed"
    elsif line.start_with?("Binary files ", "GIT binary patch")
      @file["binary"] = true
    elsif line.start_with?("--- ", "+++ ")
      value = line[4..-1].delete_suffix("\t")
      return if value == "/dev/null"

      if line[0] == "-"
        @file["old_path"] = path(value, "a/")
      else
        @file["path"] = path(value, "b/")
      end
    end
  end

  def source_line(line)
    kind = KINDS[line[0]]
    return unless kind

    old_number = new_number = nil
    if kind == "removed" || kind == "context"
      old_number = @left
      @left += 1
    end
    if kind == "added" || kind == "context"
      new_number = @right
      @right += 1
    end
    @file["deletions"] += 1 if kind == "removed"
    @file["additions"] += 1 if kind == "added"
    @hunk["lines"] << { "kind" => kind, "content" => kind == "meta" ? line : line[1..-1],
                       "old_number" => old_number, "new_number" => new_number }
  end
end
