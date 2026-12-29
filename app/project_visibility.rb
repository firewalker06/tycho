# frozen_string_literal: true

require_relative "projects"

module TnextProjectVisibility
  PATH = "/settings/hidden"

  def self.dispatch(client, request, catalog_path, runs)
    return false unless request.path == PATH && %w[GET PATCH PUT].include?(request.method)

    hidden = if request.method == "GET"
               payload(TnextProjectCatalog.read_state(catalog_path), runs)
             else
               body = TnextHost.read_json_body(client, request, 16_384)
               raise TnextHost::RequestError.new(400) unless body.is_a?(Hash)

               save(catalog_path, runs, body)
             end
    TnextHost.write_json(client, 200, { "hidden" => hidden })
    true
  rescue TnextProjects::RequestError => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue SystemCallError, IOError, JSON::ParserError
    TnextHost.write_json(client, 503, { "error" => "Could not read or save project visibility. Try again." })
    true
  end

  def self.save(path, runs, fields)
    value = hidden_value(fields)
    key = fields["key"].to_s
    TnextProjectCatalog.transaction(path) do
      state = TnextProjectCatalog.read_state(path)
      case fields["scope"]
      when "group"
        update_group(state, key.strip, value)
      when "project"
        project = state["projects"].find { |entry| entry.is_a?(Hash) && entry["key"] == key }
        raise TnextProjects::RequestError.new("Unknown project: #{key}", 404) unless project
        if TnextProjectCatalog.deleting?(state, key)
          raise TnextProjects::RequestError.new("Project deletion is in progress. Check its status.", 409)
        end

        set_hidden(project, value)
      else
        raise TnextProjects::RequestError.new("Unsupported hidden setting scope: #{fields['scope'].to_s.inspect}")
      end
      result = payload(state, runs)
      TnextProjects.save_catalog(path, state)
      result
    end
  end

  def self.hidden_value(fields)
    raise TnextProjects::RequestError.new("Missing hidden value") unless fields.key?("hidden")

    value = fields["hidden"]
    return value if value.nil? || value == true || value == false

    normalized = value.to_s.strip.downcase
    return true if %w[true yes on 1].include?(normalized)
    return false if %w[false no off 0].include?(normalized)
    return nil if %w[inherit default visible].include?(normalized)

    raise TnextProjects::RequestError.new("Invalid hidden value: #{value.inspect}")
  end

  def self.update_group(state, name, value)
    raise TnextProjects::RequestError.new("Missing group name") if name.empty?

    groups = state.fetch("groups", {})
    entry = groups[name]
    entry = {} unless entry.is_a?(Hash)
    set_hidden(entry, value)
    entry.empty? ? groups.delete(name) : groups[name] = entry
    groups.empty? ? state.delete("groups") : state["groups"] = groups
  end

  def self.set_hidden(entry, value)
    value.nil? ? entry.delete("hidden") : entry["hidden"] = value
  end

  def self.payload(state, runs)
    activity = runs.project_visibility_activity
    known = activity.to_h { |agent| [agent["key"], true] }
    seeded = state.fetch("agents", []).reject { |agent| agent.is_a?(Hash) && (known[agent["key"]] || agent["archived"] == true) }
    agents = seeded + activity.reject { |agent| agent["archived"] }
    projects = TnextProjectCatalog.projects(state, agents)
    raw = state.fetch("projects").to_h { |project| [project["key"], project] }
    projects.map! do |project|
      entry = raw.fetch(project["key"])
      group_hidden = TnextProjectCatalog.group_hidden(state, project["group"].to_s)
      source = entry["hidden"].nil? ? (group_hidden.nil? ? "default" : "group") : "project"
      project = project.reject { |field, _| %w[status agent model reasoning_effort pr_url agent_template_summaries].include?(field) }
      project.merge!("hidden" => TnextProjectCatalog.hidden?(state, entry), "hidden_config" => entry["hidden"],
                     "group_hidden" => group_hidden, "visibility_source" => source)
      project
    end
    projects.sort_by! { |project| [project["group"].to_s.downcase, project["name"].downcase, project["key"]] }

    by_group = projects.group_by { |project| project["group"] }
    names = (state.fetch("groups", {}).keys + by_group.keys).compact.reject(&:empty?).uniq.sort
    groups = names.map { |name| group_payload(state, name, by_group.fetch(name, [])) }
    hidden_projects = projects.select { |project| project["hidden"] }
    { "groups" => groups, "projects" => projects, "counts" => {
      "groups" => groups.length, "hidden_groups" => groups.count { |group| group["hidden"] },
      "projects" => projects.length, "hidden_projects" => hidden_projects.length,
      "agents" => agents.length, "hidden_agents" => hidden_projects.sum { |project| project["agent_count"] }
    } }
  end

  def self.group_payload(state, name, projects)
    value = TnextProjectCatalog.group_hidden(state, name)
    hidden = projects.select { |project| project["hidden"] }
    { "name" => name, "hidden" => value == true, "hidden_config" => value,
      "visibility_source" => value.nil? ? "default" : "group", "project_count" => projects.length,
      "hidden_project_count" => hidden.length, "visible_project_count" => projects.length - hidden.length,
      "agent_count" => projects.sum { |project| project["agent_count"] },
      "hidden_agent_count" => hidden.sum { |project| project["agent_count"] } }
  end
end
