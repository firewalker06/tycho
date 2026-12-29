# frozen_string_literal: true

require_relative "welcome"
require_relative "display_time"
require_relative "response_style"
require_relative "managed_prompts"
require_relative "project_defaults"
require_relative "quick_agent_options"

module TnextSetupRoutes
  HARNESS_CATALOG = %r{\A/harnesses/([a-z0-9_-]+)/catalog\z}
  HARNESS_UPDATE = %r{\A/setup/harnesses/([a-z0-9_-]+)/(auth-check|catalog)\z}
  QUICK_SETTINGS = "/settings/quick-agent"
  STYLE_SETTINGS = "/settings/response-style"

  def self.dispatch(client, request, catalog_path, registry, settings, peers)
    method = request.method
    path = request.path
    if method == "GET" && (path == "/setup" || path == "/setup/onboarding")
      payload = setup_response(catalog_path, registry, settings, path == "/setup")
    elsif method == "GET" && path == "/ui/fragments/harnesses"
      html = settings.harness_rows
      TnextHost.write_response(client, 200, TnextHost::HTML, html, false, "Cache-Control: no-store\r\n")
      return true
    elsif method == "GET" && path == "/quick-agent/options"
      state = TnextProjectCatalog.read_state(catalog_path)
      options = quick_settings(catalog_path, state)
      projects = eligible_projects(state).map do |project|
        project.merge("agent" => project["agent"] || TnextProjectDefaults::HARNESS,
                      "agent_template_summaries" => TnextProjectDefaults.templates(project, include_starter_prompt: true))
      end
      projects += TnextConnectedServerRoutes.quick_projects(peers)
      options["effective_project_key"] ||= projects.first && projects.first["key"]
      payload = TnextQuickAgentOptions.prepare({ "quick_agent" => options, "projects" => projects, "harnesses" => registry.profiles })
    elsif method == "GET" && (match = HARNESS_CATALOG.match(path))
      payload = TnextQuickAgentOptions.catalog(registry.catalog(match[1]))
    elsif path == "/settings/managed-prompts" && %w[GET PATCH].include?(method)
      catalog = TnextManagedPrompts.new(TnextLocalState.new(File.dirname(catalog_path)))
      body = object(client, request) if method == "PATCH"
      payload = { "managed_prompts" => body ? catalog.save(body["prompts"], body["revision"]) : catalog.settings }
    elsif path == "/settings/display-time-zone" && method == "PATCH"
      body = object(client, request)
      raise ArgumentError, "Choose a time zone." unless body.key?("time_zone")

      payload = { "time_zone" => TnextDisplayTime.save(File.dirname(catalog_path), body["time_zone"]) }
    elsif path == STYLE_SETTINGS && %w[GET PATCH PUT DELETE].include?(method)
      return serve_response_style(client, request, catalog_path)
    elsif path == QUICK_SETTINGS && method == "GET"
      payload = { "quick_agent" => quick_settings(catalog_path) }
    elsif path == QUICK_SETTINGS && %w[PATCH PUT].include?(method)
      body = object(client, request)
      key = body["default_project_key"]
      unless body.key?("default_project_key") && (key.nil? || key.is_a?(String))
        raise TnextProjects::RequestError.new("Default project must be a project key or blank")
      end

      payload = { "quick_agent" => save_default(catalog_path, key, body["revision"]) }
    elsif method == "POST" && path == "/setup/welcome"
      object(client, request)
      TnextHost.write_json(client, 201, { "project" => TnextWelcome.create(catalog_path) })
      return true
    elsif method == "POST" && path == "/setup/harnesses/refresh"
      object(client, request)
      registry.refresh
      payload = setup_response(catalog_path, registry, settings, true)
    elsif (match = HARNESS_UPDATE.match(path)) &&
          (match[2] == "auth-check" ? method == "POST" : %w[PATCH PUT].include?(method))
      body = object(client, request)
      if match[2] == "auth-check"
        registry.check_auth(match[1])
      else
        registry.update_catalog(match[1], body)
      end
      payload = setup_response(catalog_path, registry, settings, true)
    else
      return false
    end

    TnextHost.write_json(client, 200, payload)
    true
  rescue TnextManagedPrompts::Conflict => error
    TnextHost.write_json(client, 409, { "error" => error.message })
    true
  rescue ArgumentError => error
    TnextHost.write_json(client, 400, { "error" => error.message })
    true
  rescue TnextProjects::RequestError => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue TnextHarnessRegistry::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue SystemCallError, IOError
    TnextHost.write_json(client, 503, { "error" => "Could not access setup. Try again." })
    true
  end

  def self.serve_response_style(client, request, catalog_path)
    style = TnextResponseStyle.new(File.dirname(catalog_path))
    data = case request.method
    when "GET" then style.settings
    when "DELETE" then style.remove(object(client, request)["revision"])
    else
      body = object(client, request)
      style.save(body["content"], body["revision"])
    end
    TnextHost.write_json(client, 200, { "response_style" => data })
    true
  rescue TnextResponseStyle::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  end

  def self.object(client, request)
    body = TnextHost.read_json_body(client, request)
    raise TnextHost::RequestError.new(400) unless body.is_a?(Hash)

    body
  end

  def self.setup_response(catalog_path, registry, settings, detailed)
    connection = settings.summary.fetch("setup")
    { "setup" => connection.merge(setup(catalog_path, registry, detailed))
      .merge("schema" => settings.schema_readiness, "tools" => detailed ? registry.tools : []) }
  end

  def self.setup(catalog_path, registry, detailed)
    state = TnextProjectCatalog.read_state(catalog_path)
    projects = TnextProjectCatalog.visible_projects(state)
    onboarding = TnextWelcome.payload(state["projects"].empty?)
    {
      "counts" => { "projects" => projects.length, "hidden_projects" => state["projects"].length - projects.length },
      "onboarding" => onboarding,
      "harnesses" => detailed || projects.empty? ? registry.profiles(detailed) : [],
      "config" => { "loaded" => true, "path" => catalog_path, "quick_agent_settings" => quick_settings(catalog_path) }
    }
  end

  def self.eligible_projects(state)
    TnextProjectCatalog.visible_projects(state).select do |project|
      path = project["path"]
      !path.include?("\0") && File.directory?(path) && File.readable?(path)
    end
  end

  def self.quick_settings(catalog_path, state = TnextProjectCatalog.read_state(catalog_path))
    saved = TnextProjectCatalog.quick_agent_default(state)
    projects = eligible_projects(state)
    chosen = projects.find { |project| project["key"] == saved } || projects.first
    choices = projects.sort_by { |project| [project["name"].downcase, project["key"]] }.map do |project|
      { "key" => project["key"], "name" => project["name"] }
    end
    { "revision" => Digest::SHA256.hexdigest(JSON.generate(saved)),
      "default_project_key" => saved, "effective_project_key" => chosen && chosen["key"], "projects" => choices }
  end

  def self.save_default(catalog_path, key, revision)
    TnextProjectCatalog.transaction(catalog_path) do
      key = key.to_s.strip
      state = TnextProjectCatalog.read_state(catalog_path)
      unless revision == quick_settings(catalog_path, state)["revision"]
        raise TnextProjects::RequestError.new("Settings changed. Reload saved settings to keep your draft.", 409)
      end
      if !key.empty? && !eligible_projects(state).any? { |project| project["key"] == key }
        raise TnextProjects::RequestError.new("Choose a visible project with an available workspace")
      end

      config = state["quick_agent"]
      config = {} unless config.is_a?(Hash)
      state["quick_agent"] = config.merge("default_project_key" => key.empty? ? nil : key)
      TnextProjects.save_catalog(catalog_path, state)
      quick_settings(catalog_path, state)
    end
  end
end
