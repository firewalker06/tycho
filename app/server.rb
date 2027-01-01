#!/usr/bin/env ruby
# frozen_string_literal: true

require "digest"
require "socket"
require "uri"

require_relative "agent_runs"
require_relative "conversation_search" # Unused by any route yet; required only so the Spinel-compiled host includes this optional full-text search prototype (see docs/LOCAL_STATE.md).
require_relative "pi_rpc_worker"
require_relative "project_catalog"
require_relative "remote_ui"
require_relative "project_routes"
require_relative "project_visibility"
require_relative "memory_handoff_routes"
require_relative "project_deletion"
require_relative "result_views"
require_relative "settings_view"
require_relative "setup_routes"
require_relative "agent_ledger"
require_relative "now_view"
require_relative "agent_lifecycle_views"
require_relative "agent_switcher_view"
require_relative "schedule_routes"
require_relative "schedule_daemon"
require_relative "workspace_routes"
require_relative "attachment_routes"
require_relative "skill_routes"
require_relative "focus_routes"
require_relative "connected_server_routes"
require_relative "archive_review"
require_relative "live_updates"
require_relative "remote_address"
require_relative "review_routes"
require_relative "backdrop_library"
require_relative "push_routes"
require_relative "cli"

module TnextHost
  HTML = "text/html; charset=utf-8"
  JSON_TYPE = "application/json"
  HEADER_LIMIT = 64 * 1024
  HEADER_TIMEOUT = 2.0
  BODY_LIMIT = 512 * 1024
  MESSAGE_BODY_LIMIT = BODY_LIMIT + ((TnextMessageAttachments::MAX_TOTAL_BYTES + 2) / 3) * 4 + 4 * TnextMessageAttachments::MAX_FILES
  BODY_TIMEOUT = 2.0
  DISCARD_BODY_TIMEOUT = 0.1
  RESPONSE_TIMEOUT = 2.0
  STATUS = {
    200 => "OK", 201 => "Created", 202 => "Accepted", 204 => "No Content", 400 => "Bad Request", 401 => "Unauthorized", 404 => "Not Found",
    403 => "Forbidden", 406 => "Not Acceptable", 408 => "Request Timeout", 409 => "Conflict", 413 => "Content Too Large",
    415 => "Unsupported Media Type", 422 => "Unprocessable Content", 424 => "Failed Dependency",
    429 => "Too Many Requests", 500 => "Internal Server Error", 502 => "Bad Gateway", 503 => "Service Unavailable", 504 => "Gateway Timeout"
  }.freeze

  Request = Struct.new(:method, :path, :headers, :body_prefix, :query)

  class RequestError < StandardError
    attr_reader :status

    def initialize(status)
      @status = status
      super(STATUS.fetch(status))
    end
  end

  def self.run(state_dir, port, token_file, codex_path, ready_path = nil)
    abort "TYCHO_PORT must be an integer between 0 and 65535" unless TnextRuntimeConfig.valid_port?(port)

    path = File.join(state_dir, "catalog.json")
    token = TnextRuntimeConfig.token(state_dir, token_file)
    digest = token.empty? ? "" : Digest::SHA256.digest(token)
    state = TnextLocalState.new(state_dir)
    state.prepare
    command = worker_command
    runs = TnextAgentRuns.new(state_dir, codex_path, command)
    runs.result_schema.prepare
    daemon = TnextScheduleDaemon.new(state_dir, command)
    daemon.recover_logs
    schedules = TnextScheduleStore.new(state_dir, runs, daemon, ENV["TYCHO_SCHEDULE_CLOCK_FILE"].to_s)
    deletions = TnextProjectDeletion.new(path, runs, schedules, command)
    address = TnextRemoteAddress.new(port.to_i, !digest.empty?)
    server = TCPServer.new(address.host, port.to_i)
    address.listening(server.addr)
    lifecycle = TnextServerLifecycle.new(command, ENV["TYCHO_ALLOW_RESTART"] == "1",
                                         ENV["TYCHO_UPDATER"].to_s, ENV["TYCHO_VERSION"].to_s)
    state.write("runtime", "database", state.database_diagnostics.merge("instance" => lifecycle.metadata.fetch("instance")))
    peers = TnextConnectedServers.new(state_dir, address.server_origin, lifecycle)
    archive_review = TnextArchiveReview.new(path, runs, peers, schedules)
    review_store = TnextReviewStore.new(state_dir)
    review = TnextReviewRoutes.new(path, runs, review_store)
    settings = TnextSettingsView.new(address, path, runs, peers, lifecycle, schedules, review_store.provider)
    live = TnextLiveUpdates.new(address, state_dir)
    push = TnextPush.new(state_dir, runs, path)
    Signal.trap("HUP") { runs.hooks.reload } if Signal.list.key?("HUP")
    runs.hooks.sync_catalog
    runs.resume_pending
    begin
      schedules.recover_dispatches(TnextProjectCatalog.work_projects(path))
    rescue TnextProjectCatalog::InvalidData, TnextScheduleStore::Error
      # Leave incomplete dispatches available for recovery when state is readable.
    end
    warning = address.warning
    access = digest.empty? && !warning ? "anonymous loopback" : address.auth_status
    message = "Tycho Next listening on #{address.server_origin}\nAccess: #{access}\nRemote UI available at #{address.ui_url}"
    if RUBY_ENGINE == "ruby"
      seconds = ENV.delete("TYCHO_PROFILE_SECONDS")
      if seconds && seconds != "0"
        require_relative "server_profiler"
        TnextServerProfiler.start(state_dir, seconds)
      end
    end
    puts message
    puts "Server PID: #{Process.pid}"
    warn warning if warning
    $stdout.flush
    TnextAgentRunPlatform.replace(ready_path, [message, warning].compact.join("\n")) if ready_path
    next_queue_check = 0
    next_push_check = 0
    loop do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if now >= next_queue_check
        check_queues(runs, schedules, path)
        next_queue_check = now + 0.25
      end
      if now >= next_push_check
        push.poll
        next_push_check = now + 2
      end
      peers.tick
      client = live.wait(server)
      serve(client, path, digest, runs, settings, schedules, peers, lifecycle, live, review, deletions, push, archive_review) if client
      if lifecycle.pending
        bound_port = server.addr[1]
        server.close
        lifecycle.replace(bound_port)
        return
      end
    end
  end

  def self.check_queues(runs, schedules, catalog_path)
    projects = TnextProjectCatalog.work_projects(catalog_path, runs.hooks)
    begin
      schedules.recover_context(projects)
    rescue TnextScheduleStore::Error
      # Existing agent queues remain available while schedule storage recovers.
    end
    runs.dispatch_ready_queues(projects)
  rescue TnextProjectCatalog::InvalidData, JSON::ParserError, SystemCallError, IOError
    # Retain accepted work when private state is temporarily unavailable.
    nil
  end

  def self.native_entry
    # A PATH launch can leave only the program name in $0.
    entry = $0
    entry = entry.tr("\\", "/") if TnextProcessGroup.windows?
    return File.realpath(entry) unless File.basename(entry) == entry

    ENV["PATH"].to_s.split(File::PATH_SEPARATOR).each do |directory|
      next if directory.empty?

      directory = directory.tr("\\", "/") if TnextProcessGroup.windows?
      path = File.join(directory, entry)
      path += ".exe" if TnextProcessGroup.windows? && File.extname(path).empty?
      return File.realpath(path) if File.file?(path) && File.executable?(path)
    end
    abort "Cannot locate the Tycho executable. Run it with its full path."
  end

  def self.worker_command
    if RUBY_ENGINE == "spinel"
      [native_entry]
    else
      require "rbconfig"
      [RbConfig.ruby, File.expand_path($0)]
    end
  end

  def self.serve(client, catalog_path, digest, runs, settings, schedules, peers, lifecycle, live, review, deletions, push, archive_review)
    request = read_request(client)
    if request.path == "/live"
      upgraded = live.upgrade(client, request)
      reject_request(client, request, upgraded) unless upgraded == 101
      return
    end
    return if serve_public(client, request)

    if !authorized?(request.headers.fetch("authorization", ""), digest)
      reject_request(client, request, 401)
    elsif request.method == "POST" && request.path == "/live/ticket"
      reject_request(client, request, 403) if live.ticket(client, request) == 403
    elsif (handled = review.dispatch(client, request))
      review_owns_client = handled == :background
    else
      dispatch(client, request, catalog_path, runs, settings, schedules, peers, lifecycle, deletions, push, archive_review)
    end
  rescue RequestError => error
    write_error(client, error.status)
  rescue TnextProjectCatalog::InvalidData
    write_error(client, 500)
  rescue TnextScheduleStore::Error => error
    write_json(client, error.status, { "error" => error.message })
  rescue SystemCallError, IOError
    # The peer disconnected or stopped reading.
  ensure
    client.close unless upgraded == 101 || review_owns_client
  end

  def self.serve_public(client, request)
    return false unless request.method == "GET" || request.method == "HEAD"

    asset = TnextUI.asset(request.path)
    return false unless asset

    headers = "X-Tycho-Asset-Version: #{TnextUI.asset_version}\r\nX-Content-Type-Options: nosniff\r\n"
    head_only = request.method == "HEAD"
    body = asset[1]
    if request.path.start_with?(TnextBrowserAssets::PREFIX)
      headers += "Vary: Accept-Encoding\r\n"
      encoding = TnextBrowserAssets.preferred_encoding(request.headers["accept-encoding"])
      unless encoding
        write_response(client, 406, JSON_TYPE, JSON.generate({ "error" => STATUS.fetch(406) }),
                       head_only, headers + "Cache-Control: no-store\r\n")
        return true
      end
      headers += "Cache-Control: public, max-age=31536000, immutable\r\n"
      if encoding == "deflate"
        body = TnextBrowserAssets.compressed_script(request.path, body)
        headers += "Content-Encoding: deflate\r\n"
      end
    else
      headers += "Cache-Control: no-cache\r\n"
    end
    headers += "Service-Worker-Allowed: /\r\n" if request.path == "/service-worker.js"
    headers += "Content-Encoding: gzip\r\n" if asset[2] == "gzip"
    write_response(client, 200, asset[0], body, head_only, headers)
    true
  end

  def self.dispatch(client, request, catalog_path, runs, settings, schedules, peers, lifecycle, deletions, push, archive_review)
    return if push.dispatch(client, request)
    return if archive_review.dispatch(client, request)

    return if TnextConnectedServerRoutes.dispatch(client, request, peers, lifecycle, catalog_path, runs)
    if %w[GET POST].include?(request.method) && (deletion = TnextProjectDeletion::ROUTE.match(request.path))
      return deletions.dispatch(client, request, deletion)
    end
    return if TnextSetupRoutes.dispatch(client, request, catalog_path, runs.harnesses, settings, peers)
    return if TnextProjectVisibility.dispatch(client, request, catalog_path, runs)
    return if TnextProjectRoutes.dispatch(client, request, catalog_path, runs)
    return if TnextMemoryHandoffRoutes.dispatch(client, request, catalog_path, runs)
    return if TnextWorkspaceRoutes.dispatch(client, request, catalog_path)
    return if TnextAttachmentRoutes.dispatch(client, request, catalog_path, runs)
    return if TnextSkillRoutes.dispatch(client, request, catalog_path, runs)
    return if TnextFocusRoutes.dispatch(client, request, catalog_path, runs)
    return if TnextBackdropRoutes.dispatch(client, request, File.dirname(catalog_path))

    if request.method == "GET" && request.path == "/setup/summary"
      result = settings.summary
      result.fetch("setup")["unread_agent_count"] = push.unread_count
      write_json(client, 200, result)
    elsif request.method == "GET" && request.path == "/metrics"
      projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
      status, payload = runs.usage_metrics(projects, query_params(request.query))
      write_json(client, status, payload)
    elsif request.method == "GET" && request.path == TnextSettingsView::PATH
      write_response(client, 200, HTML, settings.render, false, "Cache-Control: no-store\r\n")
    elsif request.method == "GET" && request.path == TnextServerViews::LIST
      write_response(client, 200, HTML, TnextServerViews.list(peers.metadata), false, "Cache-Control: no-store\r\n")
    elsif request.method == "GET" && request.path == "/ui/fragments/catalog"
      write_catalog_fragment(client, query_params(request.query), catalog_path, runs, peers, schedules, request.headers["x-tycho-remote-server-token"].to_s)
    elsif request.method == "PUT" && (reading = %r{\A/agents/([^/]+)/reading\z}.match(request.path))
      body = read_json_body(client, request)
      raise RequestError.new(400) unless body.is_a?(Hash)

      projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
      status, payload = runs.acknowledge(reading[1], body["run_id"], projects)
      write_json(client, status, payload)
    elsif request.method == "POST" && request.path == "/ui/fragments/agents/archive-preview"
      write_archive_preview(client, request, catalog_path, runs)
    elsif request.method == "GET" && (lifecycle = TnextAgentLifecycleViews::ROUTE.match(request.path))
      write_lifecycle_fragment(client, lifecycle[1], lifecycle[2], catalog_path, runs)
    elsif request.method == "GET" && (fragment = TnextResultViews::ROUTE.match(request.path))
      write_agent_fragment(client, fragment[1], request.query, catalog_path, runs, schedules)
    elsif TnextAgentRuns.handles?(request.method, request.path)
      body = {}
      if %w[POST PUT PATCH DELETE].include?(request.method)
        control = %w[start stop read retry discard archive clone dismiss restore].include?(request.path.split("/").last) || request.method == "DELETE"
        bodyless = [nil, "0"].include?(request.headers["content-length"]) && !request.headers["transfer-encoding"] && request.body_prefix.empty?
        message = request.method == "POST" && request.path.match?(%r{\A/agents/[^/]+/(?:messages|prompt)/?\z})
        body = read_json_body(client, request, message ? MESSAGE_BODY_LIMIT : BODY_LIMIT) unless control && bodyless
      end
      projects = if request.method == "GET" || request.path.delete_suffix("/").end_with?("/stop")
                   TnextProjectCatalog.read(catalog_path).fetch("projects")
                 else
                   TnextProjectCatalog.work_projects(catalog_path)
                 end
      if request.method == "GET" && route = %r{\A/agents/([^/]+)(?:/conversation(?:/blocks/\d+)?)?/?\z}.match(request.path)
        projects = projects + TnextProjectCatalog.retained_archive_projects(TnextProjectCatalog.read_state(catalog_path),
          route[1] == "archived" ? nil : route[1])
      end
      query = request.path.include?("/conversation") || request.path.delete_suffix("/") == "/agents/archived" ? query_params(request.query) : {}
      status, payload = runs.dispatch(request.method, request.path, body, projects, query, schedules)
      if request.method == "POST" && (input = %r{\A/agents/([^/]+)/(?:messages|prompt|inquiries/[^/]+/answer)/?\z}.match(request.path))
        id = payload.dig("answer_receipt", "client_request_id") || payload.dig("queue_entry", "id")
        payload["resumed_schedules"] = schedules.user_schedule_resumptions(input[1], id) if id
      end
      if request.method == "GET" && status == 200 && payload["agent"] && request.path.match?(%r{\A/agents/[^/]+/?\z})
        agent = payload["agent"]
        begin
          schedule = schedules.schedule_for_agent(agent["key"], agent["project_key"])
          agent["schedule_key"] = schedule["key"] if schedule
        rescue TnextScheduleStore::Error
          # Agent history remains readable during schedule storage recovery.
        end
      end
      if status == 200 && payload["block"]
        if query["version"] && query["version"] != TnextResultViews.block_version(payload["block"])
          status, payload = 409, { "error" => "This conversation block changed. Refresh and try again." }
        else
          payload["content_html"] = TnextResultViews.block_content(payload["block"])
        end
      end
      write_json(client, status, payload)
    elsif TnextScheduleRoutes.handles?(request.method, request.path)
      bodyless = [nil, "0"].include?(request.headers["content-length"]) && !request.headers["transfer-encoding"] && request.body_prefix.empty?
      read_body = %w[POST PATCH PUT].include?(request.method) && !(bodyless && TnextScheduleRoutes.body_optional?(request))
      body = read_body ? read_json_body(client, request) : {}
      query = query_params(request.query)
      projects = TnextScheduleRoutes.needs_projects?(request, query) ? TnextProjectCatalog.work_projects(catalog_path) : []
      status, payload = TnextScheduleRoutes.dispatch(schedules, request.method, request.path, query, body, projects)
      write_json(client, status, payload)
    else
      reject_request(client, request, 404)
    end
  end

  def self.write_catalog_fragment(client, query, catalog_path, runs, peers, schedules, supplied)
    archived = query["view"] == "agents" && query["tab"] != "projects" && query["archived"] == "true"
    local = TnextAgentCatalog.new(catalog_path, runs, archive: archived)
    owned = peers.resources({ "agents" => local.agents, "projects" => local.projects })
    if archived
      archive_revision = runs.archive_revision
      servers = owned.fetch("servers")
      filter = query["server"].to_s
      restricted = servers.any? { |server| !server["local"] && !server["archive_sort"] && (filter.empty? || filter == server["key"]) }
      query = query.merge("sort" => "agent_updated_desc") if restricted
      positions = TnextAgentLedger.archive_positions(servers, query)
      if positions.key?("local")
        projects = local.projects + TnextProjectCatalog.retained_archive_projects(TnextProjectCatalog.read_state(catalog_path))
        offset = positions.fetch("local")
        size = TnextConnectedServers::ARCHIVE_PAGE_SIZE
        page = runs.archive_page(projects, query.merge("page" => offset / size + 1, "per_page" => size, "include_total" => "false"))
        owned.fetch("servers").first.merge!("archived_agents" => page.fetch("agents").drop(offset % size),
                                            "archive_projects" => projects,
                                            "archive_more" => !page.dig("pagination", "next_page").nil?)
      end
      owned = peers.include_archives(owned, query["server"].to_s, query, positions, supplied)
    end
    catalog = TnextOwnedCatalog.new(owned)
    if query["view"] == "projects"
      payload = { "projects" => catalog.projects }
      payload["hidden_count"] = local.hidden_count if query["include"] == "hidden_count"
      write_json(client, 200, payload)
      return
    end
    if query["view"] == "switcher"
      schedule_rows = []
      begin
        schedule_rows = schedules.agent_roles unless query["summary"] == "1"
      rescue TnextScheduleStore::Error
        schedule_rows = []
      end
      write_json(client, 200, TnextAgentSwitcherView.new(catalog, query, schedule_rows).render)
      return
    end
    ledger = TnextAgentLedger.new(catalog, query["sort"], query["q"], archived, query["page"], query["server"])
    payload = case query["view"]
    when "now"
      begin
        schedule_rows = schedules.list.first
      rescue TnextScheduleStore::Error
        schedule_rows = []
      end
      TnextNowView.new(catalog, schedule_rows).render
    when "agents" then query["tab"] == "projects" ? ledger.directory_view : ledger.agents_view
    when "project" then ledger.project_view(query["key"])
    else raise RequestError.new(400)
    end
    if archived
      ledger.paginate_archive(payload, positions)
      payload["archive_revision"] = archive_revision
      payload["results"] += " · Newest first" if restricted
    end
    payload["project_overview"] = TnextCatalogViews.project_overview(payload["project"]) if payload["project"]
    servers = catalog.servers
    write_json(client, 200, payload.merge("projects" => catalog.projects, "servers" => servers,
                                         "server_options" => TnextCatalogViews.server_options(servers)))
  rescue JSON::ParserError, SystemCallError, IOError
    write_json(client, 503, { "error" => "Could not read agent activity. Try again." })
  end

  def self.write_archive_preview(client, request, catalog_path, runs)
    body = read_json_body(client, request)
    projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
    payload = runs.lifecycle_preview(body, projects)
    payload["html"] = TnextAgentLifecycleViews.preview(payload, body["mode"])
    write_json(client, 200, payload)
  rescue TnextAgentRuns::RequestError => error
    write_json(client, error.status, { "error" => error.message })
  rescue JSON::ParserError, SystemCallError, IOError
    write_json(client, 503, { "error" => "Cannot prepare the archive preview. Try again." })
  end

  def self.write_lifecycle_fragment(client, key, mode, catalog_path, runs)
    projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
    agent, preview, templates = runs.lifecycle_view(key, mode, projects)
    html = TnextAgentLifecycleViews.render(agent, mode, preview, runs.harnesses, templates)
    write_response(client, 200, HTML, html, false, "Cache-Control: no-store\r\n")
  rescue TnextAgentRuns::RequestError, TnextHarnessRegistry::Error => error
    write_json(client, error.status, { "error" => error.message })
  rescue JSON::ParserError, SystemCallError, IOError
    write_json(client, 503, { "error" => "Cannot load this agent. Try again." })
  end

  def self.write_agent_fragment(client, segment, query, catalog_path, runs, schedules)
    params = query_params(query)
    projects = TnextProjectCatalog.read(catalog_path).fetch("projects")
    if params.key?("attachment")
      TnextAttachmentRoutes.write_fragment(client, "GET", params["attachment"], projects, runs, segment, params["embedded"] == "1")
      return
    end

    summary_id = params["summary"]
    status, payload = runs.result_view_data(segment, projects, :read)
    if status == 200
      if params["before"] && params["version"]
        index = params["before"].to_i
        anchor = payload[1][index] if index >= 0
        if !anchor || params["version"] != TnextResultViews.block_version(anchor)
          write_json(client, 409, { "error" => "Conversation history changed. Refresh and try again." })
          return
        end
      end
      begin
        schedule = schedules.schedule_for_agent(segment, payload[0]["project_key"])
      rescue TnextScheduleStore::Error
        schedule = nil
      end
      html = TnextResultViews.new(payload[0], payload[1], payload[2], summary_id, schedule, params["before"])
        .render(known_history_version: params["history_version"])
      write_response(client, status, HTML, html, false, "Cache-Control: no-store\r\n")
    else
      write_json(client, status, payload)
    end
  end

  def self.read_request(client)
    buffer = +"".b
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + HEADER_TIMEOUT
    boundary = nil
    until boundary
      chunk = read_chunk(client, 4096, deadline)
      raise RequestError.new(400) if chunk.empty?

      buffer << chunk
      boundary = buffer.index("\r\n\r\n")
      raise RequestError.new(413) if (boundary || buffer.bytesize - 3) > HEADER_LIMIT
    end

    lines = buffer.byteslice(0, boundary).split("\r\n")
    method, target, version, extra = lines.shift.to_s.split(" ")
    unless method && target && target.start_with?("/") && ["HTTP/1.1", "HTTP/1.0"].include?(version) && !extra
      raise RequestError.new(400)
    end

    headers = {}
    lines.each do |line|
      name, value = line.split(":", 2)
      raise RequestError.new(400) unless name && name.match?(/\A[!#$%&'*+.^_`|~0-9A-Za-z-]+\z/) && value

      name = name.downcase
      raise RequestError.new(400) if ["authorization", "content-length"].include?(name) && headers.key?(name)

      value = value.gsub(/\A[ \t]+|[ \t]+\z/, "")
      if name == "accept-encoding" && headers.key?(name)
        value = headers.fetch(name) + ", " + value
      end
      headers[name] = value
    end

    body_prefix = buffer.byteslice(boundary + 4, buffer.bytesize).to_s
    path, query = target.split("?", 2)
    Request.new(method, path, headers, body_prefix, query.to_s)
  end

  def self.request_body_size(request, limit)
    length = request.headers.fetch("content-length", "")
    if request.headers.key?("transfer-encoding") || !length.match?(/\A[0-9]+\z/)
      raise RequestError.new(400)
    end

    digits = length.sub(/\A0+/, "")
    raise RequestError.new(413) if digits.length > limit.to_s.length || digits.to_i > limit

    digits.to_i
  end

  def self.read_json_body(client, request, limit = BODY_LIMIT)
    body = read_body(client, request, limit)
    body.force_encoding(Encoding::UTF_8)
    raise RequestError.new(400) unless body.valid_encoding?

    JSON.parse(body)
  rescue JSON::ParserError
    raise RequestError.new(400)
  end

  def self.read_body(client, request, limit)
    size = request_body_size(request, limit)
    body = request.body_prefix.byteslice(0, size).to_s
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + BODY_TIMEOUT
    while body.bytesize < size
      chunk = read_chunk(client, [4096, size - body.bytesize].min, deadline)
      raise RequestError.new(400) if chunk.empty?

      body << chunk
    end
    body
  end

  def self.query_params(query)
    URI.decode_www_form(query).to_h
  rescue ArgumentError
    raise RequestError.new(400)
  end

  def self.read_chunk(client, max_bytes, deadline)
    loop do
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise RequestError.new(408) if remaining <= 0 || !IO.select([client], nil, nil, remaining)

      chunk = client.recv_nonblock(max_bytes, exception: false)
      return "" if chunk.nil?
      return chunk if chunk.is_a?(String)
    end
  end

  def self.authorized?(authorization, digest)
    return true if digest.empty?

    token = authorization.sub(/\ABearer[ \t]+/i, "")
    secure_match?(digest, Digest::SHA256.digest(token))
  end

  def self.secure_match?(expected, supplied)
    return false unless expected.bytesize == supplied.bytesize

    differences = 0
    expected.bytesize.times do |index|
      differences |= expected.getbyte(index) ^ supplied.getbyte(index)
    end
    differences == 0
  end

  def self.reject_request(client, request, status)
    discard_request_body(client, request)
    write_error(client, status, request.method == "HEAD")
  end

  def self.discard_request_body(client, request)
    return unless request.headers.key?("content-length")

    # Closing a socket with unread body bytes can reset the response.
    remaining = request_body_size(request, BODY_LIMIT) - request.body_prefix.bytesize
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DISCARD_BODY_TIMEOUT
    while remaining.positive?
      chunk = read_chunk(client, [4096, remaining].min, deadline)
      break if chunk.empty?

      remaining -= chunk.bytesize
    end
  rescue RequestError
    # Finishing the response takes priority when the body cannot be drained.
  end

  def self.write_error(client, status, head_only = false)
    message = case status
    when 400 then "Bad request"
    when 404 then "Not found"
    when 500 then "Internal server error"
    else STATUS.fetch(status)
    end
    write_json(client, status, { "error" => message }, head_only)
  end

  def self.write_json(client, status, payload, head_only = false)
    write_response(client, status, JSON_TYPE, JSON.generate(payload), head_only)
  end

  def self.write_response(client, status, type, body, head_only = false, extra_headers = "")
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + RESPONSE_TIMEOUT
    header = "HTTP/1.1 #{status} #{STATUS.fetch(status, "Peer response")}\r\n" \
             "Content-Type: #{type}\r\nContent-Length: #{body.bytesize}\r\n#{extra_headers}Connection: close\r\n\r\n"
    return unless write_bytes(client, header, deadline)

    write_bytes(client, body, deadline) unless head_only
  rescue SystemCallError, IOError
    # The peer disconnected or stopped reading.
  end

  def self.write_bytes(client, bytes, deadline)
    offset = 0
    while offset < bytes.bytesize
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return false if remaining <= 0 || !IO.select(nil, [client], nil, remaining)

      # Keep the payload binary so the socket writes past embedded NUL bytes.
      chunk = +"".b
      chunk << bytes.byteslice(offset, [64 * 1024, bytes.bytesize - offset].min)
      count = client.write_nonblock(chunk, exception: false)
      if count.is_a?(Integer)
        return false if count.zero?

        offset += count
      end
    end
    true
  end
end

state_dir = ENV["TYCHO_STATE_DIR"].to_s
codex_path = ENV["TYCHO_CODEX"].to_s
if ARGV[0] == "--web-daemon"
  TnextCLI.start_host(TnextRuntimeConfig.state_dir, TnextWebDaemon.ready_path(state_dir, ARGV.fetch(1)))
elsif ARGV[0] == "--agent-run-worker"
  TnextAgentRuns.new(state_dir, codex_path, TnextHost.worker_command).work(ARGV.fetch(1), ARGV.fetch(2), ARGV[3])
elsif ARGV[0] == "--pi-rpc-worker"
  exit TnextPiRpcWorker.run(ARGV.fetch(1), ARGV.drop(2))
elsif ARGV[0] == "--schedule-daemon"
  command = TnextHost.worker_command
  runs = TnextAgentRuns.new(state_dir, codex_path, command)
  runs.check_agent_recovery
  daemon = TnextScheduleDaemon.new(state_dir, command)
  schedules = TnextScheduleStore.new(state_dir, runs, daemon, ENV["TYCHO_SCHEDULE_CLOCK_FILE"].to_s)
  daemon.work(ARGV.fetch(1), schedules)
elsif ARGV[0] == "--project-deletion-worker"
  command = TnextHost.worker_command
  runs = TnextAgentRuns.new(state_dir, codex_path, command)
  TnextProjectDeletion.new(File.join(state_dir, "catalog.json"), runs, nil, command).work(ARGV.fetch(1), ARGV.fetch(2))
else
  exit(TnextCLI.run(ARGV) || 0)
end
