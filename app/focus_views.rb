# frozen_string_literal: true

require "json"
require "uri"
require_relative "result_markdown"
require_relative "attachment_views"
require_relative "focus_operation"

class TnextFocusViews
  ICONS = {
    "todo_done" => "M18 6 7 17l-5-5 M22 10l-7.5 7.5L13 16",
    "todo_working" => "M22 12a1 1 0 0 1-10 0 1 1 0 0 0-10 0 M7 20.7a1 1 0 1 1 5-8.7 1 1 0 1 0 5-8.6 M7 3.3a1 1 0 1 1 5 8.6 1 1 0 1 0 5 8.6 M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0",
    "todo_pending" => "M12.338 21.994A10 10 0 1 1 21.925 13.227 M12 6v6l2 1 M14 18l4 4 4-4 M18 14v8",
    "blocked" => "M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z M12 8v4 M12 16h.01",
    "note" => "M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7Z M14 2v4a2 2 0 0 0 2 2h4 M10 9H8 M16 13H8 M16 17H8",
    "refresh" => "M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8 M3 3v5h5",
    "bulk" => "m7 3 5 5 5-5 M7 21l5-5 5 5 M4 12h3m3 0h4m3 0h3",
    "expand" => "m7 8 5-5 5 5 M7 16l5 5 5-5 M4 12h3m3 0h4m3 0h3",
    "add" => "M5 12h14 M12 5v14",
    "delete" => "M3 6h18 M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2 M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6 M10 11v6 M14 11v6",
    "check" => "M20 6 9 17l-5-5",
    "caret" => "m9 6 6 6-6 6",
    "menu" => "M5 11a1 1 0 1 0 0 2a1 1 0 1 0 0-2 M12 11a1 1 0 1 0 0 2a1 1 0 1 0 0-2 M19 11a1 1 0 1 0 0 2a1 1 0 1 0 0-2"
  }.freeze

  def self.shell
    <<~HTML
      <section id="task-focus" aria-label="Focus" hidden>
        <p data-focus-status role="status"></p>
        <div data-focus-board></div>
        <dialog data-focus-dialog aria-labelledby="focus-dialog-title">
          <form method="dialog" data-focus-dialog-form>
            <h3 id="focus-dialog-title"></h3>
            <p data-focus-confirm-description></p>
            <div data-focus-new-field hidden>
              <label for="focus-new-item">Item title</label>
              <input id="focus-new-item" name="title" autocomplete="off" placeholder="40 characters maximum">
            </div>
            <div class="focus-form-actions">
              <button type="button" data-focus-dialog-cancel>Cancel</button>
              <button type="submit" data-focus-dialog-submit></button>
            </div>
          </form>
        </dialog>
      </section>
    HTML
  end

  def initialize(focus, agent, attachment_service: nil)
    @focus = focus
    @agent = agent
    @readonly = agent["archived"]
    @attachments = Array(agent["attachments"])
    @attachment_service = attachment_service
  end

  def payload
    { "focus" => @focus, "html" => render, "groups" => TnextFocusOperation.groups(@focus) }
  end

  def render
    groups = @focus.fetch("sections")
    return empty if groups.empty?

    completed_count = groups.sum { |group| group["items"].count { |item| item["completed"] } }
    active_count = groups.sum { |group| group["items"].length } - completed_count
    active, completed = group_rows(groups)
    <<~HTML
      <div class="focus-heading">
        <div><h2>Focus</h2><span>#{active_count} active · #{completed_count} completed</span></div>
        <div class="focus-actions">
          #{icon_button("refresh", "Refresh Focus")}
          #{@readonly ? "" : icon_button("clear", "Clear all Focus work")}
          #{icon_button("bulk", "Collapse all")}
        </div>
        <details class="focus-mobile-menu" data-focus-menu>
          <summary title="Focus actions" aria-label="Focus actions" aria-haspopup="menu">#{icon("menu")}</summary>
          <div class="focus-menu" role="menu">
            #{menu_button("refresh", "Refresh Focus")}
            #{@readonly ? "" : menu_button("clear", "Clear all Focus work")}
            #{menu_button("bulk", "Collapse all")}
          </div>
        </details>
      </div>
      <div class="focus-groups">#{active.join}#{completed_groups(completed)}</div>
    HTML
  end

  private

  def empty
    <<~HTML
      <div class="focus-empty">
        <button type="button" data-focus-action="refresh" title="Refresh Focus" aria-label="Refresh Focus">
          <img src="/focus-zen.png" width="192" height="128" alt="">
        </button>
        <p>Nothing in the Focus board</p>
      </div>
    HTML
  end

  def group_rows(groups)
    counts = {}
    active = []
    completed = []
    groups.each_with_index do |group, index|
      title = group["title"]
      occurrence = counts.fetch(title, 0)
      counts[title] = occurrence + 1
      done = TnextFocusOperation.group_completed?(group)
      list = done ? completed : active
      list << group_row(group, index, escape(JSON.generate([title, occurrence])), done)
    end
    [active, completed]
  end

  def completed_groups(rows)
    return "" if rows.empty?

    %(<section class="focus-completed"><h3>Completed</h3>#{rows.join}</section>)
  end

  def group_row(group, index, identity, done)
    title = escape(group["title"])
    list = group["items"].each_with_index.map { |item, item_index| item_row(item, index, item_index) }.join
    list = %(<li class="focus-no-items">No items</li>) if list.empty?
    add = @readonly ? "" : %(<li class="focus-add-row">#{icon_button("add", "Add item")}</li>)
    edit = text_control(group, "Group", "focus-group-#{index}")
    label = done ? "Expand" : "Collapse"
    <<~HTML
      <section class="focus-group" data-focus-group="#{index}" data-focus-identity="#{identity}">
        <div class="focus-group-heading">
          <button class="focus-disclosure" type="button" data-focus-disclosure data-icon="#{escape(group["icon"])}" data-title="#{title}"
                  aria-expanded="#{!done}" aria-controls="focus-items-#{index}" aria-label="#{label} group: #{title}">
            #{icon(group["icon"])}
            <span class="focus-caret">#{icon("caret")}</span>
          </button>
          #{edit}
          #{group_menu(title, done)}
        </div>
        <ul class="focus-items" id="focus-items-#{index}"#{done ? " hidden" : ""}>#{list}#{add}</ul>
      </section>
    HTML
  end

  def icon(kind)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{ICONS.fetch(kind)}"></path></svg>)
  end

  def action_icon(action, value = nil)
    case action
    when "delete-item", "delete-group", "clear" then icon("delete")
    when "group-toggle" then icon(value ? "check" : "refresh")
    when "bulk" then icon("bulk") + icon("expand")
    else icon(action)
    end
  end

  def group_menu(title, done)
    return "" if @readonly

    <<~HTML
      <details data-focus-menu>
        <summary title="Group actions" aria-label="Actions for group #{title}" aria-haspopup="menu">#{icon("menu")}</summary>
        <div class="focus-menu" role="menu">
          #{menu_button("group-toggle", done ? "Reopen group" : "Complete group", !done)}
          #{menu_button("delete-group", "Delete group")}
        </div>
      </details>
    HTML
  end

  def item_row(item, section_index, index)
    id = "focus-item-#{section_index}-#{index}"
    title = escape(item["title"])
    remove = @readonly ? "" : icon_button("delete-item", "Delete item: #{title}")
    attachments = item["attachments"].map { |entry| attachment(entry) }.join
    <<~HTML
      <li data-focus-item="#{index}" class="focus-item">
        <div class="focus-item-row">
          <label class="focus-check"><input type="checkbox" data-focus-check aria-label="Complete item: #{title}"#{item["completed"] ? " checked" : ""}#{@readonly ? " disabled" : ""}></label>
          #{text_control(item, "Item", id)}
          #{remove}
        </div>
        #{attachments.empty? ? "" : %(<ul class="focus-attachments">#{attachments}</ul>)}
      </li>
    HTML
  end

  def icon_button(action, label)
    %(<button type="button" data-focus-action="#{action}" aria-label="#{label}" title="#{label}">
      #{action_icon(action)}</button>)
  end

  def text_control(entry, kind, id)
    title = escape(entry["title"])
    subtitle = entry["subtitle"]
    copy = "<strong>#{title}</strong>"
    copy += %(<span>#{escape(subtitle)}</span>) unless subtitle.to_s.empty?
    return %(<div class="focus-entry-copy">#{copy}</div>) if @readonly

    <<~HTML
      <button class="focus-entry-copy" type="button" data-focus-action="edit" aria-label="Edit #{kind.downcase}: #{title}">#{copy}</button>
      <form class="focus-edit" data-focus-edit hidden>
        <label class="sr-only" for="#{id}-title">#{kind} title</label>
        <textarea id="#{id}-title" name="title" required rows="2" title="40 characters maximum">
      #{title}</textarea>
        <label class="sr-only" for="#{id}-subtitle">#{kind} description</label>
        <textarea id="#{id}-subtitle" name="subtitle" rows="2" placeholder="Description (optional, 60 characters)" title="60 characters maximum">
      #{escape(subtitle)}</textarea>
      </form>
    HTML
  end

  def attachment(entry)
    title = escape(entry["title"])
    if entry["type"] == "link"
      copy = %(<strong>#{title}</strong><small aria-hidden="true">link</small>)
      return %(<li class="task-attachment focus-link">#{TnextResultHTML.external_link(TnextAttachmentViews.icon("link") + copy, entry["url"])}</li>)
    end

    file = @attachments.find { |candidate| candidate["type"] == "file" && candidate["path"] == entry["path"] }
    size = file && (@attachment_service ? @attachment_service.file_size(file, @agent["workspace"]) : file["size_bytes"])
    unless file && (!@attachment_service || size || file["inquiry_upload"])
      return %(<li><button class="focus-unavailable" type="button" disabled>#{TnextAttachmentViews.icon("file")}#{title} (unavailable)</button></li>)
    end

    kind = TnextAttachmentViews.label(file).downcase
    meta = [kind, TnextAttachmentViews.size(size)].compact.join(" / ")
    id = URI.encode_www_form_component(file["id"])
    agent_key = URI.encode_www_form_component(@agent["key"])
    name = escape(file["filename"] || File.basename(file["path"]))
    <<~HTML
      <li class="focus-file" data-agent-key="#{escape(@agent['key'])}">
        <a href="#agent/#{agent_key}/attachment/#{id}" data-preview-attachment="#{id}">#{TnextAttachmentViews.icon(kind)}<strong>#{title}</strong><small aria-hidden="true">#{meta}</small></a>
        <button type="button" data-focus-attachment-preview aria-label="Open #{title} in new panel">#{TnextAttachmentViews.icon("preview")}</button>
        <button type="button" data-attachment-download="#{id}" data-filename="#{name}" aria-label="Download #{title}">#{TnextAttachmentViews.icon("download")}</button>
      </li>
    HTML
  end

  def menu_button(action, label, value = nil)
    intent = value.nil? ? "" : %( data-focus-value="#{value}")
    %(<button type="button" role="menuitem" data-focus-action="#{action}"#{intent}>#{action_icon(action, value)}<span>#{label}</span></button>)
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end
end
