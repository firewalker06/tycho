# frozen_string_literal: true

require_relative "agent_ledger"
require_relative "agent_roles"

class TnextAgentSwitcherView < TnextAgentLedger
  include TnextAgentRoles

  LINK_ICON = '<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="M10 13a4 4 0 0 0 6 0l3-3a4 4 0 0 0-6-6l-2 2 M14 11a4 4 0 0 0-6 0l-3 3a4 4 0 0 0 6 6l2-2"></path></svg>'
  GROUP_ICON = '<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="m6 9 6 6 6-6"></path></svg>'

  def initialize(catalog, params, schedules = [])
    super(catalog, nil, params["q"])
    index_schedules(schedules)
    @params = params
    @ordered = sorted_agents(@agents)
    @agents_by_key = @ordered.to_h { |agent| [agent["key"], agent] }
    @children = {}
    @parents = {}
    @ordered.each do |agent|
      parent = delegation(agent)["parent"]
      parent_key = reference_key(agent, parent)
      key = agent["key"]
      next unless @agents_by_key.key?(parent_key) && parent_key != key

      @parents[key] = parent_key
      (@children[parent_key] ||= []) << agent
    end
  end

  def render
    count = @ordered.count { |agent| agent["unread"] }
    return { "unread_count" => count } if @params["summary"] == "1"

    owner = @agents_by_key[@params["linked"]]
    matches = matching_agents(owner ? links(owner) : @ordered)
    scope = owner ? matches : @ordered
    @search_order = scope.map { |agent| agent["key"] }.each_with_index.to_h
    groups = owner ? matches.map { |agent| [[agent, 0]] } : delegation_groups
    match_keys = matches.to_h { |agent| [agent["key"], true] }
    rows = groups.select { |entries| entries.any? { |agent, _| match_keys.key?(agent["key"]) } }
      .flat_map { |entries| visible_rows(entries) }
    children = groups.sum { |entries| entries.length - 1 }
    reply = {
      "title" => owner ? "Linked agents" : "Agents", "owner" => owner && agent_name(owner),
      "unread_count" => count, "first_key" => @query.empty? ? nil : matches.first&.fetch("key"),
      "delegated_count" => children, "expanded" => children > 0 && rows.length == @ordered.length,
      "html" => render_rows(rows, owner)
    }
    if @query.empty? && !owner && rows.length < @ordered.length
      reply["tree"] = render_rows(groups.flat_map { |entries| visible_rows(entries, true) }, owner)
    end
    reply
  end

  private

  def delegation(agent)
    value = agent["delegation"]
    value.is_a?(Hash) ? value : {}
  end

  def reference_key(agent, reference)
    return unless reference.is_a?(Hash)

    key = reference["agent_key"] || reference["key"]
    scoped_key(agent, key) if key.is_a?(String) && !key.empty?
  end

  def scoped_key(agent, key)
    owner = agent["server_key"]
    key && owner && owner != "local" ? "#{owner}/#{key}" : key
  end

  def links(agent)
    data = delegation(agent)
    children = data["children"].is_a?(Array) ? data["children"] : []
    targets = ([data["parent"]] + children).filter_map do |reference|
      key = reference_key(agent, reference)
      next unless key && key != agent["key"] && !%w[hidden missing].include?(reference["state"])

      @agents_by_key[key] || reference_target(agent, reference, key)
    end
    (targets + @children.fetch(agent["key"], [])).uniq { |target| target["key"] }
  end

  def reference_target(agent, reference, key)
    return unless %w[active archived].include?(reference["state"])

    { "key" => key, "name" => reference["name"], "project_key" => scoped_key(agent, reference["project_key"]),
      "server_name" => agent["server_name"], "archived" => reference["state"] == "archived" }
  end

  def delegation_groups
    visited = {}
    roots = @ordered.reject { |agent| @parents.key?(agent["key"]) }
    # A cycle has no root. Start at its first unvisited record in catalog order.
    (roots + @ordered).filter_map do |agent|
      next if visited[agent["key"]]

      entries = []
      pending = [[agent, 0]]
      until pending.empty?
        current, depth = pending.pop
        key = current["key"]
        next if visited[key]

        visited[key] = true
        entries << [current, depth]
        @children.fetch(key, []).reverse.each { |child| pending << [child, depth + 1] }
      end
      entries
    end
  end

  def visible_rows(entries, all = false)
    opened = @params["open"].to_s.split(",")
    shut = @params["shut"].to_s.split(",")
    expand_all = @params["expanded"] == "1"
    hidden_below = nil
    rows = []
    entries.each_with_index do |(agent, depth), index|
      next if hidden_below && depth > hidden_below

      hidden_below = nil
      following = index + 1
      following += 1 while following < entries.length && entries[following][1] > depth
      count = following - index - 1
      key = agent["key"]
      expanded = all || !@query.empty? || opened.include?(key) || (expand_all && !shut.include?(key))
      hidden_below = depth if count > 0 && !expanded
      rows << row(agent, depth, count, expanded)
    end
    rows
  end

  def render_rows(rows, owner)
    return %(<ul class="switcher-rows" aria-label="Agents">#{rows.join}</ul>) unless rows.empty?

    message = if !@query.empty?
                "No matching agents"
              elsif owner
                "No linked agents"
              else
                "No agents"
              end
    %(<p class="switcher-empty" role="status">#{message}</p>)
  end

  def row(agent, depth, count, expanded)
    key = escape(agent["key"])
    name = escape(agent_name(agent))
    project = @project_by_key.fetch(agent["project_key"], {})
    subtitle = agent_metadata(agent, project["name"] || agent["project_key"] || agent["server_name"])
    children = delegation(agent)["children"]
    orchestrator = @children.key?(agent["key"]) || (children.is_a?(Array) && children.any? { |child| reference_key(agent, child) })
    identity = roles(agent, orchestrator)
    icon, label = TnextCatalogIcons.status(agent)
    status = status_text(agent, icon, label)
    linked = unless links(agent).empty?
               %(<button type="button" data-switcher-link="#{key}" aria-label="Show linked agents for #{name}" title="Show linked agents (Alt+Right)">#{LINK_ICON}</button>)
             end
    disclosure = if count > 0
                   label = "#{expanded ? 'Collapse' : 'Expand'} delegated agents for #{name} (#{count})"
                   %(<button type="button" data-switcher-branch="#{key}" aria-expanded="#{expanded}" aria-label="#{label}" #{'disabled' unless @query.empty?}>#{GROUP_ICON}<span>#{count}</span></button>)
                 end
    <<~HTML.chomp
      <li #{search_fields(project, agent)} class="switcher-row" data-depth="#{depth}" style="--switcher-depth:#{[depth, 4].min}">
        <a href="#{escape(agent_href(agent))}" data-switcher-agent="#{key}">
          <span class="switcher-status-icon" data-status="#{icon}">#{TnextCatalogIcons.draw(icon)}</span>
          <span class="switcher-label"><strong>#{identity}<span>#{name}</span></strong><small>#{subtitle}</small></span>
          <span class="switcher-status">#{status}</span>
        </a>
        #{linked}#{disclosure}
      </li>
    HTML
  end

  def status_text(agent, icon, label)
    unread = '<small class="switcher-unread">Unread</small>' if agent["unread"] && !agent["archived"]
    return unread if icon == :unread

    result = agent["last_result"]
    label = result if icon == :check && result.is_a?(String) && !result.empty?
    "<small>#{escape(label)}</small>#{unread}"
  end
end
