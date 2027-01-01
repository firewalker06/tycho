# frozen_string_literal: true

require_relative "connected_servers"
require_relative "server_lifecycle"
require_relative "original_peer_views"
require_relative "quick_agent_options"
require_relative "focus_routes"
require_relative "agent_lifecycle_views"

module TnextConnectedServerRoutes
  OWNER = %r{\A/servers/([a-z0-9][a-z0-9-]{0,79})(/.*)?\z}
  ROOTS = %w[agents projects attachments activity appearance].freeze
  METHODS = %w[GET HEAD POST PUT PATCH DELETE].freeze
  FRAGMENT = %r{\A/ui/fragments/(?:agents/[^/]+(?:/(?:edit|clone|archive))?|attachments/[^/]+|projects/[^/]+/(?:metadata|diff|edit))\z}
  ARCHIVE_FRAGMENT = %r{\A/ui/fragments/agents/([^/]+)/archive\z}
  FOCUS_FRAGMENT = %r{\A/ui/fragments/agents/([^/]+)/focus\z}
  WORKSPACE_VIEW = %r{\A/projects/[^/]+/workspace/view\z}
  PEER_OPTIONS = %r{\A/(?:quick-agent/options|harnesses/[a-z0-9_-]+/catalog)\z}
  SAFE_TYPE = %r{\A(?:application/(?:json|octet-stream)|text/(?:plain|html)|image/[a-zA-Z0-9.+-]+)(?:; charset=utf-8)?\z}i
  HEADERS = "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n" \
            "Content-Security-Policy: sandbox; default-src 'none'\r\n"

  def self.dispatch(client, request, peers, lifecycle, catalog_path, runs)
    method = request.method
    path = request.path
    if method == "GET" && path == "/servers"
      write_json(client, 200, { "servers" => peers.metadata })
    elsif method == "GET" && path == "/server/credentials"
      write_json(client, 200, { "servers" => peers.credential_statuses })
    elsif method == "GET" && ["/resources", "/activity", "/servers/resources", "/servers/activity"].include?(path)
      catalog = TnextAgentCatalog.new(catalog_path, runs)
      write_json(client, 200, catalog_response(path, peers, lifecycle, catalog))
    elsif method == "POST" && ["/server/restart", "/update"].include?(path)
      instance = optional_fields(client, request)["instance"] if path == "/server/restart"
      write_json(client, 202, lifecycle.request(path.split("/").last, instance), "Clear-Site-Data: \"cache\"\r\n")
    elsif method == "POST" && path == "/servers"
      peer = peers.add(fields(client, request))
      write_json(client, 201, { "server" => peer, "servers" => peers.metadata })
    elsif method == "POST" && path == "/servers/resources/refresh"
      body = optional_fields(client, request)
      tokens = body["tokens"]
      peers.refresh(nil, tokens.is_a?(Hash) ? tokens : {})
      write_json(client, 202, { "accepted" => true })
    elsif (match = OWNER.match(path))
      owned(client, request, peers, match[1], match[2].to_s, runs.harnesses)
    else
      return false
    end
    true
  rescue TnextConnectedServers::Error => error
    write_json(client, error.status, { "error" => error.message }, "", method == "HEAD")
    true
  rescue JSON::ParserError, SystemCallError, IOError
    write_json(client, 503, { "error" => "Could not read or save connected servers." })
    true
  end

  def self.catalog_response(path, peers, lifecycle, catalog)
    agents = catalog.agents.map { |agent| agent.slice(*TnextConnectedServers::AGENT_FIELDS) }
    local = { "projects" => catalog.projects, "agents" => agents }
    case path
    when "/resources"
      resources = catalog.agents.map { |agent| agent.slice(*TnextConnectedServers::AGENT_FIELDS, "delegation") }
      return local.merge("schema_version" => 1, "server" => lifecycle.metadata, "agents" => resources, "archive_sort" => true)
    when "/activity"
      activity = { "schema_version" => 1, "ready" => true,
                   "unread_count" => agents.count { |agent| agent["unread"] }, "agents" => agents }
      return activity.merge("revision" => Digest::SHA256.hexdigest(JSON.generate(activity)))
    end

    resources = peers.resources(local)
    return resources if path == "/servers/resources"

    servers = resources["servers"].map do |server|
      server.slice("key", "name", "icon", "local", "status", "stale", "agents")
            .merge("ready" => server["local"] || server["status"] == "online" || server["stale"])
    end
    activity = { "schema_version" => 1, "servers" => servers,
                 "unread_count" => servers.sum { |server| server["agents"].count { |agent| agent["unread"] } } }
    activity.merge("revision" => Digest::SHA256.hexdigest(JSON.generate(activity)))
  end

  def self.owned(client, request, peers, key, path, harnesses)
    action = [request.method, path]
    supplied = request.headers.fetch("x-tycho-remote-server-token", "")
    case action
    when ["PATCH", ""]
      peer = peers.edit(key, fields(client, request))
      write_json(client, 200, { "server" => peer, "servers" => peers.metadata })
    when ["DELETE", ""]
      peers.remove(key)
      write_json(client, 200, { "servers" => peers.metadata })
    when ["POST", "/credentials"]
      peer = peers.replace_token(key, fields(client, request)["token"])
      write_json(client, 200, { "server" => peer, "servers" => peers.metadata })
    when ["GET", "/credentials"]
      write_json(client, 200, { "server" => peers.credential_status(key) })
    when ["DELETE", "/credentials"]
      write_json(client, 200, peers.remove_credential(key))
    when ["POST", "/credentials/verify"]
      write_json(client, 200, { "verified" => true, "server" => peers.verify_credential(key) })
    when ["DELETE", "/resources"]
      peers.forget(key)
      write_json(client, 200, { "servers" => peers.metadata })
    when ["POST", "/resources/refresh"]
      peers.refresh(key, { key => supplied })
      write_json(client, 202, { "accepted" => true })
    when ["POST", "/update"]
      write_json(client, 202, peers.update(key, supplied))
    when ["POST", "/ui/fragments/agents/archive-preview"]
      write_json(client, 200, archive_preview(peers, key, fields(client, request), supplied))
    else
      path = path.delete_prefix("/proxy") if path.start_with?("/proxy/")
      forward(client, request, peers, key, path, supplied, harnesses)
    end
  end

  def self.forward(client, request, peers, key, path, supplied, harnesses)
    method = request.method
    parts = path.split("/")
    focus = method == "GET" && FOCUS_FRAGMENT.match(path)
    fragment = method == "GET" && (focus || FRAGMENT.match?(path) || WORKSPACE_VIEW.match?(path))
    allowed_read = method == "GET" && PEER_OPTIONS.match?(path)
    unless METHODS.include?(method) && (ROOTS.include?(parts[1]) || fragment || allowed_read) &&
           parts.drop(1).all? { |part| safe_segment?(part) }
      return write_json(client, 404, { "error" => "The peer resource route is unavailable." }, "", method == "HEAD")
    end

    operation = method == "PUT" && TnextFocusRoutes::OPERATION.match(path)
    return forward_focus_operation(client, request, peers, key, path, supplied, harnesses, operation[1]) if operation

    if fragment && !peers.native_fragments?(key)
      view = TnextOriginalPeerViews.new(peers, key, supplied, harnesses)
      scoped = "X-Tycho-Owner-Scoped: 1\r\n"
      if focus
        return write_json(client, 200, view.focus_document(focus[1]), scoped)
      end

      if (archive = ARCHIVE_FRAGMENT.match(path))
        html = view.archive_fragment(archive[1]) { |agent_key| archive_candidates(peers, key, [agent_key], supplied) }
        return TnextHost.write_response(client, 200, TnextHost::HTML, html, false, HEADERS)
      end

      html = view.render(path, TnextHost.query_params(request.query))
      unless html
        return write_json(client, 404, { "error" => "This action is unavailable for an original peer." })
      end
      TnextHost.write_response(client, 200, TnextHost::HTML, html, false, HEADERS + scoped)
      return
    end

    writing = %w[POST PUT PATCH DELETE].include?(method)
    body = if writing && (request.headers["transfer-encoding"] || ![nil, "0"].include?(request.headers["content-length"]))
             TnextHost.read_body(client, request, TnextHost::MESSAGE_BODY_LIMIT)
           else
             ""
           end
    validate_archive_body(body) if method == "POST" && ["/agents/archive", "/agents/archive/preview"].include?(path)
    accept = request.headers.fetch("accept", "")
    accept = "application/json" unless ["text/html", "image/*"].include?(accept)
    response = peers.forward(key, method, path, request.query, accept, body, supplied)
    status = response.status
    if focus && status == 200 && !response.json["groups"].is_a?(Array)
      view = TnextOriginalPeerViews.new(peers, key, supplied, harnesses)
      return write_json(client, 200, view.focus_document(focus[1]), "X-Tycho-Owner-Scoped: 1\r\n")
    end
    if status >= 300
      payload = response.json
      payload = { "error" => "The peer returned HTTP #{status}." } unless payload["error"].is_a?(String)
      return write_json(client, status.between?(400, 599) ? status : 502, payload, "", method == "HEAD")
    end

    if allowed_read
      payload = path == "/quick-agent/options" ? TnextQuickAgentOptions.prepare(response.json, peer: true) :
        TnextQuickAgentOptions.catalog(response.json)
      return write_json(client, status, payload)
    end

    type = response.type.match?(SAFE_TYPE) ? response.type : "application/octet-stream"
    TnextHost.write_response(client, status, type, response.body, method == "HEAD", HEADERS)
  end

  def self.forward_focus_operation(client, request, peers, key, path, supplied, harnesses, segment)
    body = fields(client, request)
    if peers.native_fragments?(key)
      response = peers.forward(key, "PUT", path, "", "application/json", JSON.generate(body), supplied)
      # Older rebuilt peers can render fragments and only accept document writes.
      unless response.status == 404
        return write_json(client, response.status.between?(200, 599) ? response.status : 502, response.json)
      end
    end

    view = TnextOriginalPeerViews.new(peers, key, supplied, harnesses)
    write_json(client, 200, view.apply_focus_operation(segment, body), "X-Tycho-Owner-Scoped: 1\r\n")
  rescue TnextFocusOperation::Conflict => error
    write_json(client, 409, { "error" => error.message })
  rescue TnextFocusOperation::Invalid => error
    write_json(client, 422, { "error" => error.message })
  end

  def self.validate_archive_body(body)
    archive_keys(JSON.parse(body))
  rescue JSON::ParserError
    raise TnextConnectedServers::Error.new(400, "Enter a valid archive request.")
  end

  def self.archive_keys(body)
    keys = body["keys"] if body.is_a?(Hash)
    unless keys.is_a?(Array) && !keys.empty? && keys.all? { |key| key.is_a?(String) && safe_segment?(key) }
      raise TnextConnectedServers::Error.new(400, "Send raw agent keys for the selected server.")
    end

    keys.uniq
  end

  def self.archive_preview(peers, owner, body, supplied)
    keys = archive_keys(body)
    preview = archive_candidates(peers, owner, keys, supplied)
    server = peers.metadata.find { |item| item["key"] == owner }
    preview["html"] = TnextAgentLifecycleViews.preview(preview, "bulk", server && server["name"])
    preview
  end

  def self.archive_candidates(peers, owner, keys, supplied)
    server = peers.metadata.find { |item| item["key"] == owner }
    unless server && server["status"] == "online"
      raise TnextConnectedServers::Error.new(502, "The selected server is unavailable.")
    end

    reply = peers.forward(owner, "POST", "/agents/archive/preview", "", "application/json", JSON.generate("keys" => keys), supplied)
    data = reply.json
    if reply.status != 200
      status = reply.status.between?(400, 599) ? reply.status : 502
      raise TnextConnectedServers::Error.new(status, data["error"] || "The peer could not prepare the archive.")
    end

    agents = data["agents"]
    scope = data["scope"]
    unless agents.is_a?(Array) && agents.all? { |agent| archive_candidate?(agent) } && scope.is_a?(Hash) &&
           same_archive_keys?(scope["root_keys"], keys) &&
           same_archive_keys?(scope["member_keys"], agents.map { |agent| agent["key"] }) &&
           (keys - scope["member_keys"]).empty?
      raise TnextConnectedServers::Error.new(502, "The peer returned an invalid archive scope.")
    end

    { "agents" => agents.map do |agent|
      candidate = agent.slice("key", "name", "archive_work_token", "running", "latest_inquiry", "suspended_inquiry", "answer_saved")
      candidate["prompt_queue"] = { "pending_count" => agent["prompt_queue"].is_a?(Hash) ? agent["prompt_queue"]["pending_count"].to_i : 0 }
      parent = agent["delegation"].is_a?(Hash) ? agent["delegation"]["parent"] : nil
      parent_key = parent["agent_key"] || parent["key"] if parent.is_a?(Hash)
      candidate["delegation"] = { "parent" => { "key" => parent_key } } if parent_key.is_a?(String)
      candidate
    end, "scope" => scope.slice("root_keys", "member_keys") }
  end

  def self.same_archive_keys?(value, expected)
    value.is_a?(Array) && value.all? { |key| key.is_a?(String) } &&
      value.uniq.length == value.length && value.sort == expected.sort
  end

  def self.archive_candidate?(agent)
    agent.is_a?(Hash) && agent["key"].is_a?(String) && safe_segment?(agent["key"]) &&
      agent["archive_work_token"].is_a?(String) && !agent["archive_work_token"].empty? && agent["archived"] != true
  end

  def self.quick_projects(peers)
    snapshot = peers.resources({ "agents" => [], "projects" => [] })
    snapshot["servers"].drop(1).flat_map do |server|
      next [] unless server["status"] == "online"

      server["projects"].map do |project|
        project.merge("key" => "#{server['key']}/#{project['key']}", "resource_key" => project["key"],
                      "server_key" => server["key"], "server_name" => server["name"])
      end
    end
  end

  def self.safe_segment?(part)
    decoded = TnextProjectRoutes.decode(part)
    !decoded.empty? && decoded != "." && decoded != ".." && !decoded.match?(/[\/\\%\x00-\x20\x7f]/)
  end

  def self.optional_fields(client, request)
    return {} if !request.headers["transfer-encoding"] && [nil, "0"].include?(request.headers["content-length"])

    fields(client, request)
  end

  def self.fields(client, request)
    fields = TnextHost.read_json_body(client, request, 16_384)
    raise TnextHost::RequestError.new(400) unless fields.is_a?(Hash)

    fields
  end

  def self.write_json(client, status, data, headers = "", head_only = false)
    TnextHost.write_response(client, status, TnextHost::JSON_TYPE, JSON.generate(data), head_only, HEADERS + headers)
  end
end
