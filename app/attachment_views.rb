# frozen_string_literal: true

require_relative "attachment_markdown"
require_relative "agent_panel_views"

module TnextAttachmentViews
  def self.agent_href(key)
    "#agent/#{URI.encode_www_form_component(key).gsub("+", "%20")}"
  end

  def self.href(item)
    "#{agent_href(item['agent_key'])}/attachment/#{item['id']}"
  end

  def self.label(item)
    item["format"] == "image" ? "Image" : item["type"] == "link" ? "Link" : "File"
  end

  ICONS = {
    "all" => "M20 11l-8 8a5 5 0 0 1-7-7l9-9a3 3 0 0 1 5 5l-9 9a1.5 1.5 0 0 1-2-2l8-8",
    "link" => "M10 13a5 5 0 0 0 7 0l3-3a5 5 0 0 0-7-7l-2 2 M14 11a5 5 0 0 0-7 0l-3 3a5 5 0 0 0 7 7l2-2",
    "file" => "M5 3h9l5 5v13H5z M14 3v6h5 M9 13h6 M9 17h6",
    "image" => "M3 3h18v18H3z M3 17l5-5 4 4 5-6 4 5 M9 8a1 1 0 1 1-2 0a1 1 0 1 1 2 0",
    "preview" => "M3 4h18v16H3z M15 4v16 M11 9l-3 3 3 3",
    "download" => "M12 3v12m-5-5 5 5 5-5 M4 15v5h16v-5",
    "delete" => "M4 6h16 M9 6V3h6v3 M6 6l1 15h10l1-15 M10 10v7 M14 10v7"
  }.freeze

  def self.icon(kind)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{ICONS.fetch(kind)}"></path></svg>)
  end

  def self.size(bytes)
    return unless bytes.is_a?(Numeric)
    return "#{bytes} B" if bytes < 1024
    return "#{(bytes / 1024.0).round} KB" if bytes < 1024 * 1024

    "#{(bytes / 1048576.0).round(1)} MB"
  end

  def self.metadata_line(item, number)
    kind = label(item).downcase
    target = kind == "link" ? item["url"].to_s.sub(%r{\Ahttps?://}i, "") : item["path"]
    target = nil if item["source"] == "remote_upload"
    fields = [number && "##{number}", kind, size(item["size_bytes"]), target]
    %(<small>#{escape(fields.compact.join(" / "))}</small>)
  end

  def self.row(item, preview = false, current: nil, number: nil)
    title = escape(item["title"])
    if item["outside_workspace"] || item["unavailable"]
      message = case item["file_error"]
                when "missing" then "File not found. Restore it or attach a new copy."
                when "broken_link" then "The file link is broken. Attach the target file again."
                when "permission" then "Tycho does not have permission to read this file."
                when "wrong_type" then "Attach a regular file. Directories and special files are unavailable."
                when "changed" then "The link target changed. Check the file and attach it again."
                when "invalid" then "Attach a local file from the host that ran the agent."
                when "restricted", "sensitive"
                  "File is restricted. Tycho excludes folders such as tmp and build in the workspace. " \
                    "Save a non-sensitive copy in previews/tycho/ and attach it again."
                when "lost", nil then "The file path was not saved. Ask the agent to attach the file again with its full path."
                else "Tycho could not read this file. Check the file and attach it again."
                end
      return <<~HTML
        <div class="task-attachment" data-attachment-kind="files">
          <span>#{title} (unavailable)</span>
          <small>#{message}</small>
        </div>
      HTML
    end
    if item["removed"]
      meta = metadata_line(item, number) if number
      return %(<div class="task-attachment"><span>#{title} (unavailable)</span>#{meta}</div>)
    end
    kind = label(item).downcase
    actions = +""
    if kind == "link"
      open = TnextResultHTML.external_link(title, item["url"])
    else
      scoped = href(item)
      flag = preview ? %( data-preview-attachment="#{item['id']}") : " data-saved-file"
      selected = item["id"] == current ? %( aria-current="page") : ""
      open = %(<a href="#{scoped}"#{flag}#{selected}>#{title}</a>)
      if number
        actions << %(<a class="attachment-tool" href="#{scoped}" data-preview-attachment="#{item['id']}" aria-label="Preview #{title}" title="Preview">#{icon("preview")}</a>)
      end
      actions << download(item, "Download #{title}", compact: true)
    end
    if current && !item["read_only"] && !item["archived"]
      actions << %(<button type="button" class="attachment-tool attachment-danger" data-remove-file="#{item['id']}" aria-label="Delete #{title}" title="Delete attachment">#{icon("delete")}</button>)
    end
    description = item["description"].to_s
    description_html = description.empty? ? "" : %(<small>#{escape(description)}</small>)
    refresh_key = %( data-refresh-key="attachment-#{item['id']}") if item["id"]
    <<~HTML
      <div class="task-attachment attachment-row"#{refresh_key} data-attachment-kind="#{kind}s">
        #{icon(kind)}
        <div class="attachment-copy">#{open}#{metadata_line(item, number)}#{description_html}</div>
        #{actions}
      </div>
    HTML
  end

  def self.collection(items, key, current = "", trigger_label: nil)
    return "" if items.empty? || (!current.empty? && items.length < 2)

    items = items.reverse
    chosen = items.index { |item| item["id"] == current }
    title = trigger_label || (current.empty? ? "Show attachments" : "Attachments")
    subtitle = chosen ? %(<small>#{escape(items[chosen]['title'])}</small>) : ""
    filters = %w[All Images Files Links].map do |name|
      type = name.downcase
      count = name == "All" ? items.length : items.count { |item| "#{label(item).downcase}s" == type }
      suffix = name == "Files" ? ", excluding images" : ""
      glyph = icon(type.delete_suffix("s"))
      %(<button type="button" data-attachment-filter="#{type}" data-refresh-key="filter-#{type}" aria-pressed="#{name == 'All'}" aria-label="#{name} (#{count})#{suffix}" title="#{name}">#{glyph}<span>#{count}</span></button>)
    end
    <<~HTML
      <details class="attachment-collection" data-attachment-collection="#{escape(key)}" data-current="#{escape(current)}">
        <summary aria-label="#{title}"><strong>Attachments</strong> <span>#{chosen ? "#{chosen + 1}/" : ""}#{items.length}</span>#{subtitle}</summary>
        <div class="attachment-collection-panel" popover="manual" data-edge-flyout="360">
          <strong>Attachments</strong>
          <div class="attachment-filters" role="group" aria-label="Filter attachments by type">#{filters.join}</div>
          <p data-filter-count role="status">#{items.length} of #{items.length} shown</p>
          <p data-filter-current hidden>The open attachment is outside this filter.</p>
          <p data-filter-empty hidden>No attachments of this type. Select All to clear the filter.</p>
          <div role="navigation" aria-label="Attachment navigation">#{items.map { |item| row(item, current: current) }.join}</div>
        </div>
      </details>
    HTML
  end

  def self.missing(record, items, id, message)
    <<~HTML
      <div data-agent-result data-attachment-page data-title="Attachment" data-subtitle="#{escape(record['name'])}">
        <div class="task-agent-nav" role="navigation" aria-label="Agent views">
          <a href="#{agent_href(record['key'])}">Conversation</a>
          #{collection(items, record["key"], id)}
        </div>
        <p role="status">#{escape(message)}</p>
      </div>
    HTML
  end

  def self.detail(item, record, project, items, service, embedded, direct)
    return viewer(item, record, project, items, service, true) if embedded

    nav = %(<div class="task-agent-nav" role="navigation" aria-label="Agent views"><a href="#{agent_href(record['key'])}">Conversation</a><a href="#{agent_href(record['key'])}/summary">Summary</a></div>)
    drawer = collection(items, record["key"], item["id"])
    if direct
      context = TnextAgentPanelViews.subtitle(record, project["name"] || project["key"])
      nav = %(<nav class="attachment-return" aria-label="Agent views">
        <a href="#{agent_href(record['key'])}/summary">Summary</a>
        <a href="#{agent_href(record['key'])}">Continue conversation</a></nav>)
    end
    layout = <<~HTML
      <details class="attachment-layout" data-attachment-disclosure="layout">
        <summary aria-label="Attachment layout">Layout</summary>
        <div role="group" aria-label="Attachment layout">
          <button type="button" data-attachment-layout="balanced" aria-pressed="true">Balanced</button>
          <button type="button" data-attachment-layout="wide" aria-pressed="false">Widen detail</button>
          <button type="button" data-attachment-layout="full" aria-pressed="false">Full view</button>
        </div>
      </details>
    HTML
    <<~HTML
      <div data-agent-result data-attachment-page#{direct ? " data-direct-attachment" : ""} data-title="#{escape(direct ? record['name'] : item['title'])}" data-subtitle="#{escape(context || record['name'])}">
        #{nav unless direct}
        <div class="attachment-layout-grid" data-layout="balanced">
          <aside class="attachment-sidebar">#{drawer}</aside>
          <div class="attachment-main">
            #{viewer(item, record, project, items, service, false, layout: layout, title_in_selector: direct && !drawer.empty?)}
          </div>
        </div>
        #{nav if direct}
      </div>
    HTML
  end

  def self.viewer(item, record, project, items, service, embedded, layout: "", title_in_selector: false)
    id = item.fetch("id")
    title = escape(item["title"])
    link = item["type"] == "link"
    target = escape(link ? item["url"] : item["path"])
    error = item["content_error"]
    copy = if link
             %(<button type="button" data-copy-target>Copy link</button>)
           elsif item["format"] == "image" && !error
             %(<button type="button" data-copy-image>Copy image</button>)
           elsif item.key?("content")
             caption = item["content_truncated"] ? "Copy preview" : "Copy content"
             %(<button type="button" data-copy-content>#{caption}</button><span data-copy-source hidden>#{escape(item["content"])}</span>)
           else
             ""
           end
    file_actions = if link
                     ""
                   elsif item["inquiry_upload"]
                     error ? "" : download(item, "Download file")
                   else
                     %(<button type="button" data-copy-target>Copy absolute path</button>#{error ? '' : download(item, 'Download file')}<button type="button" data-refresh-attachment>Refresh cache</button>)
                   end
    remove = item["read_only"] ? "" : %(<button type="button" data-delete-attachment class="attachment-danger">Delete attachment</button>)
    actions = %(<details class="attachment-actions"><summary aria-label="Attachment actions" title="Attachment actions">•••</summary><div popover="manual" data-edge-flyout="200">#{copy}#{file_actions}#{remove}</div></details>)
    kind = { "markdown" => "Markdown", "html" => "HTML" }[item["format"]] || label(item)
    affordance = if embedded
                   %(<a href="#{href(item)}" data-open-attachment>Open attachment</a><button type="button" data-close-preview>Close preview</button>)
                 else
                   ""
                 end
    <<~HTML
      <section class="attachment-viewer" data-attachment-viewer="#{id}" data-agent="#{escape(record['key'])}" data-embedded="#{embedded}"#{link ? " data-link-attachment" : ""} aria-label="#{title}">
        <div class="attachment-heading">
          <div><h2#{title_in_selector ? ' class="sr-only"' : ''}>#{title}</h2><small>#{kind}#{item["archived"] ? " · Archived" : ""}</small></div>
          <div class="attachment-heading-actions">#{layout}#{affordance}#{actions}</div>
        </div>
        <p data-attachment-target>#{target}</p>
        <p data-attachment-message role="status"></p>
        <div class="attachment-document task-markdown"#{item["format"] == "markdown" ? " data-markdown" : ""} tabindex="0" role="region" aria-label="Attachment preview">
          #{content(item, record, project, items, service)}
        </div>
      </section>
    HTML
  end

  def self.content(item, record, project, items, service)
    error = item["content_error"]
    return %(<p>#{escape(error)}</p>) if error
    return TnextResultHTML.external_link("Open link", item["url"]) if item["type"] == "link"

    source = item["content"].to_s
    truncated = item["content_truncated"] ? "<p>Showing the first 512 KB.</p>" : ""
    case item["format"]
    when "image"
      TnextAttachmentImage.render(item["title"], item["blob_path"])
    when "markdown"
      truncated + TnextAttachmentMarkdown.new(source, service, record["workspace"], project["key"], item, items).render
    when "html"
      return "<p>This HTML file is too large to preview safely. Download the full file to open it.</p>" if item["content_truncated"]

      html = interactive_html(source, item["preview_assets"] || {})
      %(<iframe sandbox="allow-popups allow-scripts" referrerpolicy="no-referrer" title="#{escape(item['title'])} preview" srcdoc="#{escape(html)}"></iframe>)
    when "binary"
      %(<p>This file type cannot be previewed.</p>#{download(item, "Download file")})
    else
      language = File.extname(item["filename"] || item["path"]).delete_prefix(".").downcase
      truncated + TnextAttachmentCode.render(language == "json" && !item["content_truncated"] ? formatted_json(source) : source, language)
    end
  end

  def self.interactive_html(source, assets)
    rewritten = source.gsub(TnextAttachments::HTML_ASSET_PATTERN) do |attribute|
      ref = Regexp.last_match(2)
      replacement = assets[ref]
      replacement ? attribute.sub(ref, replacement) : attribute
    end
    policy = [
      "default-src 'none'", "base-uri 'none'", "connect-src https:", "form-action 'none'",
      "frame-src 'none'", "font-src data: https:", "img-src data: blob: https:",
      "media-src data: blob: https:", "object-src 'none'",
      "script-src 'unsafe-inline' data: https:", "style-src 'unsafe-inline' data: https:"
    ].join("; ")
    %(<meta http-equiv="Content-Security-Policy" content="#{escape(policy)}">) + rewritten
  end

  def self.formatted_json(source)
    return source if source.strip.include?("\n") || !source.lstrip.start_with?("{", "[")

    value = JSON.parse(source)
    # Only change whitespace outside strings. Preserve duplicate keys, escaped
    # characters, and number spellings when the parser would normalize them.
    compact = source.gsub(/"(?:[^"\\]|\\.)*"|[ \t\r\n]+/) { |token| token.start_with?('"') ? token : "" }
    JSON.generate(value) == compact ? JSON.pretty_generate(value) : source
  rescue JSON::ParserError, JSON::GeneratorError
    source
  end

  def self.download(item, label, compact: false)
    filename = escape(item["filename"] || File.basename(item.fetch("path")))
    attrs = compact ? %( class="attachment-tool" aria-label="#{label}" title="Download") : ""
    %(<button type="button" data-attachment-download="#{item['id']}" data-filename="#{filename}"#{attrs}>#{compact ? icon("download") : label}</button>)
  end

  def self.escape(value)
    TnextResultHTML.escape(value)
  end
end
