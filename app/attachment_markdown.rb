# frozen_string_literal: true

require "json"
require_relative "result_markdown"
require_relative "code_highlight"

module TnextAttachmentCode
  def self.render(source, language, menu: false)
    code = TnextResultHTML.escape(source)
    mermaid = language == "mermaid"
    buttons = %(<button type="button" data-copy-code>Copy code</button>)
    buttons += %(<button type="button" data-chart-toggle aria-expanded="false">Preview chart</button>) if mermaid
    preview = mermaid ? %(<div data-chart hidden></div>) : ""
    label = TnextResultHTML.escape(language)
    grammar = TnextCodeHighlight::LANGUAGES[language.downcase] if source.bytesize <= TnextCodeHighlight::BYTE_LIMIT
    highlight = grammar ? %( data-code-language="#{grammar}") : ""
    controls = if menu
                 %(<details class="attachment-code-actions"><summary aria-label="Code actions" title="Code actions">⋯</summary>
                   <div popover="manual" data-edge-flyout="180">#{label}#{buttons}</div></details>)
               else
                 %(<div>#{label}#{buttons}</div>)
               end
    %(<div class="attachment-code syntax-code">#{controls}<pre><code#{highlight}>#{code}</code></pre>#{preview}</div>)
  end
end

module TnextAttachmentImage
  def self.render(label, path)
    alt = TnextResultHTML.escape(label)
    url = TnextResultHTML.escape(path)
    %(<span data-attachment-image="#{url}" data-refresh-key="attachment-image:#{url}"><img alt="#{alt}"><span data-image-error hidden>#{alt} (image unavailable)</span></span>)
  end
end

class TnextAttachmentMarkdown < TnextResultMarkdown
  FRONTMATTER = /\A---\n(.*?)\n(?:---|\.\.\.)(?:\n|\z)/m
  FIELD = /\A([A-Za-z][A-Za-z0-9 _-]*):[ \t]*(.+)\z/
  SCALAR = /\A[A-Za-z0-9][A-Za-z0-9 ._' \/@+%=&?()\[\],{};:\/-]*\z/

  def initialize(text, files, workspace, project_key, item, items)
    @files = files
    @workspace = workspace
    @item = item
    @items = items
    @project = URI.encode_www_form_component(project_key)
    @headings = {}
    text = text.gsub("\r\n", "\n")
    front = FRONTMATTER.match(text)
    @metadata = front ? frontmatter(front[1]) : ""
    super(front ? front.post_match : text)
  end

  def render
    @metadata + super
  end

  private

  def frontmatter(source)
    entries = source.lines.map do |line|
      entry = FIELD.match(line.chomp)
      value = scalar(entry[2].strip) if entry
      next unless value

      "<div><dt>#{escape(entry[1])}</dt><dd>#{escape(value)}</dd></div>"
    end
    if entries.empty? || entries.include?(nil)
      %(<pre aria-label="Frontmatter source">#{escape("---\n#{source}\n---")}</pre>)
    else
      %(<dl class="attachment-frontmatter" aria-label="Document metadata">#{entries.join}</dl>)
    end
  end

  def scalar(value)
    if value.start_with?('"')
      parsed = JSON.parse(value)
      return value if parsed.is_a?(String)
    elsif value.match?(/\A'(?:[^']|'')*'\z/) || (SCALAR.match?(value) && !value.match?(/:[ \t]|[ \t]#/))
      value
    end
  rescue JSON::ParserError
    nil
  end

  def fenced_code(code, language)
    TnextAttachmentCode.render(code, language.split.first.to_s, menu: true)
  end

  def heading(level, text)
    slug = text.downcase.gsub(/[^[:alnum:] _-]/, "").tr(" ", "-")
    @headings[slug] = @headings.fetch(slug, 0) + 1
    suffix = @headings[slug] == 1 ? "" : "-#{@headings[slug]}"
    %(<h#{level} id="note-#{escape(@item['id'])}-#{escape(slug)}#{suffix}">#{inline(text)}</h#{level}>)
  end

  def link_or_image(label, label_html, target, image)
    external = TnextResultHTML.external_url(target)
    return TnextResultHTML.external_link(label_html, external) if external && !image

    if !image && target.start_with?("#") && target.length > 1
      slug = percent_decode(target[1..-1])
      return label_html unless slug

      return %(<a href="#note-#{escape(@item['id'])}-#{escape(slug)}" data-document-anchor>#{label_html}</a>)
    end
    path = local_target(target)
    return image ? "#{escape(label)} (image unavailable)" : label_html unless path

    relative = @files.relative_path(path, @workspace)
    return image ? "#{escape(label)} (image unavailable)" : label_html unless relative

    match = @items.find { |entry| entry["path"] == path }
    if image
      query = URI.encode_www_form("path" => relative)
      src = match && match["format"] == "image" ? match["blob_path"] : "/projects/#{@project}/workspace/image?#{query}"
      return TnextAttachmentImage.render(label, src)
    end

    href = if match
             "#agent/#{URI.encode_www_form_component(@item['agent_key'])}/attachment/#{match['id']}"
           else
             "#project/#{@project}/files?#{URI.encode_www_form("file" => relative)}"
           end
    %(<a href="#{escape(href)}">#{label_html}</a>)
  end

  def local_target(target)
    return nil if target.match?(/\A(?:https?:|\/\/)/i)

    raw = target.split(/[?#]/, 2).first.to_s
    raw = percent_decode(raw) unless raw.match?(/\Afile:/i)
    @files.local_path(raw, File.dirname(@item["path"]), @workspace)
  end

  def percent_decode(value)
    TnextAttachments.decode_path(value)
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end
end
