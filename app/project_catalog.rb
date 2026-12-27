# frozen_string_literal: true

require "json"
require_relative "local_state"
require_relative "agent_run_platform"

module TnextProjectCatalog
  class InvalidData < StandardError; end

  def self.read(path)
    { "projects" => visible_projects(read_state(path)) }
  end

  def self.store(path)
    TnextLocalState.new(File.dirname(path))
  end

  def self.read_state(path)
    state = store(path).read("settings", "catalog") || { "projects" => [] }
    validate_state(state)
  rescue JSON::ParserError, SystemCallError, IOError
    raise InvalidData
  end

  def self.validate_state(state)
    raise InvalidData unless state.is_a?(Hash)
    unless state["projects"].is_a?(Array) && state.fetch("groups", {}).is_a?(Hash) && state.fetch("agents", []).is_a?(Array)
      raise InvalidData
    end

    state
  end

  def self.write(path, state)
    store(path).write("settings", "catalog", state)
  end

  def self.transaction(path, &operation)
    TnextAgentRunPlatform.lock("#{path}.lock", File::LOCK_EX, &operation)
  end

  def self.visible_projects(state, agents = state.fetch("agents", []))
    projects(state, agents, false)
  end

  def self.work_projects(path, hooks = nil)
    state = read_state(path)
    hooks.sync_catalog(state) if hooks
    visible_projects(state).reject { |project| deleting?(state, project["key"]) }
  end

  def self.deleting?(state, key)
    %w[queued running failed].include?(state.dig("project_deletions", key, "status"))
  end

  def self.retained_archive_projects(state, agent_key = nil)
    records = state.fetch("archived_projects", []).select do |archive|
      keys = archive.fetch("agent_keys", [])
      !keys.empty? && (!agent_key || keys.include?(agent_key))
    end
    projects({ "projects" => records.map { |archive| archive.fetch("project") } }, [])
  end

  def self.projects(state, agents, include_hidden = true)
    counts = count_agents(agents)
    visible = []
    state["projects"].each do |project|
      raise InvalidData unless project.is_a?(Hash)

      key = project["key"]
      workspace = project["path"]
      raise InvalidData unless key.is_a?(String) && !key.empty? && workspace.is_a?(String) && !workspace.empty?

      group = group_name(project)
      next if !include_hidden && hidden?(state, project)

      total, unread, running = counts.fetch(key, [0, 0, 0])
      entry = {
        "key" => key,
        "name" => (project["name"] || File.basename(workspace)).to_s,
        "group" => group.empty? ? nil : group,
        "path" => workspace,
        "status" => "configured",
        "agent_count" => total,
        "unread_agent_count" => unread,
        "running_agent_count" => running
      }
      %w[agent model reasoning_effort pr_url].each do |field|
        entry[field] = project[field] if project[field].is_a?(String)
      end
      entry["response_style"] = project["response_style"] if project.key?("response_style")
      templates = project["agent_template_summaries"] || project["agent_templates"]
      entry["agent_template_summaries"] = templates if templates.is_a?(Array)
      visible << entry
    end
    visible
  end

  def self.hidden_project(state, key)
    state.fetch("projects").find { |entry| entry["key"] == key && hidden?(state, entry) }
  end

  def self.group_name(project)
    project["group"].to_s.strip
  end

  def self.group_hidden(state, group)
    settings = state.fetch("groups", {})[group]
    settings["hidden"] if settings.is_a?(Hash)
  end

  def self.hidden?(state, project)
    value = project["hidden"]
    value = group_hidden(state, group_name(project)) if value.nil?
    value == true
  end

  def self.quick_agent_default(state)
    config = state["quick_agent"]
    value = config["default_project_key"] if config.is_a?(Hash)
    value.is_a?(String) && !value.strip.empty? ? value.strip : nil
  end

  def self.count_agents(agents)
    counts = {}
    agents.each do |agent|
      raise InvalidData unless agent.is_a?(Hash) && agent["project_key"].is_a?(String)

      key = agent["project_key"]
      project_counts = counts.fetch(key, [0, 0, 0])
      project_counts[0] += 1
      project_counts[1] += 1 if agent["unread"] == true
      project_counts[2] += 1 if agent["running"] == true
      counts[key] = project_counts
    end
    counts
  end
end
