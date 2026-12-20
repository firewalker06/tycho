# frozen_string_literal: true

require "uri"

module TnextSummaryLinkValidation
  INLINE_LINK = /(?<!!)\[(?:\\.|[^\]\\])*\]\(\s*(?:<([^>]+)>|([^\s)]+))(?:\s+(?:"[^"]*"|'[^']*'|\([^)]*\)))?\s*\)/
  REFERENCE_LINK = /(?<!!)\[((?:\\.|[^\]\\])+)\]\[((?:\\.|[^\]\\])*)\]/
  SHORTCUT_LINK = /(?<!!)\[((?:\\.|[^\]\\])+)\](?![\[(])/
  REFERENCE_DEFINITION = /\A {0,3}\[([^\]]+)\]:[ \t]*(.*)\z/
  HTML_LINK = /<a\b[^>]*\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))[^>]*>/i

  def self.http_url?(value)
    address = URI.parse(value.to_s.strip)
    %w[http https].include?(address.scheme) && !address.host.to_s.empty?
  rescue URI::InvalidURIError
    false
  end

  def self.destinations(markdown)
    source = markdown.gsub(/^\s*(`{3,}|~{3,}).*?^\s*\1\s*$/m, "")
                     .gsub(/(`+)(?!`).*?\1(?!`)/m, "")
    body, references = extract_references(source)
    inline = body.scan(INLINE_LINK).map { |angle, plain| angle || plain }
    named = body.scan(REFERENCE_LINK).map { |text, key| references[reference_key(key.empty? ? text : key)] }.compact
    shortcuts = body.gsub(REFERENCE_LINK, " ").scan(SHORTCUT_LINK).flatten.map { |key| references[reference_key(key)] }.compact
    html = body.scan(HTML_LINK).map { |parts| parts.compact.first }
    (inline + named + shortcuts + html).map { |target| target.gsub(/\\([[:punct:]])/, '\\1') }
  end

  def self.extract_references(source)
    references = {}
    body = []
    list_indent = []
    lines = source.lines.map do |line|
      content = line.chomp.sub(/\A(?: {0,3}>[ \t]?)+/, "")
      leading = content[/\A[ \t]*/]
      column = indent_width(leading)
      content = " " * column + content[leading.length..-1]
      marker = /\A( *)([*+-]|\d{1,9}[.)])([ \t]+)(.*)\z/.match(content)
      if marker
        start = marker[1].length
        list_indent.pop while !list_indent.empty? && list_indent.last.first >= start
        after_marker = start + marker[2].length
        padding = indent_width(marker[3], after_marker) - after_marker
        list_indent << [start, after_marker + (padding <= 4 ? padding : 1)]
        marker[4]
      elsif !content.strip.empty?
        list_indent.pop while !list_indent.empty? && list_indent.last.last > column
        list_indent.empty? ? content : content[list_indent.last.last..-1]
      else
        content
      end
    end
    index = 0
    while index < lines.length
      line = lines[index]
      index += 1
      match = REFERENCE_DEFINITION.match(line)
      unless match
        body << line
        next
      end

      target = match[2].strip
      if target.empty? && lines[index] && !REFERENCE_DEFINITION.match?(lines[index])
        target = lines[index].strip
        index += 1 unless target.empty?
      end
      unless target.empty?
        destination = /\A<([^>]+)>/.match(target)
        references[reference_key(match[1])] ||= destination ? destination[1] : target[/\A\S+/]
      end
    end
    [body.join("\n"), references]
  end

  def self.reference_key(value)
    value.gsub(/\\\]/, "]").strip.downcase.gsub(/\s+/, " ")
  end

  def self.indent_width(indent, start = 0)
    indent.each_char.reduce(start) { |column, char| char == "\t" ? column + 4 - column % 4 : column + 1 }
  end
end
