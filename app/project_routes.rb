# frozen_string_literal: true

require_relative "projects"
require_relative "agent_catalog"
require_relative "project_git"
require_relative "project_change_views"

module TnextProjectRoutes
  PROJECT_ROUTE = %r{\A/projects/([^/]+)/?\z}
  GIT_ROUTE = %r{\A/projects/([^/]+)/git/(status|diff)(?:/([^/]+))?/?\z}
  VIEW_ROUTE = %r{\A/ui/fragments/projects/([^/]+)/(edit|metadata|diff)\z}

  def self.dispatch(client, request, catalog_path, runs)
    if request.method == "GET" && (match = GIT_ROUTE.match(request.path))
      return git(client, catalog_path, match, TnextHost.query_params(request.query))
    end
    if request.method == "GET" && (match = VIEW_ROUTE.match(request.path))
      return view(client, catalog_path, match, TnextHost.query_params(request.query), runs.harnesses)
    end
    if request.method == "PATCH" && (match = PROJECT_ROUTE.match(request.path))
      return update(client, request, catalog_path, decode(match[1]), runs)
    end

    case request.method
    when "GET"
      if request.path == "/setup/project-creation"
        TnextHost.write_json(client, 200, { "project_creation" => TnextProjects.creation_options })
      elsif ["/projects", "/projects/"].include?(request.path)
        catalog = TnextAgentCatalog.new(catalog_path, runs)
        payload = { "projects" => catalog.projects }
        payload["hidden_count"] = catalog.hidden_count if TnextHost.query_params(request.query)["include"] == "hidden_count"
        TnextHost.write_json(client, 200, payload)
      elsif (match = PROJECT_ROUTE.match(request.path))
        key = decode(match[1])
        catalog = TnextAgentCatalog.new(catalog_path, runs)
        project = catalog.projects.find { |item| item["key"] == key }
        if project
          TnextHost.write_json(client, 200, { "project" => project })
        else
          TnextHost.write_json(client, 404, { "error" => "Project not found: #{key}" })
        end
      else
        return false
      end
    when "POST"
      return false unless ["/projects", "/projects/"].include?(request.path)

      body = TnextHost.read_json_body(client, request)
      raise TnextHost::RequestError.new(400) unless body.is_a?(Hash)

      project = TnextProjects.create(catalog_path, body, runs.harnesses)
      runs.hooks.sync_catalog
      TnextHost.write_json(client, 201, { "project" => project })
    else
      return false
    end
    true
  rescue TnextProjects::RequestError => error
    write_creation_error(client, error.status, error.message)
  rescue TnextHarnessRegistry::Error => error
    write_creation_error(client, error.status, error.message)
  rescue JSON::ParserError, SystemCallError, IOError
    TnextHost.write_json(client, 503, { "error" => "Could not read agent activity. Try again." })
    true
  end

  def self.write_creation_error(client, status, message)
    payload = { "error" => message }
    payload["details"] = { "creation_rejected" => true } if status < 500
    TnextHost.write_json(client, status, payload)
    true
  end

  def self.decode(segment)
    value = URI.decode_www_form_component(segment.gsub("+", "%2B"))
    raise TnextHost::RequestError.new(400) unless value.valid_encoding?

    value
  rescue ArgumentError
    raise TnextHost::RequestError.new(400)
  end

  def self.update(client, request, catalog_path, key, runs)
    fields = TnextHost.read_json_body(client, request, 16_384)
    raise TnextHost::RequestError.new(400) unless fields.is_a?(Hash)

    catalog = TnextAgentCatalog.new(catalog_path, runs)
    counts = catalog.projects.find { |item| item["key"] == key }
    project = TnextProjects.update(catalog_path, key, fields, runs.harnesses)
    runs.hooks.sync_catalog
    if counts
      %w[agent_count unread_agent_count running_agent_count].each { |field| project[field] = counts[field] }
    end
    TnextHost.write_json(client, 200, { "project" => project })
    true
  rescue TnextProjects::RequestError => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue TnextHarnessRegistry::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  end

  def self.scope(value)
    scope = value.to_s
    return "worktree" if scope.empty?
    return scope if TnextProjectGit::SCOPES.include?(scope)

    raise TnextProjectGit::Error.new("Unsupported Git diff scope. Use Worktree, Staged, or All.", 400)
  end

  def self.git(client, catalog_path, match, params)
    project = TnextProjects.find(catalog_path, decode(match[1]))
    raise TnextProjectGit::Error.new("Project not found", 404) unless project

    if match[2] == "status"
      raise TnextProjectGit::Error.new("Git endpoint not found", 404) if match[3]

      payload = { "git" => TnextProjectGit.new(project).status }
    else
      selected = scope(match[3] || params["scope"])
      payload = { "diff" => TnextProjectGit.new(project).diff(selected) }
    end
    TnextHost.write_json(client, 200, payload)
    true
  rescue TnextProjectGit::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  end

  def self.view(client, catalog_path, match, params, harnesses)
    projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
    key = decode(match[1])
    project = projects.find { |entry| entry["key"] == key }
    raise TnextProjectGit::Error.new("Project not found", 404) unless project

    html = case match[2]
           when "edit"
             TnextProjectChangeViews.edit(project, projects, harnesses.profiles)
           when "metadata"
             TnextProjectChangeViews.metadata(git_metadata(project))
           when "diff"
             selected = scope(params["scope"])
             TnextProjectChangeViews.diff(project, TnextProjectGit.new(project).diff(selected))
           end
    TnextHost.write_response(client, 200, TnextHost::HTML, html, false, "Cache-Control: no-store\r\n")
    true
  rescue TnextProjectGit::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue TnextHarnessRegistry::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  end

  def self.git_metadata(project)
    TnextProjectGit.new(project).status
  rescue TnextProjectGit::Error => error
    raise unless error.message == "Project workspace is not a Git worktree"

    { "git_metadata_known" => false, "git_metadata_state" => "failed" }
  end
end
