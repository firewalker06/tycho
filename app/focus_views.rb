# frozen_string_literal: true

require "json"
require "uri"
require_relative "result_markdown"
require_relative "attachment_views"
require_relative "focus_operation"

class TnextFocusViews
  MARKS = {
    "todo_done" => "m3 12 6 6L21 6",
    "todo_working" => "M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0 M22 12a5 5 0 1 0-10 0a5 5 0 1 1-10 0 M7 20.7a5 5 0 1 1 5-8.7a5 5 0 1 0 5-8.6 M7 3.3a5 5 0 1 1 5 8.6a5 5 0 1 0 5 8.6",
    "todo_pending" => "M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0 M12 6v6l4 2",
    "blocked" => "M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0 M5 5l14 14",
    "note" => "M6 3h8l4 4v14H6z M14 3v5h4 M9 12h6 M9 16h6"
  }.freeze

  ICONS = {
    "refresh" => "M20 8a8 8 0 1 1-3-3m3-3v6h-6",
    "clear" => "M4 6h16 M9 6V3h6v3 M6 6l1 15h10l1-15 M10 10v7 M14 10v7",
    "bulk" => "m7 4 5 5 5-5m-10 16 5-5 5 5",
    "add" => "M12 6v12 M6 12h12",
    "delete-item" => "M4 6h16 M9 6V3h6v3 M6 6l1 15h10l1-15 M10 10v7 M14 10v7"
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
          <summary aria-label="Focus actions" aria-haspopup="menu">⋯</summary>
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
      <div class="focus-heading">
        <h2>Focus</h2>
        <button type="button" data-focus-action="refresh">Refresh Focus</button>
      </div>
      <p class="task-result-notice">Nothing in the Focus board</p>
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
    list = "<li>No items</li>" if list.empty?
    add = @readonly ? "" : %(<li class="focus-add-row">#{icon_button("add", "Add item")}</li>)
    edit = text_control(group, "Group", "focus-group-#{index}")
    label = done ? "Expand" : "Collapse"
    <<~HTML
      <section class="focus-group" data-focus-group="#{index}" data-focus-identity="#{identity}">
        <div class="focus-group-heading">
          <button class="focus-disclosure" type="button" data-focus-disclosure data-title="#{title}"
                  aria-expanded="#{!done}" aria-controls="focus-items-#{index}" aria-label="#{label} group: #{title}">
            #{group_icon(group["icon"])}
          </button>
          #{edit}
          #{group_menu(title, done)}
        </div>
        <ul class="focus-items" id="focus-items-#{index}"#{done ? " hidden" : ""}>#{list}#{add}</ul>
      </section>
    HTML
  end

  def group_icon(kind)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{MARKS.fetch(kind)}"></path></svg>)
  end

  def group_menu(title, done)
    return "" if @readonly

    <<~HTML
      <details data-focus-menu>
        <summary aria-label="Actions for group #{title}" aria-haspopup="menu">⋯</summary>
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
          <input type="checkbox" data-focus-check aria-label="Complete item: #{title}"#{item["completed"] ? " checked" : ""}#{@readonly ? " disabled" : ""}>
          #{text_control(item, "Item", id)}
          #{remove}
        </div>
        #{attachments.empty? ? "" : %(<ul class="focus-attachments">#{attachments}</ul>)}
      </li>
    HTML
  end

  def icon_button(action, label)
    %(<button type="button" data-focus-action="#{action}" aria-label="#{label}" title="#{label}">
      <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{ICONS.fetch(action)}"></path></svg></button>)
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
        <div class="focus-form-actions">
          <button type="button" data-focus-action="cancel-edit">Cancel</button>
          <button type="submit">Save</button>
        </div>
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
    unless file && (!@attachment_service || @attachment_service.file_source_available?(file, @agent["workspace"]))
      return %(<li><button type="button" disabled>#{title} (unavailable)</button></li>)
    end

    id = URI.encode_www_form_component(file["id"])
    agent_key = URI.encode_www_form_component(@agent["key"])
    name = escape(file["filename"] || File.basename(file["path"]))
    <<~HTML
      <li data-agent-key="#{escape(@agent['key'])}">
        <a href="#agent/#{agent_key}/attachment/#{id}" data-preview-attachment="#{id}">#{title}</a>
        <button type="button" data-focus-attachment-preview aria-label="Open #{title} in new panel">Preview</button>
        <button type="button" data-attachment-download="#{id}" data-filename="#{name}" aria-label="Download #{title}">Download</button></li>
    HTML
  end

  def menu_button(action, label, value = nil)
    intent = value.nil? ? "" : %( data-focus-value="#{value}")
    %(<button type="button" role="menuitem" data-focus-action="#{action}"#{intent}>#{label}</button>)
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end
end
