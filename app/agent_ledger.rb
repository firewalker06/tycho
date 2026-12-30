# frozen_string_literal: true

require "time"
require "uri"
require_relative "agent_roles"
require_relative "catalog_icons"
require_relative "result_markdown"
require_relative "server_views"

class TnextAgentLedger
  include TnextAgentRoles

  SORTS = {
    "relevancy" => "Relevancy",
    "agent_name_asc" => "Agents A-Z",
    "agent_name_desc" => "Agents Z-A",
    "agent_updated_desc" => "Agents latest update",
    "agent_updated_asc" => "Agents oldest update",
    "project_asc" => "Projects ascending",
    "project_desc" => "Projects descending"
  }.freeze
  ALIASES = { "alphabetical" => "agent_name_asc", "updated_desc" => "agent_updated_desc", "updated_asc" => "agent_updated_asc" }.freeze
  NO_MATCH = 4

  def initialize(catalog, sort, query, archived = false, limit = nil, server = nil)
    index_schedules([])
    @projects = archived ? catalog.archive_projects : catalog.projects
    @archived = archived
    @server_count = catalog.respond_to?(:servers) ? catalog.servers.length : 1
    @limit = [limit.to_i, 25].max
    @agents = archived ? catalog.archived_agents : catalog.agents
    @server = server.to_s
    unless @server.empty?
      @projects = @projects.select { |project| project["server_key"] == @server }
      @agents = @agents.select { |agent| agent["server_key"] == @server }
    end
    if catalog.respond_to?(:servers)
      @selected_server = catalog.servers.find { |item| item["key"] == @server }
      @peer_archive_more = (@selected_server ? [@selected_server] : catalog.servers).any? { |item| item["archive_more"] }
    end
    @sort = ALIASES.fetch(sort, sort)
    @sort = "relevancy" unless SORTS.key?(@sort)
    @query_text = query.to_s.scrub.strip
    @query = @query_text.downcase
    @by_project = @agents.group_by { |agent| agent["project_key"] }
    @project_by_key = @projects.to_h { |project| [project["key"], project] }
  end

  def agents_view
    ordered = matching_agents(@agents)
    count = ordered.length
    ordered = ordered.first(@limit) if @archived
    html, first_href, empty_projects = @sort.start_with?("project_") ? grouped_results(ordered) : flat_results(ordered)
    if html.empty?
      html = if @archived && @selected_server && @selected_server["archive_error"]
               empty("Server archive unavailable", escape(@selected_server["archive_error"]))
             elsif @selected_server && @selected_server["status"] != "online"
               empty("Server data unavailable", "Open Settings to check the connection.")
             elsif @archived && @query.empty?
               empty("No archived agents", "Archived agents appear here.")
             elsif @query.empty? && @selected_server
               empty("No projects configured", "This server has no visible projects.")
             elsif @query.empty?
               empty("No projects configured", 'Select <a href="#projects/new">New project</a> to create a folder on this server.')
             else
               empty("No matches", "Try an agent name, project name, status, branch, or summary.", "no-matches")
             end
    end
    if @archived && (count > @limit || @peer_archive_more)
      html += '<button type="button" data-load-archive>Load more archived agents</button>'
    end
    count_label = "#{count} #{count == 1 ? 'agent' : 'agents'}"
    if @archived
      result_label = @query.empty? ? "#{count_label} shown" : "#{count_label} match “#{@query_text}”"
    else
      populated = ordered.map { |agent| agent["project_key"] }.uniq.length
      projects = @query.empty? ? populated : populated + empty_projects.to_i
      project_label = "#{projects} #{projects == 1 ? 'project' : 'projects'}"
      if @query.empty?
        result_label = "#{count_label} in #{project_label}"
        result_label += " · #{empty_projects} empty" if empty_projects.to_i.positive?
      else
        result_label = "#{count_label} and #{project_label} match “#{@query_text}”"
      end
    end
    {
      "html" => html, "first_href" => first_href, "results" => result_label, "selectable" => !@agents.empty? && !@archived,
      "title" => "Agents", "subtitle" => "#{total('agent_count')} managed / #{@projects.length} projects / #{total('unread_agent_count')} unread"
    }
  end

  def project_view(key)
    project = @project_by_key[key]
    return { "project" => nil, "html" => "" } unless project

    rows = creation_order(@by_project.fetch(key, []))
    { "project" => project, "html" => agent_list(rows, "Project agents", :project) }
  end

  private

  def grouped_results(ordered)
    by_project = ordered.group_by { |agent| agent["project_key"] }
    matches = sorted_projects.each_with_index.map do |project, index|
      agents = by_project.fetch(project["key"], [])
      agents = creation_order(agents) if @query.empty?
      rank = project_match(project)
      rank = [rank, agent_match(agents.first)].min unless agents.empty?
      [rank, index, project, agents]
    end
    groups = matches.select { |match| match[0] < NO_MATCH && (!@archived || !match[3].empty?) }.sort_by { |match| [match[0], match[1]] }
    return ["", nil] if groups.empty?

    # A delegation can cross project boundaries. Render each tree once, under its
    # root project, while each header counts agents owned by that project.
    if @query.empty? && !@archived
      keys = ordered.to_h { |agent| [agent["key"], true] }
      children = creation_order(ordered).group_by { |agent| agent.dig("delegation", "parent", "key") }
    end
    _, _, first_project, first_agents = groups.first
    first_agents = tree_roots(first_agents, keys) if keys
    first_href = first_agents.empty? ? project_href(first_project) : agent_href(first_agents.first)
    html = project_list(groups.map { |_, _, project, agents| project_group(project, agents, keys, children) })
    [html, first_href, groups.count { |_, _, _, agents| agents.empty? }]
  end

  def flat_results(ordered)
    agents = agent_list(ordered, "Agents", :grid)
    first_agent = ordered.first
    agent_link = first_agent && agent_href(first_agent)
    return [agents, agent_link] if @archived || (@query.empty? && first_agent)
    return [agents, agent_link] if @selected_server && @selected_server["status"] != "online"

    matches = sorted_projects.each_with_index.filter_map do |project, index|
      next if @by_project.key?(project["key"])

      rank = project_match(project)
      [rank, index, project] if rank < NO_MATCH
    end
    return [agents, agent_link] if matches.empty?

    matches.sort_by! { |rank, index, _| [rank, index] }
    projects = project_list(matches.map { |_, _, project| project_group(project, []) })
    rank, _, first_project = matches.first
    if first_agent && agent_match(first_agent) <= rank
      [agents + projects, agent_link, matches.length]
    else
      [projects + agents, project_href(first_project), matches.length]
    end
  end

  def total(field)
    @projects.sum { |project| project[field] }
  end

  def sorted_projects
    ordered = @projects.sort_by { |project| name_key(project) }
    @sort == "project_desc" ? ordered.reverse : ordered
  end

  def sorted_agents(agents, order = @sort)
    return agents.sort_by { |agent| name_key(agent) }.reverse if order == "agent_name_desc"

    agents.sort_by do |agent|
      name = name_key(agent)
      case order
      when "agent_updated_desc" then [-activity(agent), name]
      when "agent_updated_asc" then [activity(agent), name]
      when "relevancy"
        [agent["awaiting_input"] ? 0 : 1, agent["last_result"] == "no action" ? 1 : 0, -activity(agent), name]
      else name
      end
    end
  end

  def creation_order(agents)
    agents.sort_by { |agent| [agent["created_at"].to_s, agent["key"]] }
  end

  def activity(agent)
    value = agent["archived_at"] || agent["updated_at"] || agent["finished_at"] || agent["started_at"] || agent["created_at"]
    value ? Time.iso8601(value.to_s).to_f : 0
  rescue ArgumentError
    0
  end

  def name_key(item)
    [natural_key(item["name"] || item["key"]), natural_key(item["key"]), item["key"]]
  end

  def natural_key(text)
    text.to_s.downcase.split(/([0-9]+)/, -1).each_with_index.map { |part, index| index.odd? ? part.to_i : part }
  end

  def matching_agents(agents)
    ordered = sorted_agents(agents)
    return ordered if @query.empty?

    matches = ordered.each_with_index.map { |agent, index| [agent_match(agent), index, agent] }
    matches.select { |match| match[0] < NO_MATCH }.sort_by { |match| [match[0], match[1]] }.map(&:last)
  end

  def project_match(project)
    return 0 if @query.empty?
    return 1 if includes_query?(project["name"])
    return 2 if includes_query?(project["group"])
    return 3 if includes_query?(project["key"])

    NO_MATCH
  end

  def agent_match(agent)
    return 0 if @query.empty? || includes_query?(agent["name"])

    project_match(@project_by_key.fetch(agent["project_key"], {}))
  end

  def includes_query?(value)
    value.to_s.downcase.include?(@query)
  end

  def agent_href(agent)
    "#agent/#{segment(agent['key'])}"
  end

  def project_href(project)
    "#project/#{segment(project['key'])}"
  end

  def segment(value)
    URI.encode_www_form_component(value).gsub("+", "%20")
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end

  def empty(title, body, id = "catalog-empty")
    %(<section id="#{id}" class="empty-panel"><strong>#{title}</strong><p>#{body}</p></section>)
  end

  def project_list(rows)
    return "" if rows.empty?

    %(<ul id="projects" aria-label="Project list">#{rows.join}</ul>)
  end

  def project_group(project, agents, keys = nil, children = nil)
    href = escape(project_href(project))
    name = project["name"]
    owner = owner_mark(project)
    count = %(<span class="catalog-project-count" aria-label="#{agents.size} #{agents.size == 1 ? 'agent' : 'agents'}">#{agents.size}</span>) unless agents.empty?
    create = unless @archived || (project["server_status"] && project["server_status"] != "online")
               %(<a class="catalog-project-create" href="#{href}/agent/new" aria-label="New agent for #{escape(name)}" title="New agent">#{TnextCatalogIcons.draw(:plus)}</a>)
             end
    roots = keys ? tree_roots(agents, keys) : agents
    <<~HTML
      <li class="catalog-project#{agents.empty? ? ' catalog-project-empty' : ''}" data-refresh-key="#{href}">
        <div class="catalog-project-heading">
          <a class="catalog-project-link" href="#{href}" aria-label="#{escape(name)}">#{TnextCatalogIcons.draw(:folder)}<span>#{highlight(name)}</span></a>#{owner}#{count}#{create}
        </div>
        #{agent_list(roots, "Agents in #{name}", :grid, children)}
      </li>
    HTML
  end

  def tree_roots(agents, keys)
    agents.reject { |agent| keys[agent.dig("delegation", "parent", "key")] }
  end

  def agent_list(agents, label, layout = :now, descendants = nil)
    return "" if agents.empty?

    if layout == :grid && @query.empty?
      unless descendants
        keys = agents.to_h { |agent| [agent["key"], true] }
        descendants = agents.group_by { |agent| agent.dig("delegation", "parent", "key") }
        agents = tree_roots(agents, keys)
      end
      rows = agents.map { |agent| agent_tree_row(agent, descendants, []).first }
    else
      rows = agents.map { |agent| agent_row(agent, layout) }
    end
    %(<ul class="catalog-agent-list catalog-agent-#{layout}" data-refresh-key="agent-list" aria-label="#{escape(label)}">#{rows.join}</ul>)
  end

  def agent_tree_row(agent, descendants, ancestors)
    key = agent["key"]
    children = descendants.fetch(key, []).reject { |child| ancestors.include?(child["key"]) }
    total = running = 0
    rows = children.map do |child|
      html, size, active = agent_tree_row(child, descendants, ancestors + [key])
      total += size
      running += active
      html
    end
    tree = ""
    if total.positive?
      label = "#{agent["name"] || key} with #{total} delegated #{total == 1 ? "agent" : "agents"}"
      tree = %(<details class="catalog-delegates" data-refresh-key="delegates" data-tree="#{escape(key)}">
        <summary data-refresh-key="toggle" data-label="#{escape(label)}" aria-label="Show #{escape(label)}" aria-expanded="false">#{TnextCatalogIcons.draw(:caret)}<span>#{total}</span></summary>
        <ul class="catalog-agent-list">#{rows.join}</ul>
      </details>)
    end
    row = agent_row(agent, :grid, tree, running)
    running += 1 if agent["running"] || agent["status"] == "running"
    [row, total + 1, running]
  end

  def agent_row(agent, layout, tree = "", running = 0)
    project = @project_by_key.fetch(agent["project_key"])
    name = agent["name"] || agent["key"]
    unread = agent["unread"] ? '<span class="catalog-unread">Unread</span>' : ""
    status = agent["archived"] ? "Archived" : agent["last_result"].to_s
    check = if layout == :grid && !agent["archived"]
              disabled = [nil, "online"].include?(agent["server_status"]) ? "" : " disabled"
              %(<label class="catalog-select" data-refresh-key="select-agent"><input type="checkbox" data-agent-select value="#{escape(agent['key'])}" aria-label="Select #{escape(name)}" hidden#{disabled}></label>)
            else
              ""
            end
    return catalog_row(agent, project, name, check, tree, running) unless layout == :now

    description = [project["name"], agent["server_name"], status, agent["unread"] ? "Unread" : nil].compact.join(", ")
    <<~HTML
      <li class="catalog-agent" data-refresh-key="#{escape(agent_href(agent))}">#{check}<a href="#{escape(agent_href(agent))}" aria-label="#{escape(name)}" aria-description="#{escape(description)}">
        <span class="catalog-agent-name"><strong>#{escape(name)}</strong><small>#{escape(project["name"])}#{owner_mark(agent)}</small></span>
        <span class="catalog-agent-state">#{unread}<span>#{escape(status)}</span></span>
      </a>#{tree}</li>
    HTML
  end

  def catalog_row(agent, project, name, check, tree, running)
    href = escape(agent_href(agent))
    icon, status = row_status(agent)
    meta = agent_metadata(agent, project["name"])
    description = "#{project['name']}, #{status}"
    badge = ""
    if running.positive?
      count = "#{running} delegated #{running == 1 ? "agent" : "agents"} running"
      description += ", #{count}"
      badge = %(<span class="delegated-running-count" aria-label="#{count}">#{running}</span>)
    end
    icons = roles(agent, !tree.empty?)
    <<~HTML
      <li class="catalog-agent" data-refresh-key="#{href}">#{check}<a href="#{href}" aria-label="#{escape(name)}" aria-description="#{escape(description)}">
        <span class="catalog-row-mark" data-status="#{icon}" data-tone="#{%w[Succeeded Partial].include?(status) ? 'success' : 'default'}" role="img" aria-label="#{status}" title="#{status}">#{TnextCatalogIcons.draw(icon)}<span class="sr-only">#{status}</span>#{badge}</span>
        <span class="catalog-agent-name"><strong>#{icons}<span>#{highlight(name)}</span></strong><small>#{meta}</small></span>
      </a>#{tree}</li>
    HTML
  end

  def agent_metadata(agent, project_name)
    meta = []
    stamp = activity(agent)
    if stamp.positive?
      age = [(Time.now.to_f - stamp).to_i, 0].max
      value = age >= 86_400 ? "#{age / 86_400}d" : age >= 3600 ? "#{age / 3600}h" : age >= 60 ? "#{age / 60}m" : "#{age}s"
      freshness = age < 900 ? "fresh" : age < 3600 ? "recent" : ""
      meta << %(<time data-agent-age class="#{freshness}" datetime="#{Time.at(stamp).utc.iso8601}">#{value}</time>)
    end
    meta << "Archived · read-only" if agent["archived"]
    meta << highlight(project_name) unless project_name.to_s.empty?
    meta << owner_mark(agent) if @server_count > 1
    harness = agent["agent"]
    if harness.is_a?(String) && !harness.empty?
      logo = harness == "codex" ? '<img src="/harness-logos/openai-blossom-dark.svg" alt="" width="13" height="13">' : ""
      meta << %(<span class="catalog-harness">#{logo}#{escape(harness)}</span>)
    end
    meta.concat([agent["model"], agent["reasoning_effort"]].filter_map do |value|
      escape(value) if value.is_a?(String) && !value.empty?
    end)
    meta.join(" / ")
  end

  def row_status(agent)
    return [:archived, "Archived"] if agent["archived"]
    return [:waiting, "Answer required"] if agent["awaiting_input"] || agent["status"] == "awaiting-input"
    return [:running, "Running"] if agent["running"] || agent["status"] == "running"
    return [:blocked, "Blocked"] if agent["blocked"] || agent["status"] == "blocked"
    return [:unread, "Unread"] if agent["unread"]
    return [:stopped, "Stopped"] if %w[stopped paused].include?(agent["status"])
    return [:failed, "Failed"] if %w[failed error cancelled canceled].include?(agent["status"])
    return [:check, "No action"] if agent["last_result"] == "no action"

    return [:check, "Never run"] if agent["status"] == "idle" || agent["last_result"] == "never run"
    return [:check, "Succeeded"] if agent["status"] == "succeeded" || agent["last_result"] == "success"
    return [:check, "Partial"] if agent["status"] == "partial"
    return [:stopped, "Inquiry dismissed"] if agent["status"] == "inquiry-dismissed"

    [:unknown, "Unknown status"]
  end

  def highlight(value)
    text = value.to_s
    return escape(text) if @query.empty?

    result = +""
    plain_start = offset = 0
    length = @query_text.length
    while offset + length <= text.length
      part = text[offset, length]
      if part.downcase == @query
        result << escape(text[plain_start...offset]) << "<mark>" << escape(part) << "</mark>"
        offset += length
        plain_start = offset
      else
        offset += 1
      end
    end
    result << escape(text[plain_start..-1])
  end

  def owner_mark(item)
    return "" unless item["server_key"]

    if item["server_local"]
      %(<span class="catalog-owner catalog-host" aria-label="Host" title="Host">#{TnextServerIcons.draw("home")}</span>)
    else
      status = TnextServerViews.health(item["server_status"])
      title = "#{item['server_name']} · #{status}"
      %(<span class="catalog-owner" title="#{escape(title)}">#{TnextServerIcons.draw(item['server_icon'])}#{escape(item['server_name'])}#{item["server_status"] == "online" ? "" : " · #{status}"}</span>)
    end
  end
end
