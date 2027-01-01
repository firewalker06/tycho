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
  PAGE_SIZE = 25

  def self.archive_positions(servers, query)
    page = [query["page"].to_i, 1].max
    filter = query["server"].to_s
    cursor = query["cursor"] && JSON.parse(query["cursor"])
    servers.each_with_object({}) do |server, positions|
      key = server.fetch("key")
      next unless filter.empty? || filter == key

      offset = cursor.is_a?(Hash) ? cursor[key] : (page - 1) * PAGE_SIZE
      positions[key] = offset if offset.is_a?(Integer) && offset >= 0
    end
  end

  def paginate_archive(payload, positions)
    failed = @servers.select { |server| server["archive_error"] }
    payload["archive_error"] = failed.map { |server| server["archive_error"] }.join(" ") unless failed.empty?
    next_positions = {}
    positions.each do |owner, offset|
      source = @servers.find { |server| server["key"] == owner }
      consumed = @shown.count { |agent| agent["server_key"] == owner }
      available = @agents.count { |agent| agent["server_key"] == owner }
      next_positions[owner] = offset + consumed if consumed < available || source["archive_more"]
    end
    payload["next_cursor"] = next_positions.to_json unless next_positions.empty?
  end

  def initialize(catalog, sort, query, archived = false, page = nil, server = nil)
    index_schedules([])
    @projects = archived ? catalog.archive_projects : catalog.projects
    @archived = archived
    @servers = catalog.respond_to?(:servers) ? catalog.servers : []
    @server_count = [@servers.length, 1].max
    @page = [page.to_i, 1].max
    @agents = archived ? catalog.archived_agents : catalog.agents
    @server = server.to_s
    unless @server.empty?
      @projects = @projects.select { |project| project["server_key"] == @server }
      @agents = @agents.select { |agent| agent["server_key"] == @server }
    end
    @selected_server = @servers.find { |item| item["key"] == @server }
    @sort = ALIASES.fetch(sort, sort)
    @sort = @archived ? "agent_updated_desc" : "relevancy" unless SORTS.key?(@sort)
    @query_text = query.to_s.scrub.strip
    @query = @query_text.downcase
    @by_project = @agents.group_by { |agent| agent["project_key"] } unless @archived
    @project_by_key = @projects.to_h { |project| [project["key"], project] }
  end

  def directory_view
    projects = sorted_projects.select { |project| project_match(project) < NO_MATCH }
    @search_order = projects.map { |project| project["key"] }.each_with_index.to_h
    rows = projects.map do |project|
      project_group(project, @by_project.fetch(project["key"], []))
    end
    html = project_list(rows)
    html = empty("No matches", "Try a project name or group.", "no-matches") if html.empty?
    label = "#{projects.size} #{projects.size == 1 ? 'project' : 'projects'}"
    label += " match “#{@query_text}”" unless @query.empty?
    { "html" => html, "first_href" => projects.first && project_href(projects.first),
      "results" => label, "selectable" => false, "title" => "Agents", "subtitle" => "#{@projects.size} projects" }
  end

  def agents_view
    @search_order = sorted_agents(@agents).map { |agent| agent["key"] }.each_with_index.to_h unless @archived
    paged = @archived && @servers.any? { |server| server.key?("archive_more") }
    ordered = paged ? merge_archive_windows : matching_agents(@agents)
    ordered = ordered.first(PAGE_SIZE) if @archived
    @shown = ordered if @archived
    count = ordered.length
    html = agent_list(ordered, "Agents", :grid)
    first_href = ordered.first && agent_href(ordered.first)
    if html.empty?
      html = if @archived && @selected_server && @selected_server["archive_error"]
               empty("Server archive unavailable", escape(@selected_server["archive_error"]))
             elsif @selected_server && @selected_server["status"] != "online"
               empty("Server data unavailable", "Open Settings to check the connection.")
             elsif @archived && @query.empty?
               empty("No archived agents", "Archived agents appear here.")
             elsif @query.empty? && !@projects.empty?
               empty("No agents", "Open Projects to create an agent.")
             elsif @query.empty? && @selected_server
               empty("No projects configured", "This server has no visible projects.")
             elsif @query.empty?
               empty("No projects configured", 'Select <a href="#projects/new">New project</a> to create a folder on this server.')
             else
               empty("No matches", "Try an agent name, project name, status, branch, or summary.", "no-matches")
             end
    end
    count_label = "#{count} #{count == 1 ? 'agent' : 'agents'}"
    if @archived
      result_label = "Page #{@page} · #{count_label} shown"
    else
      projects = ordered.map { |agent| agent["project_key"] }.uniq.length
      project_label = "#{projects} #{projects == 1 ? 'project' : 'projects'}"
      if @query.empty?
        result_label = "#{count_label} in #{project_label}"
      else
        result_label = "#{count_label} match “#{@query_text}”"
      end
    end
    {
      "html" => html, "first_href" => first_href, "results" => result_label, "selectable" => !@agents.empty? && !@archived,
      "title" => "Agents", "subtitle" => @archived ? "Archived agents" :
        "#{total('agent_count')} managed / #{@projects.length} projects / #{total('unread_agent_count')} unread"
    }
  end

  def project_view(key)
    project = @project_by_key[key]
    return { "project" => nil, "html" => "" } unless project

    rows = creation_order(@by_project.fetch(key, []))
    { "project" => project, "html" => agent_list(rows, "Project agents", :project) }
  end

  private

  def total(field)
    @projects.sum { |project| project[field] }
  end

  def sorted_projects
    ordered = @projects.sort_by { |project| name_key(project) }
    @sort == "project_desc" ? ordered.reverse : ordered
  end

  def sorted_agents(agents, order = @sort)
    return sorted_archive(agents) if @archived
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

  # Each cursor counts a prefix of the owner's original order. Compare only
  # the next rows, and stop when an unseen row could precede the next head.
  def merge_archive_windows
    windows = @agents.group_by { |agent| agent["server_key"] }
    unfinished = @servers.select { |server| server["archive_more"] }.map { |server| server["key"] }
    page = []
    while page.size < PAGE_SIZE && !windows.empty?
      heads = windows.values.map(&:first)
      agent = if @sort == "agent_name_desc"
                heads.max_by { |row| [-agent_match(row), archive_sort_key(row)] }
              else
                heads.min_by { |row| [agent_match(row), archive_sort_key(row)] }
              end
      page << agent
      owner = agent["server_key"]
      windows[owner].shift
      next unless windows[owner].empty?

      break if unfinished.include?(owner)
      windows.delete(owner)
    end
    page
  end

  def archive_sort_key(agent)
    key = agent["resource_key"] || agent["key"]
    tie = [key, agent["key"]]
    case @sort
    when "agent_name_asc", "agent_name_desc" then [agent_name(agent).downcase, tie]
    when "agent_updated_asc" then [activity(agent), tie]
    when "relevancy" then [agent["last_result"] == "no action" ? 1 : 0, -activity(agent), tie]
    else [-activity(agent), tie]
    end
  end

  def sorted_archive(agents)
    ordered = agents.sort_by { |agent| archive_sort_key(agent) }
    @sort == "agent_name_desc" ? ordered.reverse : ordered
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
    key = @archived ? project["resource_key"] || project["key"] : project["key"]
    return 3 if includes_query?(key)

    NO_MATCH
  end

  def agent_name(agent)
    agent["name"] || agent["key"]
  end

  def agent_match(agent)
    return 0 if @query.empty? || includes_query?(agent_name(agent))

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

  def search_fields(project, agent = nil)
    fields = [agent && agent_name(agent), project["name"], project["group"], project["key"]]
    order = @search_order ? @search_order[(agent || project)["key"]] : 0
    %(data-search-fields="#{escape(fields.to_json)}" data-search-order="#{order}")
  end

  def project_group(project, agents)
    href = escape(project_href(project))
    name = project["name"]
    owner = owner_mark(project)
    count = %(<span class="catalog-project-count" aria-label="#{agents.size} #{agents.size == 1 ? 'agent' : 'agents'}">#{agents.size}</span>) unless agents.empty?
    create = unless @archived || (project["server_status"] && project["server_status"] != "online")
               %(<a class="catalog-project-create" href="#{href}/agent/new" aria-label="New agent for #{escape(name)}" title="New agent">#{TnextCatalogIcons.draw(:project_create)}</a>)
             end

    <<~HTML
      <li #{search_fields(project)} class="catalog-project#{agents.empty? ? ' catalog-project-empty' : ''}" data-refresh-key="#{href}">
        <div class="catalog-project-heading">
          <a class="catalog-project-link" href="#{href}" aria-label="#{escape(name)}">#{TnextCatalogIcons.draw(:folder)}<span>#{highlight(name)}</span></a>#{owner}#{count}#{create}#{row_menu(name, href, "Open project", create && %(<a href="#{href}/agent/new">New agent</a>))}
        </div>
      </li>
    HTML
  end

  def row_menu(name, href, label, extra)
    %(<details class="catalog-row-menu"><summary aria-label="Actions for #{escape(name)}">#{TnextCatalogIcons.draw(:more)}</summary><div><a href="#{href}">#{label}</a>#{extra}</div></details>)
  end

  def tree_roots(agents, keys)
    agents.reject { |agent| keys[agent.dig("delegation", "parent", "key")] }
  end

  def agent_list(agents, label, layout = :now, descendants = nil)
    return "" if agents.empty?

    if layout == :grid && @query.empty? && !@archived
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
    name = agent_name(agent)
    unread = agent["unread"] ? '<span class="catalog-unread">Unread</span>' : ""
    status = agent["archived"] ? "Archived" : agent["last_result"].to_s
    check = if layout == :grid && !agent["archived"]
              disabled = [nil, "online"].include?(agent["server_status"]) ? "" : " disabled"
              %(<label class="catalog-select" data-refresh-key="select-agent"><input type="checkbox" data-agent-select value="#{escape(agent['key'])}" aria-label="Select #{escape(name)}"#{disabled}></label>)
            else
              ""
            end
    return catalog_row(agent, project, name, check, tree, running, layout) unless layout == :now

    description = [project["name"], agent["server_name"], status, agent["unread"] ? "Unread" : nil].compact.join(", ")
    <<~HTML
      <li class="catalog-agent" data-refresh-key="#{escape(agent_href(agent))}">#{check}<a href="#{escape(agent_href(agent))}" aria-label="#{escape(name)}" aria-description="#{escape(description)}">
        <span class="catalog-agent-name"><strong>#{escape(name)}</strong><small>#{escape(project["name"])}#{owner_mark(agent)}</small></span>
        <span class="catalog-agent-state">#{unread}<span>#{escape(status)}</span></span>
      </a></li>
    HTML
  end

  def catalog_row(agent, project, name, check, tree, running, layout)
    href = escape(agent_href(agent))
    icon, status = TnextCatalogIcons.status(agent)
    meta = agent_metadata(agent, project["name"])
    description = "#{project['name']}, #{status}"
    badge = ""
    if running.positive?
      count = "#{running} delegated #{running == 1 ? "agent" : "agents"} running"
      description += ", #{count}"
      badge = %(<span class="delegated-running-count" aria-label="#{count}">#{running}</span>)
    end
    icons = roles(agent, !tree.empty?)
    if layout == :grid
      actions = %(<a href="#{escape(project_href(project))}">Open project</a>)
      if !agent["archived"] && [nil, "online"].include?(agent["server_status"])
        actions += %(<a href="#{href}/edit">Edit agent</a><a href="#{href}/clone">Clone agent</a><a href="#{href}/archive">Archive agent</a>)
      end
      menu = row_menu(name, href, "Open agent", actions)
    end
    <<~HTML
      <li #{search_fields(project, agent)} class="catalog-agent" data-refresh-key="#{href}">#{check}<a href="#{href}" aria-label="#{escape(name)}" aria-description="#{escape(description)}">
        <span class="catalog-row-mark" data-status="#{icon}" data-tone="#{%w[Succeeded Partial].include?(status) ? 'success' : 'default'}" role="img" aria-label="#{status}" title="#{status}">#{TnextCatalogIcons.draw(icon)}<span class="sr-only">#{status}</span>#{badge}</span>
        <span class="catalog-agent-name"><strong>#{icons}<span>#{highlight(name)}</span></strong><small>#{meta}</small></span>
      </a>#{menu}#{tree}</li>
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
