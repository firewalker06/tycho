# frozen_string_literal: true

require "uri"

module TnextResultHTML
  def self.escape(value)
    value.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
      .gsub('"', "&quot;").gsub("'", "&#39;")
  end

  def self.external_url(value)
    return nil unless value.is_a?(String)

    url = value.strip
    return nil unless url.match?(/\Ahttps?:\/\//i)
    return nil if url.match?(/[\x00-\x20\x7f\\]/)

    address = URI.parse(url)
    return nil if address.host.to_s.empty? || address.userinfo

    url
  rescue URI::InvalidURIError, ArgumentError
    nil
  end

  def self.external_link(label_html, url)
    %(<a href="#{escape(url)}" target="_blank" rel="noopener noreferrer">#{label_html}</a>)
  end
end

# Render the Markdown used in saved results. Every input character is either
# escaped or interpreted as Markdown with fixed output elements.
class TnextResultMarkdown
  FENCE = /\A {0,3}(\x60{3,}|~{3,}).*\z/
  HEADING = /\A {0,3}(\#{1,6})[ \t]+(.+)\z/
  LIST = /\A {0,3}(?:([-+*])|(\d{1,9})[.)])[ \t]+(.*)\z/
  QUOTE = /\A {0,3}>[ \t]?/
  RULE = /\A {0,3}(?:(?:\*[ \t]*){3,}|(?:-[ \t]*){3,}|(?:_[ \t]*){3,})\z/
  TABLE_DIVIDER = /\A[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*(?:\|[ \t]*:?-{3,}:?[ \t]*)*\|?[ \t]*\z/
  REFERENCE = /\A {0,3}\[([^\[\]]+)\]:[ \t]*(?:<([^<>]+)>|(\S+))(?:[ \t]+["'][^"']*["'])?[ \t]*\z/
  INLINE = /
    \\[[:punct:]] | \\\n | \x20{2,}\n
    | (?<!\x60)((?>\x60+)).*?(?<!\x60)\1(?!\x60)
    | !?\[(?:\\.|[^\[\]\\\n])*\]
      (?:\(\s*(?:<[^<>\n]*>|(?:[^()\s]|\([^()\s]*\))+)(?:[ \t]+["'][^"'\n]*["'])?\s*\)|\[[^\[\]\n]*\])?
    | <https?:\/\/[^<>\s]+> | https?:\/\/[^<>\s]+
    | \*\*[^*\n]+\*\* | __[^_\n]+__ | ~~[^~\n]+~~
    | \*[^*\n]+\* | (?<![[:alnum:]_])_[^_\n]+_(?![[:alnum:]_])
  /imx
  LINK = /\A(!?)\[([^\]]*)\](?:\(\s*(?:<([^<>]*)>|((?:[^()\s]|\([^()\s]*\))+))(?:[ \t]+["'][^"']*["'])?\s*\)|\[([^\]]*)\])?\z/

  def initialize(value)
    @lines = value.to_s.gsub("\r\n", "\n").gsub("\r", "\n").lines
    @references = {}
    marker = nil
    @lines.map! do |line|
      if marker
        marker = nil if closes_fence?(line, marker)
      elsif (fence = FENCE.match(line.chomp))
        marker = fence[1]
      elsif (reference = REFERENCE.match(line.chomp))
        key = reference_key(reference[1])
        @references[key] ||= reference[2] || reference[3]
        line = "\n"
      end
      line
    end
  end

  def render
    blocks(@lines, 0)
  end

  private

  def blocks(lines, depth)
    return TnextResultHTML.escape(lines.join) if depth >= 8

    output = +""
    index = 0
    while index < lines.length
      line = lines[index].chomp
      if line.strip.empty?
        index += 1
      elsif (match = FENCE.match(line))
        index += 1
        code = +""
        while index < lines.length && !closes_fence?(lines[index], match[1])
          code << lines[index]
          index += 1
        end
        index += 1
        output << fenced_code(code, line.sub(/\A {0,3}(?:\x60{3,}|~{3,})/, "").strip)
      elsif (match = HEADING.match(line))
        level = [match[1].length + 2, 6].min
        output << heading(level, match[2].sub(/[ \t]+#+[ \t]*\z/, ""))
        index += 1
      elsif RULE.match?(line)
        output << "<hr>"
        index += 1
      elsif QUOTE.match?(line)
        quoted = []
        while index < lines.length && QUOTE.match?(lines[index])
          quoted << lines[index].sub(QUOTE, "")
          index += 1
        end
        output << "<blockquote>#{blocks(quoted, depth + 1)}</blockquote>"
      elsif (match = LIST.match(line))
        tag = match[2] ? "ol" : "ul"
        start = match[2] && match[2] != "1" ? %( start="#{match[2]}") : ""
        output << "<#{tag}#{start}>"
        while index < lines.length && (item = LIST.match(lines[index].chomp)) && !!item[2] == !!match[2]
          output << "<li>#{inline(item[3])}</li>"
          index += 1
        end
        output << "</#{tag}>"
      elsif table?(line, lines[index + 1])
        headers = cells(line)
        output << "<div class=\"task-table\"><table><thead>#{table_row(headers, "th")}</thead><tbody>"
        index += 2
        while index < lines.length && lines[index].include?("|")
          row = cells(lines[index])[0, headers.length]
          row << "" while row.length < headers.length
          output << table_row(row, "td")
          index += 1
        end
        output << "</tbody></table></div>"
      else
        paragraph = +lines[index]
        index += 1
        while index < lines.length && !block_start?(lines[index]) && !table?(lines[index], lines[index + 1])
          paragraph << lines[index]
          index += 1
        end
        output << "<p>#{inline(paragraph.chomp)}</p>"
      end
    end
    output
  end

  def fenced_code(code, _language)
    "<pre><code>#{TnextResultHTML.escape(code)}</code></pre>"
  end

  def heading(level, text)
    "<h#{level}>#{inline(text)}</h#{level}>"
  end

  def closes_fence?(line, marker)
    match = /\A {0,3}(\x60+|~+)[ \t]*\z/.match(line.chomp)
    match && match[1][0] == marker[0] && match[1].length >= marker.length
  end

  def block_start?(line)
    text = line.chomp
    text.strip.empty? || FENCE.match?(text) || HEADING.match?(text) ||
      RULE.match?(text) || QUOTE.match?(text) || LIST.match?(text)
  end

  def table?(line, divider)
    divider && line.include?("|") && TABLE_DIVIDER.match?(divider.chomp) &&
      cells(line).length == cells(divider).length
  end

  def cells(line)
    line.strip.sub(/\A\|/, "").sub(/(?<!\\)\|\z/, "").split(/(?<!\\)\|/, -1).map(&:strip)
  end

  def table_row(values, tag)
    "<tr>#{values.map { |value| "<#{tag}>#{inline(value)}</#{tag}>" }.join}</tr>"
  end

  def inline(text, allow_links = true)
    output = +""
    cursor = 0
    while (token = INLINE.match(text, cursor))
      output << TnextResultHTML.escape(text[cursor...token.begin(0)])
      output << inline_token(token[0], allow_links)
      cursor = token.end(0)
    end
    output << TnextResultHTML.escape(text[cursor..-1])
  end

  def inline_token(token, allow_links)
    if (code = /\A((?>\x60+))(.*?)\1\z/m.match(token))
      text = code[2].gsub("\n", " ")
      if text.start_with?(" ") && text.end_with?(" ") && !text.strip.empty?
        text = text[1...-1]
      end
      "<code>#{TnextResultHTML.escape(text)}</code>"
    elsif token.end_with?("\n")
      "<br>"
    elsif token.start_with?("\\")
      TnextResultHTML.escape(token[1..-1])
    elsif token.start_with?("[", "![")
      inline_link(token, allow_links)
    elsif token.start_with?("*", "_", "~~")
      count = token.start_with?("**", "__", "~~") ? 2 : 1
      tag = token.start_with?("~~") ? "del" : count == 2 ? "strong" : "em"
      "<#{tag}>#{inline(token[count...-count], allow_links)}</#{tag}>"
    else
      autolink(token, allow_links)
    end
  end

  def inline_link(token, allow_links)
    match = LINK.match(token)
    return TnextResultHTML.escape(token) unless match

    label = match[2]
    if match[3] || match[4]
      target = match[3] || match[4]
    else
      reference = match[5].to_s.empty? ? label : match[5]
      target = @references[reference_key(reference)]
      return TnextResultHTML.escape(token) unless target
    end

    label_html = inline(label, false)
    allow_links ? link_or_image(label, label_html, target, !match[1].empty?) : label_html
  end

  def link_or_image(_label, label_html, target, image)
    url = TnextResultHTML.external_url(target)
    !image && url ? TnextResultHTML.external_link(label_html, url) : label_html
  end

  def autolink(token, allow_links)
    target = token
    suffix = ""
    if token.start_with?("<")
      target = token[1...-1]
    else
      target = token.sub(/[.,!?:;]+\z/, "")
      if (closing = /\)+\z/.match(target))
        extra = [closing[0].length, target.count(")") - target.count("(")].min
        target = target[0...-extra] if extra > 0
      end
      suffix = token[target.length..-1]
    end
    url = allow_links && TnextResultHTML.external_url(target)
    return TnextResultHTML.escape(token) unless url

    TnextResultHTML.external_link(TnextResultHTML.escape(target), url) + TnextResultHTML.escape(suffix)
  end

  def reference_key(value)
    value.strip.downcase.gsub(/[ \t]+/, " ")
  end
end
