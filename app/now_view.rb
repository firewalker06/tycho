# frozen_string_literal: true

require "time"
require "uri"
require_relative "result_markdown"
require_relative "server_views"

class TnextNowView
  STATUS = {
    "Answer required" => ["warning", '<path d="M3.85 8.62a4 4 0 0 1 4.78-4.77 4 4 0 0 1 6.74 0 4 4 0 0 1 4.78 4.78 4 4 0 0 1 0 6.74 4 4 0 0 1-4.77 4.78 4 4 0 0 1-6.75 0 4 4 0 0 1-4.78-4.77 4 4 0 0 1 0-6.76Z M9.09 9a3 3 0 0 1 5.83 1c0 2-3 3-3 3 M12 17h.01"/>'],
    "Running" => ["active", '<path d="m15 10.42 4.8-5.07 M19 18h3 M9.5 22 21.414 9.415A2 2 0 0 0 21.2 6.4l-5.61-4.208A1 1 0 0 0 14 3v2a2 2 0 0 1-1.394 1.906L8.677 8.053A1 1 0 0 0 8 9c-.155 6.393-2.082 9-4 9a2 2 0 0 0 0 4h14"/>'],
    "Blocked" => ["danger", '<circle cx="12" cy="12" r="10"/><path d="m4.9 4.9 14.2 14.2"/>'],
    "Unread" => ["warning", '<path d="M12.7 3H4a2 2 0 0 0-2 2v16.286a.71.71 0 0 0 1.212.502l2.202-2.202A2 2 0 0 1 6.828 19H20a2 2 0 0 0 2-2v-4.7"/><circle cx="19" cy="6" r="3"/>'],
  }.freeze
  CHECK = '<path d="M20 6 9 17l-5-5"/>'
  PAUSE = '<rect width="4" height="16" x="14" y="4" rx="1"/><rect width="4" height="16" x="6" y="4" rx="1"/>'
  CALENDAR = '<path d="M8 2v4 M16 2v4 M21 14V6a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h8 M3 10h18"/><path d="m16 20 2 2 4-4"/>'
  ORCHESTRATOR = '<path d="M10 10V5a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v5 M14 6a6 6 0 0 1 6 6v3 M4 15v-3a6 6 0 0 1 6-6"/><rect x="2" y="15" width="20" height="4" rx="1"/>'
  SUBAGENT = '<path d="m15 12-9.373 9.373a1 1 0 0 1-3.001-3L12 9 M18 15l4-4 M21.5 11.5l-1.914-1.914A2 2 0 0 1 19 8.172v-.344a2 2 0 0 0-.586-1.414l-1.657-1.657A6 6 0 0 0 12.516 3H9l1.243 1.243A6 6 0 0 1 12 8.485V10l2 2h1.172a2 2 0 0 1 1.414.586L18.5 14.5"/>'
  TAKEOVER = '<path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.8 17 5 19 5a1 1 0 0 1 1 1z M6.376 18.91a6 6 0 0 1 11.249.003"/><circle cx="12" cy="11" r="4"/>'
  HARNESS_LOGOS = {
    "agy" => "antigravity-icon-one-color.svg", "claude" => "claude-spark-clay.svg",
    "codex" => "openai-blossom-dark.svg", "dsh" => "deepseek-icon.svg",
    "opencode" => "opencode-logo-dark.svg", "pi" => "pi-logo-auto.svg"
  }.freeze

  def initialize(catalog, schedules)
    @catalog = catalog
    @projects = catalog.projects.to_h { |project| [project["key"], project] }
    @schedule_by_target = schedules.each_with_object({}) do |schedule, index|
      key = schedule["last_target_key"].to_s
      key = schedule["agent_key"].to_s if key.empty?
      index[key] ||= schedule unless key.empty?
    end
  end

  def render
    agents = @catalog.agents.select { |agent| available?(agent) }.sort_by { |agent| sort_key(agent) }
    trees = delegation_trees(agents)
    waiting = trees.select { |agent, _| agent["awaiting_input"] }
    blocked = trees.select { |agent, _| agent["blocked"] }
    running = trees.select { |agent, _| agent["running"] }
    unread = trees.select { |agent, _| agent["unread"] && status(agent) == "Unread" }
    html = attention_card(waiting) +
      section("Now", "highest priority", waiting + blocked) +
      section("Unread", "new activity", unread) +
      section("Running", "background", running)
    known_projects = agents.group_by { |agent| agent["project_key"] }
    unresolved = @projects.values.any? do |project|
      available?(project) && !known_projects.key?(project["key"]) &&
        (project["running_agent_count"].positive? || project["unread_agent_count"].positive?)
    end
    { "html" => html, "all_clear" => html.empty? && !unresolved }
  end

  private

  def escape(value)
    TnextResultHTML.escape(value)
  end

  def segment(value)
    URI.encode_www_form_component(value).gsub("+", "%20")
  end

  def name(agent)
    agent["name"].to_s.empty? ? agent.fetch("key") : agent["name"]
  end

  def updated(agent)
    agent["updated_at"] || agent["finished_at"] || agent["started_at"] || agent["created_at"]
  end

  def activity(agent)
    value = updated(agent)
    value ? Time.iso8601(value.to_s).to_f : 0
  rescue ArgumentError
    0
  end

  def natural(value)
    value.to_s.downcase.split(/([0-9]+)/, -1).each_with_index.map { |text, index| index.odd? ? text.to_i : text }
  end

  def sort_key(agent)
    [-activity(agent), natural(name(agent)), natural(agent["key"])]
  end

  def available?(resource)
    !resource["server_stale"] && [nil, "online"].include?(resource["server_status"])
  end

  def parent_key(agent)
    parent = agent.dig("delegation", "parent", "key").to_s
    return parent if parent.empty? || [nil, "local"].include?(agent["server_key"])

    "#{agent['server_key']}/#{parent}"
  end

  def delegation_trees(agents)
    keys = agents.to_h { |agent| [agent["key"], true] }
    by_parent = agents.group_by { |agent| parent_key(agent) }
    roots = agents.reject { |agent| parent_key(agent) != agent["key"] && keys[parent_key(agent)] }
    visited = {}
    (roots + agents).filter_map do |agent|
      next if visited[agent["key"]]

      descendants = []
      collect(agent, by_parent, visited, descendants)
      agent = agent.merge("running" => true) if descendants.any? { |child| child["running"] }
      [agent, descendants]
    end
  end

  def collect(agent, by_parent, visited, descendants)
    visited[agent["key"]] = true
    by_parent.fetch(agent["key"], []).each do |child|
      next if visited[child["key"]]

      descendants << child
      collect(child, by_parent, visited, descendants)
    end
  end

  def status(agent)
    return "Answer required" if agent["awaiting_input"]
    return "Running" if agent["running"]
    return "Blocked" if agent["blocked"]
    return "Unread" if agent["unread"]

    return "No action" if agent["last_result"] == "no action"

    value = agent["status"].to_s
    return "Idle" if value.empty?

    value.tr("_-", " ").split.map(&:capitalize).join(" ")
  end

  def attention_card(waiting)
    return "" if waiting.empty?

    agent = waiting.first.first
    count = waiting.length
    <<~HTML
      <section class="attention-summary" data-refresh-key="waiting-summary">
        <div class="attention-summary-copy">
          <strong><span>#{count}</span> waiting</strong>
          <small>#{count == 1 ? "Agent needs" : "Agents need"} your input</small>
        </div>
        <button class="attention-summary-action" type="button" data-first-waiting data-open-agent="#{escape(agent['key'])}"
          data-refresh-key="answer-next" aria-label="Answer #{escape(name(agent))}">Answer next</button>
      </section>
    HTML
  end

  def section(title, subtitle, trees)
    return "" if trees.empty?

    <<~HTML
      <section class="now-section" data-refresh-key="#{title}" aria-label="#{title}">
        <h2 class="section-label"><strong>#{title}</strong><span>#{subtitle}</span></h2>
        <div class="now-grid">#{trees.map { |agent, children| tree(agent, children, title) }.join}</div>
      </section>
    HTML
  end

  def tree(agent, children, section)
    return row(agent) if children.empty?

    key = escape(agent["key"])
    id = "#{section.downcase}-delegates-#{escape(segment(agent['key']))}"
    count = children.length
    label = "#{name(agent)} with #{count} delegated #{count == 1 ? 'agent' : 'agents'}"
    <<~HTML
      <div class="now-tree" role="group" aria-label="#{escape(label)}" data-now-tree="#{key}" data-refresh-key="tree:#{key}">
        <div class="now-tree-parent">
          #{row(agent, running_children: children.count { |child| child['running'] }, orchestrator: true)}
          <button class="now-tree-toggle" type="button" data-now-toggle="#{escape(label)}" aria-controls="#{id}"
            aria-expanded="false" aria-label="Show #{escape(label)}">#{icon('<path d="m6 9 6 6 6-6"/>')}<span>#{count}</span></button>
        </div>
        <div class="now-tree-children" id="#{id}" hidden>#{children.map { |child| row(child, delegated: true) }.join}</div>
      </div>
    HTML
  end

  def row(agent, running_children: 0, orchestrator: false, delegated: false)
    key = escape(agent.fetch("key"))
    label = status(agent)
    intent, artwork = status_art(label)
    count = %(<span class="now-running-count" aria-label="#{running_children} delegated agents running">#{running_children}</span>) if running_children.positive?
    <<~HTML
      <button class="agent-row" type="button" data-open-agent="#{key}" data-live-row="agent:#{key}"
        aria-label="Open #{escape(name(agent))}, #{escape(label)}#{', delegated agent' if delegated}">
        <span class="agent-row-status"><span class="now-status" data-intent="#{intent}" role="img" aria-label="#{escape(label)}" title="#{escape(label)}">#{icon(artwork)}</span>#{count}</span>
        <span class="now-row-title">
          <strong><span class="now-name">#{roles(agent, orchestrator)}<span class="agent-name-label">#{escape(name(agent))}</span></span></strong>
          <span class="agent-block-subtitle">#{metadata(agent)}</span>
        </span>
      </button>
    HTML
  end

  def status_art(label)
    STATUS.fetch(label) do
      case label
      when "Failed", "Error", "Cancelled", "Canceled" then STATUS.fetch("Blocked")
      when "Paused", "Stopped" then ["warning", PAUSE]
      when "Succeeded", "Success", "Completed", "Partial" then ["success", CHECK]
      else ["neutral", CHECK]
      end
    end
  end

  def roles(agent, orchestrator)
    tags = []
    schedule = @schedule_by_target[agent["key"]] if [nil, "local"].include?(agent["server_key"])
    if schedule || agent["scheduled"] || !agent["schedule_key"].to_s.empty?
      state = schedule ? schedule["status"].to_s : ""
      intent = { "stopped" => "danger", "paused" => "warning", "scheduled" => "success" }.fetch(state, "info")
      tags << role_icon("Scheduled agent", intent, CALENDAR)
    end
    tags << role_icon("Orchestrator", "active", ORCHESTRATOR) if orchestrator
    parent = agent.dig("delegation", "parent")
    if parent
      tags << if parent["owner"] == "user"
                role_icon("Taken-over subagent", "warning", TAKEOVER)
              else
                role_icon("Subagent", "active", SUBAGENT)
              end
    end
    tags.join
  end

  def role_icon(label, intent, artwork)
    %(<span class="now-role" data-intent="#{intent}" role="img" aria-label="#{label}" title="#{label}">#{icon(artwork)}</span>)
  end

  def metadata(agent)
    project = @projects[agent["project_key"]]
    date = escape(updated(agent))
    fields = [%(<time datetime="#{date}" data-now-age>n/a</time>), escape((project && project["name"]) || agent["project_key"] || "Project")]
    if @catalog.servers.length > 1
      owner = escape(agent["server_name"])
      fields << %(<span class="now-harness" title="#{owner}">#{TnextServerIcons.draw(agent['server_local'] ? 'home' : agent['server_icon'])}#{owner}</span>)
    end
    harness = agent["agent"].to_s
    mark = HARNESS_LOGOS[harness]
    fields << if mark
                %(<span class="now-harness"><span class="now-harness-mark" aria-hidden="true" data-harness="#{harness}" style="--now-harness-url:url('/harness-logos/#{mark}')"></span><span>#{escape(harness)}</span></span>)
              else
                escape(harness)
              end
    fields.concat(%w[model reasoning_effort].map { |field| escape(agent[field]) })
    fields.reject(&:empty?).join(" / ")
  end

  def icon(artwork)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24">#{artwork}</svg>)
  end
end
