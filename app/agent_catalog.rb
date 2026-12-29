# frozen_string_literal: true

require_relative "project_catalog"

class TnextAgentCatalog
  attr_reader :projects, :agents, :archived_agents, :archive_projects, :hidden_count

  def initialize(path, runs)
    state = TnextProjectCatalog.read_state(path)
    visible = TnextProjectCatalog.visible_projects(state)
    @hidden_count = state.fetch("projects").length - visible.length
    @agents = runs.catalog_agents(visible)
    @archive_projects = (visible + TnextProjectCatalog.retained_archive_projects(state)).uniq { |project| project["key"] }
    @archived_agents = runs.catalog_agents(@archive_projects, true)
    actual_keys = (@agents + @archived_agents).to_h { |agent| [agent["key"], true] }
    seeded = state.fetch("agents", []).reject { |agent| actual_keys[agent["key"]] }
    @projects = TnextProjectCatalog.visible_projects(state, seeded + @agents)
  end
end

class TnextOwnedCatalog
  attr_reader :projects, :archive_projects, :agents, :archived_agents, :servers

  def initialize(snapshot)
    @projects = []
    @archive_projects = []
    @agents = []
    @archived_agents = []
    @servers = snapshot.fetch("servers").map do |server|
      owner = server.fetch("key")
      metadata = {
        "server_key" => owner, "server_name" => server["name"], "server_icon" => server["icon"],
        "server_status" => server["status"], "server_local" => server["local"]
      }
      visible = server.fetch("projects")
      visible_keys = visible.to_h { |project| [project["key"], true] }
      archived = (visible + server.fetch("archive_projects", [])).uniq { |project| project["key"] }
      archived_keys = archived.to_h { |project| [project["key"], true] }
      @projects.concat(scoped_projects(visible, metadata))
      @archive_projects.concat(scoped_projects(archived, metadata))
      @agents.concat(scoped_agents(server.fetch("agents"), metadata, visible_keys))
      @archived_agents.concat(scoped_agents(server.fetch("archived_agents", []), metadata, archived_keys))
      server.reject { |key, _| %w[projects archive_projects agents archived_agents].include?(key) }
    end
  end

  private

  def scoped_projects(projects, metadata)
    projects.map do |project|
      key = project.fetch("key")
      counts = %w[agent_count running_agent_count unread_agent_count].to_h { |name| [name, project[name].to_s.to_i] }
      project.merge(metadata).merge(counts).merge("key" => scope(metadata["server_key"], key), "resource_key" => key)
    end
  end

  def scoped_agents(agents, metadata, project_keys)
    owner = metadata["server_key"]
    agents.filter_map do |agent|
      project_key = agent["project_key"]
      next unless project_keys[project_key]

      waiting = agent["awaiting_input"]
      waiting = agent["status"] == "awaiting-input" if waiting.nil?
      agent.merge(metadata).merge("key" => scope(owner, agent["key"]), "resource_key" => agent["key"],
                                  "project_key" => scope(owner, project_key), "awaiting_input" => waiting == true)
    end
  end

  def scope(owner, key)
    owner == "local" ? key : "#{owner}/#{key}"
  end
end
