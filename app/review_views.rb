# frozen_string_literal: true

require_relative "result_markdown"
require_relative "review_detail"

class TnextReviewViews
  include TnextReviewDetail
  def initialize(review, agent, project_name)
    @review = review
    @agent = agent
    @key = agent.fetch("key")
    @project_name = project_name
  end

  # The section is also suitable for the shared detail pane.
  def render(params)
    title = @agent["name"].to_s
    title = @key if title.empty?
    error = @review.workspace_error(@agent)
    body = if @review.provider.capability["enabled"]
             listing(params)
           else
             notice("GitHub review unavailable", "Run gh auth login on the host to enable pull request review.") +
               '<button type="button" data-review-retry>Retry</button>'
           end
    <<~HTML
      <section class="review-content" aria-label="Pull request review" data-review-content
               data-title="#{escape(title)}" data-subtitle="#{escape(@project_name)}">
        #{workspace_notice(error) if error}
        #{body}
      </section>
    HTML
  end

  def render_comments(comments, params)
    TnextReviewThreadViews.new(comments, params["file"], @agent["archived"], full_diff_jumps(comments, params)).render
  end

  private

  def workspace_notice(error)
    <<~HTML
      <section class="empty-panel review-empty" data-review-workspace-error role="alert">
        <strong>Workspace unavailable</strong>
        <p>#{escape(error)}</p>
        <p>Restore the workspace to post new comments. You can still check previous posts.</p>
        <button type="button" data-review-retry>Check workspace</button>
      </section>
    HTML
  end

  def listing(params)
    data = @review.listing(@agent)
    refs = data.fetch("pull_requests")
    selected = params["pr"].to_s.empty? ? refs.first : refs.find { |item| item["id"] == params["pr"] }
    actions = toolbar + add_form(data.fetch("catalog_revision"), refs.empty?)
    options = refs.map { |item| link(item, selected) }.join
    management = if refs.empty?
                   actions
                 else
                   %(<details class="review-manage"><summary>Manage pull requests (#{refs.length})</summary>
                     #{actions}<nav aria-label="Pull requests">#{options}</nav></details>)
                 end
    body = if selected
             detail(selected, data.fetch("catalog_revision"))
           elsif refs.empty? && params["pr"].to_s.empty?
             notice("No pull requests", "Attach an exact GitHub pull request URL to inspect its diff.")
           else
             notice("Pull request unavailable", "This pull request is no longer attached.") +
               %(<a href="#{review_hash}">Back to Review</a>)
           end
    if params.key?("file")
      return selected ? full_detail(selected, params) : body
    end
    body += saved_detail(selected, params) if selected
    management + %(<div data-review-feedback></div><div class="review-detail">#{body}</div>)
  end

  def toolbar
    <<~HTML
      <div class="review-toolbar" role="group" aria-label="Pull request diff actions">
        <button type="button" data-review-action="metadata/refresh">Refresh metadata</button>
        <button type="button" data-review-action="refresh">Refresh all diffs</button>
      </div>
    HTML
  end

  def add_form(revision, empty)
    label = empty ? "Attach your first PR diff" : "Attach another PR diff"
    <<~HTML
      <form class="review-add" aria-label="Attach pull request diff" data-review-add>
        <input type="hidden" name="catalog_revision" value="#{revision}">
        <label>#{label}
          <input type="url" name="url" required autocomplete="url" spellcheck="false"
                 placeholder="https://github.com/owner/repo/pull/123">
        </label>
        <button type="submit">Attach PR</button>
      </form>
    HTML
  end

  def link(item, selected)
    current = item["id"] == (selected && selected["id"]) ? ' aria-current="page"' : ""
    <<~HTML
      <a href="#{review_hash(item["id"])}"#{current}>
        <strong>#{escape(item["title"])}</strong>
        <small>#{escape(identity(item))} · #{freshness(item["snapshot"])}</small>
      </a>
    HTML
  end

  def detail(item, revision)
    id = escape(item["id"])
    snapshot = item["snapshot"]
    state = item["merged"] ? "Merged" : item["draft"] ? "Draft" : item["state"].to_s.capitalize
    heading = %(<h2>#{escape(item["title"])}</h2>)
    identity_line = [escape(identity(item)), freshness(snapshot), state].reject(&:empty?).join(" · ")
    actions = <<~HTML
      <div class="review-toolbar">
        #{snapshot ? fetch_button(id, "Refresh") : ""}
        <a href="#{escape(item["url"])}" target="_blank" rel="noreferrer">Open pull request</a>
        <button type="button" data-review-remove="#{id}" data-review-revision="#{revision}" aria-label="Remove pull request diff">Remove</button>
      </div>
    HTML
    if snapshot
      return <<~HTML
        <details class="review-card" data-review-details="#{id}">
          <summary>#{heading}<span>#{identity_line}</span></summary>
          #{snapshot_summary(snapshot)}
          #{actions}
        </details>
      HTML
    end

    <<~HTML
      <section class="review-card" aria-label="Pull request diff">
        #{heading}<p>#{identity_line}</p>#{actions}
        #{notice("Diff not fetched", "Fetch this pull request diff to inspect it in Tycho.")}
        #{fetch_button(id, "Fetch diff")}
      </section>
    HTML
  end

  def fetch_button(id, label)
    %(<button type="button" data-review-action="#{id}/refresh">#{label}</button>)
  end

  def snapshot_summary(snapshot)
    %(<p class="review-snapshot" data-review-snapshot="#{escape(snapshot["snapshot_id"])}">Revision #{escape(snapshot["head_sha"])} · #{snapshot["file_count"].to_i} changed files</p>)
  end

  def identity(item)
    "#{item["repository"]}##{item["number"]}"
  end

  def freshness(snapshot)
    return "Not fetched" unless snapshot

    snapshot["fresh"] ? "Fresh" : "Stale"
  end

  def review_hash(id = nil)
    path = "#agent/#{escape(@key)}/pr-diffs"
    id ? path + "/" + escape(id) : path
  end

  def notice(title, message)
    %(<section class="empty-panel review-empty"><strong>#{escape(title)}</strong><p>#{escape(message)}</p></section>)
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end
end
