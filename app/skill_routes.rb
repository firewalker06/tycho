# frozen_string_literal: true

require_relative "skills"
require_relative "skill_views"

module TnextSkillRoutes
  AGENT = %r{\A/agents/([a-zA-Z0-9_-]+)/skills\z}
  PROJECT = %r{\A/projects/([a-z0-9_-]+)/skills/([a-z0-9_-]+)\z}
  CHANGE = %r{\A/skills/([a-z0-9_-]+)/(install|update)\z}

  def self.dispatch(client, request, catalog_path, runs)
    path = request.path
    method = request.method
    registry = runs.harnesses
    if method == "GET" && path == "/skills"
      payload = { "skill_installation" => TnextSkills.statuses(registry) }
    elsif method == "GET" && path == "/ui/fragments/skills"
      html = TnextSkillViews.render(TnextSkills.statuses(registry))
      TnextHost.write_response(client, 200, TnextHost::HTML, html, false, "Cache-Control: no-store\r\n")
      return true
    elsif method == "GET" && (agent = AGENT.match(path))
      projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
      status, result = runs.skill_workspace(agent[1], projects)
      if status != 200
        TnextHost.write_json(client, status, result)
        return true
      end

      payload = TnextSkills.discover(result[0], registry.skill_adapter(result[1]))
    elsif method == "GET" && (project = PROJECT.match(path))
      selected = TnextProjects.find(catalog_path, project[1])
      raise TnextSkills::Error.new("Project not found.", 404) unless selected

      payload = TnextSkills.discover(selected["path"], registry.skill_adapter(project[2]))
    elsif method == "POST" && (change = CHANGE.match(path))
      body = TnextHost.read_json_body(client, request)
      unless body.is_a?(Hash) && body["confirmed"] == true
        raise TnextSkills::Error.new("Confirm the skill installation or update first.", 400)
      end

      result = TnextSkills.apply(change[1], registry.skill_adapter(change[1]), change[2])
      payload = { "result" => result, "skill_installation" => TnextSkills.statuses(registry) }
    else
      return false
    end
    TnextHost.write_json(client, 200, payload)
    true
  rescue TnextSkills::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue TnextHarnessRegistry::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue SystemCallError, IOError
    TnextHost.write_json(client, 503, { "error" => "Could not access skills." })
    true
  end
end
