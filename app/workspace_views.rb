# frozen_string_literal: true

require_relative "result_markdown"
require_relative "workspace_files"
require_relative "workspace_browser"

class TnextWorkspaceViews
  ERRORS = {
    "binary" => ["Binary file", "This file is not safe to show as text."],
    "too_large" => ["File too large", "Text previews are limited to 256 KB."],
    "image_too_large" => ["Image too large", "Image previews are limited to 20 MB."],
    "sensitive" => ["Sensitive file", "Tycho blocks previews that may contain credentials or private keys."],
    "workspace_unavailable" => ["Workspace unavailable", "The project root is missing or offline."],
    "directory_too_large" => ["Directory too large", "This directory exceeds the 5,000-entry browse limit."],
    "search_too_large" => ["Workspace too large", "This workspace exceeds the 10,000-entry search limit."],
    "permission_denied" => ["Permission denied", "Tycho cannot access this workspace path."]
  }.freeze

  def initialize(project, params, files = nil)
    @project = project
    @params = params
    @files = files
    @path = params["path"].to_s
    @file = params["file"].to_s
    @query = params["query"].to_s.strip
    @hash = "#project/#{URI.encode_www_form_component(project["key"]).gsub("+", "%20")}/files"
  end

  def render
    case @params["part"]
    when "list"
      listing
    when "preview"
      preview
    else
      <<~HTML
        <nav class="workspace-crumbs" aria-label="Workspace path">#{breadcrumbs}</nav>
        <div class="workspace-grid#{@file.empty? ? "" : " has-preview"}">
          <section class="workspace-pane workspace-list-pane" aria-labelledby="workspace-list-title">
            <div class="workspace-pane-head">
              <div><h2 id="workspace-list-title">#{h(basename(@path, "Project root"))}</h2>
              <p>#{h(@path.empty? ? "Workspace" : @path)}</p></div>
              <button type="button" data-workspace-refresh aria-label="Refresh workspace directory">Refresh</button>
            </div>
            <label class="sr-only" for="workspace-search">Search workspace files</label>
            <div class="workspace-search">
              <input id="workspace-search" type="search" autocomplete="off" maxlength="200"
                     placeholder="Search files" value="#{h(@query)}">
            </div>
            <div id="workspace-list">#{listing}</div>
          </section>
          <section id="workspace-preview" class="workspace-pane workspace-preview-pane" aria-label="File preview">#{preview}</section>
          <template data-workspace-empty-preview>#{empty_preview}</template>
        </div>
        <p data-workspace-delete-status role="status" hidden></p>
      HTML
    end
  end

  private

  def files
    @files ||= TnextWorkspaceFiles.new(@project["path"])
  end

  def h(value)
    TnextResultHTML.escape(value)
  end

  def href(path, file = "")
    params = {}
    params["path"] = path unless path.empty?
    params["file"] = file unless file.empty?
    h(params.empty? ? @hash : "#{@hash}?#{URI.encode_www_form(params)}")
  end

  def basename(path, fallback)
    path.split("/").last || fallback
  end

  def breadcrumbs
    parts = @path.split("/").reject(&:empty?)
    parts = [] if parts.length > TnextWorkspaceFiles::DEPTH_LIMIT
    current = ""
    links = []
    (["Root"] + parts).each_with_index do |part, index|
      current = current.empty? ? part : "#{current}/#{part}" if index.positive?
      if index == parts.length
        links << %(<span aria-current="page">#{h(part)}</span>)
      else
        links << %(<a href="#{href(current)}" data-workspace-directory>#{h(part)}</a>)
      end
    end
    links.join('<span aria-hidden="true">/</span>')
  end

  def listing
    searching = !@query.empty?
    offset = @params["offset"]
    result = if searching
      files.search(@query, offset, nil)
    else
      files.list(@path, offset, nil)
    end

    entries = result["entries"]
    count = result["total"]
    status = searching ? "#{count} #{count == 1 ? "match" : "matches"}" : ""
    empty_list = if searching
      empty("No matching files", "No files match “#{@query}”.")
    elsif @path.empty?
      empty("Empty workspace", "This project directory has no browsable files.")
    else
      empty("Empty directory", "Choose a parent directory from the breadcrumb path.")
    end
    body = if entries.empty?
      empty_list
    else
      rows = entries.map { |entry| entry_row(entry, searching) }.join
      label = searching ? "Search results for #{@query}" : "Files in #{@path.empty? ? "project root" : @path}"
      %(<ul class="workspace-entry-list" aria-label="#{h(label)}">#{rows}</ul>) +
        %(<div data-workspace-empty-list hidden>#{empty_list}</div>)
    end
    more = result["next_offset"]
    load = more ? %(<button class="workspace-more" type="button" data-workspace-more="#{more}">Load more</button>) : ""
    %(<p class="workspace-search-status" role="status">#{h(status)}</p>#{body}#{load})
  rescue TnextWorkspaceFiles::Error => error
    feedback(error, false)
  rescue SystemCallError, IOError => error
    feedback(TnextWorkspaceFiles.status_error(error), false)
  end

  def entry_row(entry, searching)
    directory = entry["kind"] == "directory"
    name = entry["name"]
    path = entry["path"]
    info = if searching
      path
    elsif directory
      entry["symlink"] ? "Linked directory" : "Directory"
    else
      "#{size_label(entry["size_bytes"])} / #{entry["symlink"] ? "linked file" : "file"}"
    end
    link = directory ? href(path) : href(@path, path)
    label = "#{directory ? "Open directory" : "Preview file"} #{searching ? path : name}"
    icon = if directory
      '<path d="M3 6h6l2 2h10v11H3z"/>'
    else
      '<path d="M6 3h8l4 4v14H6z M9 12h6 M9 16h6"/>'
    end
    <<~HTML
      <li data-search-path="#{h(path)}" #{directory ? "" : %(data-workspace-file="#{h(path)}")}><a class="workspace-entry" href="#{link}" aria-label="#{h(label)}" #{directory ? "data-workspace-directory" : ""}
          #{!directory && path == @file ? 'aria-current="true"' : ""}>
        <svg class="icon" viewBox="0 0 24 24" aria-hidden="true">#{icon}</svg>
        <span><strong>#{h(name)}</strong><small>#{h(info)}</small></span>
        #{directory ? '<span aria-hidden="true">›</span>' : ""}
      </a></li>
    HTML
  end

  def size_label(size)
    if size < 1024
      "#{size} B"
    elsif size < 1024 * 1024
      "#{(size / 1024.0).round(1)} KB"
    else
      "#{(size / (1024.0 * 1024)).round(1)} MB"
    end
  end

  def empty(title, message)
    %(<div class="workspace-empty"><strong>#{h(title)}</strong><p>#{h(message)}</p></div>)
  end

  def feedback(error, file)
    title, message = ERRORS[error.code] || case error.code
    when "not_found" then file ? ["File missing", "This file changed or was deleted."] : ["Directory missing", "This directory changed or was deleted."]
    else ["Workspace error", error.message]
    end
    %(<div class="workspace-feedback" role="alert"><strong>#{h(title)}</strong><p>#{h(message)}</p></div>)
  end

  def preview
    return empty_preview if @file.empty?

    record = files.preview(@file)
    toolbar(record) + preview_body(record)
  rescue TnextWorkspaceFiles::Error => error
    toolbar(nil) + feedback(error, true)
  rescue SystemCallError, IOError => error
    toolbar(nil) + feedback(TnextWorkspaceFiles.status_error(error), true)
  end

  def empty_preview
    empty("Select a text file", "Files open here without changing the workspace.")
  end

  def toolbar(record)
    name = record ? record["name"] : basename(@file, "File preview")
    info = record ? "#{size_label(record["size_bytes"])} / #{@file}" : "File preview"
    close_url = href(@path)
    edit = record && record["editable"]
    delete_action = %(data-workspace-delete="#{h(record["version"])}") if edit
    <<~HTML
      <div class="workspace-pane-head">
        <div><h2>#{h(name)}</h2><p>#{h(info)}</p></div>
        <div class="workspace-actions">
          #{edit ? '<button type="button" data-workspace-edit>Edit</button>' : ""}
          #{edit ? %(<button class="workspace-desktop-action workspace-danger" type="button" #{delete_action}>Delete file</button>) : ""}
          <a class="workspace-desktop-action workspace-button" href="#{close_url}" aria-label="Close file preview">Close</a>
          <details class="workspace-file-menu">
            <summary aria-label="File actions" title="File actions">⋯</summary>
            <div class="workspace-menu"><a href="#{close_url}">Close</a>
              #{edit ? %(<button class="workspace-danger" type="button" #{delete_action}>Delete file</button>) : ""}
            </div>
          </details>
        </div>
      </div>
    HTML
  end

  def preview_body(record)
    case record["format"]
    when "image"
      %(<div class="workspace-image"><img data-workspace-image alt="#{h(record["name"])}"><p role="status">Loading image preview…</p></div>)
    else
      text = record["content"]
      body = if record["format"] == "markdown"
        %(<div class="workspace-document result-markdown">#{TnextResultMarkdown.new(text).render}</div>)
      else
        content = pretty_text(text, record["name"])
        %(<pre class="workspace-document" tabindex="0" aria-label="Preview of #{h(record["name"])}"><code>#{h(content)}</code></pre>)
      end
      return body unless record["editable"]

      %(<p class="workspace-operation-error" role="alert" hidden></p>) +
        body + %(<template data-workspace-editor>#{editor(record)}</template>)
    end
  end

  def pretty_text(text, name)
    return text unless File.extname(name).downcase == ".json"

    JSON.pretty_generate(JSON.parse(text))
  rescue JSON::ParserError, JSON::GeneratorError
    text
  end

  def editor(record)
    # The parser consumes one leading newline in a textarea. An extra newline
    # makes the first newline in the file survive that rule.
    text = record["content"]
    crlf = text.include?("\r\n") && !text.gsub("\r\n", "").match?(/[\r\n]/)
    <<~HTML
      <form class="workspace-editor" data-version="#{h(record["version"])}" #{crlf ? 'data-crlf="1"' : ""}>
        <label class="sr-only" for="workspace-file-content">File content</label>
        <textarea id="workspace-file-content" name="content" spellcheck="false" rows="20">
      #{h(text)}</textarea>
        <div class="workspace-actions">
          <button type="button" data-workspace-cancel>Cancel</button>
          <button type="button" data-workspace-expand aria-label="Open full-screen editor">Expand</button>
          <button type="submit">Save file</button>
        </div>
        <div class="workspace-operation-error" role="alert" hidden></div>
      </form>
    HTML
  end
end
