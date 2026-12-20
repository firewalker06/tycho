# frozen_string_literal: true

require_relative "projects"
require_relative "workspace_files"
require_relative "workspace_views"

module TnextWorkspaceRoutes
  ROUTE = /\A\/projects\/([^\/]+)\/workspace(?:\/(search|preview|image|file|view))?\z/
  NO_STORE = "Cache-Control: no-store\r\n"
  IMAGE_HEADERS = NO_STORE + "X-Content-Type-Options: nosniff\r\n" \
    "Content-Security-Policy: sandbox; default-src 'none'; style-src 'unsafe-inline'\r\n"
  BODY_LIMIT = TnextWorkspaceFiles::TEXT_LIMIT * 6 + 32_768

  def self.dispatch(client, request, catalog_path)
    match = ROUTE.match(request.path)
    return false unless match

    action = match[2].to_s
    write = action == "file" && ["PUT", "DELETE"].include?(request.method)
    if !write && (request.method != "GET" || action == "file")
      TnextHost.write_error(client, 404, request.method == "HEAD")
      return true
    end

    key = decode(match[1], false)
    project = TnextProjects.find(catalog_path, key)
    unless project
      raise TnextWorkspaceFiles::Error.new(404, "project_not_found", "Project not found")
    end

    if write
      body = TnextHost.read_json_body(client, request, BODY_LIMIT)
      deleting = request.method == "DELETE"
      unless body.is_a?(Hash) && body["path"].is_a?(String) && body["version"].is_a?(String) &&
          body["version"].match?(/\A[0-9a-f]{64}\z/) && (deleting || body["content"].is_a?(String))
        raise TnextHost::RequestError.new(400)
      end

      result = mutate(catalog_path, project, body, deleting)
      json(client, 200, { (deleting ? "deleted" : "preview") => result })
    else
      read(client, project, action, query_params(request.query))
    end
    true
  rescue TnextWorkspaceFiles::Error => error
    write_error(client, error)
  rescue SystemCallError, IOError => error
    write_error(client, TnextWorkspaceFiles.status_error(error))
  end

  def self.mutate(catalog_path, project, body, deleting)
    # All equivalent project roots in this state directory use one lock.
    lock = File.open(File.join(File.dirname(catalog_path), "workspace.lock"), File::RDWR | File::CREAT, 0o600)
    raise IOError unless lock.flock(File::LOCK_EX)

    files = TnextWorkspaceFiles.new(project["path"])
    files.mutate(body["path"], body["version"], body["content"], deleting)
  ensure
    lock.close if lock
  end

  def self.read(client, project, action, params)
    if action == "view"
      if [params["path"], params["file"]].any? { |value| value && value.bytesize > TnextWorkspaceFiles::PATH_LIMIT }
        raise TnextHost::RequestError.new(400)
      end

      html = TnextWorkspaceViews.new(project, params).render
      TnextHost.write_response(client, 200, TnextHost::HTML, html, false, NO_STORE)
      return
    end

    files = TnextWorkspaceFiles.new(project["path"])
    path = params["path"]
    offset = params["offset"]
    limit = params["limit"]
    case action
    when "image"
      mime, content = files.image(path)
      TnextHost.write_response(client, 200, mime, content, false, IMAGE_HEADERS)
    when "preview"
      json(client, 200, { "preview" => files.preview(path) })
    when "search"
      json(client, 200, { "workspace" => files.search(params["query"], offset, limit) })
    else
      json(client, 200, { "workspace" => files.list(path, offset, limit) })
    end
  end

  def self.query_params(query)
    params = {}
    query.split("&").each do |pair|
      key, value = pair.split("=", 2)
      params[decode(key.to_s, true)] = decode(value.to_s, true)
    end
    params
  end

  def self.decode(value, form)
    decoded = URI.decode_www_form_component(form ? value : value.gsub("+", "%2B"))
    raise TnextHost::RequestError.new(400) unless decoded.valid_encoding?

    decoded
  rescue ArgumentError
    raise TnextHost::RequestError.new(400)
  end

  def self.json(client, status, data)
    TnextHost.write_response(client, status, TnextHost::JSON_TYPE, JSON.generate(data), false, NO_STORE)
  end

  def self.write_error(client, error)
    json(client, error.status, { "error" => error.message, "details" => { "code" => error.code } })
    true
  end
end
