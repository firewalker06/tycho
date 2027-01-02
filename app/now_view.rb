# frozen_string_literal: true

require "time"
require "uri"
require_relative "agent_roles"
require_relative "catalog_icons"
require_relative "result_markdown"
require_relative "server_views"

class TnextNowView
  include TnextAgentRoles

  def initialize(catalog, schedules)
    @catalog = catalog
    @projects = catalog.projects.to_h { |project| [project["key"], project] }
    index_schedules(schedules)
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
    icon, label = TnextCatalogIcons.status(agent)
    count = %(<span class="now-running-count" aria-label="#{running_children} delegated agents running">#{running_children}</span>) if running_children.positive?
    <<~HTML
      <button class="agent-row" type="button" data-open-agent="#{key}" data-live-row="agent:#{key}"
        aria-label="Open #{escape(name(agent))}, #{escape(label)}#{', delegated agent' if delegated}">
        <span class="agent-row-status"><span class="catalog-row-mark" data-status="#{icon}" data-tone="#{%w[Succeeded Partial].include?(label) ? 'success' : 'default'}" role="img" aria-label="#{escape(label)}" title="#{escape(label)}">#{TnextCatalogIcons.draw(icon)}</span>#{count}</span>
        <span class="now-row-title">
          <strong>#{roles(agent, orchestrator)}<span class="agent-name-label">#{escape(name(agent))}</span></strong>
          <span class="agent-block-subtitle">#{metadata(agent)}</span>
        </span>
      </button>
    HTML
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
    unless harness.empty?
      fields << harness_mark(harness)
    end
    fields.concat(%w[model reasoning_effort].map { |field| escape(agent[field]) })
    fields.reject(&:empty?).join(" / ")
  end

  def icon(artwork)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24">#{artwork}</svg>)
  end
end
