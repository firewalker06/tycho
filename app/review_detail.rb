# frozen_string_literal: true

require "uri"
require_relative "result_markdown"
require_relative "code_highlight"

module TnextReviewDetail
  ROW_LIMIT = 300

  def full_detail(item, params)
    unless params["snapshot"].to_s.match?(/\A[0-9a-f]{24}\z/)
      return diff_unavailable(item, "Diff snapshot unavailable", "Open the saved full diff from Review.")
    end

    snapshot = @review.diff(@agent, item["id"], params["snapshot"])
    files = snapshot.fetch("files")
    path = params["file"].to_s
    file = path.empty? ? files.first : files.find { |entry| entry["path"] == path }
    if !file && !path.empty?
      return diff_unavailable(item, "Diff revision unavailable", "This file is absent from the saved revision.")
    end

    if params.key?("side") || params.key?("line")
      target = target_line(file, params["side"], params["line"]) if !path.empty? && current_snapshot?(item, snapshot)
      unless target
        return diff_unavailable(item, "Line unavailable in this diff.", "The saved diff does not have a matching line in the current revision.") +
          %(<a data-review-full-link href="#{escape(full_diff_route(item, snapshot, file))}">Open full diff</a>)
      end
    end

    <<~HTML
      #{back_to_review(item)}
      <p class="review-snapshot">Revision #{escape(snapshot["head_sha"])}</p>
      #{queue(item, snapshot, file, true, target)}
    HTML
  rescue TnextReviewProvider::Error => error
    diff_unavailable(item, "Diff snapshot unavailable", error.message)
  end

  def saved_detail(item, params)
    return "" unless item["snapshot"]

    snapshot = @review.diff(@agent, item["id"])
    files = snapshot.fetch("files")
    file = files.find { |entry| entry["path"] == params["review_file"] } || files.first
    queue(item, snapshot, file, false)
  rescue TnextReviewProvider::Error => error
    notice("Diff unavailable", error.message) + '<button type="button" data-review-retry>Retry</button>'
  end

  def queue(item, snapshot, file, full, target = nil)
    files = snapshot.fetch("files")
    files_html = files.map do |entry|
      current = entry == file ? ' aria-current="true"' : ""
      %(<button type="button" data-review-file="#{escape(entry["path"])}"#{current}>#{escape(entry["path"])}</button>)
    end.join
    picker_html = files.map do |entry|
      selected = entry == file ? " selected" : ""
      %(<option value="#{escape(entry["path"])}"#{selected}>#{escape(entry["path"])}</option>)
    end.join
    position = files.index(file) + 1 if file
    path = file && file["path"]
    current = current_snapshot?(item, snapshot)
    focus = target ? %( data-review-target="#{target}") : ""
    <<~HTML
      <section class="review-queue" aria-label="Review" data-review-queue data-pr="#{escape(item["id"])}"
               data-snapshot="#{escape(snapshot["snapshot_id"])}" data-file="#{escape(path)}"
               data-head="#{escape(snapshot["head_sha"])}" data-full="#{full}" data-current="#{current}"#{focus}>
        <section class="review-recovery" aria-label="Unsent Review drafts" data-review-recovery hidden>
          <p>Unsent drafts from earlier revisions</p>
          <ul></ul>
        </section>
        <p class="review-progress" role="status" data-review-progress>0/#{files.length} files reviewed</p>
        <div class="review-grid">
          <nav class="review-files" aria-label="Review files">#{files_html}</nav>
          <div class="review-source">
            #{if file
                %(<label class="review-file-picker"><span class="sr-only">Changed file</span><select data-review-picker>#{picker_html}</select></label>
                  <div class="review-file-title">
                    <strong aria-hidden="true">#{position.to_s.rjust(2, "0")}</strong>
                    <div><h3 data-review-file-heading>#{escape(path)}</h3>
                      <small>File #{position} of #{files.length} · #{escape(file["status"])}<span data-review-thread-count></span></small>
                    </div>
                  </div>)
              end}
            <div class="review-toolbar review-tabs" role="group" aria-label="Review view">
              <button type="button" data-review-tab="code" aria-pressed="true">Code &amp; threads</button>
              <button type="button" data-review-tab="discussion" aria-pressed="false">PR discussion</button>
              <button type="button" data-review-reload-comments title="Reload comments">
                <svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M3 4v6h6 M3 10a9 9 0 1 1 1 7"></path></svg>
                <span>Reload comments</span>
              </button>
            </div>
            <p role="status" data-review-comments-status></p>
            <div data-review-panel="code">
              #{file ? code_panel(item, snapshot, file, full) : notice("No changed files", "The saved diff contains no changed files.")}
              <div class="review-toolbar" data-review-file-actions#{file ? "" : " hidden"}>
                <button type="button" data-review-mark>Mark reviewed &amp; advance</button>
                <button type="button" data-review-unmark hidden>Mark unreviewed</button>
                <button type="button" data-review-step="-1">← Previous file</button>
                <button type="button" data-review-step="1">Next file →</button>
              </div>
              <section data-review-inline-threads aria-label="Inline threads"></section>
            </div>
            <div data-review-panel="discussion" hidden>
              <h3>GitHub PR discussion</h3>
              #{snapshot["body"].to_s.empty? ? "" : %(<p class="review-comment-text">#{escape(snapshot["body"])}</p>)}
              <button type="button" data-review-compose="discussion">New GitHub comment</button>
              <section data-review-discussion aria-label="Discussion comments"></section>
            </div>
            <p role="status" data-review-post-status></p>
            <section data-review-editor hidden>
              <form aria-label="GitHub comment draft" data-review-post>
                <h3 data-review-destination></h3>
                <label>GitHub comment<textarea name="body" rows="3" required></textarea></label>
                <p data-review-stale-draft hidden>This draft refers to an earlier diff. Copy the text and select a line in the current diff to start a new comment.</p>
                <div class="review-toolbar">
                  <button type="submit" data-review-submit>Post to GitHub</button>
                  <button type="button" data-review-cancel>Cancel</button>
                  <button type="button" data-review-set-aside hidden>Set aside submission</button>
                </div>
                <p role="alert" data-review-post-error></p>
              </form>
            </section>
            <section class="review-unconfirmed" aria-label="Unconfirmed submissions" data-review-unconfirmed tabindex="-1" hidden>
              <h3>Unconfirmed submissions</h3>
              <div data-review-unconfirmed-items></div>
              <template data-review-unconfirmed-item>
                <details>
                  <summary></summary>
                  <p class="review-comment-text"></p>
                  <button type="button" data-review-resume>Open saved submission</button>
                </details>
              </template>
            </section>
            <aside class="review-private">
              <strong>Tycho Conversation · private draft</strong>
              <p>Code and thread references stay in Tycho.</p>
              #{!@agent["archived"] ? %(<a data-review-open-draft href="#agent/#{escape(@key)}">Open draft</a>) : ""}
              <p data-review-private-status role="status"></p>
            </aside>
          </div>
        </div>
      </section>
    HTML
  end

  def current_snapshot?(item, snapshot)
    item.dig("snapshot", "fresh") == true && item.dig("snapshot", "snapshot_id") == snapshot["snapshot_id"]
  end

  def target_line(file, side, number)
    column = { "LEFT" => "old_number", "RIGHT" => "new_number" }[side]
    number = number.to_s
    return unless file && column && number.match?(/\A[1-9][0-9]*\z/)

    file.fetch("hunks").each_with_index do |hunk, hi|
      li = hunk.fetch("lines").index { |row| row[column].to_s == number }
      return "#{hi}:#{li}" if li
    end
    nil
  end

  def selectable_rows(file)
    file.fetch("hunks").sum { |hunk| hunk.fetch("lines").count { |line| line["kind"] != "meta" } }
  end

  def full_diff_route(item, snapshot, file, target = {})
    query = { "file" => file && file["path"], "snapshot" => snapshot["snapshot_id"] }.merge(target)
    review_hash(item["id"]) + "?" + URI.encode_www_form(query)
  end

  def full_diff_jumps(comments, params)
    return {} unless params["snapshot"].to_s.match?(/\A[0-9a-f]{24}\z/) && !params["file"].to_s.empty?

    item = @review.listing(@agent).fetch("pull_requests").find { |entry| entry["id"] == params["pr"] }
    return {} unless item && item.dig("snapshot", "snapshot_id") == params["snapshot"] && item.dig("snapshot", "fresh") == true

    snapshot = @review.diff(@agent, item["id"], params["snapshot"])
    file = snapshot.fetch("files").find { |entry| entry["path"] == params["file"] }
    return {} unless file && selectable_rows(file) > ROW_LIMIT

    links = {}
    comments.fetch("inline").each do |comment|
      next if comment["in_reply_to_id"] || comment["path"] != file["path"] || comment["commit_id"] != snapshot["head_sha"]

      side, number = comment.values_at("side", "line")
      next unless target_line(file, side, number)

      links[comment["id"]] = full_diff_route(item, snapshot, file, "side" => side, "line" => number)
    end
    links
  rescue TnextReviewProvider::Error
    {}
  end

  def code_panel(item, snapshot, file, full)
    rows = selectable_rows(file)
    if !full && rows > ROW_LIMIT
      route = full_diff_route(item, snapshot, file)
      return %(<div class="review-deferred"><p>This file has more than #{ROW_LIMIT} rows. Open the full diff to review the code.</p>
        <a data-review-full-link href="#{escape(route)}">Open full diff</a></div>)
    end
    return '<p>No selectable text. This file can still be marked reviewed.</p>' if rows.zero?

    source = file.fetch("hunks")
    grammar = TnextCodeHighlight::LANGUAGES[File.extname(file["path"]).delete_prefix(".").downcase]
    if grammar && source.sum { |hunk| hunk["lines"].sum { |line| line["content"].to_s.bytesize } } > TnextCodeHighlight::BYTE_LIMIT
      grammar = nil
    end
    hunks = source.each_with_index.map do |hunk, hi|
      header = %(<div class="review-hunk"><code>#{escape(hunk["header"])}</code></div>)
      header + hunk.fetch("lines").each_with_index.map { |line, li| code_line(line, hi, li, grammar) }.join
    end.join
    <<~HTML
      <div class="review-code syntax-code" aria-label="Changed lines">#{hunks}</div>
      <div class="review-toolbar review-line-actions">
        <span data-review-selection></span>
        #{!@agent["archived"] ? '<button type="button" data-review-private="code">Add code to Tycho Conversation</button>' : ""}
        <button type="button" data-review-compose="inline">Comment on selected line</button>
      </div>
      <div class="review-toolbar" data-review-jumps aria-label="Threads by line"></div>
    HTML
  end

  def code_line(line, hi, li, grammar)
    kind = line["kind"]
    left = line["old_number"]
    right = line["new_number"]
    label = [left && "Old line #{left}", right && "New line #{right}"].compact.join(" · ")
    button = if left || right
               %(<button type="button" data-review-line="#{hi}:#{li}" data-old="#{left}" data-new="#{right}"
                  aria-label="Select line #{right || left}" title="#{label}" aria-pressed="false"><span>#{left}</span><span>#{right}</span></button>)
             end
    sign = { "added" => "+", "removed" => "-" }.fetch(kind, " ")
    content = escape(line["content"])
    content = %(<span data-code-language="#{grammar}">#{content}</span>) if grammar && (left || right)
    %(<div class="review-line #{kind}" data-review-row><div class="review-gutter">#{button}</div>
      <code>#{sign} #{content}</code></div>)
  end

  def diff_unavailable(item, title, message)
    back_to_review(item) + notice(title, message)
  end

  def back_to_review(item)
    %(<a data-review-back href="#{review_hash(item["id"])}">Back to Review</a>)
  end
end

class TnextReviewThreadViews
  def initialize(comments, file, read_only, full_jumps)
    @comments = comments
    @file = file
    @read_only = read_only
    @full_jumps = full_jumps
  end

  def render
    roots = @comments.fetch("inline").reject { |item| item["in_reply_to_id"] }
    inline = roots.select { |item| item["path"] == @file }
    discussion = @comments.fetch("discussion")
    <<~HTML
      <template data-review-thread-template="inline" data-count="#{roots.length}" data-file-count="#{inline.length}">
        <div class="review-toolbar">
          <strong>#{inline.length} inline threads</strong>
          #{inline.empty? ? "" : '<button type="button" data-review-thread-step="-1">← Previous thread</button>
             <button type="button" data-review-thread-step="1">Next thread →</button>'}
        </div>
        #{inline.empty? ? "<p>No inline threads in this file.</p>" : inline.map { |item| thread(item, true) }.join}
      </template>
      <template data-review-thread-template="discussion" data-count="#{discussion.length}">
        #{discussion.empty? ? "<p>No top-level comments.</p>" : discussion.map { |item| thread(item, false) }.join}
      </template>
      #{@comments["possibly_truncated"] ? '<p role="status">Only the first 1,000 comments per source are shown.</p>' : ""}
    HTML
  end

  private

  def thread(item, inline)
    id = item["id"].to_i
    kind = inline ? "inline" : "discussion"
    replies = inline ? @comments.fetch("inline").select { |reply| reply["in_reply_to_id"] == id } : []
    line = item["line"].to_s
    line = "" unless line.match?(/\A[1-9][0-9]*\z/)
    side = %w[LEFT RIGHT].include?(item["side"]) ? item["side"] : ""
    jump = @full_jumps[item["id"]]
    <<~HTML
      <article class="review-thread" tabindex="-1" id="review-thread-#{kind}-#{id}"
               data-review-thread="#{id}" data-side="#{side}" data-current-line="#{line}" data-commit="#{escape(item["commit_id"])}">
        #{comment(item, inline)}
        #{replies.map { |reply| comment(reply, true) }.join}
        <div class="review-toolbar">
          #{inline && jump ? %(<a data-review-full-jump href="#{escape(jump)}">Jump to line #{line}</a>) : ""}
          #{inline && !jump && !line.empty? ? %(<button type="button" data-review-line-jump="#{id}" hidden>Jump to line #{line}</button>) : ""}
          #{inline && !jump ? '<span data-review-line-unavailable>Line unavailable in this diff.</span>' : ""}
          #{inline ? %(<button type="button" data-review-compose="reply" data-comment="#{id}">Reply on GitHub</button>) : ""}
          #{@read_only ? "" : %(<button type="button" data-review-private="#{kind}" data-comment="#{id}">Add to Tycho Conversation</button>)}
        </div>
      </article>
    HTML
  end

  def comment(item, inline)
    line = item["line"] || item["original_line"]
    label = escape(item.dig("user", "login") || "GitHub user")
    %(<div class="review-comment"><details data-review-comment="#{item["id"].to_i}"><summary>#{label}#{inline && line ? " · Line #{line.to_i}" : ""}</summary>
      <small><time datetime="#{escape(item["created_at"])}">#{escape(item["created_at"])}</time></small></details>
      <p class="review-comment-text">#{escape(item["body"])}</p></div>)
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end
end
