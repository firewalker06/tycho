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

  def self.row(item, preview = false, current = "")
    title = escape(item["title"])
    return %(<div class="task-attachment"><span>#{title} (unavailable)</span></div>) if item["removed"]

    scoped = href(item)
    link = item["type"] == "link"
    open = if link
             TnextResultHTML.external_link(title, item["url"])
           else
             flag = preview ? %( data-preview-attachment="#{item['id']}") : " data-saved-file"
             selected = item["id"] == current ? %( aria-current="page") : ""
             %(<a href="#{scoped}"#{flag}#{selected}>#{title}</a>)
           end
    action = link ? %(<a href="#{scoped}" aria-label="View #{title} link">View link</a>) : download(item, "Download #{title}")
    description = item["description"].to_s
    description_html = description.empty? ? "" : %(<small>#{escape(description)}</small>)
    <<~HTML
      <div class="task-attachment attachment-row" data-refresh-key="attachment-#{item['id']}" data-attachment-kind="#{label(item).downcase}s">
        <div>#{open}<small>#{label(item)}</small>#{description_html}</div>
        #{action}
      </div>
    HTML
  end

  def self.collection(items, key, current = "", trigger_label: nil)
    return "" if items.empty? || (!current.empty? && items.length < 2)

    chosen = items.find { |item| item["id"] == current }
    title = trigger_label || (current.empty? ? "Show attachments" : "Attachments")
    subtitle = chosen ? %(<small>#{escape(chosen['title'])}</small>) : ""
    filters = %w[All Images Files Links].map do |name|
      type = name.downcase
      count = name == "All" ? items.length : items.count { |item| "#{label(item).downcase}s" == type }
      suffix = name == "Files" ? ", excluding images" : ""
      %(<button type="button" data-attachment-filter="#{type}" data-refresh-key="filter-#{type}" aria-pressed="#{name == 'All'}" aria-label="#{name} (#{count})#{suffix}">#{name} #{count}</button>)
    end
    <<~HTML
      <details class="attachment-collection" data-attachment-collection="#{escape(key)}" data-current="#{escape(current)}">
        <summary aria-label="#{title}"><strong>Attachments</strong> <span>#{items.length}</span>#{subtitle}</summary>
        <div class="attachment-collection-panel" popover="manual" data-edge-flyout="360">
          <div class="attachment-filters" role="group" aria-label="Filter attachments by type">#{filters.join}</div>
          <p data-filter-count role="status">#{items.length} of #{items.length} shown</p>
          <p data-filter-current hidden>The open attachment is outside this filter.</p>
          <p data-filter-empty hidden>No attachments of this type. Select All to clear the filter.</p>
          <div role="navigation" aria-label="Attachment navigation">#{items.map { |item| row(item, false, current) }.join}</div>
        </div>
      </details>
    HTML
  end

  def self.summary_menu(items)
    return "" if items.empty?

    <<~HTML
      <details class="attachment-summary-menu" data-attachment-disclosure="summary" data-panel-menu data-panel-collection="Summary attachments">
        <summary aria-label="Choose summary attachment">Attachments <span>#{items.length}</span></summary>
        <div class="attachment-collection-panel" popover="manual" data-edge-flyout="360" role="region" aria-label="Summary attachments">
          #{items.map { |item| row(item, true) }.join}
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
    drawer = direct ? "" : collection(items, record["key"], item["id"])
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
      <div data-agent-result data-attachment-page data-title="#{escape(item['title'])}" data-subtitle="#{escape(record['name'])}">
        #{nav}
        <div class="attachment-layout-grid" data-layout="balanced">
          <aside class="attachment-sidebar">#{drawer}</aside>
          <div class="attachment-main">
            #{layout}
            #{viewer(item, record, project, items, service, false)}
          </div>
        </div>
      </div>
    HTML
  end

  def self.viewer(item, record, project, items, service, embedded)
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
                   %(<a href="#{href(item)}" data-open-attachment>Open attachment</a><button type="button" data-close-preview>Close preview</button>) +
                     TnextAgentPanelViews.layout_menu("attachment")
                 else
                   ""
                 end
    confirmation = item["read_only"] ? "" : <<~HTML
      <dialog class="attachment-confirm" aria-label="Delete #{title}?">
        <form method="dialog">
          <h3>Delete #{title}?</h3>
          <p>This removes the attachment from the agent. The source file stays on disk.</p>
          <button value="cancel" autofocus>Cancel</button>
          <button value="delete" class="attachment-danger">Delete attachment</button>
        </form>
      </dialog>
    HTML
    <<~HTML
      <section class="attachment-viewer" data-attachment-viewer="#{id}" data-agent="#{escape(record['key'])}" data-embedded="#{embedded}"#{link ? " data-link-attachment" : ""} aria-label="#{title}">
        <div class="attachment-heading">
          <div><h2>#{title}</h2><small>#{kind}#{item["archived"] ? " · Archived" : ""}</small></div>
          <div class="attachment-heading-actions">#{affordance}#{actions}</div>
        </div>
        <p data-attachment-target>#{target}</p>
        <p data-attachment-message role="status"></p>
        <div class="attachment-document task-markdown" tabindex="0" role="region" aria-label="Attachment preview">
          #{content(item, record, project, items, service)}
        </div>
        #{confirmation}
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
      download(item, "Download file")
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

  def self.download(item, label)
    filename = escape(item["filename"] || File.basename(item.fetch("path")))
    %(<button type="button" data-attachment-download="#{item['id']}" data-filename="#{filename}">#{label}</button>)
  end

  def self.escape(value)
    TnextResultHTML.escape(value)
  end
end
