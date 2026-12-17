# frozen_string_literal: true

require "base64"
require "digest"
require "fileutils"
require "ipaddr"
require "json"
require "net/http"
require "open3"
require "thread"
require "socket"
require "uri"

require_relative "harness_registry"
require_relative "log_file_reader"
require_relative "registry"
require_relative "remote_ui"
require_relative "remote_live_stream"
require_relative "terminal_qr"
require_relative "version"
require_relative "domain/tycho_updater"
require_relative "domain/backdrop_image_store"
require_relative "domain/project"
require_relative "domain/project_git_metadata_cache"
require_relative "domain/project_workspace"
require_relative "domain/project_deletion"
require_relative "domain/attachment_normalizer"
require_relative "domain/constants"
require_relative "domain/agent_attachment_store"
require_relative "domain/agent_activity_snapshot"
require_relative "domain/agent_list_cache"
require_relative "domain/agent_chat_log"
require_relative "domain/agent_store"
require_relative "domain/agent_focus"
require_relative "domain/context_handoff"
require_relative "domain/conversation_blocks_cache"
require_relative "domain/delegation_actor"
require_relative "domain/request_timing"
require_relative "domain/serve_diagnostics"
require_relative "domain/agent_archive_store"
require_relative "domain/executable_resolver"
require_relative "domain/file_store"
require_relative "domain/file_transaction"
require_relative "domain/git_diff"
require_relative "domain/harness_catalog"
require_relative "domain/harness_auth_check"
require_relative "domain/push_notification_store"
require_relative "domain/push_subscription_store"
require_relative "domain/pull_request_diff"
require_relative "domain/pull_request_review"
require_relative "domain/pull_request_selection"
require_relative "domain/response_style_policy"
require_relative "domain/remote_credential_store"
require_relative "domain/schedule_daemon_supervisor"
require_relative "domain/scheduler"
require_relative "domain/server_identity"
require_relative "domain/skill_discovery"
require_relative "domain/skill_installer"
require_relative "domain/onboarding"
require_relative "domain/remote_project_creation"
require_relative "domain/visibility"
require_relative "domain/web_push_notifier"
require_relative "domain/agent_notification"
require_relative "domain/usage_metrics"
require_relative "domain/remote_server_control"

module HQ
  class RemoteServer
    DEFAULT_HOST = "127.0.0.1"
    DEFAULT_PORT = 7373
    AGENT_PUSH_POLL_INTERVAL = 5
    AGENT_LIST_CACHE_MAX_AGE = AGENT_PUSH_POLL_INTERVAL * 3
    MAX_CLIENT_WORKERS = 32
    CLIENT_DRAIN_TIMEOUT = 5
    CLIENT_READ_TIMEOUT = 10
    CLIENT_HEADER_TIMEOUT = 1.0
    MAX_CLIENT_CONNECTIONS_PER_ADDRESS = 24
    MAX_HEADER_BYTES = 64 * 1024
    SLOW_REQUEST_THRESHOLD_MS = 500
    ACTIVITY_AGENT_FIELDS = %i[
      key name project_key template_key scheduled schedule_key agent model reasoning_effort status running unread
      awaiting_input blocked run_count created_at started_at finished_at updated_at last_exit_code last_result summary
      context_pressure archived archived_at delegation state_revision
    ].freeze
    REMOTE_DAEMON_LOG_FILE = File.join(LOGS_DIR, "remote_server_daemon.log")
    RESTART_CACHE_RESET_HEADERS = {
      "Cache-Control" => "no-store, max-age=0, must-revalidate",
      "Clear-Site-Data" => "\"cache\"",
      "Pragma" => "no-cache",
      "Expires" => "0"
    }.freeze

    class Error < StandardError
      attr_reader :status, :details

      def initialize(message, status: 400, details: nil)
        super(message)
        @status = status
        @details = details
      end
    end

    def initialize(host: DEFAULT_HOST, port: DEFAULT_PORT, public_url: nil, startup_messages: nil,
                   restart_command: nil, token: HQ.env("REMOTE_TOKEN"), logger: HQ.logger, output: $stdout,
                   daemonize_after_startup: false, daemon_log_path: REMOTE_DAEMON_LOG_FILE, daemonizer: nil,
                   resource_catalog: nil, resource_snapshot_path: nil, agent_activity_snapshot: nil,
                   agent_list_cache: nil, project_metadata_cache: nil,
                   registry: nil, clock: -> { Time.now }, slow_request_ms: SLOW_REQUEST_THRESHOLD_MS,
                   header_timeout: HQ.env("REMOTE_HEADER_TIMEOUT", CLIENT_HEADER_TIMEOUT),
                   connections_per_address: HQ.env("REMOTE_CONNECTIONS_PER_ADDRESS", MAX_CLIENT_CONNECTIONS_PER_ADDRESS))
      @host = host.to_s.empty? ? DEFAULT_HOST : host.to_s
      @port = port.to_i.positive? ? port.to_i : DEFAULT_PORT
      @public_url = public_url.to_s
      @startup_messages = Array(startup_messages).map(&:to_s).reject(&:empty?)
      @restart_command = Array(restart_command).map(&:to_s).reject(&:empty?)
      @token = token.to_s
      @logger = logger
      @output = output
      @daemonize_after_startup = daemonize_after_startup ? true : false
      @daemon_log_path = daemon_log_path.to_s.empty? ? REMOTE_DAEMON_LOG_FILE : daemon_log_path.to_s
      @daemonizer = daemonizer
      @resource_catalog = resource_catalog || RemoteResourceCatalog.new(snapshot_path: resource_snapshot_path)
      @agent_activity_snapshot = agent_activity_snapshot || AgentActivitySnapshot.new
      @conversation_blocks_cache = ConversationBlocksCache.new
      @agent_list_cache = agent_list_cache || AgentListCache.new(max_age: AGENT_LIST_CACHE_MAX_AGE)
      @project_metadata_cache = project_metadata_cache || ProjectGitMetadataCache.new
      @registry = registry
      @clock = clock
      @serve_diagnostics = ServeDiagnostics.new
      @client_header_timeout = Float(header_timeout)
      unless @client_header_timeout.finite? && @client_header_timeout.positive?
        raise ArgumentError, "TYCHO_REMOTE_HEADER_TIMEOUT must be a finite positive number of seconds"
      end
      @connections_per_address = Integer(connections_per_address.to_s, 10)
      unless @connections_per_address.between?(1, MAX_CLIENT_WORKERS - 1)
        raise ArgumentError, "TYCHO_REMOTE_CONNECTIONS_PER_ADDRESS must be between 1 and #{MAX_CLIENT_WORKERS - 1}"
      end
      @client_addresses = {}
      @client_workers = {}
      @max_client_workers = MAX_CLIENT_WORKERS
      @client_read_timeout = CLIENT_READ_TIMEOUT
      @slow_request_ms = slow_request_ms
      @client_workers_mutex = Mutex.new
      @output_mutex = Mutex.new
      @live_stream = RemoteLiveStream.new(logger: @logger)
    end

    def shutdown
      @shutdown = true
      close_listener!
      true
    end

    def start
      server = bind_listener
      @port = server.addr[1]
      @server = server
      RemoteServerControl.publish(host: @host, port: @port)
      @shutdown = false
      @restart_requested = false
      shutdown = proc do
        @shutdown = true
        begin
          server.close
        rescue IOError, SystemCallError
          nil
        end
      end
      trap("INT", &shutdown)
      trap("TERM", &shutdown)
      @startup_messages.each { |message| log_server(message) }
      if unauthenticated_non_loopback?
        log_server("Warning: TYCHO_REMOTE_TOKEN is unset while binding to #{@host}; set TYCHO_REMOTE_TOKEN before using Tycho Remote from another device")
      end
      log_server("Remote server listening on http://#{@host}:#{@port}")
      yield @port if block_given?
      unless @public_url.empty?
        log_server("Remote UI available at #{@public_url}")
        log_server("Scan this QR code to open HQ Remote")
        @output.puts
        @output.puts(TerminalQR.render(@public_url))
        @output.flush if @output.respond_to?(:flush)
      end
      daemonize_after_startup! if @daemonize_after_startup
      warm_resource_catalog!

      push_thread = start_push_notification_thread
      @live_stream.start { live_snapshot }
      until @shutdown
        begin
          if IO.select([server], nil, nil, 0.25)
            client = server.accept_nonblock
            spawn_client_worker(client)
          end
        rescue IO::WaitReadable
          nil
        rescue IOError, Errno::EBADF
          break if @shutdown
        end
      end
    ensure
      @shutdown = true
      @live_stream.close
      push_thread&.join(CLIENT_DRAIN_TIMEOUT)
      @project_metadata_cache.close
      drain_client_workers
      RemoteServerControl.clear(host: @host, port: @port)
      server&.close unless server&.closed?
      @daemon_log_io&.close
      @server = nil
      perform_restart! if @restart_requested
    end

    private

    def bind_listener
      TCPServer.new(@host, @port)
    end

    Request = Struct.new(:method, :path, :query, :headers, :body, keyword_init: true) do
      def [](key)
        headers[key.to_s.downcase]
      end

      def query_params
        @query_params ||= URI.decode_www_form(query.to_s).to_h
      end
    end

    # One thread per accepted client: a slow request (for example a large
    # conversation read) must not block cheap cached reads. Requests are short
    # lived, so a thread per client is simpler than a pool. MAX_CLIENT_WORKERS
    # bounds the fan-out. Reject an address at its limit before waiting for a
    # global slot, so its extra sockets cannot block the listener.
    def spawn_client_worker(client)
      accepted_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @serve_diagnostics.accept
      address = IPAddr.new(client.peeraddr(false)[3]).native.to_s
      at_limit = @client_workers_mutex.synchronize do
        @client_addresses.count { |_worker, peer| peer == address } >= @connections_per_address
      end
      if at_limit
        reject_client_connection(client)
        return
      end

      wait_for_client_slot
      @client_workers_mutex.synchronize do
        worker = Thread.new do
          Thread.current.report_on_exception = false
          begin
            admission_ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - accepted_at) * 1000
            handle_client(client, admission_ms: admission_ms)
          rescue StandardError => e
            @logger.error("Remote") { "client worker failed: #{e.class} - #{e.message}" }
          ensure
            @client_workers_mutex.synchronize do
              @client_workers.delete(Thread.current)
              @client_addresses.delete(Thread.current)
            end
          end
        end
        @client_workers[worker] = client
        @client_addresses[worker] = address
      end
    rescue StandardError => e
      @logger.error("Remote") { "could not start client worker: #{e.class} - #{e.message}" }
      client.close unless client.closed?
    end

    # Never wait for an over-limit client to read. A single small nonblocking
    # write normally fits in the empty send buffer; otherwise close immediately.
    def reject_client_connection(client)
      @serve_diagnostics.reject_connection
      body = JSON.generate(error: "Too many open connections from this address")
      response = "HTTP/1.1 429 Too Many Requests\r\n" \
                 "Content-Type: application/json\r\nContent-Length: #{body.bytesize}\r\n" \
                 "Retry-After: 1\r\nConnection: close\r\n\r\n#{body}"
      client.write_nonblock(response, exception: false)
    rescue IOError, SystemCallError
      nil
    ensure
      client.close unless client.closed?
    end

    def wait_for_client_slot
      while !@shutdown && @client_workers_mutex.synchronize { @client_workers.size } >= @max_client_workers
        sleep(0.005)
      end
    end

    # Waits for in-flight requests up to CLIENT_DRAIN_TIMEOUT, then closes the
    # sockets of workers that are still alive so stalled reads end promptly.
    def drain_client_workers
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + CLIENT_DRAIN_TIMEOUT
      workers = @client_workers_mutex.synchronize { @client_workers.keys }
      workers.each do |worker|
        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        worker.join(remaining) if remaining.positive?
      end
      stragglers = @client_workers_mutex.synchronize { @client_workers.dup }
      stragglers.each do |worker, client|
        next unless worker.alive?

        begin
          client.close unless client.closed?
        rescue IOError, SystemCallError
          nil
        end
        worker.join(1)
      end
    end

    def start_push_notification_thread
      Thread.new do
        Thread.current.report_on_exception = false
        until @shutdown
          poll_agent_push_notifications!
          sleep(0.25)
        end
      end
    end

    def handle_client(client, admission_ms: 0.0)
      timing = RequestTiming.start
      timing.record("admission", admission_ms)
      status = nil
      request = read_request(client)
      unless request
        status = 400
        write_http(client, status, error: "Bad request")
        return
      end

      timing.route_started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if request.path == "/live"
        status = upgrade_live_stream(client, request)
        return
      end

      if ui_request?(request)
        result = route_ui(request.path)
        status = result.fetch(:status, 200)
        write_http(client, status, result.fetch(:body, ""), content_type: result.fetch(:content_type),
                   headers: result.fetch(:headers, {}))
        return
      end

      unless authorized?(request)
        status = 401
        write_http(client, status, error: "Unauthorized")
        return
      end

      if request.method == "POST" && request.path == "/live/ticket"
        origin = live_origin(client, request)
        raise Error.new("Origin forbidden", status: 403) unless origin

        status = 200
        write_http(client, status, { ticket: @live_stream.ticket(origin) }, headers: { "Cache-Control" => "no-store" })
        return
      end

      if request.method == "GET" && request.path == "/diagnostics/serve"
        status = 200
        snapshot = @serve_diagnostics.snapshot
        snapshot[:active_worker_slots] = @client_workers_mutex.synchronize { @client_workers.size }
        snapshot[:worker_limit] = MAX_CLIENT_WORKERS
        snapshot[:connections_per_address] = @connections_per_address
        snapshot[:header_timeout_seconds] = @client_header_timeout
        write_http(client, status, snapshot)
        return
      end

      cached_read = if request.method == "GET" && request.path == "/servers/resources"
                      @resource_catalog.snapshot
                    elsif request.method == "GET" && request.path == "/servers/activity"
                      activity_catalog
                    elsif request.method == "GET" && request.path == "/activity"
                      @agent_activity_snapshot.snapshot
                    end
      if cached_read
        result = ok(cached_read)
        status = result.fetch(:status)
        write_http(client, status, result.fetch(:body))
        return
      end

      service = RemoteService.new(
        registry: @registry || Registry.new,
        clock: @clock,
        server_url: "http://#{@host}:#{@port}",
        public_url: @public_url,
        auth_required: !@token.empty?,
        restartable: restartable?,
        agent_activity_snapshot: @agent_activity_snapshot,
        conversation_blocks_cache: @conversation_blocks_cache,
        agent_list_cache: @agent_list_cache,
        project_metadata_cache: @project_metadata_cache,
        project_metadata_demand: -> { metadata_request_open?(client) },
        queue_processor_active: -> { queue_processor_active? }
      )
      result = route(service, request.method, request.path, json_body(request), request)
      status = result.fetch(:status, 200)
      write_http(client, status, result.fetch(:body, {}),
                 content_type: result.fetch(:content_type, "application/json"),
                 headers: result.fetch(:headers, {}), raw_body: result.fetch(:raw_body, false))
    rescue Error => e
      status = e.status
      payload = { error: e.message }
      payload[:details] = e.details if e.details
      write_http(client, status, payload)
    rescue JSON::ParserError
      status = 400
      write_http(client, status, error: "Invalid JSON body")
    rescue StandardError => e
      status = 500
      label = request ? "#{request.method} #{request.path}" : "request"
      @logger.error("Remote") { "#{label}: #{e.class} - #{e.message}" }
      write_http(client, status, error: "Internal server error")
    ensure
      @serve_diagnostics.record(request, timing) if timing
      log_request(request, status || 500, timing) if timing
      RequestTiming.clear
      client&.close unless status == 101
    end

    def live_origin(client, request)
      origin = request["Origin"].to_s
      host = request["Host"].to_s
      browser_uri = URI.parse(origin)
      return unless %w[http https].include?(browser_uri.scheme) && browser_uri.host &&
                    browser_uri.path.empty? && !browser_uri.userinfo && !browser_uri.query && !browser_uri.fragment

      public_uri = URI.parse(@public_url)
      same_public_origin = browser_uri.scheme == public_uri.scheme &&
                           browser_uri.host == public_uri.host && browser_uri.port == public_uri.port
      loopback = IPAddr.new(client.peeraddr(false)[3]).native.loopback? && live_loopback_host?(browser_uri.hostname)
      return if @token.empty? && !loopback
      return origin if same_public_origin

      origin if origin == "http://#{host}"
    rescue URI::InvalidURIError
      nil
    end

    def live_loopback_host?(host)
      host == "localhost" || IPAddr.new(host).loopback?
    rescue IPAddr::InvalidAddressError
      false
    end

    def upgrade_live_stream(client, request)
      origin = live_origin(client, request)
      raise Error.new("Origin forbidden", status: 403) unless origin

      protocols = request["Sec-WebSocket-Protocol"].to_s.split(",").map(&:strip)
      unless @live_stream.authorized?(origin, protocols)
        raise Error.new("Stream authentication required", status: 401)
      end

      env = request.headers.to_h { |name, value| ["HTTP_#{name.upcase.tr("-", "_")}", value] }
      env["REQUEST_METHOD"] = request.method
      key = request["Sec-WebSocket-Key"].to_s
      unless WebSocket::Driver.websocket?(env) && request["Sec-WebSocket-Version"] == "13" &&
             key.match?(/\A[A-Za-z0-9+\/]{22}==\z/) && request.body.empty?
        raise Error.new("Invalid WebSocket handshake", status: 400)
      end

      address = IPAddr.new(client.peeraddr(false)[3]).native.to_s
      raise Error.new("Too many live connections", status: 429) unless @live_stream.attach(client, address, env)

      101
    end

    def live_snapshot
      registry = @registry || Registry.new
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      # CLI, runner, and scheduler processes use the same stores. Recheck
      # committed file generations and sample time-based state every 3 seconds.
      signature = [@agent_list_cache.signature, now.to_i / 3, *live_config_signature(registry)]
      if signature != @live_signature
        service = RemoteService.new(registry:, server_url: "http://#{@host}:#{@port}",
                                    public_url: @public_url, agent_list_cache: @agent_list_cache,
                                    project_metadata_cache: @project_metadata_cache)
        refresh_live_peers(service, now)
        @live_local_snapshot = service.live_snapshot
        @live_signature = signature
      end

      catalog = @resource_catalog.snapshot
      servers = catalog.fetch(:servers).map do |entry|
        entry = entry.except(:retry_after_ms, :last_success_at, :last_attempt_at)
        entry[:local] ? entry.merge(@live_local_snapshot.fetch(:resources)) : entry
      end
      @live_local_snapshot.except(:resources).merge(catalog: { schema_version: catalog[:schema_version], servers: })
    end

    def live_config_signature(registry)
      [registry.path, SCHEDULES_FILE, SCHEDULES_STATE_FILE, SCHEDULER_DAEMON_FILE, DELEGATIONS_FILE].map do |path|
        stat = File.stat(path)
        [path, stat.ino, stat.size, stat.mtime]
      rescue Errno::ENOENT
        nil
      end
    end

    def refresh_live_peers(service, now)
      return if @live_peer_refresh_at && now < @live_peer_refresh_at

      @live_peer_refresh_at = now + 3
      @resource_catalog.reconcile(registry: service.registry, server_url: service.server_url)
      service.registry.remote_servers.each do |peer|
        @resource_catalog.refresh(peer.key, registry: service.registry, server_url: service.server_url, local_service: service)
      end
    end

    # Metadata demand is read-only and optional. A disconnected request may still
    # finish building a cached response, but must not start new background Git.
    def metadata_request_open?(client)
      return false if @shutdown || client.closed?

      available = client.recv_nonblock(1, Socket::MSG_PEEK, exception: false)
      available == :wait_readable || (available.is_a?(String) && !available.empty?)
    rescue IOError, SystemCallError
      false
    end

    def daemonize_after_startup!
      FileUtils.mkdir_p(File.dirname(@daemon_log_path))
      log_server("Remote server daemonizing; logs at #{@daemon_log_path}")
      @output.flush if @output.respond_to?(:flush)
      daemonizer = @daemonizer || Process.method(:daemon)
      daemonizer.call(true, false)
      @daemon_log_io = File.open(@daemon_log_path, "ab")
      @daemon_log_io.sync = true
      @output = @daemon_log_io
      log_server("Remote server daemon started with PID #{Process.pid}")
    end

    def poll_agent_push_notifications!
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @last_agent_push_poll ||= now - AGENT_PUSH_POLL_INTERVAL
      return if now - @last_agent_push_poll < AGENT_PUSH_POLL_INTERVAL

      @last_agent_push_poll = now
      service = RemoteService.new(registry: @registry || Registry.new,
                                  clock: @clock,
                                  server_url: "http://#{@host}:#{@port}",
                                  public_url: @public_url,
                                  auth_required: !@token.empty?,
                                  agent_activity_snapshot: @agent_activity_snapshot,
                                  conversation_blocks_cache: @conversation_blocks_cache,
                                  agent_list_cache: @agent_list_cache)
      service.dispatch_agent_push_notifications! do
        @queue_processor_last_success = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    rescue StandardError => e
      HQ.logger.warn("Push") { "Agent push notification poll failed: #{e.class} - #{e.message}" }
    end

    def queue_processor_active?
      last_success = @queue_processor_last_success
      !!(last_success && Process.clock_gettime(Process::CLOCK_MONOTONIC) - last_success <= AGENT_LIST_CACHE_MAX_AGE)
    end

    def route(service, method, path, body, request = nil)
      parts = path.split("/").reject(&:empty?)
      body = body.is_a?(Hash) ? body.dup : {}
      actor = request_actor(body)
      if parts.first == "servers"
        broker = RemoteBroker.new(registry: service.registry, server_url: service.server_url)
        @resource_catalog.reconcile(registry: service.registry, server_url: service.server_url)
        return ok(servers: broker_servers(broker)) if method == "GET" && parts == ["servers"]
        return ok(activity_catalog) if method == "GET" && parts == ["servers", "activity"]
        return ok(@resource_catalog.snapshot) if method == "GET" && parts == ["servers", "resources"]
        if method == "POST" && parts == ["servers", "resources", "refresh"]
          tokens = body["tokens"].is_a?(Hash) ? body["tokens"] : {}
          refreshes = broker.servers.map do |server|
            @resource_catalog.refresh(
              server[:key],
              registry: service.registry,
              server_url: service.server_url,
              local_service: service,
              token_override: tokens[server[:key]].to_s,
              force: body["force"] == true
            )
          end
          return accepted({
            accepted: refreshes.any? { |refresh| refresh[:accepted] },
            refreshes: refreshes
          })
        end
        if method == "POST" && parts.length == 4 && parts[2, 2] == ["resources", "refresh"]
          return accepted(@resource_catalog.refresh(
                            parts[1],
                            registry: service.registry,
                            server_url: service.server_url,
                            local_service: service,
                            token_override: remote_server_token(request),
                            force: body["force"] == true
                          ))
        end
        if method == "DELETE" && parts.length == 3 && parts[2] == "resources"
          unless @resource_catalog.forget(parts[1])
            raise Error.new("Unknown peer server: #{parts[1]}", status: 404)
          end

          return ok(@resource_catalog.snapshot)
        end
        if method == "POST" && parts.length == 3 && parts[2] == "credentials"
          result = service.save_remote_server_credential(parts[1], body)
          @resource_catalog.reconcile(registry: service.registry, server_url: service.server_url)
          return ok(enrich_server_response(result))
        end
        if method == "POST" && parts == ["servers"]
          result = service.add_remote_server(body)
          @resource_catalog.reconcile(registry: service.registry, server_url: service.server_url)
          return created(enrich_server_response(result))
        end
        if method == "PATCH" && parts.length == 2
          result = service.update_remote_server(parts[1], body)
          @resource_catalog.reconcile(registry: service.registry, server_url: service.server_url)
          return ok(enrich_server_response(result))
        end
        if method == "DELETE" && parts.length == 2
          result = service.remove_remote_server(parts[1])
          @resource_catalog.reconcile(registry: service.registry, server_url: service.server_url)
          return ok(result)
        end
        if method == "POST" && parts.length == 3 && parts[2] == "update"
          return accepted(broker.update(parts[1], request))
        end
        if parts.length >= 3 && RemoteBroker::RESOURCE_ROOTS.include?(parts[2])
          resource_path = "/#{parts.drop(2).join("/")}"
          return broker.proxy(parts[1], method, resource_path, body, request)
        end
        if parts.length >= 3 && parts[2] == "proxy"
          proxy_path = "/#{parts.drop(3).join("/")}"
          proxy_path = "/" if proxy_path == "/"
          return broker.proxy(parts[1], method, proxy_path, body, request)
        end
      end
      if parts[0, 2] == ["appearance", "images"]
        store = BackdropImageStore.new
        begin
          return { status: 200, body: { images: store.list }, headers: { "Cache-Control" => "no-store" } } if method == "GET" && parts.length == 2
          if parts.length == 3
            return ok(image: store.upload(parts[2], body)) if method == "PUT"
            return ok(store.remove(parts[2])) if method == "DELETE"
          end
          if method == "GET" && parts.length == 4 && parts[3] == "blob"
            image, bytes = store.read(parts[2])
            return { status: 200, body: bytes, raw_body: true, content_type: "image/png",
                     headers: { "Cache-Control" => "private, no-cache", "ETag" => %Q("#{image.fetch("version")}"), "X-Content-Type-Options" => "nosniff" } }
          end
        rescue BackdropImageStore::Error => e
          raise Error.new(e.message, status: e.message == "Image not found" ? 404 : 422)
        end
      end
      return ok(service.agent_activity) if method == "GET" && parts == ["activity"]
      return ok(service.resource_snapshot) if method == "GET" && parts == ["resources"]
      return ok(service.metrics_query(request&.query_params || {})) if method == "GET" && parts == ["metrics"]
      return ok(service.metrics_backfill(body)) if method == "POST" && parts == ["metrics", "backfill"]
      return ok(setup: service.setup_summary) if method == "GET" && parts == ["setup", "summary"]
      if method == "GET" && parts == ["agents", "archived"]
        return ok(service.archived_agents(request&.query_params || {}))
      end
      return ok(agents: service.agents) if method == "GET" && parts == ["agents"]
      return created(agent: service.create_agent(body, actor:)) if method == "POST" && parts == ["agents"]
      return ok(schedules: service.schedules(include_archived: request&.query_params&.fetch("include_archived", nil) == "true"), daemon: service.schedule_daemon) if method == "GET" && parts == ["schedules"]
      return created(schedule: service.create_schedule(body)) if method == "POST" && parts == ["schedules"]
      return ok(service.archive_schedule_sessions) if method == "POST" && parts == ["schedules", "archive-sessions"]
      return ok(service.reload_schedules) if method == "POST" && parts == ["schedules", "reload"]
      return accepted(service.start_schedule_daemon(body)) if method == "POST" && parts == ["schedules", "daemon", "start"]
      return accepted(service.stop_schedule_daemon) if method == "POST" && parts == ["schedules", "daemon", "stop"]
      return accepted(service.restart_schedule_daemon(body)) if method == "POST" && parts == ["schedules", "daemon", "restart"]
      return ok(service.preview_archive_agents(body)) if method == "POST" && parts == ["agents", "archive", "preview"]
      return ok(service.archive_agents(body)) if method == "POST" && parts == ["agents", "archive"]
      return created(project: service.create_project(body)) if method == "POST" && parts == ["projects"]
      return ok(project_creation: service.project_creation) if method == "GET" && parts == ["setup", "project-creation"]
      return ok(projects: service.projects) if method == "GET" && parts == ["projects"]
      return ok(skill_installation: service.skill_installation) if method == "GET" && parts == ["skills"]
      if method == "POST" && parts.length == 3 && parts.first == "skills" && %w[install update].include?(parts[2])
        return ok(service.change_skills(parts[1], parts[2], body))
      end
      return created(project: service.create_welcome_project) if method == "POST" && parts == ["setup", "welcome"]
      return ok(setup: service.refresh_harnesses) if method == "POST" && parts == ["setup", "harnesses", "refresh"]
      if method == "POST" && parts.length == 4 && parts[0, 2] == ["setup", "harnesses"] && parts[3] == "auth-check"
        return ok(setup: service.check_harness_auth(parts[2]))
      end
      if %w[PATCH PUT].include?(method) && parts.length == 4 && parts[0, 2] == ["setup", "harnesses"] && parts[3] == "catalog"
        return ok(setup: service.update_harness_catalog(parts[2], body))
      end
      return ok(hidden: service.hidden_settings) if method == "GET" && parts == ["settings", "hidden"]
      return ok(hidden: service.update_hidden_setting(body)) if %w[PATCH PUT].include?(method) && parts == ["settings", "hidden"]
      return ok(service.quick_agent_options) if method == "GET" && parts == ["quick-agent", "options"]
      if method == "GET" && parts.length == 3 && parts[0] == "harnesses" && parts[2] == "catalog"
        return ok(service.harness_model_catalog(parts[1]))
      end
      return ok(quick_agent: service.quick_agent_settings) if method == "GET" && parts == ["settings", "quick-agent"]
      if %w[PATCH PUT].include?(method) && parts == ["settings", "quick-agent"]
        return ok(quick_agent: service.update_quick_agent_settings(body))
      end
      return ok(session_loops: service.session_loop_settings) if method == "GET" && parts == ["settings", "session-loops"]
      if %w[PATCH PUT].include?(method) && parts == ["settings", "session-loops"]
        return ok(session_loops: service.update_session_loop_settings(body))
      end
      if %w[PATCH PUT].include?(method) && parts == ["settings", "session-loops", "defaults"]
        return ok(session_loops: service.update_session_loop_defaults(body))
      end
      if %w[PATCH PUT].include?(method) && parts == ["settings", "session-loops", "prompt-templates"]
        return ok(session_loops: service.update_session_loop_prompt_templates(body))
      end
      return ok(managed_prompts: service.managed_prompt_settings) if method == "GET" && parts == ["settings", "managed-prompts"]
      if %w[PATCH PUT].include?(method) && parts == ["settings", "managed-prompts"]
        return ok(managed_prompts: service.update_managed_prompt_settings(body))
      end
      return ok(response_style: service.response_style) if method == "GET" && parts == ["settings", "response-style"]
      if %w[PATCH PUT].include?(method) && parts == ["settings", "response-style"]
        return ok(response_style: service.update_response_style(body))
      end
      if method == "DELETE" && parts == ["settings", "response-style"]
        return ok(response_style: service.delete_response_style)
      end
      return ok(setup: service.setup) if method == "GET" && parts == ["setup"]
      return ok(service.search_index) if method == "GET" && parts == ["search"]
      return ok(service.memory_handoffs) if method == "GET" && parts == ["memory-handoffs"]
      return accepted(update_and_restart!(service), headers: RESTART_CACHE_RESET_HEADERS) if method == "POST" && parts == ["update"]
      return accepted(schedule_restart!, headers: RESTART_CACHE_RESET_HEADERS) if method == "POST" && parts == ["server", "restart"]
      return ok(service.push_config) if method == "GET" && parts == ["push", "config"]
      return ok(service.push_status(body)) if method == "POST" && parts == ["push", "status"]
      return ok(notifications: service.notifications) if method == "GET" && parts == ["notifications"]
      if parts.length == 2 && parts.first == "notifications" && method == "GET"
        return ok(notification: service.notification(URI::DEFAULT_PARSER.unescape(parts[1])))
      end
      if parts.length == 3 && parts.first == "notifications" && parts[2] == "read" && method == "POST"
        return ok(notification: service.mark_notification_read(URI::DEFAULT_PARSER.unescape(parts[1])))
      end
      return service.attachment_blob(parts[1]) if method == "GET" && parts.length == 3 && parts.first == "attachments" && parts[2] == "blob"
      return ok(service.delete_attachment(parts[1])) if method == "DELETE" && parts.length == 2 && parts.first == "attachments"
      return ok(attachment: service.attachment(parts[1])) if method == "GET" && parts.length == 2 && parts.first == "attachments"
      if parts == ["push", "subscriptions"]
        return created(service.save_push_subscription(body, user_agent: request&.[]("User-Agent"))) if method == "POST"
        return ok(service.disable_push_subscription(body)) if method == "DELETE"
      end
      return ok(service.preview_agent_notification(body)) if method == "POST" && parts == ["push", "agent-preview"]
      return ok(service.send_agent_notification(body)) if method == "POST" && parts == ["push", "agent-test"]
      return ok(service.send_test_push(body)) if method == "POST" && parts == ["push", "test"]

      if parts.length >= 2 && parts.first == "agents"
        key = parts[1]
        tail = parts.drop(2)
        return ok(agent: service.agent(key)) if method == "GET" && tail.empty?
        return ok(agent: service.update_agent(key, body)) if %w[PATCH PUT].include?(method) && tail.empty?
        if method == "POST" && tail == ["context-pressure", "acknowledge"]
          return ok(agent: service.acknowledge_context_pressure(key, body))
        end
        return ok(agent: service.dismiss_context_pressure(key)) if method == "POST" && tail == ["context-pressure", "dismiss"]
        return ok(service.retry_context_replacement_recovery(key)) if method == "POST" && tail == ["context-replacement-recovery", "retry"]
        return ok(service.clear_context_replacement_recovery(key)) if method == "POST" && tail == ["context-replacement-recovery", "clear"]
        return ok(service.update_agent_delegation(key, body)) if %w[PATCH PUT].include?(method) && tail == ["delegation"]
        return ok(service.archive_agent(key)) if method == "DELETE" && tail.empty?
        return created(service.create_agent_loop(key, body)) if method == "POST" && tail == ["loop-schedule"]
        if method == "GET" && tail == ["conversation"]
          return ok(service.conversation_snapshot(key, request&.query_params || {}))
        end
        return ok(metadata: service.conversation_metadata(key)) if method == "GET" && tail == ["conversation", "metadata"]
        if method == "GET" && tail.length == 3 && tail.first(2) == %w[conversation blocks]
          return ok(service.conversation_block(key, tail.last))
        end
        return ok(focus: service.agent_focus(key)) if method == "GET" && tail == ["focus"]
        return ok(focus: service.update_agent_focus(key, body)) if method == "PUT" && tail == ["focus"]
        return ok(debug: service.agent_debug(key)) if method == "GET" && tail == ["debug"]
        return ok(log: service.agent_log(key, request&.query_params || {})) if method == "GET" && tail == ["logs"]
        if method == "POST" && tail == ["memory", "capture", "dry-run"]
          return ok(memory_capture: service.agent_memory_capture_dry_run(key))
        end
        if method == "POST" && tail == ["memory", "rebuild"]
          return ok(memory_rebuild: service.rebuild_agent_memory(key))
        end
        return ok(service.agent_pull_request_listing(key)) if method == "GET" && tail == ["pull-requests"]
        return created(service.add_agent_pull_request(key, body)) if method == "POST" && tail == ["pull-requests"]
        if method == "POST" && tail == ["pull-requests", "metadata", "refresh"]
          return ok(service.refresh_agent_pull_request_metadata(key))
        end
        return ok(service.refresh_agent_pull_requests(key)) if method == "POST" && tail == ["pull-requests", "refresh"]
        if tail.length == 3 && tail.first == "pull-requests" && tail[2] == "comments"
          return ok(service.agent_pull_request_comments(key, tail[1])) if method == "GET"
          return created(comment: service.post_agent_pull_request_comment(key, tail[1], body)) if method == "POST"
        end
        if tail.length == 3 && tail.first == "pull-requests" && tail[2] == "diff"
          return ok(diff: service.agent_pull_request_diff(key, tail[1])) if method == "GET"
        end
        if tail.length == 3 && tail.first == "pull-requests" && tail[2] == "refresh"
          return ok(diff: service.refresh_agent_pull_request_diff(key, tail[1])) if method == "POST"
        end
        if tail.length == 2 && tail.first == "pull-requests" && method == "DELETE"
          return ok(service.remove_agent_pull_request(key, tail[1], body))
        end
        return ok(agent: service.mark_agent_read(key)) if method == "PUT" && tail == ["reading"]
        if method == "POST" && tail.length == 3 && tail.first == "inquiries" && tail[2] == "answer"
          return ok(service.answer_inquiry(key, tail[1], body, actor:))
        end
        if method == "POST" && tail.length == 3 && tail.first == "inquiries" && tail[2] == "dismiss"
          return ok(service.dismiss_inquiry(key, tail[1], actor:))
        end
        if method == "POST" && tail.length == 3 && tail.first == "inquiries" && tail[2] == "restore"
          return ok(service.restore_inquiry(key, tail[1], actor:))
        end
        if tail.length == 2 && tail.first == "prompt-queue"
          return ok(service.edit_queued_prompt(key, tail[1], body)) if %w[PATCH PUT].include?(method)
          return ok(service.delete_queued_prompt(key, tail[1])) if method == "DELETE"
        end
        return ok(service.process_prompt_queue(key, body)) if method == "POST" && tail == ["prompt-queue", "process"]
        return ok(service.remove_prompt_queue(key, body)) if method == "POST" && tail == ["prompt-queue", "remove"]
        return ok(service.agent_prompt_queue(key)) if method == "GET" && tail == ["prompt-queue"]
        return ok(service.prompt_queue_notice(key)) if method == "GET" && tail == ["prompt-queue", "notice"]
        return ok(service.read_prompt_queue(key)) if method == "POST" && tail == ["prompt-queue", "read"]
        return ok(service.retry_prompt_queue(key, body)) if method == "POST" && tail == ["prompt-queue", "retry"]
        return ok(service.discard_prompt_queue(key, body)) if method == "POST" && tail == ["prompt-queue", "discard"]
        if method == "POST" && tail.length == 3 && tail.first == "queue-work" && tail[2] == "complete"
          return ok(service.complete_queue_work(key, tail[1], body))
        end
        if method == "POST" && [%w[messages], %w[prompt]].include?(tail)
          result = service.submit_prompt(key, body, actor:)
          return { status: 409, body: result } if result[:rejection]
          return result[:queued] ? accepted(result) : ok(result)
        end
        return ok(service.start_agent(key, body, actor:)) if method == "POST" && tail == ["start"]
        return ok(service.stop_agent(key)) if method == "POST" && tail == ["stop"]
        return created(service.clone_agent(key, body)) if method == "POST" && tail == ["clone"]
        return ok(service.archive_agent(key, body)) if method == "POST" && tail == ["archive"]
      end

      if parts.length >= 2 && parts.first == "schedules"
        key = parts[1]
        tail = parts.drop(2)
        return ok(message: service.schedule_message(key)) if method == "GET" && tail == ["message"]
        return ok(message: service.update_schedule_message(key, body)) if %w[PATCH PUT].include?(method) && tail == ["message"]
        return ok(schedule: service.schedule(key)) if method == "GET" && tail.empty?
        return ok(service.schedule_message_file(key, request: request)) if method == "GET" && tail == ["message_file"]
        return ok(schedule: service.update_schedule(key, body)) if %w[PATCH PUT].include?(method) && tail.empty?
        return ok(service.update_schedule_message_file(key, body)) if method == "PUT" && tail == ["message_file"]
        return ok(service.delete_schedule(key)) if method == "DELETE" && tail.empty?
        return ok(service.run_schedule(key)) if method == "POST" && tail == ["run"]
        return ok(service.archive_schedule_session(key)) if method == "POST" && tail == ["archive-session"]
        return ok(service.refresh_schedule_session(key)) if method == "POST" && tail == ["refresh-session"]
        return ok(schedule: service.archive_schedule(key)) if method == "POST" && tail == ["archive"]
        return ok(schedule: service.pause_schedule(key)) if method == "POST" && tail == ["pause"]
        return ok(service.resume_schedule(key)) if method == "POST" && tail == ["resume"]
        return ok(service.resume_and_run_schedule(key)) if method == "POST" && tail == ["resume-and-run"]
      end

      if parts.length >= 2 && parts.first == "projects"
        key = parts[1]
        tail = parts.drop(2)
        return ok(deletion: service.project_deletion(key)) if method == "GET" && tail == ["deletion"]
        return accepted({ deletion: service.delete_project(key, body) }) if method == "POST" && tail == ["deletion"]
        return ok(project: service.project(key)) if method == "GET" && tail.empty?
        return ok(project: service.update_project(key, body)) if %w[PATCH PUT].include?(method) && tail.empty?
        if method == "GET" && tail == ["workspace"]
          return ok(workspace: service.project_workspace(key, request&.query_params || {}))
        end
        if method == "GET" && tail == ["workspace", "search"]
          return ok(workspace: service.search_project_workspace(key, request&.query_params || {}))
        end
        if method == "GET" && tail == ["workspace", "preview"]
          return ok(preview: service.project_workspace_preview(key, request&.query_params || {}))
        end
        if method == "GET" && tail == ["workspace", "image"]
          return service.project_workspace_image(key, request&.query_params || {})
        end
        if method == "PUT" && tail == ["workspace", "file"]
          return ok(preview: service.update_project_workspace_file(key, body))
        end
        if method == "DELETE" && tail == ["workspace", "file"]
          return ok(service.delete_project_workspace_file(key, body))
        end
        return ok(git: service.project_git_status(key)) if method == "GET" && tail == ["git", "status"]
        if method == "GET" && tail[0, 2] == ["git", "diff"] && tail.length <= 3
          return ok(diff: service.project_git_diff(key, scope: tail[2] || request&.query_params&.fetch("scope", nil)))
        end
        return ok(service.skills(key, tail[1])) if method == "GET" && tail.length == 2 && tail.first == "skills"
      end

      raise Error.new("Not found", status: 404)
    end

    def activity_catalog
      local = @agent_activity_snapshot.snapshot
      catalog = @resource_catalog.snapshot
      servers = Array(catalog[:servers]).map do |server|
        source_agents = if server[:local] && local[:ready]
                          local[:agents]
                        else
                          Array(server[:agents])
                        end
        agents = source_agents.map { |agent| agent.slice(*ACTIVITY_AGENT_FIELDS) }
        {
          key: server[:key],
          name: server[:name],
          icon: server[:icon],
          local: server[:local],
          status: server[:status],
          stale: server[:stale],
          ready: server[:local] ? local[:ready] : !server[:last_success_at].nil?,
          activity_error: server[:error],
          activity_status: server[:status],
          activity_retry_after_ms: server[:retry_after_ms],
          agents: agents
        }
      end
      activity = {
        schema_version: AgentActivitySnapshot::SCHEMA_VERSION,
        generated_at: Time.now.utc.iso8601,
        unread_count: servers.sum do |server|
          server[:local] ? local[:unread_count].to_i : server[:agents].count { |agent| agent[:unread] }
        end,
        servers: servers
      }
      activity[:revision] = Digest::SHA256.hexdigest(JSON.generate(activity.except(:generated_at)))
      activity
    end

    def broker_servers(broker)
      enrich_servers(broker.servers)
    end

    def enrich_server_response(result)
      servers = enrich_servers(result.fetch(:servers, []))
      server = result[:server]
      enriched_server = servers.find { |entry| entry[:key] == server[:key] } if server
      result.merge(servers: servers, server: enriched_server || server)
    end

    def enrich_servers(servers)
      catalog_metadata = @resource_catalog.snapshot.fetch(:servers, []).to_h do |server|
        [server[:key], { version: server[:version], update: server[:update] }]
      end
      servers.map do |server|
        metadata = catalog_metadata[server[:key]]
        next server unless metadata

        enriched = metadata[:version].to_s.empty? ? server : server.merge(version: metadata[:version])
        metadata[:update] ? enriched.merge(update: metadata[:update]) : enriched
      end
    end

    def update_and_restart!(service)
      update = service.update_tycho
      scheduler = service.restart_running_schedule_daemon(command: [update.fetch(:executable), "schedule", "daemon"])
      schedule_restart!.merge(update: update, scheduler: scheduler)
    end

    def route_ui(path)
      if RemoteUI::NOW_MASCOT_ASSETS.key?(path)
        return ui_asset("image/webp", RemoteUI.now_mascot_asset(path),
                        headers: { "Cache-Control" => "public, max-age=3600", "X-Content-Type-Options" => "nosniff" })
      end
      if RemoteUI.theme_photo_route?(path)
        content_type = path.end_with?(".webp") ? "image/webp" : "text/plain; charset=utf-8"
        return ui_asset(content_type, RemoteUI.theme_photo_asset(path), headers: { "Cache-Control" => "public, max-age=3600", "X-Content-Type-Options" => "nosniff" })
      end
      if RemoteUI.font_asset_route?(path)
        return ui_asset(
          "font/woff2",
          RemoteUI.font_asset(path),
          headers: {
            "Cache-Control" => "public, max-age=31536000, immutable",
            "X-Content-Type-Options" => "nosniff"
          }
        )
      end

      if RemoteUI.harness_logo_route?(path)
        return ui_asset(
          "image/svg+xml; charset=utf-8",
          RemoteUI.harness_logo_asset(path),
          headers: { "Cache-Control" => "public, max-age=3600" }
        )
      end

      case path
      when "/", "/ui", "/ui/"
        ui_asset("text/html; charset=utf-8", RemoteUI.index)
      when "/ui.css"
        ui_asset("text/css; charset=utf-8", RemoteUI.css)
      when "/ui-helpers.js"
        ui_asset("application/javascript; charset=utf-8", RemoteUI.helpers_js)
      when "/ui.js"
        ui_asset("application/javascript; charset=utf-8", RemoteUI.js)
      when "/service-worker.js"
        ui_asset(
          "application/javascript; charset=utf-8",
          RemoteUI.service_worker_js,
          headers: {
            "Cache-Control" => "no-cache, max-age=0, must-revalidate",
            "Service-Worker-Allowed" => "/"
          }
        )
      when "/manifest.webmanifest"
        ui_asset("application/manifest+json; charset=utf-8", RemoteUI.manifest_json)
      when "/remote-logo.png", "/favicon.png", "/favicon.ico"
        ui_asset("image/png", RemoteUI.png_asset("remote-logo"))
      when "/remote-logo-horizontal.png"
        ui_asset("image/png", RemoteUI.png_asset("remote-logo-horizontal"))
      when "/remote-logo-light.png"
        ui_asset("image/png", RemoteUI.png_asset("remote-logo-light"))
      when "/remote-logo-horizontal-light.png"
        ui_asset("image/png", RemoteUI.png_asset("remote-logo-horizontal-light"))
      when "/focus-zen.png"
        ui_asset("image/png", RemoteUI.png_asset("focus-zen"))
      when "/apple-touch-icon.png"
        ui_asset("image/png", RemoteUI.png_asset("apple-touch-icon"))
      when "/pwa-icon-192.png"
        ui_asset("image/png", RemoteUI.png_asset("pwa-icon-192"))
      when "/pwa-icon-512.png"
        ui_asset("image/png", RemoteUI.png_asset("pwa-icon-512"))
      when "/pwa-icon-maskable-512.png"
        ui_asset("image/png", RemoteUI.png_asset("pwa-icon-maskable-512"))
      when "/favicon.svg"
        ui_asset("image/svg+xml; charset=utf-8", RemoteUI.favicon_svg)
      else
        raise Error.new("Not found", status: 404)
      end
    end

    def ui_asset(content_type, body, headers: {})
      {
        status: 200,
        content_type: content_type,
        body: body,
        headers: { "X-Tycho-Asset-Version" => RemoteUI.asset_version }.merge(headers)
      }
    end

    def ui_request?(request)
      return false unless request.method == "GET"
      return true if RemoteUI::NOW_MASCOT_ASSETS.key?(request.path)
      return true if RemoteUI.theme_photo_route?(request.path)
      return true if RemoteUI.font_asset_route?(request.path)
      return true if RemoteUI.harness_logo_route?(request.path)

      [
        "/",
        "/ui",
        "/ui/",
        "/ui.css",
        "/ui-helpers.js",
        "/ui.js",
        "/service-worker.js",
        "/manifest.webmanifest",
        "/remote-logo.png",
        "/remote-logo-horizontal.png",
        "/remote-logo-light.png",
        "/remote-logo-horizontal-light.png",
        "/focus-zen.png",
        "/apple-touch-icon.png",
        "/pwa-icon-192.png",
        "/pwa-icon-512.png",
        "/pwa-icon-maskable-512.png",
        "/favicon.png",
        "/favicon.svg",
        "/favicon.ico"
      ].include?(request.path)
    end

    def authorized?(request)
      return true if @token.empty?

      auth = request["Authorization"].to_s
      token = auth.sub(/\ABearer\s+/i, "")
      token == @token
    end

    def unauthenticated_non_loopback?
      @token.empty? && !loopback_host?(@host)
    end

    def loopback_host?(host)
      value = host.to_s.downcase
      value == "localhost" || value == "::1" || value.start_with?("127.")
    end

    def json_body(request)
      raw = request.body.to_s
      return {} if raw.strip.empty?

      parsed = JSON.parse(raw)
      parsed.is_a?(Hash) ? parsed : {}
    end

    def ok(body)
      { status: 200, body: body }
    end

    def accepted(body, headers: {})
      { status: 202, body: body, headers: headers }
    end

    def created(body)
      { status: 201, body: body }
    end

    def restartable?
      !@restart_command.empty?
    end

    def schedule_restart!
      raise Error.new("Remote restart is unavailable for this host", status: 409) unless restartable?

      @restart_command = TychoUpdater.stable_command(@restart_command)
      @restart_requested = true
      @shutdown = true
      close_listener!
      {
        restarting: true,
        command: @restart_command.first
      }
    end

    def close_listener!
      listener = @server
      return unless listener
      return if listener.closed?

      listener.close
    rescue IOError, SystemCallError
      nil
    end

    def perform_restart!
      command = @restart_command
      return if command.empty?

      log_server("Restarting Remote server via #{command.join(" ")}")
      exec(*command)
    end

    # Reads with a total deadline so a silent or truncated client cannot hold
    # a worker (and a MAX_CLIENT_WORKERS slot) forever.
    def read_request(client)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @client_header_timeout
      buffer = +"".b
      head = read_until_blank_line(client, buffer, deadline)
      return nil if head.nil?

      lines = head.split("\n").map(&:chomp)
      request_line = lines.shift.to_s.strip
      return nil if request_line.empty?

      method, raw_path, _version = request_line.split(/\s+/, 3)
      headers = {}
      lines.each do |line|
        name, value = line.split(":", 2)
        headers[name.to_s.downcase] = value.to_s.strip unless name.to_s.empty?
      end
      length = headers["content-length"].to_i
      if raw_path.to_s.split("?", 2).first.to_s.split("/").reject(&:empty?).each_cons(2).include?(%w[appearance images]) && length > 7 * 1024 * 1024
        raise Error.new("Image request exceeds 7 MiB", status: 413)
      end
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @client_read_timeout
      buffer << read_chunk(client, deadline) while buffer.bytesize < length
      body = buffer.byteslice(0, length).to_s.force_encoding(Encoding::UTF_8)
      path, query = raw_path.to_s.split("?", 2)
      Request.new(method: method.to_s.upcase, path: path, query: query.to_s, headers: headers, body: body)
    end

    # Returns the header block and leaves any already-read body bytes in buffer.
    def read_until_blank_line(client, buffer, deadline)
      loop do
        if (match = buffer.match(/\r?\n\r?\n/n))
          head = buffer.byteslice(0, match.begin(0)).to_s.force_encoding(Encoding::UTF_8)
          buffer.replace(buffer.byteslice(match.end(0)..).to_s)
          return head
        end
        raise Error.new("Request headers too large", status: 413) if buffer.bytesize > MAX_HEADER_BYTES

        chunk = read_chunk(client, deadline, eof_ok: true)
        if chunk.nil?
          return nil if buffer.strip.empty?

          head = buffer.dup.force_encoding(Encoding::UTF_8)
          buffer.clear
          return head
        end
        buffer << chunk
      end
    end

    def read_chunk(client, deadline, eof_ok: false)
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Error.new("Request timed out", status: 408) unless remaining.positive?

      begin
        chunk = client.read_nonblock(16 * 1024, exception: false)
      rescue EOFError, IOError, SystemCallError
        chunk = nil
      end
      case chunk
      when :wait_readable
        raise Error.new("Request timed out", status: 408) unless IO.select([client], nil, nil, remaining)

        read_chunk(client, deadline, eof_ok: eof_ok)
      when nil
        return nil if eof_ok

        raise Error.new("Incomplete request body", status: 400)
      else
        chunk.b
      end
    end

    def write_http(client, status, body = nil, content_type: "application/json", headers: {}, raw_body: false, **payload)
      body = payload if body.nil? && !payload.empty?
      content = RequestTiming.measure("json_encode") do
        raw_body || !content_type.start_with?("application/json") ? body.to_s : JSON.pretty_generate(body)
      end
      if (timing = RequestTiming.current)
        timing.record("route", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - timing.route_started_at) * 1000) if timing.route_started_at
        timing.response_bytes = content.bytesize
      end
      write_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      reason = reason_phrase(status)
      response_headers = headers
      timing_header = RequestTiming.current&.server_timing_header
      client.write "HTTP/1.1 #{status} #{reason}\r\n"
      client.write "Content-Type: #{content_type}\r\n"
      client.write "Content-Length: #{content.bytesize}\r\n"
      response_headers.each { |name, value| client.write "#{name}: #{value}\r\n" }
      client.write "Server-Timing: #{timing_header}\r\n" if timing_header
      client.write "Connection: close\r\n"
      client.write "\r\n"
      client.write content
    rescue IOError, SystemCallError
      nil
    ensure
      if write_started
        RequestTiming.current&.record("write", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - write_started) * 1000)
      end
    end

    def log_request(request, status, timing)
      elapsed_ms = timing.total_ms.round(1)
      line = if request
               "#{request.method} #{request.path} #{status} #{elapsed_ms}ms"
             else
               "bad_request #{status} #{elapsed_ms}ms"
             end
      return log_server(line) if elapsed_ms < @slow_request_ms

      stages = timing.stage_summary
      log_server("slow #{line}#{" [#{stages}]" unless stages.empty?}", level: :warn)
    rescue StandardError
      nil
    end

    def warm_resource_catalog!
      service = RemoteService.new(
        server_url: "http://#{@host}:#{@port}",
        public_url: @public_url,
        auth_required: !@token.empty?,
        restartable: restartable?,
        agent_activity_snapshot: @agent_activity_snapshot,
        conversation_blocks_cache: @conversation_blocks_cache
      )
      @resource_catalog.reconcile(registry: service.registry, server_url: service.server_url)
      @resource_catalog.refresh(
        "local",
        registry: service.registry,
        server_url: service.server_url,
        local_service: service
      )
    rescue StandardError => e
      HQ.logger.warn("RemoteResources") { "Initial local resource refresh failed: #{e.class} - #{e.message}" }
    end

    def remote_server_token(request)
      request&.[]("X-Tycho-Remote-Server-Token").to_s
    end

    def request_actor(body)
      parent_key = body.is_a?(Hash) ? body["parent_agent_key"].to_s.strip : ""
      return DelegationActor.user_actor if parent_key.empty?

      DelegationActor.parent_actor(parent_key)
    end

    def log_server(line, level: :info)
      @logger.public_send(level, "Remote") { line }
      @output_mutex.synchronize do
        @output.puts("[Remote] #{Time.now.strftime("%H:%M:%S")} #{line}")
        @output.flush if @output.respond_to?(:flush)
      end
    rescue StandardError
      nil
    end

    def reason_phrase(status)
      {
        101 => "Switching Protocols",
        200 => "OK",
        201 => "Created",
        202 => "Accepted",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        409 => "Conflict",
        408 => "Request Timeout",
        413 => "Content Too Large",
        429 => "Too Many Requests",
        415 => "Unsupported Media Type",
        502 => "Bad Gateway",
        504 => "Gateway Timeout",
        500 => "Internal Server Error"
      }.fetch(status, "OK")
    end
  end

  class RemoteResourceCatalog
    SCHEMA_VERSION = 1
    SNAPSHOT_SCHEMA_VERSION = 1
    MAX_WORKERS = 4
    OPEN_TIMEOUT = 0.5
    READ_TIMEOUT = 1.0
    REFRESH_INTERVAL_SECONDS = 2
    FAILURE_BACKOFF_SECONDS = [2, 5, 15, 30, 60].freeze

    LocalConfig = Struct.new(:key, :name, :url, keyword_init: true) do
      def resolved_token
        ""
      end
    end

    def initialize(max_workers: MAX_WORKERS, logger: HQ.logger, snapshot_path: nil)
      @logger = logger
      @max_workers = [max_workers.to_i, 1].max
      @snapshot_path = snapshot_path.to_s.strip
      @snapshot_path = nil if @snapshot_path.empty?
      @mutex = Mutex.new
      @worker_mutex = Mutex.new
      @persistence_mutex = Mutex.new
      @entries = {}
      @inflight = {}
      @revision = 0
      @queue = Queue.new
      @workers = nil
      @persisted_entries = load_persisted_entries
    end

    def reconcile(registry:, server_url:)
      credential_resolver = RemoteCredentialResolver.new(store: RemoteCredentialStore.new(registry: registry))
      configs = [
        LocalConfig.new(key: "local", name: "Local", url: server_url.to_s)
      ] + Array(registry.remote_servers)
      next_keys = configs.map(&:key)

      persistence_changed = false
      @mutex.synchronize do
        removed_keys = @entries.keys - next_keys
        removed_persisted_keys = @persisted_entries.keys - next_keys
        @entries.delete_if { |key, _entry| removed_keys.include?(key) }
        @inflight.delete_if { |key, _value| !next_keys.include?(key) }
        removed_persisted_keys.each { |key| @persisted_entries.delete(key) }
        persistence_changed = removed_persisted_keys.any?
        configs.each_with_index do |config, index|
          existing = @entries[config.key]
          existing = nil if existing && existing[:url].to_s != config.url.to_s
          metadata = {
            key: config.key,
            name: config.name,
            icon: index.zero? ? "home" : config.icon,
            url: config.url,
            local: index.zero?,
            auth_configured: index.zero? ? false : credential_resolver.configured?(config),
            version: index.zero? ? HQ::VERSION : existing&.fetch(:version, nil)
          }
          persisted = @persisted_entries[config.key]
          if persisted && !valid_persisted_entry?(persisted, metadata)
            @persisted_entries.delete(config.key)
            persisted = nil
            persistence_changed = true
          end
          @entries[config.key] = if existing
                                   existing.merge(metadata)
                                 else
                                   restored_entry(metadata, persisted)
                                 end
        end
      end
      persist_peer_snapshots! if persistence_changed
    end

    def snapshot
      @mutex.synchronize do
        servers = @entries.values
                          .sort_by { |entry| [entry[:local] ? 0 : 1, entry[:name].to_s.downcase, entry[:key]] }
                          .map { |entry| entry.merge(retry_after_ms: retry_after_ms(entry)) }
        deep_copy(
          schema_version: SCHEMA_VERSION,
          revision: @revision,
          generated_at: Time.now.iso8601,
          servers: servers
        )
      end
    end

    def forget(key)
      forgotten = false
      @mutex.synchronize do
        entry = @entries[key.to_s]
        return false unless entry && !entry[:local]

        @entries[key.to_s] = entry.merge(
          last_success_at: nil,
          stale: false,
          resource_mode: nil,
          agents: [],
          projects: []
        )
        @persisted_entries.delete(key.to_s)
        @revision += 1
        forgotten = true
      end
      persist_peer_snapshots! if forgotten
      forgotten
    end

    def refresh(key, registry:, server_url:, local_service:, token_override: nil, force: false)
      ensure_workers!
      reconcile(registry:, server_url:)
      server_key = key.to_s
      config = config_for(server_key, registry:, server_url:)

      @mutex.synchronize do
        raise RemoteServer::Error.new("Unknown remote server: #{server_key}", status: 404) unless @entries.key?(server_key)

        if @inflight[server_key]
          return {
            accepted: false,
            server_key: server_key,
            revision: @revision,
            retry_after_ms: 0
          }
        end

        entry = @entries.fetch(server_key)
        retry_after = retry_after_ms(entry)
        if !force && retry_after.positive?
          return {
            accepted: false,
            server_key: server_key,
            revision: @revision,
            retry_after_ms: retry_after
          }
        end

        @inflight[server_key] = true
        @entries[server_key] = entry.merge(refreshing: true)
        @revision += 1
      end
      @queue << {
        key: server_key,
        config: config,
        local_service: server_key == "local" ? local_service : nil,
        token_override: token_override.to_s,
        credential_resolver: RemoteCredentialResolver.new(store: RemoteCredentialStore.new(registry: registry))
      }
      refresh_payload(server_key, accepted: true)
    end

    private

    def ensure_workers!
      @worker_mutex.synchronize do
        return if @workers

        @workers = Array.new(@max_workers) do
          Thread.new do
            loop { perform_refresh(@queue.pop) }
          rescue StandardError => e
            @logger.error("RemoteResources") { "Refresh worker stopped: #{e.class} - #{e.message}" }
          end
        end
      end
    end

    def perform_refresh(job)
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      result = fetch_snapshot(job)
      elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      if result[:success]
        record_success(job[:key], result, elapsed_ms)
      else
        record_failure(job[:key], result, elapsed_ms)
      end
    rescue StandardError => e
      elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      record_failure(job[:key], { category: "offline", error: e.class.name }, elapsed_ms)
    ensure
      job[:token_override] = nil if job
    end

    def fetch_snapshot(job)
      if job[:local_service]
        return successful_snapshot(job[:local_service].resource_snapshot, mode: "native")
      end

      client = RemoteClient.new(
        job.fetch(:config),
        open_timeout: OPEN_TIMEOUT,
        read_timeout: READ_TIMEOUT,
        token_override: job[:token_override],
        credential_resolver: job[:credential_resolver]
      )
      response = client.request("GET", "/resources")
      return legacy_snapshot(client) if response[:status].to_i == 404
      return failed_response(response) unless response[:status].to_i.between?(200, 299)

      successful_snapshot(response[:body], mode: "native")
    end

    def legacy_snapshot(client)
      agents = client.request("GET", "/agents")
      return failed_response(agents) unless agents[:status].to_i.between?(200, 299)

      projects = client.request("GET", "/projects")
      return failed_response(projects) unless projects[:status].to_i.between?(200, 299)

      successful_snapshot(
        {
          "schema_version" => SCHEMA_VERSION,
          "agents" => value_for(agents[:body], "agents"),
          "projects" => value_for(projects[:body], "projects")
        },
        mode: "legacy"
      )
    end

    def successful_snapshot(payload, mode:)
      version = value_for(payload, "schema_version").to_i
      unless version == SCHEMA_VERSION
        return {
          success: false,
          category: "incompatible",
          error: "unsupported resource schema #{version}"
        }
      end

      agents = value_for(payload, "agents")
      projects = value_for(payload, "projects")
      unless agents.is_a?(Array) && projects.is_a?(Array) &&
             agents.all?(Hash) && projects.all?(Hash)
        return {
          success: false,
          category: "incompatible",
          error: "resource snapshot must contain complete agent and project arrays"
        }
      end
      {
        success: true,
        version: resource_version(payload),
        update: update_capability(payload),
        agents: agents,
        projects: projects,
        resource_mode: mode
      }
    end

    def failed_response(response)
      error = value_for(response[:body], "error").to_s
      category = if error.include?("rejected broker credentials")
                   "unauthorized"
                 elsif response[:status].to_i == 504
                   "timeout"
                 else
                   "offline"
                 end
      { success: false, category: category, error: error }
    end

    def record_success(key, result, elapsed_ms)
      now = Time.now.iso8601
      persist = false
      @mutex.synchronize do
        entry = @entries[key]
        return unless entry

        persist = !entry[:local]
        @entries[key] = entry.merge(
          status: "online",
          latency_ms: elapsed_ms,
          last_checked_at: now,
          last_success_at: now,
          stale: false,
          refreshing: false,
          error: nil,
          failure_count: 0,
          next_refresh_at: (Time.now + REFRESH_INTERVAL_SECONDS).iso8601,
          retry_after_ms: REFRESH_INTERVAL_SECONDS * 1000,
          resource_mode: result[:resource_mode],
          version: result[:version],
          update: result[:update],
          agents: decorate_resources(result[:agents], entry, kind: "agent"),
          projects: decorate_resources(result[:projects], entry, kind: "project")
        )
        @inflight.delete(key)
        @revision += 1
      end
      persist_peer_snapshots! if persist
      @logger.info("RemoteResources") { "#{key} refreshed in #{elapsed_ms}ms" }
    end

    def record_failure(key, result, elapsed_ms)
      now = Time.now.iso8601
      @mutex.synchronize do
        entry = @entries[key]
        return unless entry

        status = result[:category] == "unauthorized" ? "unauthorized" : "offline"
        failure_count = entry[:failure_count].to_i + 1
        backoff = FAILURE_BACKOFF_SECONDS.fetch(
          [failure_count - 1, FAILURE_BACKOFF_SECONDS.length - 1].min
        )
        @entries[key] = entry.merge(
          status: status,
          latency_ms: elapsed_ms,
          last_checked_at: now,
          stale: !entry[:last_success_at].nil?,
          refreshing: false,
          error: result[:category].to_s,
          failure_count: failure_count,
          next_refresh_at: (Time.now + backoff).iso8601,
          retry_after_ms: backoff * 1000
        )
        @inflight.delete(key)
        @revision += 1
      end
      @logger.warn("RemoteResources") { "#{key} refresh #{result[:category]} after #{elapsed_ms}ms" }
    end

    def decorate_resources(resources, entry, kind:)
      Array(resources).filter_map do |resource|
        next unless resource.is_a?(Hash)

        normalized = resource.each_with_object({}) { |(key, value), result| result[key.to_sym] = value }
        normalized.merge(
          server_key: entry[:key],
          server_name: entry[:name],
          server_local: entry[:local],
          resource_kind: kind
        )
      end
    end

    def empty_entry(metadata)
      metadata.merge(
        status: "loading",
        latency_ms: nil,
        last_checked_at: nil,
        last_success_at: nil,
        stale: false,
        refreshing: false,
        error: nil,
        failure_count: 0,
        next_refresh_at: nil,
        retry_after_ms: 0,
        resource_mode: nil,
        update: nil,
        agents: [],
        projects: []
      )
    end

    def restored_entry(metadata, persisted)
      entry = empty_entry(metadata)
      return entry unless valid_persisted_entry?(persisted, metadata)

      entry.merge(
        last_success_at: value_for(persisted, "last_success_at"),
        stale: true,
        version: value_for(persisted, "version"),
        resource_mode: value_for(persisted, "resource_mode"),
        agents: decorate_resources(value_for(persisted, "agents"), metadata, kind: "agent"),
        projects: decorate_resources(value_for(persisted, "projects"), metadata, kind: "project")
      )
    end

    def load_persisted_entries
      return {} unless @snapshot_path

      payload = FileStore.read_json(@snapshot_path, fallback: {})
      return {} unless value_for(payload, "schema_version").to_i == SNAPSHOT_SCHEMA_VERSION

      Array(value_for(payload, "servers")).each_with_object({}) do |entry, result|
        next unless entry.is_a?(Hash)

        key = value_for(entry, "key").to_s
        next if key.empty? || key == "local"

        result[key] = entry
      end
    rescue StandardError => e
      @logger.warn("RemoteResources") do
        "Failed to load persisted resource snapshots: #{e.class} - #{e.message}"
      end
      {}
    end

    def valid_persisted_entry?(persisted, metadata)
      return false unless persisted.is_a?(Hash)
      return false unless value_for(persisted, "key").to_s == metadata[:key].to_s
      return false unless value_for(persisted, "url").to_s == metadata[:url].to_s
      return false if value_for(persisted, "last_success_at").to_s.empty?

      agents = value_for(persisted, "agents")
      projects = value_for(persisted, "projects")
      agents.is_a?(Array) && projects.is_a?(Array) &&
        agents.all?(Hash) && projects.all?(Hash)
    end

    def persist_peer_snapshots!
      return unless @snapshot_path

      @persistence_mutex.synchronize do
        payload = @mutex.synchronize do
          {
            schema_version: SNAPSHOT_SCHEMA_VERSION,
            saved_at: Time.now.iso8601,
            servers: @entries.values.filter_map do |entry|
              next if entry[:local] || entry[:last_success_at].to_s.empty?

              {
                key: entry[:key],
                url: entry[:url],
                version: entry[:version],
                last_success_at: entry[:last_success_at],
                resource_mode: entry[:resource_mode],
                agents: persisted_resources(entry[:agents]),
                projects: persisted_resources(entry[:projects])
              }
            end
          }
        end
        FileStore.write_json(@snapshot_path, payload)
        persisted = Array(payload[:servers]).to_h { |entry| [entry[:key].to_s, entry] }
        @mutex.synchronize { @persisted_entries = persisted }
      end
    rescue StandardError => e
      @logger.warn("RemoteResources") do
        "Failed to persist resource snapshots: #{e.class} - #{e.message}"
      end
    end

    def persisted_resources(resources)
      Array(resources).map do |resource|
        resource.each_with_object({}) do |(key, value), result|
          name = key.to_s
          next if %w[server_key server_name server_local server_stale resource_kind].include?(name)

          result[name] = value
        end
      end
    end

    def resource_version(payload)
      build = value_for(payload, "build")
      version = build.is_a?(Hash) ? value_for(build, "version").to_s : ""
      version = value_for(payload, "version").to_s if version.empty?
      server = value_for(payload, "server")
      version = value_for(server, "version").to_s if version.empty? && server.is_a?(Hash)
      version.empty? ? nil : version
    end

    def update_capability(payload)
      server = value_for(payload, "server")
      update = value_for(server, "update")
      return nil unless update.is_a?(Hash) && value_for(update, "available") == true

      { available: true, detail: value_for(update, "detail").to_s }
    end

    def config_for(key, registry:, server_url:)
      return LocalConfig.new(key: "local", name: "Local", url: server_url.to_s) if key == "local"

      Array(registry.remote_servers).find { |config| config.key == key }
    end

    def refresh_payload(key, accepted:)
      {
        accepted: accepted,
        server_key: key,
        revision: @mutex.synchronize { @revision },
        retry_after_ms: 0
      }
    end

    def retry_after_ms(entry)
      value = entry[:next_refresh_at].to_s
      return 0 if value.empty?

      [((Time.iso8601(value) - Time.now) * 1000).ceil, 0].max
    rescue ArgumentError
      0
    end

    def value_for(hash, key)
      return nil unless hash.is_a?(Hash)

      hash[key] || hash[key.to_sym]
    end

    def deep_copy(value)
      Marshal.load(Marshal.dump(value))
    end
  end

  class RemoteClient
    DEFAULT_TIMEOUT = 5

    def initialize(config, timeout: DEFAULT_TIMEOUT, open_timeout: nil, read_timeout: nil, token_override: nil,
                   credential_resolver: nil)
      @config = config
      @base_uri = URI.parse(config.url)
      @open_timeout = open_timeout || timeout
      @read_timeout = read_timeout || timeout
      @token_override = token_override.to_s
      @credential_resolver = credential_resolver
      @credential = resolve_credential
    end

    def request(method, path, body: nil, query: nil)
      uri = target_uri(path, query)
      response = perform_request(method, uri, body)
      response_payload(response, raw_body: attachment_blob_path?(path))
    rescue Net::OpenTimeout, Net::ReadTimeout
      {
        status: 504,
        body: { error: "Remote server #{@config.key} timed out" }
      }
    rescue SystemCallError, IOError, SocketError, OpenSSL::SSL::SSLError => e
      {
        status: 502,
        body: { error: "Remote server #{@config.key} is unreachable: #{e.message}" }
      }
    end

    private

    def target_uri(path, query)
      target_path = path.to_s
      target_path = "/#{target_path}" unless target_path.start_with?("/")
      base_path = @base_uri.path.to_s.sub(%r{/+\z}, "")
      uri = @base_uri.dup
      uri.path = "#{base_path}#{target_path}"
      uri.query = query.to_s.empty? ? nil : query.to_s
      uri
    end

    def perform_request(method, uri, body)
      request = request_for(method, uri)
      request["Accept"] = "application/json"
      token = @credential.token.to_s
      request["Authorization"] = "Bearer #{token}" unless token.to_s.empty?
      if request.request_body_permitted?
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(body || {})
      end

      Net::HTTP.start(
        uri.hostname,
        uri.port,
        use_ssl: uri.scheme == "https",
        open_timeout: @open_timeout,
        read_timeout: @read_timeout
      ) do |http|
        http.request(request)
      end
    end

    def request_for(method, uri)
      klass = {
        "GET" => Net::HTTP::Get,
        "POST" => Net::HTTP::Post,
        "PUT" => Net::HTTP::Put,
        "PATCH" => Net::HTTP::Patch,
        "DELETE" => Net::HTTP::Delete
      }.fetch(method.to_s.upcase) do
        raise RemoteServer::Error.new("Unsupported broker method: #{method}", status: 400)
      end
      klass.new(uri)
    end

    def response_payload(response, raw_body: false)
      content_type = response["content-type"].to_s
      if [401, 403].include?(response.code.to_i)
        @credential_resolver&.rejected!(@credential, @config)
        return {
          status: 502,
          body: { error: "Remote server #{@config.key} rejected broker credentials" }
        }
      end

      if content_type.start_with?("application/json") && !raw_body
        parsed = JSON.parse(response.body.to_s)
        @credential_resolver&.verified!(@credential, @config) if response.code.to_i.between?(200, 299)
        parsed = redact_value(parsed) if response.code.to_i >= 400
        return {
          status: response.code.to_i,
          body: parsed.is_a?(Hash) ? parsed : { data: parsed },
          content_type: content_type.empty? ? "application/json" : content_type,
          headers: proxy_response_headers(response)
        }
      end

      if response.code.to_i >= 400
        return {
          status: response.code.to_i,
          body: { error: redact_value(response.body.to_s.empty? ? response.message : response.body.to_s) }
        }
      end

      {
        status: response.code.to_i,
        body: response.body.to_s,
        content_type: content_type.empty? ? "application/octet-stream" : content_type,
        headers: proxy_response_headers(response),
        raw_body: raw_body
      }
    rescue JSON::ParserError
      {
        status: response.code.to_i >= 400 ? response.code.to_i : 502,
        body: { error: "Remote server #{@config.key} returned invalid JSON" }
      }
    end

    def redact_value(value)
      token = @credential.token.to_s
      return value if token.empty?

      case value
      when Hash
        value.transform_values { |item| redact_value(item) }
      when Array
        value.map { |item| redact_value(item) }
      when String
        value.gsub(token, "[REDACTED]")
      else
        value
      end
    end

    def attachment_blob_path?(path)
      path.to_s.match?(%r{\A/attachments/[^/]+/blob\z})
    end

    def resolve_credential
      if !@token_override.empty? && @credential_resolver
        return @credential_resolver.transient(@config, @token_override)
      end
      return @credential_resolver.resolve(@config) if @credential_resolver

      RemoteCredentialResolver::Credential.new(
        server_key: @config.key,
        token: @token_override.empty? ? @config.resolved_token : @token_override,
        source: "legacy",
        state: "legacy"
      )
    rescue RemoteCredentialResolver::Error => e
      raise RemoteServer::Error.new(e.message, status: 502)
    end

    def proxy_response_headers(response)
      headers = {}
      %w[cache-control etag x-content-type-options content-disposition].each do |name|
        value = response[name]
        headers[name.split("-").map(&:capitalize).join("-")] = value if value
      end
      headers
    end
  end

  class RemoteBroker
    LOOPBACK_PEER_KEY = /\Aloopback-(\d{1,5})\z/
    RESOURCE_ROOTS = %w[appearance activity agents projects attachments].freeze

    LocalServerConfig = Struct.new(:key, :name, :url, keyword_init: true) do
      def resolved_token
        ""
      end
    end

    def initialize(registry:, server_url: nil, timeout: RemoteClient::DEFAULT_TIMEOUT, logger: HQ.logger)
      @registry = registry
      @server_url = server_url.to_s
      @timeout = timeout
      @logger = logger
      @credential_resolver = RemoteCredentialResolver.new(store: RemoteCredentialStore.new(registry: registry))
    end

    def servers
      [server_payload(local_config, local: true)] +
        remote_configs.map { |config| server_payload(config, local: false) }
    end

    def proxy(key, method, path, body, request)
      config = find_config!(key)
      raise RemoteServer::Error.new("Cannot proxy to local server", status: 400) if local_key?(config.key)
      unless resource_path?(path)
        raise RemoteServer::Error.new("Peer access is limited to agents, projects, and attachments", status: 404)
      end

      response = RemoteClient.new(
        config,
        timeout: @timeout,
        token_override: remote_server_token(request),
        credential_resolver: @credential_resolver
      ).request(method, path, body:, query: request&.query)
      log_recoverable_activity_failure(config.key, method, path, response) if response[:status].to_i >= 500
      response
    end

    def update(key, request)
      config = configured_remote!(key)

      response = RemoteClient.new(
        config,
        timeout: @timeout,
        token_override: remote_server_token(request),
        credential_resolver: @credential_resolver
      ).request("POST", "/update", body: {})
      return response[:body] if response[:status].to_i.between?(200, 299)

      detail = response[:body].is_a?(Hash) ? response[:body][:error] || response[:body]["error"] : nil
      raise RemoteServer::Error.new(detail.to_s.empty? ? "Remote server #{config.key} did not accept an update" : detail,
                                    status: response[:status].to_i)
    end

    private

    def log_recoverable_activity_failure(peer_key, method, path, response)
      return unless path.to_s.split("/").reject(&:empty?).first == "activity"
      response_body = response[:body]
      error = if response_body.is_a?(Hash)
                response_body[:error] || response_body["error"]
              end
      return if error.to_s.include?("rejected broker credentials")

      @logger.warn("RemoteBroker") do
        "Peer activity fetch failed peer=#{peer_key.inspect} method=#{method.to_s.upcase} " \
          "path=#{path.to_s.inspect} status=#{response[:status].to_i}; treating as recoverable"
      end
    end

    def remote_configs
      Array(@registry.remote_servers)
    end

    def local_config
      LocalServerConfig.new(
        key: "local",
        name: "Local",
        url: @server_url.empty? ? nil : @server_url
      )
    end

    def find_config!(key)
      value = key.to_s
      return local_config if local_key?(value)

      configured = remote_configs.find { |config| config.key == value }
      return configured if configured
      return loopback_config(value) if loopback_key?(value)

      raise RemoteServer::Error.new("Unknown remote server: #{key}", status: 404)
    end

    def configured_remote!(key)
      config = remote_configs.find { |candidate| candidate.key == key.to_s }
      return config if config

      raise RemoteServer::Error.new("Unknown configured remote server: #{key}", status: 404)
    end

    def local_key?(key)
      key.to_s == "local"
    end

    def loopback_key?(key)
      match = key.to_s.match(LOOPBACK_PEER_KEY)
      return false unless match

      port = match[1].to_i
      port.positive? && port <= 65_535
    end

    def loopback_config(key)
      port = key.to_s.match(LOOPBACK_PEER_KEY)[1].to_i
      LocalServerConfig.new(
        key: key,
        name: "Loopback #{port}",
        url: "http://127.0.0.1:#{port}"
      )
    end

    def remote_server_token(request)
      value = request&.[]("X-Tycho-Remote-Server-Token").to_s
      value.empty? ? request&.[]("x-tycho-remote-server-token").to_s : value
    end

    def server_payload(config, local:)
      {
        key: config.key,
        name: config.name,
        icon: local ? "home" : (config.respond_to?(:icon) ? config.icon : "server"),
        url: config.url,
        local: local,
        auth_configured: local ? false : @credential_resolver.configured?(config),
        version: local ? HQ::VERSION : nil
      }
    end

    def resource_path?(path)
      root = path.to_s.split("/").reject(&:empty?).first
      RESOURCE_ROOTS.include?(root)
    end
  end

  class RemoteService
    ATTACHMENT_CONTENT_LIMIT = 512 * 1024
    HTML_ATTACHMENT_CONTENT_LIMIT = 5_000_000
    ATTACHMENT_TEXT_SNIFF_LIMIT = 64 * 1024
    HTML_PREVIEW_ASSET_LIMIT = 2 * 1024 * 1024
    HTML_PREVIEW_ASSET_TYPES = {
      ".css" => "text/css",
      ".gif" => "image/gif",
      ".jpeg" => "image/jpeg",
      ".jpg" => "image/jpeg",
      ".js" => "application/javascript",
      ".mjs" => "application/javascript",
      ".png" => "image/png",
      ".svg" => "image/svg+xml",
      ".webp" => "image/webp",
      ".woff" => "font/woff",
      ".woff2" => "font/woff2"
    }.freeze
    MAX_PULL_REQUEST_INBOX_ITEMS = 100
    MAX_PROMPT_PULL_REQUEST_COMMENT_BYTES = 8 * 1024
    PROMPT_CLIENT_REQUEST_ID_PATTERN = /\Aclient-[a-zA-Z0-9-]{1,100}\z/
    IMAGE_CONTENT_TYPES = {
      ".gif" => "image/gif",
      ".heic" => "image/heic",
      ".jpeg" => "image/jpeg",
      ".jpg" => "image/jpeg",
      ".png" => "image/png",
      ".svg" => "image/svg+xml; charset=utf-8",
      ".webp" => "image/webp"
    }.freeze

    Error = RemoteServer::Error
    attr_reader :registry, :server_url

    def initialize(registry: Registry.new, server_url: nil, public_url: nil, auth_required: false,
                   push_subscription_store: nil,
                   push_notification_store: nil,
                   web_push_notifier: nil,
                   schedule_daemon_supervisor: nil,
                   restartable: false,
                   tycho_updater: nil,
                   skill_installer: nil,
                   github_client: GitHubAPIClient.new,
                   pull_request_diff_store: PullRequestDiff::Store.new,
                   agent_activity_snapshot: AgentActivitySnapshot.new,
                   conversation_blocks_cache: ConversationBlocksCache.new,
                   agent_list_cache: AgentListCache.new,
                   project_metadata_cache: ProjectGitMetadataCache.new,
                   project_metadata_demand: nil,
                   queue_processor_active: nil,
                   clock: -> { Time.now })
      @registry = registry
      @queue_processor_active = queue_processor_active
      @clock = clock
      @project_metadata_cache = project_metadata_cache
      @project_metadata_demand = project_metadata_demand
      @projects = registry.projects.map { |config| @project_metadata_cache.apply(Project.new(config)) }
      @agent_store = AgentStore.new(@projects)
      @project_deletion = ProjectDeletion.new(registry:)
      @agent_archive_store = AgentArchiveStore.new
      state_root = File.dirname(AGENTS_FILE)
      @push_subscription_store = push_subscription_store || PushSubscriptionStore.new(
        path: File.join(state_root, File.basename(PUSH_SUBSCRIPTIONS_FILE))
      )
      @push_notification_store = push_notification_store || PushNotificationStore.new(
        path: File.join(state_root, File.basename(PUSH_NOTIFICATIONS_FILE))
      )
      @web_push_notifier = web_push_notifier || WebPushNotifier.new(
        subscription_store: @push_subscription_store,
        vapid_path: File.join(state_root, File.basename(WEB_PUSH_VAPID_FILE))
      )
      @schedule_daemon_supervisor = schedule_daemon_supervisor
      @server_url = server_url.to_s
      @public_url = public_url.to_s
      @auth_required = auth_required ? true : false
      @restartable = restartable ? true : false
      @tycho_updater = tycho_updater || TychoUpdater.new
      skills_home = HQ.env_present("TYCHO_SKILLS_HOME", Dir.home)
      @skill_installer = skill_installer || SkillInstaller.new(home: skills_home)
      @github_client = github_client
      @pull_request_diff_store = pull_request_diff_store
      @agent_activity_snapshot = agent_activity_snapshot
      @conversation_blocks_cache = conversation_blocks_cache
      @agent_list_cache = agent_list_cache
      @pull_request_fetch_lock = Mutex.new
      @pull_request_fetches = {}
      @archived_query_lock = Mutex.new
      @archived_query_cache = {}
    end

    def add_remote_server(body)
      name = body["name"].to_s.strip
      url = body["url"].to_s.strip
      token = body["token"].to_s
      raise Error.new("Server name is required", status: 400) if name.empty?
      validate_ad_hoc_remote_url!(url)

      config = RemoteServerConfig.new(key: "candidate", name: name, url: url.sub(%r{/+\z}, ""), token:, token_env: "")
      response = RemoteClient.new(config).request("GET", "/agents")
      unless response[:status].to_i.between?(200, 299)
        detail = response.dig(:body, "error") || response.dig(:body, :error) || response[:status]
        raise Error.new("#{name} rejected the agent request: #{detail}", status: 502)
      end

      stored = @registry.add_remote_server!(name:, url:)
      broker = RemoteBroker.new(registry: @registry, server_url: @server_url)
      {
        server: broker.servers.find { |server| server[:key] == stored.key },
        servers: broker.servers
      }
    rescue ConfigError => e
      raise Error.new(e.message, status: 400)
    end

    def update_remote_server(key, body)
      updated = @registry.update_remote_server!(
        key,
        name: body["name"],
        icon: body["icon"]
      )
      broker = RemoteBroker.new(registry: @registry, server_url: @server_url)
      {
        server: broker.servers.find { |server| server[:key] == updated.key },
        servers: broker.servers
      }
    rescue ConfigError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown") ? 404 : 400)
    end

    def save_remote_server_credential(key, body)
      config = Array(@registry.remote_servers).find { |server| server.key == key.to_s }
      raise Error.new("Unknown remote server: #{key}", status: 404) unless config
      unless config.token_env.to_s.empty?
        raise Error.new(
          "Remote server #{key} uses external credential #{config.token_env}; update that source on this Tycho host",
          status: 409
        )
      end

      token = body["token"].to_s
      raise Error.new("Remote token is required", status: 400) if token.empty?

      store = RemoteCredentialStore.new(registry: @registry)
      resolver = RemoteCredentialResolver.new(store: store)
      response = RemoteClient.new(config, credential_resolver: resolver, token_override: token).request("GET", "/agents")
      unless response[:status].to_i.between?(200, 299)
        detail = response.dig(:body, "error") || response.dig(:body, :error) || response[:status]
        raise Error.new("Remote server #{key} rejected the credential: #{detail}", status: 502)
      end

      resolver.save(config, token: token, verified: true)
      {
        credential: remote_credential_metadata(config, resolver),
        servers: RemoteBroker.new(registry: @registry, server_url: @server_url).servers
      }
    end

    def remove_remote_server(key)
      removed = @registry.remove_remote_server!(key)
      RemoteCredentialStore.new(registry: @registry).remove_server(key)
      broker = RemoteBroker.new(registry: @registry, server_url: @server_url)
      {
        removed: removed,
        servers: broker.servers
      }
    rescue ConfigError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown") ? 404 : 400)
    end

    def remote_credential_metadata(config, resolver)
      credential = resolver.resolve(config)
      metadata = resolver.store.metadata(config.key).fetch(credential.source, {})
      {
        server_key: config.key,
        source: credential.source,
        state: credential.state,
        origin: metadata["origin"],
        verified_at: metadata["verified_at"],
        rejected_at: metadata["rejected_at"]
      }
    end

    def agents
      all_agents = read_all_agents.reject(&:archived?)
      context = delegation_reference_context(all_agents)
      relationships = delegation_relationship_context
      visible_agents(all_agents).map do |agent|
        agent_payload(agent, reference_context: context, relationship_context: relationships)
      end
    end

    def agent_activity
      @agent_activity_snapshot.snapshot
    end

    def archived_agents(params = {})
      page = positive_integer(params["page"], default: 1, name: "page")
      raise Error.new("page must be at most 1000000", status: 400) if page > 1_000_000
      per_page = positive_integer(params["per_page"], default: 50, name: "per_page")
      raise Error.new("per_page must be at most 100", status: 400) if per_page > 100

      project_key = params["project_key"].to_s.strip
      query = params["q"].to_s.strip.downcase
      archive_snapshot = @agent_archive_store.all
      active_keys = load_all_agents.map(&:key).sort
      projects_by_key = @projects.to_h { |project| [project.key, project] }
      # Branch search uses only last observed metadata. Searching never requests Git.
      # Cold projects have no branch match until a detail view has read that project.
      project_search_revision = @projects.map do |project|
        [project.key, project.name, project.group, project.branch]
      end
      cache_key = [archive_snapshot.object_id, active_keys, project_search_revision, project_key, query]
      records = @archived_query_lock.synchronize do
        @archived_query_cache[cache_key] ||= begin
          active_index = active_keys.to_h { |key| [key, true] }
          matches = archive_snapshot.select do |record|
            !active_index[record.agent.key] && archived_agent_visible?(record.agent)
          end
          matches.select! { |record| record.agent.project_key == project_key } unless project_key.empty?
          unless query.empty?
            matches.select! do |record|
              agent = record.agent
              project = projects_by_key[agent.project_key]
              [
                agent.key,
                agent.display_name,
                agent.project_key,
                agent.status,
                agent.last_summary,
                project&.name,
                project&.group,
                project&.branch
              ]
                .compact.any? { |value| value.to_s.downcase.include?(query) }
            end
          end
          matches.sort_by { |record| record.agent.archived_at || Time.at(0) }.reverse.freeze
        end
        @archived_query_cache.shift while @archived_query_cache.length > 8
        @archived_query_cache.fetch(cache_key)
      end
      total = records.length
      page_records = if total.zero? || page > (total.to_f / per_page).ceil
                       []
                     else
                       records.slice((page - 1) * per_page, per_page) || []
                     end
      reference_context = delegation_reference_context
      relationship_context = delegation_relationship_context
      total_pages = (total.to_f / per_page).ceil
      {
        agents: page_records.map do |record|
          agent_list_payload(
            record.agent,
            reference_context: reference_context,
            relationship_context: relationship_context
          )
        end,
        pagination: {
          page: page,
          per_page: per_page,
          total: total,
          total_pages: total_pages,
          next_page: page < total_pages ? page + 1 : nil
        }
      }
    end

    def live_snapshot
      ScheduleStore.new.with_lock do
        agents = cached_all_agents
        resources = resource_snapshot(all_agents: agents).slice(:agents, :projects)
        { resources:, schedules: scheduler.list(agents:), daemon: schedule_daemon }
      end
    end

    def resource_snapshot(all_agents: load_all_agents)
      agents = visible_agents(all_agents)
      reference_context = delegation_reference_context(all_agents)
      relationship_context = delegation_relationship_context
      agents_by_project = agents.group_by(&:project_key)
      {
        schema_version: RemoteResourceCatalog::SCHEMA_VERSION,
        generated_at: Time.now.iso8601,
        build: {
          version: HQ::VERSION
        },
        server: {
          update: @tycho_updater.status
        },
        agents: agents.map { |agent| agent_list_payload(agent, reference_context:, relationship_context:) },
        projects: visible_projects.map do |project|
          project_list_payload(project, agents: agents_by_project.fetch(project.key, []))
        end
      }
    end

    def agent(key)
      agent_payload(find_agent_reference!(key))
    end

    # A compact, source-shaped feed for Second Brain reconciliation. The group
    # map is deliberately live configuration, while run provenance stays in
    # the persisted run record.
    def memory_handoffs
      projects = @projects.each_with_object({}) do |project, result|
        group = project.group.to_s
        result[project.key] = group if %w[Personal Cookpad].include?(group)
      end
      runs = load_all_agents.flat_map do |agent|
        next [] unless projects.key?(agent.project_key)

        agent.runs.filter_map do |run|
          handoff = MemoryHandoff.normalize(run.metadata.is_a?(Hash) ? run.metadata["memory_handoff"] : nil)
          next unless run.run_id.to_s.strip != "" && run.finished_at && run.status == "success" && handoff

          {
            run_id: run.run_id,
            finished_at: run.finished_at.iso8601,
            status: run.status,
            project: agent.project_key,
            metadata: { memory_handoff: handoff }
          }
        end
      end
      {
        server: ServerIdentity.load.fetch("id"),
        projects: projects,
        runs: runs.sort_by { |run| [run[:finished_at], run[:run_id]] }
      }
    end

    def agent_debug(key)
      agent = find_agent!(key)
      memory_events = AgentMemory.new(agent).events
      {
        agent: agent_payload(agent),
        run: agent_run_debug_payload(agent),
        files: agent_debug_files(agent),
        memory: {
          exists: File.exist?(agent.memory_path),
          event_count: memory_events.length,
          event_types: count_values(memory_events.map { |event| event["type"].to_s.empty? ? "unknown" : event["type"].to_s }),
          conversation_event_count: memory_events.count { |event| %w[system_prompt user_message assistant_message].include?(event["type"]) },
          assistant_message_count: memory_events.count { |event| event["type"] == "assistant_message" },
          run_summary_count: memory_events.count { |event| event["type"] == "run_summary" },
          last_event: memory_events.last
        },
        recent_app_log: filtered_log_tail(LOG_FILE, agent.key, 50)
      }
    end

    def agent_log(key, params)
      agent = find_agent!(key)
      type = params.fetch("type", "raw").to_s
      tail = bounded_tail(params["tail"], default: 200, max: 1_000)
      path = agent_log_path(agent, type)
      {
        agent_key: agent.key,
        type: type,
        path: path,
        exists: File.file?(path),
        tail: type == "app" ? filtered_log_tail(path, agent.key, tail) : file_tail(path, tail)
      }
    end

    def agent_memory_capture_dry_run(key)
      agent = find_agent!(key)
      lines = current_agent_run_lines(agent)
      conversation, system = Parser.parse_stream(lines, agent_type: agent.agent)
      assistant_messages = conversation.select { |entry| entry.role == "assistant" }
      tool_entries = system.reject { |entry| entry.type == :usage }
      usage_entries = system.select { |entry| entry.type == :usage }
      {
        agent_key: agent.key,
        raw_log_path: agent.raw_log_path,
        raw_log_exists: File.exist?(agent.raw_log_path),
        current_run_line_count: lines.length,
        conversation_entry_count: conversation.length,
        assistant_message_count: assistant_messages.length,
        system_entry_count: system.length,
        tool_entry_count: tool_entries.length,
        usage_entry_count: usage_entries.length,
        would_append_run_summary: !agent.last_summary.to_s.strip.empty?,
        summary: agent.last_summary,
        status: agent.effective_status
      }
    rescue StandardError => e
      {
        agent_key: key.to_s,
        error: e.message,
        error_class: e.class.name
      }
    end

    def rebuild_agent_memory(key)
      agent = find_agent!(key)
      written = AgentChatLog.new(agent).rebuild_memory_from_raw_log!
      raise Error.new("Unable to rebuild memory from raw log", status: 422) unless written
      save_agent(agent)

      {
        agent_key: agent.key,
        memory_path: agent.memory_path,
        event_count: written
      }
    end

    def agent_focus(key)
      AgentFocus.new(find_agent_reference!(key)).read
    rescue AgentFocus::Error => e
      raise Error.new(e.message, status: 422)
    end

    def update_agent_focus(key, attrs)
      find_agent!(key)
      result = nil
      @agent_store.update_agent!(key) do |agent|
        result = AgentFocus.new(agent).replace(attrs["sections"], expected_revision: attrs["revision"])
      end
      result
    rescue AgentFocus::Conflict => e
      raise Error.new(e.message, status: 409)
    rescue AgentFocus::Error => e
      raise Error.new(e.message, status: 422)
    end

    def focus_payload(agent)
      document = AgentFocus.new(agent).read
      attachments = agent.attachments
      document.merge("sections" => document["sections"].map do |section|
        section.merge("items" => section["items"].map do |item|
          item.merge("attachments" => item["attachments"].map { |entry| focus_attachment_payload(agent, entry, attachments) })
        end)
      end)
    rescue AgentFocus::Error => e
      { "revision" => nil, "sections" => [], "error" => e.message }
    end

    def focus_attachment_payload(agent, entry, attachments)
      return entry unless entry["type"] == "file"

      source = attachments.find { |attachment| attachment["path"] == entry["path"] }
      return entry.merge("unavailable" => true) unless source

      attachment_payload(agent, source).merge("title" => entry["title"])
    end

    def agent_pull_requests(key)
      ensure_github_enabled!
      agent = find_agent!(key)
      references = agent_pull_request_references(agent)
      snapshots = @pull_request_diff_store.all
      catalog = pull_request_catalog(agent).discover(references, metadata_by_id: snapshots)
      references.map do |reference|
        pull_request_reference_payload(reference, catalog[reference.id], snapshots[reference.id])
      end
    end

    def agent_pull_request_listing(key)
      agent = find_agent!(key)
      pull_requests = agent_pull_requests(key)
      { pull_requests:, catalog_revision: pull_request_catalog(agent).revision }
    end

    def add_agent_pull_request(key, attrs)
      agent = find_agent!(key)
      ensure_github_enabled!
      reference = PullRequestDiff.manual_reference_from_url(attrs["url"], agent_key: agent.key)
      catalog = pull_request_catalog(agent)
      catalog.add(reference, expected_revision: attrs["catalog_revision"])
      listing = agent_pull_request_listing(key)
      listing.merge(pull_request_id: reference.id)
    rescue PullRequestDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def remove_agent_pull_request(key, id, attrs)
      agent = find_agent!(key)
      ensure_github_enabled!
      reference = pull_request_reference!(agent, id)
      catalog = pull_request_catalog(agent)
      catalog.remove(reference.id, expected_revision: attrs["catalog_revision"])
      {
        removed: true,
        pull_request_id: id.to_s,
        pull_requests: agent_pull_requests(key),
        catalog_revision: catalog.revision
      }
    rescue PullRequestDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def refresh_agent_pull_request_metadata(key)
      agent = find_agent!(key)
      ensure_github_enabled!
      references = agent_pull_request_references(agent)
      catalog_store = pull_request_catalog(agent)
      catalog_store.discover(references)
      refreshed = []
      failed = []
      references.each do |reference|
        refreshed << [reference, github_provider.metadata(reference)]
      rescue PullRequestDiff::Error => e
        failed << {
          id: reference.id,
          repository: reference.repository,
          number: reference.number,
          error: e.message
        }
      end
      catalog = catalog_store.save_all_metadata(refreshed)
      snapshots = @pull_request_diff_store.all
      {
        pull_requests: references.map do |reference|
          pull_request_reference_payload(reference, catalog[reference.id], snapshots[reference.id])
        end,
        catalog_revision: catalog_store.revision,
        refreshed: refreshed.map { |reference, _metadata| reference.id },
        failed:
      }
    end

    def agent_pull_request_comments(key, id)
      pull_request_review(key, id).comments
    rescue GitHubAPIClient::Error, PullRequestDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def post_agent_pull_request_comment(key, id, body)
      pull_request_review(key, id).post(body)
    rescue GitHubAPIClient::Error, PullRequestDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def pull_request_review(key, id)
      ensure_github_enabled!
      agent = find_agent!(key)
      reference = pull_request_reference!(agent, id)
      PullRequestReview.new(client: @github_client, reference:,
                            snapshot: @pull_request_diff_store.fetch(reference.id))
    end

    def agent_pull_request_diff(key, id)
      ensure_github_enabled!
      agent = find_agent!(key)
      reference = pull_request_reference!(agent, id)
      snapshot = @pull_request_diff_store.fetch(reference.id)
      raise Error.new("Pull request diff has not been fetched yet", status: 404) unless snapshot
      return snapshot if PullRequestDiff.current_snapshot?(snapshot)

      refresh_pull_request_snapshot(reference)
    rescue PullRequestDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def refresh_agent_pull_request_diff(key, id)
      agent = find_agent!(key)
      ensure_github_enabled!
      reference = pull_request_reference!(agent, id)
      refresh_pull_request_snapshot(reference)
    rescue PullRequestDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def refresh_agent_pull_requests(key)
      agent = find_agent!(key)
      ensure_github_enabled!
      refreshed = []
      failed = []
      agent_pull_request_references(agent).each do |reference|
        refreshed << refresh_pull_request_snapshot(reference)
      rescue PullRequestDiff::Error => e
        failed << {
          id: reference.id,
          repository: reference.repository,
          number: reference.number,
          error: e.message
        }
      end
      { refreshed: refreshed, failed: failed }
    end

    def schedules(include_archived: false)
      scheduler.list(agents: cached_all_agents, include_archived:)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    end

    def schedule_daemon
      scheduler.daemon_state.to_hash
    end

    def schedule(key)
      found = schedules.find { |item| item[:key] == key.to_s }
      raise Error.new("Unknown schedule: #{key}", status: 404) unless found

      found
    end

    def schedule_message_file(key, request: nil)
      schedule = find_schedule_definition!(key)
      raise Error.new("Schedule #{key.inspect} is not using file-based message mode") unless schedule.message_source == "file"

      requested_path = request&.query_params&.fetch("path", nil)
      message_file = requested_path.to_s.strip
      message_file = schedule.message_file.to_s if message_file.empty?
      raise Error.new("Schedule #{key.inspect} has no message file", status: 400) if message_file.empty?

      path = resolve_schedule_message_path!(key, message_file)
      {
        message_file: message_file,
        content: File.read(path)
      }
    rescue Errno::ENOENT => e
      raise Error.new(e.message, status: 404)
    end

    def update_schedule_message_file(key, attrs)
      schedule = find_schedule_definition!(key)
      raise Error.new("Schedule #{key.inspect} is not using file-based message mode") unless schedule.message_source == "file"

      message_file = required_text(attrs, "message_file", fallback: "message_file").to_s.strip
      path = resolve_schedule_message_path!(key, message_file)
      File.write(path, attrs["content"].to_s)
      { message_file: message_file, content: attrs["content"].to_s }
    end

    def create_schedule(attrs)
      created = schedule_registry.create(attrs)
      schedule(created.key)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    end

    def create_agent_loop(key, attrs)
      now = Time.now
      agents = load_all_agents
      agent = agents.find { |candidate| candidate.key == key.to_s }
      raise Error.new("Unknown agent: #{key}", status: 404) unless agent

      interval = Integer(attrs["interval_minutes"].to_s, 10)
      ends_at = Time.iso8601(required_text(attrs, "ends_at", fallback: "ends_at"))
      schedule_key = required_text(attrs, "schedule_key", fallback: "schedule_key").strip
      name = attrs["name"].to_s.strip
      name = "Loop #{agent.name || agent.key}" if name.empty?
      message = required_text(attrs, "message", fallback: "message").strip
      result = scheduler.create_agent_loop!(
        agent:, agents: sort_agents(agents), schedule_key:, name:, interval_minutes: interval,
        ends_at:, message:, now:
      )

      {
        schedule: result.fetch(:schedule),
        agent: agent_payload(result.fetch(:agent)),
        daemon: ensure_loop_schedule_daemon
      }
    rescue ArgumentError, TypeError
      raise Error.new("Loop interval and end time must be valid", status: 400)
    rescue Scheduler::LoopStartError => e
      raise Error.new(e.message, status: 409)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    end

    def update_schedule(key, attrs)
      schedule_registry.update(key, attrs)
      schedule(key)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown schedule:") ? 404 : 400)
    end

    def delete_schedule(key)
      result = scheduler.remove(key)
      detached_agents = result.fetch(:agents)
      {
        deleted: true,
        key: key.to_s,
        detached_agent_keys: detached_agents.map(&:key),
        agents: detached_agents.map { |agent| agent_payload(agent) },
        agent: detached_agents.one? ? agent_payload(detached_agents.first) : nil
      }
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def schedule_message(key)
      schedule_message_payload(schedule_definition!(key))
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def update_schedule_message(key, attrs)
      schedule = schedule_definition!(key)
      raise ScheduleRegistry::Error, "Schedule #{key.inspect} does not use a message_file" unless schedule.message_source == "file"

      File.write(schedule.message_path, attrs["content"].to_s)
      schedule_message_payload(schedule)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def run_schedule(key)
      schedule_result(scheduler.run_now(key))
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def schedule_result(result)
      if result.fetch(:status) == :failed
        raise Error.new(result.fetch(:error), status: 409)
      end
      unless result.fetch(:status) == :started
        raise Error.new("Schedule did not start: #{result.fetch(:status)}", status: 409)
      end

      {
        schedule: result.fetch(:schedule),
        agent: result[:agent] ? agent_payload(result[:agent]) : nil
      }.compact
    end

    def refresh_schedule_session(key)
      schedule_result(scheduler.refresh_session(key))
    rescue Scheduler::RefreshError => e
      raise Error.new(e.message, status: 409)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def archive_schedule_session(key)
      scheduler.archive_session(key)
    rescue Scheduler::ArchiveError => e
      raise Error.new(e.message, status: 409, details: { reason: e.reason })
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def archive_schedule_sessions
      scheduler.archive_sessions
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    end

    def archive_schedule(key)
      scheduler.archive(key)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 409)
    end

    def pause_schedule(key)
      scheduler.pause(key)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def resume_schedule(key)
      result = scheduler.resume(key)
      if result.fetch(:status) == :failed
        raise Error.new(result.fetch(:error), status: 409)
      end

      {
        schedule: result.fetch(:schedule),
        agent: result[:agent] ? agent_payload(result[:agent]) : nil
      }.compact
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def resume_and_run_schedule(key)
      schedule_result(scheduler.resume_and_run_now(key))
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 404)
    end

    def reload_schedules
      scheduler.validate!
      { ok: true }
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    end

    def start_schedule_daemon(attrs = {})
      scheduler.validate!
      schedule_daemon_supervisor.start!(
        interval: attrs["interval"],
        dry_run: truthy?(attrs["dry_run"])
      )
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    rescue ScheduleDaemonSupervisor::Error => e
      raise Error.new(e.message, status: 409)
    end

    def stop_schedule_daemon
      schedule_daemon_supervisor.stop!
    rescue ScheduleDaemonSupervisor::Error => e
      raise Error.new(e.message, status: 409)
    end

    def restart_schedule_daemon(attrs = {}, command: nil)
      scheduler.validate!
      schedule_daemon_supervisor.restart!(
        interval: attrs["interval"],
        dry_run: truthy?(attrs["dry_run"]),
        command: command
      )
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    rescue ScheduleDaemonSupervisor::Error => e
      raise Error.new(e.message, status: 409)
    end

    def restart_running_schedule_daemon(command:)
      scheduler.validate!
      schedule_daemon_supervisor.restart_if_running!(command: command)
    rescue ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 400)
    rescue ScheduleDaemonSupervisor::Error => e
      raise Error.new(e.message, status: 409)
    end

    def attachment(id)
      agent, attachment = RequestTiming.measure("attachment_lookup") { find_attachment!(id) }
      payload = attachment_payload(agent, attachment)
      return payload unless payload["type"].to_s == "file"
      return payload unless %w[html markdown text].include?(payload["format"].to_s)

      path = attachment_file_path(attachment, agent.workspace)
      unless path && File.file?(path)
        payload["content_error"] = "Attachment file is not readable."
        return payload
      end

      size = File.size(path)
      content_limit = payload["format"].to_s == "html" ? HTML_ATTACHMENT_CONTENT_LIMIT : ATTACHMENT_CONTENT_LIMIT
      payload["content"] = RequestTiming.measure("attachment_read") do
        File.open(path, "rb") { |file| file.read(content_limit) }.to_s.scrub
      end
      payload["content_truncated"] = size > content_limit
      if payload["format"].to_s == "html" && !payload["content_truncated"]
        payload["preview_assets"] = html_preview_assets(payload["content"], path, agent.workspace)
      end
      payload
    rescue SystemCallError => e
      payload["content_error"] = e.message
      payload
    end

    def attachment_blob(id)
      agent, attachment = RequestTiming.measure("attachment_lookup") { find_attachment!(id) }
      raise Error.new("Attachment file not found", status: 404) unless attachment["type"].to_s == "file"

      path = attachment_file_path(attachment, agent.workspace)
      raise Error.new("Attachment file is not readable", status: 404) unless path && File.file?(path)

      {
        status: 200,
        content_type: attachment_content_type(attachment, path),
        headers: {
          "Cache-Control" => "private, max-age=60",
          "Content-Disposition" => attachment_content_disposition(attachment, path),
          "X-Content-Type-Options" => "nosniff"
        },
        raw_body: true,
        body: RequestTiming.measure("attachment_read") { File.binread(path) }
      }
    rescue SystemCallError => e
      raise Error.new(e.message, status: 404)
    end

    def delete_attachment(id)
      agents = load_all_agents
      target_agent = nil
      target_attachment = nil

      agents.each do |agent|
        attachment = agent.attachments.find { |item| attachment_id(agent, item) == id.to_s }
        next unless attachment

        target_agent = agent
        target_attachment = attachment
        break
      end
      raise Error.new("Attachment not found", status: 404) unless target_agent && target_attachment

      deleted = target_agent.delete_attachment!(target_attachment)
      cleanup_uploaded_attachment_file(target_agent, target_attachment) if deleted
      save_agents(sort_agents(agents))
      {
        deleted: deleted,
        attachment_id: id.to_s,
        agent: agent_payload(target_agent)
      }
    end

    def project_creation
      { home: Dir.home, starter_directory: USER_WORKSPACES_DIR }
    end

    def create_project(attrs)
      key = attrs["key"].to_s.strip
      name = attrs["name"].to_s.strip
      group = attrs["group"].to_s.strip
      request_id = attrs["creation_request_id"].to_s.downcase
      reject_project_creation!("Use a project key with letters, numbers, hyphens, or underscores") unless key.match?(/\A[a-z0-9][a-z0-9_-]*\z/)
      reject_project_creation!("Enter a project name") if name.empty?
      unless request_id.empty? || request_id.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
        reject_project_creation!("Invalid project creation request ID")
      end
      receipt = unless request_id.empty?
        { "id" => request_id, "fingerprint" => Digest::SHA256.hexdigest(JSON.generate([key, name, group, attrs["path"].to_s.strip])) }
      end
      if receipt && (replay = @registry.project_creation_key(receipt))
        return confirmed_created_project(replay, request_id)
      end
      reject_project_creation!("Duplicate project key: #{key}", status: 409) if @registry.projects.any? { |project| project.key == key }
      reject_project_creation!("Choose a visible group; this group is hidden") if @registry.groups[group]&.hidden

      workspace = RemoteProjectCreation.new.prepare!(attrs["path"], key: key)
      @registry.add_project!(key: key, name: name, path: workspace, group: group, creation_receipt: receipt)
      confirmed_created_project(key, request_id)
    rescue Registry::ProjectCreationConflict => e
      reject_project_creation!(e.message, status: 409)
    rescue RemoteProjectCreation::Error => e
      reject_project_creation!(e.message)
    rescue ConfigError => e
      raise Error.new(e.message, status: receipt ? 503 : 400)
    end

    def reject_project_creation!(message, status: 400)
      raise Error.new(message, status: status, details: { creation_rejected: true })
    end

    def confirmed_created_project(key, request_id)
      @registry.load!
      reload_projects_from_registry!
      result = project(key)
      request_id.empty? ? result : result.merge(creation_request_id: request_id)
    rescue StandardError
      raise if request_id.empty?

      raise Error.new("Project creation could not be confirmed. Retry the same request", status: 503)
    end

    def projects
      agents_by_project = load_agents.group_by(&:project_key)
      visible_projects.map do |project|
        project_list_payload(project, agents: agents_by_project.fetch(project.key, []))
      end
    end

    def project(key)
      target = find_project!(key)
      agents = visible_agents(cached_all_agents).select { |agent| agent.project_key == target.key }
      project_detail_payload(target, agents:)
    end

    def project_git_status(key)
      project = find_project!(key)
      GitDiff.new(project.path).status_payload(project_key: project.key)
    rescue GitDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def project_git_diff(key, scope: nil)
      project = find_project!(key)
      GitDiff.new(project.path).diff_payload(scope:, project_key: project.key)
    rescue GitDiff::Error => e
      raise Error.new(e.message, status: e.status)
    end

    def project_workspace(key, params = {})
      project = find_project!(key)
      ProjectWorkspace.new(project.path).list(
        path: params["path"].to_s,
        offset: params["offset"],
        limit: params["limit"]
      )
    rescue ProjectWorkspace::Error => e
      raise Error.new(e.message, status: e.status, details: { code: e.code })
    end

    def project_workspace_preview(key, params = {})
      project = find_project!(key)
      ProjectWorkspace.new(project.path).preview(path: params["path"].to_s)
    rescue ProjectWorkspace::Error => e
      raise Error.new(e.message, status: e.status, details: { code: e.code })
    end

    def search_project_workspace(key, params = {})
      project = find_project!(key)
      ProjectWorkspace.new(project.path).search(
        query: params["query"],
        offset: params["offset"],
        limit: params["limit"]
      )
    rescue ProjectWorkspace::Error => e
      raise Error.new(e.message, status: e.status, details: { code: e.code })
    end

    def project_workspace_image(key, params = {})
      project = find_project!(key)
      image = ProjectWorkspace.new(project.path).image(path: params["path"].to_s)
      {
        status: 200,
        content_type: image.fetch(:mime_type),
        headers: {
          "Cache-Control" => "private, max-age=60",
          "Content-Disposition" => "inline; filename=\"#{http_quoted_filename(image.fetch(:name))}\"",
          "X-Content-Type-Options" => "nosniff"
        },
        body: image.fetch(:body)
      }
    rescue ProjectWorkspace::Error => e
      raise Error.new(e.message, status: e.status, details: { code: e.code })
    end

    def update_project_workspace_file(key, attrs)
      project = find_project!(key)
      ProjectWorkspace.new(project.path).write(
        path: attrs["path"].to_s,
        content: attrs["content"],
        expected_version: attrs["version"].to_s
      )
    rescue ProjectWorkspace::Error => e
      raise Error.new(e.message, status: e.status, details: { code: e.code })
    end

    def delete_project_workspace_file(key, attrs)
      project = find_project!(key)
      { deleted: ProjectWorkspace.new(project.path).delete(
        path: attrs["path"].to_s,
        expected_version: attrs["version"].to_s
      ) }
    rescue ProjectWorkspace::Error => e
      raise Error.new(e.message, status: e.status, details: { code: e.code })
    end

    def project_deletion(key)
      job = @project_deletion.status(key)
      if job && %w[completed failed].include?(job["status"])
        @registry.load!
        reload_projects_from_registry!
      end
      return nil if job && job["status"] == "completed" && @projects.any? { |project| project.key == key }

      job
    end

    def delete_project(key, attrs)
      job = @project_deletion.status(key)
      find_project!(key) unless job
      @project_deletion.start(key, remove_data: attrs.fetch("remove_data", false), confirmation: attrs["confirmation"],
                              request_id: attrs.fetch("request_id", ""))
    rescue ArgumentError, ConfigError, ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 409)
    end

    def update_project(key, attrs)
      current = find_project!(key)
      updated = @registry.update_project!(current.key, project_attrs(current, attrs))
      raise Error.new("Unknown project: #{key}", status: 404) unless updated

      reload_projects_from_registry!
      project(current.key)
    rescue ConfigError => e
      raise Error.new(e.message)
    end

    def search_index
      {
        agents: agents,
        projects: projects
      }
    end

    def setup
      setup_payload.merge(
        harnesses: harness_readiness,
        skill_installation: skill_installation,
        tools: tool_readiness
      )
    end

    def setup_summary
      setup_payload.merge(
        harnesses: [],
        skill_installation: { harnesses: [] },
        tools: []
      )
    end

    def setup_payload
      all_agents = cached_all_agents
      agents = visible_agents(all_agents)
      hidden_projects = HQ::Visibility.hidden_projects(@projects)
      hidden_agent_count = HQ::Visibility.hidden_agents(all_agents, @projects).length
      {
        server_url: empty_to_nil(@server_url),
        ui_url: empty_to_nil(ui_url(@server_url)),
        public_ui_url: empty_to_nil(@public_url),
        tailscale: tailscale_payload,
        auth: {
          required: @auth_required,
          status: auth_status,
          warning: auth_warning
        },
        server: {
          restartable: @restartable,
          update: @tycho_updater.status
        },
        github: @github_client.capability,
        build: {
          version: HQ::VERSION,
          asset_version: HQ::RemoteUI.asset_version
        },
        counts: {
          projects: visible_projects.length,
          hidden_projects: hidden_projects.length,
          archived_projects: archived_project_count,
          agents: agents.length,
          hidden_agents: hidden_agent_count,
          running_agents: agents.count(&:running?),
          unread_agents: agents.count(&:unread?)
        },
        schema: schema_readiness,
        config: config_readiness,
        onboarding: onboarding_payload,
        logs: log_summary(agents),
        push: push_config,
        refresh_intervals: {
          active_ms: 5_000,
          idle_ms: 10_000,
          hidden_ms: 30_000
        },
        safety: safety_guidance
      }
    end

    def update_tycho
      @tycho_updater.update!
    rescue TychoUpdater::Error => e
      raise Error.new(e.message, status: 409)
    end

    def skill_installation
      {
        harnesses: @skill_installer.statuses(harnesses: HQ.harness_keys)
      }
    end

    def change_skills(harness, action, body)
      unless body["confirmed"] == true
        raise Error.new("Confirm this #{action} action before changing agent skills", status: 400)
      end

      result = @skill_installer.apply(harness: harness, action: action)
      {
        skill_installation: skill_installation,
        result: result
      }
    rescue SkillInstaller::InstallError => e
      status = { "permission" => 403, "network" => 502 }.fetch(e.category, 409)
      raise Error.new(e.message, status: status, details: e.to_h)
    end

    def refresh_harnesses
      HarnessCatalog.clear_cache!
      @registry.load!
      @projects = @registry.projects
      setup
    end

    def check_harness_auth(harness_key)
      key = harness_key.to_s
      config = @registry.custom_harnesses.find { |candidate| candidate.key == key }
      adapter, command, environment = if config
                                        execution = config.resolved_execution
                                        [config.adapter, execution.fetch(:command), execution.fetch(:env)]
                                      elsif HQ::BUILTIN_HARNESSES.include?(key)
                                        [key, [ExecutableResolver.resolve_tool(key).command], {}]
                                      else
                                        raise Error.new("Unknown harness #{harness_key.inspect}", status: 404)
                                      end
      snapshot = HarnessAuthCheck.new.check(adapter:, command:, environment:)
      @registry.update_harness_auth_snapshot!(key, snapshot.to_h)
      refresh_harnesses
    rescue ConfigError => e
      raise Error.new(e.message)
    end

    def update_harness_catalog(harness_key, attrs)
      @registry.update_harness_catalog!(harness_key, attrs)
      HarnessCatalog.clear_cache!
      @projects = @registry.projects
      setup
    rescue ConfigError => e
      raise Error.new(e.message)
    end

    def create_welcome_project
      existing = @projects.find { |project| project.key == Onboarding::WELCOME_PROJECT_KEY }
      if existing
        return project_detail_payload(existing,
                                      agents: load_agents.select { |agent| agent.project_key == existing.key })
      end

      unless @projects.empty?
        raise Error.new("Welcome sandbox can only be created before projects are configured")
      end

      workspace = RemoteProjectCreation.new.prepare!(
        Onboarding.welcome_workspace_path, key: Onboarding::WELCOME_PROJECT_KEY,
        files: { "README.md" => Onboarding.welcome_readme, "notes.md" => Onboarding.welcome_notes }
      )
      @registry.add_project!(Onboarding.welcome_project_attrs(agent: HQ.harness_keys.first, workspace_path: workspace))
      reload_projects_from_registry!
      project(Onboarding::WELCOME_PROJECT_KEY)
    rescue ConfigError, RemoteProjectCreation::Error => e
      raise Error.new(e.message)
    end

    def hidden_settings
      agents = load_all_agents
      agents_by_project = agents.group_by(&:project_key)
      group_names = (@registry.groups.keys + @projects.map(&:group)).map(&:to_s).reject(&:empty?).uniq.sort
      project_payloads = @projects.sort_by { |project| [project.group.to_s.downcase, project.name.to_s.downcase, project.key] }.map do |project|
        project_visibility_payload(project, agents_by_project.fetch(project.key, []))
      end
      group_payloads = group_names.map { |group_name| group_visibility_payload(group_name, project_payloads) }

      {
        groups: group_payloads,
        projects: project_payloads,
        counts: {
          groups: group_payloads.length,
          hidden_groups: group_payloads.count { |group| group[:hidden] },
          projects: project_payloads.length,
          hidden_projects: project_payloads.count { |project| project[:hidden] },
          agents: agents.length,
          hidden_agents: HQ::Visibility.hidden_agents(agents, @projects).length
        }
      }
    end

    def update_hidden_setting(attrs)
      scope = attrs["scope"].to_s
      key = attrs["key"].to_s
      hidden = hidden_setting_value(attrs)

      case scope
      when "group"
        @registry.update_group_hidden!(key, hidden)
      when "project"
        updated = @registry.update_project_hidden!(key, hidden)
        raise Error.new("Unknown project: #{key}", status: 404) unless updated
      else
        raise Error.new("Unsupported hidden setting scope: #{scope.inspect}")
      end

      reload_projects_from_registry!
      hidden_settings
    end

    def quick_agent_settings
      available = @registry.quick_agent_projects
      saved = @registry.quick_agent_settings[:default_project_key]
      effective = available.find { |project| project.key == saved } || available.first
      {
        default_project_key: saved,
        effective_project_key: effective&.key,
        projects: available.sort_by { |project| [project.name.downcase, project.key] }.map do |project|
          { key: project.key, name: project.name }
        end
      }
    end

    # Creation metadata only: no executable, tool, skill, or peer discovery.
    def quick_agent_options
      settings = quick_agent_settings
      projects = @registry.quick_agent_projects.map do |config|
        project = find_project!(config.key)
        {
          key: project.key,
          name: project.name,
          agent: project.config.agent,
          model: project.config.model,
          reasoning_effort: project.config.reasoning_effort,
          agent_template_summaries: agent_template_summaries(project)
        }
      end
      harnesses = HQ.harness_keys.map do |name|
        { name: name, adapter: HQ.custom_harness(name)&.adapter || name }.merge(
          HarnessCatalog.for_listing(name, registry: @registry, discover: false)
        )
      end
      { quick_agent: settings, projects: projects, harnesses: harnesses }
    end

    def harness_model_catalog(name)
      harness = name.to_s.strip.downcase
      raise Error.new("Unknown harness: #{name}", status: 404) unless HQ.harness_keys.include?(harness)

      HarnessCatalog.for_listing(harness, registry: @registry, discover: true)
    end

    def update_quick_agent_settings(attrs)
      @registry.update_quick_agent_settings!(attrs)
      reload_projects_from_registry!
      quick_agent_settings
    rescue ConfigError => e
      raise Error.new(e.message, status: 400)
    end

    def session_loop_settings
      @registry.session_loop_settings
    end

    def managed_prompt_settings
      { prompts: @registry.managed_prompts, defaults: ManagedPromptCatalog.defaults }
    end

    def update_managed_prompt_settings(attrs)
      prompts = attrs["prompts"] || attrs[:prompts]
      raise Registry::ConfigError, "Managed prompts must be supplied" unless prompts.is_a?(Hash)

      @registry.update_managed_prompts!(prompts)
      managed_prompt_settings
    end

    def update_session_loop_settings(attrs)
      @registry.update_session_loop_settings!(attrs)
    rescue ConfigError => e
      raise Error.new(e.message, status: 400)
    end

    def update_session_loop_defaults(attrs)
      @registry.update_session_loop_defaults!(attrs)
    rescue ConfigError => e
      raise Error.new(e.message, status: 400)
    end

    def update_session_loop_prompt_templates(attrs)
      @registry.update_session_loop_prompt_templates!(attrs)
    rescue ConfigError => e
      raise Error.new(e.message, status: 400)
    end

    def response_style
      path = ResponseStylePolicy.path
      return { path: path, content: "", bytes: 0, exists: false } unless File.exist?(path)

      content = FileStore.read_text(path)
      {
        path: path,
        content: content,
        bytes: content.bytesize,
        exists: true
      }
    rescue StandardError => e
      raise Error.new("Unable to read response style: #{e.message}", status: 500)
    end

    def update_response_style(attrs)
      content = attrs["content"]
      raise Error.new("Response style content must be a string") unless content.is_a?(String)
      if content.bytesize > 65_536
        raise Error.new("Response style must be 64 KB or smaller")
      end

      FileStore.atomic_write(ResponseStylePolicy.path, content)
      response_style
    rescue Error
      raise
    rescue StandardError => e
      raise Error.new("Unable to save response style: #{e.message}", status: 500)
    end

    def delete_response_style
      FileUtils.rm_f(ResponseStylePolicy.path)
      response_style
    rescue StandardError => e
      raise Error.new("Unable to remove response style: #{e.message}", status: 500)
    end

    def push_config
      @web_push_notifier.config.merge(
        notification_types: AgentNotification::TYPES.map { |key, type| { key: key, title: type[:title], event: type[:event] } },
        secure_context_required: true,
        localhost_allowed: true,
        magic_dns_https_required: true
      )
    end

    def push_status(attrs)
      @push_subscription_store.status(attrs["endpoint"]).merge(
        subscription_count: @push_subscription_store.count
      )
    end

    def save_push_subscription(attrs, user_agent: nil)
      subscription = @push_subscription_store.save_subscription(attrs, user_agent: user_agent)
      {
        subscribed: true,
        subscription_id: subscription["id"],
        subscription_count: @push_subscription_store.count
      }
    rescue ArgumentError => e
      raise Error.new(e.message)
    end

    def disable_push_subscription(attrs)
      endpoint = attrs["endpoint"].to_s
      disabled = @push_subscription_store.disable(endpoint)
      {
        subscribed: false,
        subscription_id: disabled&.fetch("id", nil),
        subscription_count: @push_subscription_store.count
      }
    end

    def send_test_push(attrs)
      raise Error.new("This browser has no enabled subscription", status: 409) unless @push_subscription_store.enabled_endpoint?(attrs["endpoint"])

      result = @web_push_notifier.send_test!(endpoint: attrs["endpoint"])
      raise Error.new("No matching push subscription", status: 404) if result.fetch(:attempted).zero?

      result
    end

    def preview_agent_notification(attrs)
      matches = notification_debug_matches(attrs)
      if matches.length > 1
        return { choices: matches.map { |agent, state| { key: agent.key, name: agent.display_name, target_state: state } } }
      end
      agent, target_state = matches.first
      status = attrs["type"].to_s
      raise Error.new("Choose a supported notification type") unless AgentNotification::TYPES.key?(status)

      message = AgentNotification.build(agent, status:, unread_count: 1, id: "preview")
      {
        agent: { key: agent.key, name: agent.display_name, session_id: agent.session_id,
                 harness: agent.agent, target_state: target_state },
        server: ServerIdentity.load.slice("id", "name"),
        type: status, event: message[:event], payload: message[:payload],
        target_url: "/#agent/#{URI.encode_www_form_component(agent.key)}",
        build: { version: HQ::VERSION, asset_version: RemoteUI.asset_version },
        delivery: "Preview only; nothing sent"
      }
    end

    def send_agent_notification(attrs)
      preview = preview_agent_notification(attrs)
      raise Error.new("Choose one matching agent", status: 409) if preview[:choices]
      endpoint = attrs["endpoint"].to_s
      if endpoint.empty? || !@push_subscription_store.status(endpoint)[:subscribed]
        raise Error.new("This browser has no enabled subscription on this server", status: 409)
      end

      agent, target_state = notification_debug_matches(attrs.merge("agent_key" => preview[:agent][:key])).first
      message = AgentNotification.build(agent, status: attrs["type"], unread_count: 1,
                                       id: "debug:#{SecureRandom.uuid}")
      message[:record][:target_state] = target_state
      message[:record][:debug] = true
      result = deliver_agent_notification(message, endpoint: endpoint)
      preview.merge(payload: message[:payload], record_id: message[:id], delivery: result,
                    subscription: @push_subscription_store.status(endpoint).slice(
                      :subscribed, :last_response_code, :last_accepted_at, :last_error_class, :failure_count
                    ))
    end

    def dispatch_agent_push_notifications!
      checked = block_given? ? -> { yield } : nil
      agents, events = load_agents_with_events(on_poll_success: checked)
      @push_notification_store.reconcile_queue_failures!(active_queue_failure_notification_ids(agents))
      notification_candidates = notification_agents(agents)
      replace_agent_activity_snapshot!(agents)
      notification_keys = notification_candidates.map(&:key)
      totals = dispatch_agent_push_events(
        events.select { |event| notification_keys.include?(event.agent_key) },
        agents: notification_candidates
      )
      merge_push_totals(totals, dispatch_queue_failure_pushes(notification_candidates))
    end

    def notifications
      agents, = @agent_store.load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false)
      @push_notification_store.all.map { |event| notification_payload(event, agents:) }
    end

    def notification(id)
      event = @push_notification_store.find(id)
      raise Error.new("Unknown notification: #{id}", status: 404) unless event

      notification_payload(event)
    end

    def mark_notification_read(id)
      event = @push_notification_store.mark_read!(id)
      raise Error.new("Unknown notification: #{id}", status: 404) unless event

      notification_payload(event)
    end

    def metrics_query(filters = {})
      UsageMetrics.query(filters)
    rescue ArgumentError => e
      raise Error.new(e.message, status: 400)
    end

    def metrics_backfill(attrs = {})
      UsageMetrics.backfill({
        "timezone" => attrs["timezone"],
        "include_raw" => attrs["durable_only"] != true
      })
    rescue ArgumentError, ConfigError => e
      raise Error.new(e.message, status: 400)
    end

    def skills(project_key, agent_kind)
      project = find_project!(project_key)
      agent = agent_kind.to_s.empty? ? "codex" : agent_kind.to_s
      {
        project_key: project.key,
        agent: agent,
        trigger: SkillDiscovery.trigger_for(agent),
        skills: SkillDiscovery.discover(workspace: project.path, agent_kind: agent)
      }
    end

    # Default/maximum number of conversation blocks returned by a single
    # GET /agents/:key/conversation call. A huge finished agent's transcript
    # (megabytes, thousands of blocks) must not be shipped and rendered in one
    # pass -- see Fizzy #226 (iOS Safari PWA content-process crash from an
    # unbounded conversation payload/DOM). Callers page backward from the tail
    # with `before` (see #conversation_snapshot).
    CONVERSATION_TAIL_DEFAULT_LIMIT = 50
    CONVERSATION_TAIL_MAX_LIMIT = 2_000
    # Block count alone does not bound the payload: one archived agent's
    # 200-block tail was 4.8 MB of tool output. The tail is also limited by
    # serialized bytes (newest blocks win; at least one block is always
    # returned), and oversized tool content is cut with a marker. The full
    # block stays available through #conversation_block.
    CONVERSATION_TAIL_BYTE_BUDGET = 256 * 1024
    CONVERSATION_TOOL_CONTENT_LIMIT = 8 * 1024
    CONVERSATION_TRUNCATABLE_KINDS = %w[tool_call tool_result].freeze
    # Digest only needs to detect "did anything change", not describe the
    # entire transcript. Fingerprint a tail wider than the 50-block first paint
    # window, so loaded older pages stay observable (plus the
    # total count), rather than `JSON.generate`-ing a whole multi-megabyte
    # block array. This keeps /conversation/metadata polling bounded while
    # making metadata-only updates to every normally visible block observable.
    CONVERSATION_DIGEST_WINDOW_SIZE = 200
    CONVERSATION_METADATA_FINGERPRINT_DEPTH = 4
    CONVERSATION_METADATA_FINGERPRINT_ITEMS = 8

    # Returns the FULL, unwindowed conversation. Used internally (delegation
    # context, queue-work lookups, tests) where the caller genuinely needs
    # every block; the HTTP GET /agents/:key/conversation route uses
    # #conversation_snapshot directly so it can apply the default tail window.
    def conversation(key)
      conversation_for_agent_cached(find_agent_reference!(key))
    end

    # Returns a windowed slice of the agent's conversation, tail-first.
    #
    # params:
    #   "limit"  - max blocks to return (default CONVERSATION_TAIL_DEFAULT_LIMIT,
    #              capped at CONVERSATION_TAIL_MAX_LIMIT).
    #   "before" - number of the most-recent blocks the caller already has
    #              (i.e. how far from the tail to page backward). Omitted or 0
    #              returns the tail. This is a count from the end, not an
    #              absolute index, so it stays correct even if new blocks were
    #              appended since the caller's last fetch.
    #
    # conversation_block_count/_digest always describe the FULL transcript so
    # the existing revision/digest polling contract (app.js `receiveConversationMetadata`)
    # keeps working unchanged; only the `conversation` array itself is windowed.
    def conversation_snapshot(key, params = {})
      target = find_agent_reference!(key)
      blocks = conversation_for_agent_cached(target)
      total = blocks.length
      limit = bounded_tail(params["limit"], default: CONVERSATION_TAIL_DEFAULT_LIMIT,
                                             max: CONVERSATION_TAIL_MAX_LIMIT)
      already_loaded = params["before"].to_i
      already_loaded = 0 if already_loaded.negative?
      end_index = [total - already_loaded, 0].max
      start_index = [end_index - limit, 0].max
      window = blocks[start_index...end_index] || []
      window, start_index = apply_conversation_byte_budget(window, start_index)
      {
        conversation: window,
        conversation_revision: agent_revision(target),
        conversation_block_count: total,
        conversation_digest: conversation_digest_for(blocks),
        conversation_window_start: start_index,
        conversation_has_older: start_index.positive?
      }
    end

    # Returns one complete (untruncated) block by its absolute index in the
    # full transcript, i.e. the `block_index` marker on a truncated block.
    def conversation_block(key, index)
      blocks = conversation_for_agent_cached(find_agent_reference!(key))
      position = Integer(index.to_s, 10, exception: false)
      if position.nil? || position.negative? || position >= blocks.length
        raise Error.new("Conversation block not found", status: 404)
      end

      { block: blocks[position], block_index: position, conversation_block_count: blocks.length }
    end

    # Keeps the newest blocks whose serialized size fits the byte budget and
    # truncates oversized tool content. Returns the kept window and its new
    # absolute start index, so `conversation_window_start` and
    # `conversation_has_older` stay truthful and `before` paging continues
    # from the first kept block.
    def apply_conversation_byte_budget(window, start_index)
      kept = []
      used = 0
      window.each_with_index.reverse_each do |block, offset|
        shaped = truncate_conversation_block(block, start_index + offset)
        size = JSON.generate(shaped).bytesize
        break if kept.any? && used + size > CONVERSATION_TAIL_BYTE_BUDGET

        kept.unshift(shaped)
        used += size
      end
      [kept, start_index + window.length - kept.length]
    end

    def truncate_conversation_block(block, index)
      content = block[:content]
      return block unless CONVERSATION_TRUNCATABLE_KINDS.include?(block[:kind]) && content.is_a?(String)
      return block if content.bytesize <= CONVERSATION_TOOL_CONTENT_LIMIT

      shown = content.byteslice(0, CONVERSATION_TOOL_CONTENT_LIMIT).scrub("")
      block.merge(
        content: "#{shown}\n... [truncated: showing #{shown.bytesize} of #{content.bytesize} bytes]",
        content_truncated: true,
        content_bytes: content.bytesize,
        block_index: index
      )
    end

    # Only the parsed chat blocks, which depend on this agent's own files, are
    # cached. Everything that reads other agents or the agent record (delegation
    # references, hidden-agent redaction, queue-work state) is projected from
    # them on every read, so another agent changing state is never served stale.
    def conversation_for_agent_cached(target)
      RequestTiming.measure("block_build") do
        blocks = @conversation_blocks_cache.fetch(target.key, conversation_cache_revision(target)) do
          chat_blocks_for_agent(target)
        end
        project_conversation_blocks(target, blocks)
      end
    end

    def chat_blocks_for_agent(target)
      AgentChatLog.new(target).chat_blocks
    end

    # Validates cached blocks against this agent's own files, so writes to the
    # shared agents file by other agents do not invalidate it. Size is included
    # with a nanosecond mtime to catch same-tick appends. Live-run blocks depend
    # on pid, finished_at and the latest run, which live in the agent record.
    def conversation_cache_revision(target)
      files = [target.raw_log_path, target.memory_path, target.attachments_path, target.pull_request_catalog_path]
      stamps = files.map do |path|
        stat = path && File.stat(path)
        stat ? [stat.mtime.to_i, stat.mtime.nsec, stat.size] : nil
      rescue SystemCallError
        nil
      end
      [stamps, target.pid, target.finished_at&.to_f, target.runs.last&.run_id]
    end

    def conversation_digest_for(blocks)
      window = blocks.last(CONVERSATION_DIGEST_WINDOW_SIZE)
      fingerprint = {
        "total" => blocks.length,
        "rendered_tail" => window.map { |block| conversation_block_fingerprint(block) }
      }
      Digest::SHA256.hexdigest(JSON.generate(fingerprint))
    end

    def conversation_block_fingerprint(block)
      content = block[:content].to_s
      [
        block[:kind], block[:role], block[:tool_name], block[:created_at], content.bytesize, content[0, 64],
        conversation_metadata_fingerprint(block[:metadata])
      ]
    end

    # Metadata is rendered with its block, but may contain arbitrary nested
    # payloads. Keep its digest contribution deterministic and bounded while
    # retaining a content hash for every included string.
    def conversation_metadata_fingerprint(metadata)
      return nil unless metadata

      fingerprint = { "metadata" => bounded_conversation_metadata_value(metadata) }
      if metadata.is_a?(Hash)
        fingerprint["queue_work"] = bounded_conversation_metadata_value(
          metadata.slice("queue_work_state", "queue_work_projection", "queue_work_dispositions")
        )
      end
      JSON.generate(fingerprint)
    end

    def bounded_conversation_metadata_value(value, depth: 0)
      return ["depth", value.class.name] if depth >= CONVERSATION_METADATA_FINGERPRINT_DEPTH

      case value
      when Hash
        entries = value.map { |key, item| [key.to_s, item] }.sort_by(&:first)
        ["hash", entries.length, entries.first(CONVERSATION_METADATA_FINGERPRINT_ITEMS).map do |key, item|
          [key, bounded_conversation_metadata_value(item, depth: depth + 1)]
        end]
      when Array
        ["array", value.length, value.first(CONVERSATION_METADATA_FINGERPRINT_ITEMS).map do |item|
          bounded_conversation_metadata_value(item, depth: depth + 1)
        end]
      when String
        ["string", value.bytesize, Digest::SHA256.hexdigest(value)]
      when Numeric, TrueClass, FalseClass, NilClass
        value
      else
        ["object", value.class.name, Digest::SHA256.hexdigest(value.to_s)]
      end
    end

    def conversation_metadata(key)
      snapshot = conversation_snapshot(key)
      {
        revision: snapshot.fetch(:conversation_revision),
        block_count: snapshot.fetch(:conversation_block_count),
        digest: snapshot.fetch(:conversation_digest)
      }
    end

    def project_conversation_blocks(target, blocks)
      return conversation_messages(target) if blocks.empty?

      reference_context = nil
      blocks.map do |block|
        if delegation_reference?(block.metadata)
          reference_context ||= delegation_reference_context
        end
        content, metadata = sanitized_delegation_block(block.content.to_s, block.metadata, reference_context:)
        if metadata.is_a?(Hash) && !metadata["sleep_recovery_for_incident_id"].to_s.empty? &&
           !metadata["circuit_breaker_recovery"].is_a?(Hash)
          recovery = legacy_circuit_breaker_recovery_metadata(target, metadata, block)
          metadata = metadata.merge("circuit_breaker_recovery" => recovery) if recovery
        end
        if metadata.is_a?(Hash) && metadata["queue_read"] == true
          batch = target.queue_work_batch(metadata["queue_work_batch_id"])
          if batch
            queue_payload = QueueWork.payload(batch)
            metadata = metadata.merge(
              "queue_work_state" => queue_payload["state"],
              "queue_work_projection" => queue_payload.slice(
                "batch_id", "state", "user_instruction_count", "report_count", "required_actions",
                "contextual_reports", "entry_ids", "unresolved_entry_ids"
              ),
              "queue_work_dispositions" => queue_payload["dispositions"]
            )
          end
        end
        {
          kind: block.kind.to_s,
          role: block.role,
          content: content,
          tool_name: block.tool_name,
          metadata: metadata,
          created_at: block.created_at
        }.compact
      end
    end

    def legacy_circuit_breaker_recovery_metadata(target, metadata, block)
      incident_id = metadata["sleep_recovery_for_incident_id"].to_s
      batch = target.queue_work_batch(metadata["queue_work_batch_id"])
      entry = Array(batch&.fetch("entries", nil)).find do |item|
        item["source"] == "sleep_circuit_breaker_recovery" &&
          item.dig("message_metadata", "sleep_recovery_for_incident_id").to_s == incident_id
      end
      return nil unless entry

      incident = target.runs.reverse_each.filter_map do |run|
        value = run.metadata&.dig("sleep_circuit_breaker_incident")
        value if value.is_a?(Hash) && value["id"].to_s == incident_id
      end.first
      message_metadata = entry["message_metadata"].is_a?(Hash) ? entry["message_metadata"] : {}
      accepted_at = ManagedAgent.parse_time(entry["accepted_at"])
      not_before = ManagedAgent.parse_time(entry["not_before"])
      resumed_at = block.created_at
      resumed_at = resumed_at.iso8601(6) if resumed_at.respond_to?(:iso8601)
      {
        "incident_id" => incident_id,
        "entry_id" => entry["id"],
        "instruction" => entry["prompt"],
        "accepted_at" => entry["accepted_at"],
        "not_before" => entry["not_before"],
        "resumed_at" => resumed_at,
        "delay_seconds" => accepted_at && not_before ? (not_before - accepted_at).round : nil,
        "blocking_call_count" => message_metadata["sleep_recovery_blocking_call_count"] || incident&.dig("blocking_call_count"),
        "threshold" => message_metadata["sleep_recovery_threshold"] || incident&.dig("threshold"),
        "stopped_at" => message_metadata["sleep_recovery_observed_at"] || incident&.dig("observed_at"),
        "queue_work_batch_id" => batch["id"]
      }.compact
    end

    def delegation_reference?(metadata)
      return false unless metadata.is_a?(Hash)

      author = metadata["message_author"]
      return true if metadata["agent_reference"].is_a?(Hash)
      if metadata["delegated_actions"].is_a?(Array)
        return true if metadata["delegated_actions"].any? do |action|
          action.is_a?(Hash) && action["agent_reference"].is_a?(Hash)
        end
      end

      author.is_a?(Hash) && author["type"] == "agent" && !author["agent_key"].to_s.empty?
    end

    def conversation_messages(target)
      target.conversation_messages.map do |message|
        {
          kind: "message",
          role: message.role,
          content: message.content.to_s,
          created_at: message.created_at&.iso8601,
          metadata: message.metadata
        }.compact
      end
    end

    def mark_agent_read(key)
      target = find_agent!(key)
      return agent_payload(target) unless target.unread?

      # The cache signature must be read under the store lock, before and after the write.
      before = nil
      RequestTiming.measure("agent_write") do
        @agent_store.mark_read!(
          target.key,
          before_write: -> { before = @agent_list_cache.signature },
          after_write: lambda { |record|
            @agent_list_cache.update_record!(record, before_signature: before,
                                                     signature: @agent_list_cache.signature)
          }
        )
      end
      target.mark_read!
      @agent_activity_snapshot.upsert!(target)
      agent_payload(target)
    end

    def submit_prompt(key, attrs = {}, actor: nil, **attribute_keywords)
      attrs = attribute_keywords.transform_keys(&:to_s).merge(attrs)
      actor ||= delegation_actor_from_attrs(attrs)
      if attrs.key?("delay") && attrs["parent_agent_key"].to_s.empty? && attrs["sender_agent_key"].to_s == key.to_s
        actor = DelegationActor.internal_actor(key)
      end
      reference = find_agent_reference!(key)
      request_id = prompt_client_request_id(attrs)
      receipt_mode = attrs["response_mode"] == "receipt"
      source = actor.internal? ? "internal_continuation" : actor.parent? ? "parent" : "user"
      event_id = request_id ? "prompt-arrival:#{request_id}" : "prompt-arrival:#{SecureRandom.uuid}"
      if receipt_mode
        raise Error.new("A valid message request ID is required", status: 400) unless request_id
        unless attrs["expected_server_id"] == @agent_store.delegation_coordinator.delegation_store.server_identity.fetch("id")
          raise Error.new("Message destination has changed; refresh and try again", status: 409)
        end
        fingerprint = Digest::SHA256.hexdigest(JSON.generate([
          key, attrs.reject { |name, _| %w[client_request_id response_mode expected_server_id].include?(name) }.sort.to_h,
          source, actor.agent_key
        ]))
      end
      prepare_input = lambda do |target|
        begin
          pull_request_context = render_prompt_pull_request_contexts(target, attrs)
          uploads = prompt_uploads(attrs)
          text = [prompt_text(attrs, attachments: uploads), pull_request_context].reject(&:empty?).join("\n")
          { prompt: text, attachment_importer: uploads.empty? ? nil : lambda { |agent|
            import_prompt_attachments(agent, attrs, dedupe_key: request_id)
          } }
        rescue Error => e
          # Only local input validation can produce a durable rejection, never a transport error.
          raise AgentStore::PromptInputRejected, e.message if receipt_mode && [400, 404, 409].include?(e.status)
          raise
        end
      end
      archive_metadata = {
        "archived_arrival" => true, "archive_abort_message" => ManagedAgent::ARCHIVE_ABORT_MESSAGE,
        "prompt_arrival_event_id" => event_id, "client_request_id" => request_id, "source" => source,
        "authority" => actor.parent? ? { "owner" => actor.agent_key } : nil
      }.compact
      accept = lambda do |schedule_targets_for|
        prepared = receipt_mode ? { prompt: attrs["prompt"].to_s } : prepare_input.call(reference)
        @agent_store.accept_or_abort_prompt!(
          key, **prepared, actor:, event_id:, archive_metadata:, receipt_fingerprint: fingerprint,
          message_metadata: { "minimal" => attrs["minimal"] == true },
          input_preparer: receipt_mode ? prepare_input : nil, receipt_schedule_targets_for: schedule_targets_for,
          delayed: attrs.key?("delay"), delay: attrs["delay"], client_request_id: request_id,
          source:, retire_inquiry_id: attrs["retire_inquiry_id"],
          start: truthy?(attrs["start"]), parent_server_id: attrs["parent_server_id"]
        )
      end
      if receipt_mode
        # Scheduler paths already take schedule -> agent locks. Keep that order here.
        result, resumed_schedules = scheduler.store.with_lock do
          replay = @agent_store.replay_prompt_receipt(key, event_id:, fingerprint:)
          accepted = replay || accept.call(lambda { |current_target|
            actor.user? && current_target.scheduled? ? scheduler.user_message_resume_targets(key) : []
          })
          metadata = accepted[:receipt_metadata] || accepted[:entry]&.dig("message_metadata", "prompt_receipt")
          resumed = []
          if metadata && !metadata["rejected"]
            if metadata["schedule_resume_complete"]
              resumed = metadata.fetch("schedule_resume_result").map { |item| item.transform_keys(&:to_sym) }
            else
              resumed = scheduler.resume_after_user_message(key, effect_id: "#{key}/#{event_id}", stops: metadata["schedule_resume_targets"] || [])
              accepted[:agent] = @agent_store.complete_prompt_receipt_effect!(key, event_id:, resumed_schedules: resumed)
            end
          end
          [accepted, resumed]
        end
      else
        result = accept.call(nil)
      end
      if result.fetch(:status) == :archived
        raise Error.new(ManagedAgent::ARCHIVE_ABORT_MESSAGE, status: 409)
      end

      target = result.fetch(:agent)
      if receipt_mode && result[:status] == :rejected
        return {
          error: result.fetch(:receipt_metadata).fetch("reason"),
          rejection: { version: 1, client_request_id: request_id, agent_key: key,
                       server_id: @agent_store.delegation_coordinator.delegation_store.server_identity.fetch("id") }
        }
      end
      resumed_schedules = actor.user? && target.scheduled? ? scheduler.resume_after_user_message(target.key) : [] unless receipt_mode
      @agent_activity_snapshot.upsert!(target)
      return prompt_acceptance_receipt(target, request_id, result, resumed_schedules) if receipt_mode

      if result.fetch(:status) == :queued
        entry = result.fetch(:entry)
        visible_entries = target.queued_prompts
        return {
          accepted: true,
          queued: true,
          started: false,
          replayed: result.fetch(:replayed),
          queue_position: visible_entries.index { |candidate| candidate["id"] == entry["id"] }.to_i + 1,
          queue_entry: prompt_queue_entry_payload(target, entry),
          agent: agent_payload(target),
          conversation: conversation(target.key),
          resumed_schedules: resumed_schedules
        }
      end

      {
        agent: agent_payload(target),
        conversation: conversation(target.key),
        resumed_schedules: resumed_schedules,
        replayed: result.fetch(:replayed)
      }
    rescue DelegationStore::Error => e
      status = if e.message.start_with?("Unknown parent agent")
                 404
               elsif e.message.include?("cannot delegate to itself") || e.message.include?("different parent")
                 409
               else
                 actor&.parent? ? 403 : 409
               end
      raise Error.new(e.message, status:)
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def edit_queued_prompt(key, entry_id, attrs)
      find_agent!(key)
      prompt = required_text(attrs, "prompt", fallback: "content")
      target, entry = @agent_store.edit_queued_prompt!(key, entry_id, prompt:)
      @agent_activity_snapshot.upsert!(target)
      { queue_entry: prompt_queue_entry_payload(target, entry), agent: agent_payload(target) }
    rescue ArgumentError => e
      status = e.message.start_with?("Unknown queued prompt") ? 404 : 409
      raise Error.new(e.message, status:)
    end

    def delete_queued_prompt(key, entry_id)
      find_agent!(key)
      target, entry = @agent_store.delete_queued_prompt!(key, entry_id)
      Array(entry["attachments"]).each { |attachment| cleanup_uploaded_attachment_file(target, attachment) }
      @agent_activity_snapshot.upsert!(target)
      { deleted: prompt_queue_entry_payload(target, entry), agent: agent_payload(target) }
    rescue ArgumentError => e
      status = e.message.start_with?("Unknown queued prompt") ? 404 : 409
      raise Error.new(e.message, status:)
    end

    def failed_queue_snapshot(attrs)
      return {} unless attrs.key?("expected_entry_ids") || attrs.key?("expected_batch_id")

      ids = queue_action_entry_ids(attrs, "expected_entry_ids", allow_empty: true)
      batch_id = attrs["expected_batch_id"].to_s
      raise Error.new("Expected queue batch is required", status: 422) if batch_id.empty?

      { expected_entry_ids: ids, expected_batch_id: batch_id }
    end

    def retry_prompt_queue(key, attrs = {})
      find_agent!(key)
      result = @agent_store.retry_prompt_queue!(key, **failed_queue_snapshot(attrs), include_result: true)
      target = result.fetch("agent")
      @agent_activity_snapshot.upsert!(target)
      result.reject { |name, _value| name == "agent" }.merge(agent: agent_payload(target), conversation: conversation(target.key))
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def process_prompt_queue(key, attrs = {})
      entry_ids = queue_action_entry_ids(attrs, "entry_ids")
      expected_entry_ids = queue_action_entry_ids(attrs, "expected_entry_ids", allow_empty: true)
      result = @agent_store.process_prompt_queue_entries!(key, entry_ids:, expected_entry_ids:)
      target = result.fetch("agent")
      @conversation_blocks_cache.delete(key)
      @agent_activity_snapshot.upsert!(target)
      result.reject { |name, _value| name == "agent" }.merge(agent: agent_payload(target))
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def remove_prompt_queue(key, attrs = {})
      entry_ids = queue_action_entry_ids(attrs, "entry_ids")
      expected_entry_ids = queue_action_entry_ids(attrs, "expected_entry_ids", allow_empty: true)
      result = @agent_store.remove_prompt_queue_entries!(
        key, entry_ids:, expected_entry_ids:, reason: attrs["reason"], expected_batch_id: attrs["expected_batch_id"]
      )
      target = result.fetch("agent")
      @conversation_blocks_cache.delete(key)
      @agent_activity_snapshot.upsert!(target)
      result.reject { |name, _value| name == "agent" }.merge(agent: agent_payload(target))
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def discard_prompt_queue(key, attrs = {})
      find_agent!(key)
      result = @agent_store.discard_prompt_queue!(key, reason: attrs["reason"], **failed_queue_snapshot(attrs))
      target = result.fetch("agent")
      @conversation_blocks_cache.delete(key)
      @agent_activity_snapshot.upsert!(target)
      {
        discarded: result.fetch("discarded"),
        batch: result.fetch("batch"),
        agent: agent_payload(target),
        conversation: conversation(target.key)
      }
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def read_prompt_queue(key)
      find_agent!(key)
      result = @agent_store.read_prompt_queue!(key)
      entries = Array(result.fetch(:entries))
      delegated = entries.count { |entry| entry["source"] == "delegation_callback" }
      {
        read: true,
        agent_key: key.to_s,
        consumed_count: entries.length,
        delegated_reply_count: delegated,
        user_prompt_count: entries.length - delegated,
        content: result.fetch(:content),
        entries: result.fetch(:read_entries),
        attachments: Array(result.fetch(:attachments)),
        read_id: result.fetch(:read_id),
        batch: result.fetch(:batch),
        idempotent: result.fetch(:idempotent)
      }
    rescue ArgumentError => e
      status = e.message.start_with?("Unknown agent") ? 404 : 409
      raise Error.new(e.message, status:)
    end

    def complete_queue_work(key, batch_id, attrs = {})
      find_agent!(key)
      dispositions = attrs["dispositions"]
      raise Error.new("Dispositions must be an array", status: 400) unless dispositions.is_a?(Array)

      result = @agent_store.complete_queue_work!(key, batch_id:, dispositions:)
      @conversation_blocks_cache.delete(key)
      @agent_activity_snapshot.upsert!(result.fetch("agent"))
      result.reject { |name, _value| name.to_s == "agent" }
    rescue ArgumentError => e
      missing = e.message.start_with?("Unknown agent") || e.message.start_with?("Unknown queue-work batch")
      raise Error.new(e.message, status: missing ? 404 : 409)
    end

    def agent_prompt_queue(key)
      target = cached_agent(key)
      target = read_all_agents.find { |agent| agent.key == key } unless target.is_a?(ManagedAgent)
      raise Error.new("Unknown agent: #{key}", status: 404) unless target && !target.archived?

      { prompt_queue: prompt_queue_payload(target) }
    end

    def prompt_queue_notice(key)
      agents, = @agent_store.load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false)
      target = agents.find { |agent| agent.key == key.to_s }
      raise Error.new("Unknown agent: #{key}", status: 404) unless target

      entries = target.queued_prompts
      return { queue_notice: nil } if entries.empty?

      delegated = entries.count { |entry| entry["source"] == "delegation_callback" }
      {
        queue_notice: {
          agent_key: target.key,
          pending_count: entries.length,
          delegated_reply_count: delegated,
          user_prompt_count: entries.length - delegated
        }
      }
    end

    def answer_inquiry(key, inquiry_id, attrs = {}, actor: DelegationActor.user_actor, **attribute_keywords)
      attrs = attribute_keywords.transform_keys(&:to_s).merge(attrs)
      raise Error.new("Parent-declared requests cannot answer user inquiries", status: 403) if actor.parent?

      if attrs["response_mode"] == "answer_receipt"
        raise Error.new("Only users can answer inquiries", status: 403) unless actor.user?

        return answer_inquiry_with_receipt(key, inquiry_id, attrs)
      end

      answer = required_text(attrs, "answer", fallback: "prompt")
      feedback = attrs["feedback"].to_s.strip
      answer, feedback_embedded = inquiry_answer_with_feedback(answer, feedback, supplied: attrs.key?("feedback"))
      target = find_agent!(key)
      attachments = import_prompt_attachments(target, attrs)
      target = @agent_store.answer_inquiry!(
        key,
        inquiry_id:,
        answer:,
        attachments:,
        feedback:,
        feedback_embedded:
      )
      target = @agent_store.start_agent!(target.key) if truthy?(attrs["start"]) && !target.running?
      resumed_schedules = target.scheduled? ? scheduler.resume_after_user_message(target.key) : []
      @agent_activity_snapshot.upsert!(target)
      { agent: agent_payload(target), conversation: conversation(target.key), resumed_schedules: resumed_schedules }
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def answer_inquiry_with_receipt(key, inquiry_id, attrs)
      request_id = prompt_client_request_id(attrs)
      raise Error.new("A valid answer request ID is required", status: 400) unless request_id

      server_id = @agent_store.delegation_coordinator.delegation_store.server_identity.fetch("id")
      raise Error.new("Answer destination has changed", status: 409) unless attrs["expected_server_id"] == server_id

      find_agent!(key)
      begin
        created_at = Time.iso8601(attrs.fetch("intent_created_at"))
      rescue KeyError, ArgumentError, TypeError
        raise Error.new("A valid answer creation time is required", status: 400)
      end
      fingerprint = Digest::SHA256.hexdigest(JSON.generate([key, inquiry_id, attrs.sort.to_h, "user"]))
      result = scheduler.store.with_lock do
        accepted = @agent_store.accept_inquiry_intent!(
          key, inquiry_id:, intent_id: request_id, fingerprint:, created_at:, start: truthy?(attrs["start"]),
          schedule_targets_for: ->(target) { target.scheduled? ? scheduler.user_message_resume_targets(key) : [] },
          prepare: lambda { |target|
            begin
              answer = required_text(attrs, "answer", fallback: "prompt")
              feedback = attrs["feedback"].to_s.strip
              answer, embedded = inquiry_answer_with_feedback(answer, feedback, supplied: attrs.key?("feedback"))
              { answer:, feedback:, feedback_embedded: embedded,
                attachments: import_prompt_attachments(target, attrs, dedupe_key: "inquiry-#{request_id}") }
            rescue Error => e
              raise AgentStore::PromptInputRejected, e.message if [400, 404, 409].include?(e.status)
              raise
            end
          }
        )
        record = accepted.fetch(:receipt)
        unless record["rejected"]
          target = @agent_store.finish_inquiry_start!(key, intent_id: request_id)
          record = target.inquiry_receipts.fetch(request_id)
          unless record["schedule_resume_complete"]
            target = @agent_store.complete_inquiry_schedule_effect!(key, intent_id: request_id) do |original, allow_resume|
              scheduler.resume_after_user_message(key, effect_id: "#{key}/inquiry/#{created_at.to_i}/#{request_id}", stops: original.fetch("schedule_resume_targets"), allow_resume:)
            end
          end
          accepted[:agent] = target
          accepted[:receipt] = target.inquiry_receipts.fetch(request_id)
        end
        accepted
      end
      record = result.fetch(:receipt)
      binding = { version: 1, client_request_id: request_id, agent_key: key, inquiry_id:, server_id: }
      return { error: record.fetch("reason"), answer_rejection: binding } if record["rejected"]

      target = result.fetch(:agent)
      @agent_activity_snapshot.upsert!(target)
      # Keep the existing display response. Card789 owns removal of duplicate reads.
      { agent: agent_payload(target), conversation: conversation(key), resumed_schedules: record.fetch("schedule_resume_result"),
        answer_receipt: binding.merge(accepted: true, replayed: result.fetch(:replayed), accepted_at: record.fetch("accepted_at"),
                                      start_result: record.fetch("start_result"), authority: record["authority"]) }
    end

    def dismiss_inquiry(key, inquiry_id, actor: DelegationActor.user_actor)
      raise Error.new("Parent-declared requests cannot dismiss user inquiries", status: 403) if actor.parent?
      reference = find_agent_reference!(key)
      raise Error.new("Archived agent is read-only: #{key}", status: 409) if reference.archived?

      target = @agent_store.suspend_inquiry!(key, inquiry_id)
      @agent_activity_snapshot.upsert!(target)
      { agent: agent_payload(target) }
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def restore_inquiry(key, inquiry_id, actor: DelegationActor.user_actor)
      raise Error.new("Parent-declared requests cannot restore user inquiries", status: 403) if actor.parent?
      reference = find_agent_reference!(key)
      raise Error.new("Archived agent is read-only: #{key}", status: 409) if reference.archived?

      target = @agent_store.restore_inquiry!(key, inquiry_id)
      @agent_activity_snapshot.upsert!(target)
      { agent: agent_payload(target) }
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def update_agent_delegation(key, attrs)
      find_agent!(key)
      connected = attrs["connected"]
      unless [true, false].include?(connected)
        raise Error.new("connected must be true or false", status: 422)
      end

      child, relation, counts, changed = @agent_store.set_delegation_connected!(key, connected:) do |candidate|
        unless HQ::Visibility.agent_visible?(candidate, @projects)
          raise Error.new("Unknown agent: #{key}", status: 404)
        end
      end
      {
        agent: agent_payload(child),
        relationship: {
          id: relation.fetch("id"),
          connected: relation["connected"] != false,
          changed: changed
        },
        suppressed_reports: counts.fetch(:suppressed_reports),
        cancelled_resumes: counts.fetch(:cancelled_resumes)
      }
    rescue DelegationStore::Error => e
      raise Error.new(e.message, status: 409)
    rescue ArgumentError
      if visible_archived_agent(key)
        raise Error.new("Archived agent is read-only: #{key}", status: 409)
      end

      raise Error.new("Unknown agent: #{key}", status: 404)
    end

    def start_agent(key, attrs = {}, actor: nil, **attribute_keywords)
      attrs = attribute_keywords.transform_keys(&:to_s).merge(attrs)
      actor ||= delegation_actor_from_attrs(attrs)
      target = find_agent!(key)
      target = associate_delegation_from_attrs!(target, attrs, actor:)
      @agent_store.accept_prompt_from!(target, actor:) if target.delegation_parent
      target = @agent_store.start_agent!(target.key, prefer_queued: true, actor:) unless target.running?
      @agent_activity_snapshot.upsert!(target)
      { agent: agent_payload(target) }
    end

    def stop_agent(key)
      target = find_agent!(key)
      target = @agent_store.stop_agent!(target.key)
      @agent_activity_snapshot.upsert!(target)
      { agent: agent_payload(target) }
    end

    def create_agent(attrs = {}, actor: nil, effective_settings: nil, **attribute_keywords)
      attrs = attribute_keywords.transform_keys(&:to_s).merge(attrs)
      actor ||= delegation_actor_from_attrs(attrs)
      project_key = attrs["project_key"]
      if truthy?(attrs["quick_agent"])
        project_key = quick_agent_settings[:effective_project_key] if project_key.to_s.empty?
        unless @registry.quick_agent_projects.any? { |project| project.key == project_key }
          raise Error.new("Choose a visible project with an available workspace", status: 400)
        end
      end
      project = find_project!(project_key)
      template_key = attrs["template_key"].to_s
      template_key = project.agent_templates.first&.key.to_s if template_key.empty?
      parent_key = attrs["parent_agent_key"].to_s.strip
      delegation = if parent_key.empty?
                     nil
                   else
                     {
                       parent_key:,
                       parent_server_id: attrs["parent_server_id"],
                       actor:,
                       validate: ->(agents) { validate_delegation_parent!(attrs, agents:, actor:) }
                     }
                   end
      request_id = prompt_client_request_id(attrs)
      if attrs.key?("client_request_id") && !request_id
        raise Error.new("Invalid creation request ID", status: 400)
      end
      creation_request = if request_id
                           fingerprint = Digest::SHA256.hexdigest(JSON.generate([attrs.sort.to_h, actor&.agent_key]))
                           { "id" => request_id, "fingerprint" => fingerprint }
                         end
      newly_created = false
      creation_archive_health = {}
      target = @agent_store.create_from_template_and_persist!(project, template_key, delegation:, creation_request:, creation_archive_health:) do |candidate, _current|
        newly_created = true
        candidate.initial_request_minimal = attrs["minimal"] == true
        candidate.update!(**agent_attrs(candidate, attrs, project: project, creating: true, effective: effective_settings))
        candidate.preserve_name! unless attrs["name"].to_s.strip.empty?
        @agent_store.ensure_project_context_prompt!(candidate, project)
      rescue Error => e
        # This block runs under the store lock only after receipt lookup found
        # no accepted request. Earlier validation failures cannot prove that.
        raise Error.new(e.message, status: e.status, details: (e.details || {}).merge(creation_rejected: true))
      end
      if target.archived? && !archived_agent_visible?(target)
        raise Error.new("Creation request is unavailable", status: 404)
      end
      target = @agent_store.start_agent!(target.key, actor:) if newly_created && truthy?(attrs["start"])
      @agent_activity_snapshot.upsert!(target) unless target.archived?
      payload = agent_payload(target)
      payload[:creation_archive_health] = creation_archive_health unless creation_archive_health.empty?
      payload
    rescue AgentArchiveStore::ReceiptLookupError
      raise Error.new("Could not check creation request. Try again.", status: 503)
    rescue ArgumentError => e
      raise Error.new(e.message, status: 409)
    rescue DelegationStore::Error => e
      raise Error.new(e.message, status: actor&.parent? ? 403 : 409)
    end

    def update_agent(key, attrs)
      target = @agent_store.update_agent!(key) do |candidate, _agents, _events|
        raise Error.new("Agent is running", status: 409) if candidate.running?

        project = find_project!(candidate.project_key)
        resolved = agent_attrs(candidate, attrs, project: project, creating: false)
        other_keys = %i[template_key workspace prompt sandbox_mode agent model reasoning_effort response_style]
        if other_keys.all? { |key_name| resolved[key_name] == candidate.public_send(key_name) }
          candidate.rename!(resolved[:name])
        else
          candidate.update!(**resolved)
          @agent_store.ensure_project_context_prompt!(candidate, project)
        end
      end
      agent_payload(target)
    end

    def clone_agent(key, attrs)
      source = find_agent!(key)
      current = load_all_agents
      source = current.find { |agent| agent.key == key.to_s } || source
      archive_source = truthy?(attrs["archive_source"])
      archive_unresolved_inquiry = truthy?(attrs["archive_unresolved_inquiry"])
      context_handoff = truthy?(attrs["context_handoff"])
      replace_schedule_target = truthy?(attrs["replace_schedule_target"])
      atomic_archive = archive_source && !replace_schedule_target && !truthy?(attrs["start"])
      expected_schedule_key = attrs["expected_schedule_key"].to_s.strip if replace_schedule_target
      confirmation_token = attrs["expected_work_token"].to_s
      if archive_unresolved_inquiry || !confirmation_token.empty?
        unless archive_unresolved_inquiry && atomic_archive && !context_handoff
          raise Error.new("Inquiry archive confirmation is only available for Clone and archive without start, schedule replacement, or handoff", status: 409)
        end
      end
      if replace_schedule_target && expected_schedule_key.to_s.empty?
        raise Error.new("A schedule target replacement requires the expected schedule key", status: 409)
      end
      if replace_schedule_target && source.schedule_key.to_s != expected_schedule_key
        actual = source.schedule_key.to_s
        detail = actual.empty? ? "is no longer connected to a schedule" : "now belongs to schedule #{actual.inspect}"
        raise Error.new("Agent #{source.key} #{detail}", status: 409)
      end

      if archive_unresolved_inquiry && !archive_source
        raise Error.new("Unresolved inquiry archival requires source archival", status: 409)
      end
      if archive_unresolved_inquiry && confirmation_token.empty?
        raise Error.new("Missing archive work confirmation", status: 400)
      end
      @agent_store.assert_context_replacement_archive_safe!(source.key, archive_unresolved_inquiry:) if archive_source

      project = find_project!(source.project_key)
      target = @agent_store.clone_agent(source, existing_agents: current)

      if replace_schedule_target
        replacement = scheduler.replace_session_target!(
          source_key: source.key,
          target: target,
          expected_schedule_key:,
          archive_source:
        ) do |current_source, candidate|
          candidate.update!(**agent_attrs(candidate, attrs, project: project, creating: false))
          ContextHandoff.prepare!(current_source, candidate, schedule_replacement: true, archive_source:) if context_handoff
        end
        target = replacement.fetch(:agent)
        schedule_replacement = replacement.fetch(:schedule)
      else
        target.update!(**agent_attrs(target, attrs, project: project, creating: false))
        @agent_store.ensure_project_context_prompt!(target, project)
        ContextHandoff.prepare!(source, target, archive_source:) if context_handoff
        unless atomic_archive
          next_agents = current.reject { |agent| agent.key == target.key }
          next_agents.unshift(target)
          save_agents(sort_agents(next_agents))
        end
      end
      target = @agent_store.start_agent!(target.key) if truthy?(attrs["start"])
      if archive_source
        begin
          archive_path = if atomic_archive
                           @agent_store.archive_context_replacement_source!(
                             source.key, replacement: target, expected_work_token: attrs["expected_work_token"],
                             archive_unresolved_inquiry:
                           )
                         else
                           @agent_store.archive_context_replacement_source!(
                             source.key, expected_work_token: attrs["expected_work_token"],
                             archive_unresolved_inquiry:
                           )
                         end
        rescue ArgumentError
          recover_context_replacement_archive_rejection!(source, target) unless atomic_archive
          raise
        end
      end
      publish_context_replacement!(source, target, archive_source:)
      {
        agent: agent_payload(target),
        source_agent_key: source.key,
        archived: archive_source,
        archive_path: archive_path,
        schedule_replacement: schedule_replacement
      }.compact
    rescue AgentStore::ArchiveWorkChanged => e
      raise Error.new("Source work changed. Review the current inquiry and queue, then confirm Clone and archive again.", status: 409,
                      details: { work_changed: true, agent_keys: e.message.split(",") })
    rescue AgentStore::StaleScheduleTarget, ArgumentError, ScheduleRegistry::Error => e
      raise Error.new(e.message, status: 409)
    end

    def publish_context_replacement!(source, target, archive_source:)
      @conversation_blocks_cache.delete(source.key) if archive_source
      context_replacement_follow_up("remove source activity snapshot") { @agent_activity_snapshot.remove!(source.key) } if archive_source
      context_replacement_follow_up("reconcile source notification") do
        @push_notification_store.reconcile_agent!(source.key, state: "archived", archived_at: Time.now)
      end if archive_source
      context_replacement_follow_up("reconcile archived schedule") { reconcile_archived_schedule_agent(source) } if archive_source
      context_replacement_follow_up("upsert replacement activity snapshot") { @agent_activity_snapshot.upsert!(target) }
      context_replacement_follow_up("publish clone hook") do
        HQ.hooks.publish("agent.cloned",
                         agent_key: target.key,
                         source_agent_key: source.key,
                         project_key: target.project_key,
                         name: target.name,
                         agent: target.agent,
                         model: target.model,
                         reasoning_effort: target.reasoning_effort)
      end
    end

    def context_replacement_follow_up(name)
      yield
    rescue StandardError => e
      HQ.logger.warn("RemoteService") { "Context replacement #{name} failed: #{e.class}: #{e.message}" }
    end

    def recover_context_replacement_archive_rejection!(source, target, pending_actions: nil)
      actions = pending_actions || ["record_correction", "stop_replacement", *(source.scheduled? ? ["restore_schedule"] : [])]
      @agent_store.record_context_replacement_recovery!(target.key, source_key: source.key,
                                                        pending_actions: actions, errors: {},
                                                        queue_work_retained: target.pending_prompts?) unless pending_actions
      errors = {}
      if actions.include?("record_correction")
        begin
          ContextHandoff.record_archive_rejection!(source, target)
        rescue StandardError => e
          errors["record_correction"] = e.message
        end
      end
      if actions.include?("stop_replacement")
        begin
          @agent_store.stop_context_replacement!(target.key)
        rescue StandardError => e
          errors["stop_replacement"] = e.message
        end
      end
      if actions.include?("restore_schedule")
        begin
          scheduler.restore_context_replacement_source!(source_key: source.key, replacement_key: target.key)
        rescue StandardError => e
          errors["restore_schedule"] = e.message
        end
      end
      recovered = @agent_store.complete_context_replacement_recovery!(
        target.key, source_key: source.key, errors:
      )
      if recovered.context_replacement_recovery
        detail = recovered.context_replacement_recovery.fetch("errors", {}).values.join("; ")
        detail = "retained replacement queue work requires explicit action" if detail.empty?
        HQ.logger.warn("RemoteService") { "Context replacement archive-rejection recovery needs retry: #{detail}" }
      end
    end

    def retry_context_replacement_recovery(key)
      target = find_agent!(key)
      recovery = target.context_replacement_recovery || raise(Error.new("No context replacement recovery is pending", status: 409))
      source = find_agent!(recovery.fetch("source_agent_key"))
      actions = Array(recovery["pending_actions"])
      actions.unshift("stop_replacement") if target.running? && !actions.include?("stop_replacement")
      recover_context_replacement_archive_rejection!(source, target, pending_actions: actions)
      { agent: agent_payload(find_agent!(key)) }
    end

    def clear_context_replacement_recovery(key)
      target = @agent_store.clear_context_replacement_recovery_if_safe!(key)
      { agent: agent_payload(target) }
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    end

    def acknowledge_context_pressure(key, attrs)
      target = @agent_store.update_agent!(key) do |candidate, _agents, _events|
        candidate.acknowledge_context_pressure!(attrs["signal_id"])
      end
      agent_payload(target)
    rescue ArgumentError => e
      raise Error.new(e.message, status: 409)
    end

    def dismiss_context_pressure(key)
      target = @agent_store.update_agent!(key) { |candidate, _agents, _events| candidate.dismiss_context_pressure! }
      agent_payload(target)
    end

    def archive_agent(key, attrs = {})
      if attrs["guard_work_state"] == true && attrs["expected_work_token"].to_s.empty?
        raise Error.new("Missing archive work confirmation", status: 400)
      end
      target = find_agent!(key)

      archived_callback_count = target.queued_prompts.count { |entry| entry["source"] == "delegation_callback" }
      archive_path = @agent_store.archive_agent!(target.key, expected_work_token: attrs["expected_work_token"])
      @conversation_blocks_cache.delete(target.key)
      @agent_activity_snapshot.remove!(target.key)
      @push_notification_store.reconcile_agent!(target.key, state: "archived", archived_at: Time.now)
      schedule_reconciled = reconcile_archived_schedule_agent(target)
      {
        archived: true,
        agent_key: target.key,
        archive_path: archive_path,
        archived_delegation_callback_count: archived_callback_count,
        schedule_reconciled: schedule_reconciled
      }
    rescue ArgumentError => e
      raise Error.new(e.message, status: e.message.start_with?("Unknown agent") ? 404 : 409)
    rescue AgentStore::ArchiveWorkChanged => e
      raise Error.new("Agent work changed after confirmation. Review it and confirm again.", status: 409,
                      details: { work_changed: true, agent_keys: e.message.split(",") })
    rescue AgentStore::ArchivePartialFailure => e
      raise Error.new(e.message, status: 500, details: {
        archive_partial: true,
        stopped_agent_keys: e.stopped_agent_keys,
        affected_agent_keys: e.affected_agent_keys
      })
    end

    def preview_archive_agents(attrs)
      keys = Array(attrs["keys"]).map { |key| key.to_s.strip }.reject(&:empty?).uniq
      raise Error.new("Missing agent keys") if keys.empty?

      preview = @agent_store.preview_archive(keys)
      {
        scope: preview.slice(:root_keys, :member_keys),
        agents: preview.fetch(:agents).map { |agent| agent_payload(agent) }
      }
    rescue ArgumentError => e
      raise Error.new(e.message, status: 404)
    end

    def archive_agents(attrs)
      payload = attrs || {}
      keys = Array(payload["keys"]).map { |key| key.to_s.strip }.reject(&:empty?).uniq
      raise Error.new("Missing agent keys") if keys.empty?
      expected = payload["expected_work_states"]
      raise Error.new("Invalid archive work confirmation", status: 400) unless expected.nil? || expected.is_a?(Hash)
      if expected && expected.transform_keys(&:to_s).keys.sort != keys.sort
        raise Error.new("Archive work confirmation is incomplete", status: 400)
      end

      scope = payload["expected_descendant_scope"]
      unless scope.nil?
        valid = expected && scope.is_a?(Hash) && %w[root_keys member_keys].all? do |name|
          scope[name].is_a?(Array) && !scope[name].empty? &&
            scope[name].all? { |key| key.is_a?(String) && !key.strip.empty? }
        end
        raise Error.new("Invalid descendant scope confirmation", status: 400) unless valid

        scope = scope.slice("root_keys", "member_keys").transform_values { |values| values.map(&:strip).uniq.sort }
        unless (scope.fetch("root_keys") - scope.fetch("member_keys")).empty? &&
               (keys - scope.fetch("member_keys")).empty?
          raise Error.new("Archive targets are outside the confirmed descendant scope", status: 400)
        end
      end

      current = load_all_agents
      agents_by_key = current.to_h { |agent| [agent.key, agent] }
      if expected
        unknown = keys.reject { |key| agents_by_key.key?(key) }
        raise Error.new("Unknown agent: #{unknown.first}", status: 404) unless unknown.empty? || scope

        callback_counts = {}
        paths = @agent_store.archive_agents!(keys, expected_work_states: expected.transform_keys(&:to_s), expected_descendant_scope: scope) do |targets|
          agents_by_key = targets.to_h { |agent| [agent.key, agent] }
          callback_counts = targets.to_h do |target|
            [target.key, target.queued_prompts.count { |entry| entry["source"] == "delegation_callback" }]
          end
        end
        archived = keys.map do |key|
          target = agents_by_key.fetch(key)
          @conversation_blocks_cache.delete(target.key)
          @agent_activity_snapshot.remove!(target.key)
          @push_notification_store.reconcile_agent!(target.key, state: "archived", archived_at: Time.now)
          {
            agent_key: key,
            archive_path: paths.fetch(key),
            archived_delegation_callback_count: callback_counts.fetch(key),
            schedule_reconciled: reconcile_archived_schedule_agent(target)
          }
        end
        return { archived:, skipped: [], failed: [], archive_count: archived.length }
      end

      archived = []
      skipped = []
      failed = []

      keys.each do |key|
        target = agents_by_key[key]
        unless target
          failed << { agent_key: key, error: "Agent not found" }
          next
        end

        archived_callback_count = target.queued_prompts.count { |entry| entry["source"] == "delegation_callback" }
        archive_path = @agent_store.archive_agent!(target.key)
        @conversation_blocks_cache.delete(target.key)
        @agent_activity_snapshot.remove!(target.key)
        @push_notification_store.reconcile_agent!(target.key, state: "archived", archived_at: Time.now)
        archived << {
          agent_key: target.key,
          archive_path: archive_path,
          archived_delegation_callback_count: archived_callback_count,
          schedule_reconciled: reconcile_archived_schedule_agent(target)
        }
      rescue StandardError => e
        failed << { agent_key: key, error: e.message }
      end

      {
        archived: archived,
        skipped: skipped,
        failed: failed,
        archive_count: archived.length
      }
    rescue AgentStore::ArchiveScopeChanged => e
      raise Error.new("Descendants changed after confirmation. Review the selection and confirm again.", status: 409,
                      details: { scope_changed: true, root_keys: e.message.split(",") })
    rescue AgentStore::ArchiveWorkChanged => e
      raise Error.new("Agent work changed after confirmation. Review it and confirm again.", status: 409,
                      details: { work_changed: true, agent_keys: e.message.split(",") })
    rescue AgentStore::ArchivePartialFailure => e
      raise Error.new(e.message, status: 500, details: {
        archive_partial: true,
        stopped_agent_keys: e.stopped_agent_keys,
        affected_agent_keys: e.affected_agent_keys
      })
    end

    def reconcile_archived_schedule_agent(agent)
      scheduler.reconcile_archived_agent!(agent.key, archived_agent: agent)
    rescue StandardError
      false
    end

    private

    def validate_ad_hoc_remote_url!(value)
      uri = URI.parse(value.to_s.strip)
      unless %w[http https].include?(uri.scheme) && ad_hoc_remote_host?(uri.host) && uri.port.positive? && uri.port <= 65_535
        raise Error.new("Ad hoc servers must use a loopback or Tailscale MagicDNS http(s) URL", status: 400)
      end
      raise Error.new("Remote server url must not include credentials", status: 400) unless uri.userinfo.to_s.empty?
    rescue URI::InvalidURIError => e
      raise Error.new("Invalid remote server url: #{e.message}", status: 400)
    end

    def ad_hoc_remote_host?(host)
      normalized = host.to_s.downcase.delete_suffix(".")
      return true if %w[127.0.0.1 localhost ::1].include?(normalized)

      normalized.end_with?(".ts.net") || normalized.end_with?(".beta.tailscale.net")
    end

    def visible_projects
      HQ::Visibility.visible_projects(@projects)
    end

    def visible_agents(agents)
      HQ::Visibility.visible_agents(agents, @projects)
    end

    def notification_agents(agents)
      visible_agents(agents)
    end

    def replace_agent_activity_snapshot!(agents)
      @agent_activity_snapshot.replace!(visible_agents(agents))
    end

    def hidden_setting_value(attrs)
      raise Error.new("Missing hidden value") unless attrs.key?("hidden")

      value = attrs["hidden"]
      return nil if value.nil?
      return value if [true, false].include?(value)

      normalized = value.to_s.strip.downcase
      return true if %w[true yes on 1].include?(normalized)
      return false if %w[false no off 0].include?(normalized)
      return nil if %w[inherit default visible].include?(normalized)

      raise Error.new("Invalid hidden value: #{value.inspect}")
    end

    def group_visibility_payload(group_name, project_payloads)
      config = @registry.groups[group_name]
      projects = project_payloads.select { |project| project[:group].to_s == group_name.to_s }
      hidden_config = config&.hidden
      hidden = hidden_config == true
      {
        name: group_name,
        hidden: hidden,
        hidden_config: hidden_config,
        visibility_source: hidden_config.nil? ? "default" : "group",
        project_count: projects.length,
        hidden_project_count: projects.count { |project| project[:hidden] },
        visible_project_count: projects.count { |project| !project[:hidden] },
        agent_count: projects.sum { |project| project[:agent_count].to_i },
        hidden_agent_count: projects.select { |project| project[:hidden] }.sum { |project| project[:agent_count].to_i }
      }
    end

    def project_visibility_payload(project, agents)
      {
        key: project.key,
        name: project.name,
        group: empty_to_nil(project.group),
        path: project.path,
        hidden: project.hidden?,
        hidden_config: project.hidden_config,
        group_hidden: project.group_hidden,
        visibility_source: project.visibility_source,
        agent_count: agents.length,
        running_agent_count: agents.count(&:running?),
        unread_agent_count: agents.count(&:unread?)
      }
    end

    def scheduler
      Scheduler.new(
        registry: @registry,
        schedule_registry: schedule_registry,
        push_notification_store: @push_notification_store,
        web_push_notifier: @web_push_notifier
      )
    end

    def ensure_loop_schedule_daemon
      daemon = schedule_daemon
      return daemon if %w[running stale untracked].include?(daemon[:status].to_s)

      schedule_daemon_supervisor.start!(interval: nil, dry_run: false).fetch(:daemon)
    rescue ScheduleDaemonSupervisor::Error => e
      { status: "stopped", error: e.message }
    end

    def schedule_registry
      ScheduleRegistry.new(projects: @projects, harness_catalogs: @registry.harness_catalogs)
    end

    def schedule_definition!(key)
      schedule = schedule_registry.find(key)
      raise ScheduleRegistry::Error, "Unknown schedule: #{key}" unless schedule

      schedule
    end

    def schedule_message_payload(schedule)
      unless schedule.message_source == "file"
        raise ScheduleRegistry::Error, "Schedule #{schedule.key.inspect} does not use a message_file"
      end

      {
        key: schedule.key,
        message_file: schedule.message_file,
        path: schedule.message_path,
        content: File.read(schedule.message_path)
      }
    end

    def find_schedule_definition!(key)
      schedule_definition = schedule_registry.find(key)
      raise Error.new("Unknown schedule: #{key}", status: 404) unless schedule_definition

      schedule_definition
    end

    def resolve_schedule_message_path!(key, message_file)
      value = message_file.to_s
      if value.start_with?("/") || value.split("/").include?("..") || !value.start_with?("schedules/")
        raise Error.new("Schedule #{key.inspect} message_file must be a relative path under schedules/")
      end

      path = File.expand_path(value.delete_prefix("schedules/"), schedule_registry.schedules_root)
      root = File.join(schedule_registry.schedules_root, "")
      unless path.start_with?(root)
        raise Error.new("Schedule #{key.inspect} message_file must stay inside schedules/")
      end

      raise Error.new("Schedule #{key.inspect} message_file does not exist: #{message_file}") unless File.file?(path)
      path
    end

    def schedule_daemon_supervisor
      @schedule_daemon_supervisor ||= ScheduleDaemonSupervisor.new
    end

    # Registry writes preserve cached values without warming other projects.
    def reload_projects_from_registry!
      @projects = @registry.projects.map { |config| @project_metadata_cache.apply(Project.new(config)) }
      @agent_store = AgentStore.new(@projects)
    end

    def load_agents
      visible_agents(load_all_agents)
    end

    def load_all_agents
      agents, events = RequestTiming.measure("agent_load") { load_agents_with_events }
      notification_candidates = notification_agents(agents)
      @push_notification_store.reconcile_queue_failures!(active_queue_failure_notification_ids(agents))
      replace_agent_activity_snapshot!(agents)
      notification_keys = notification_candidates.map(&:key)
      dispatch_agent_push_events(events.select { |event| notification_keys.include?(event.agent_key) },
                                 agents: notification_candidates)
      dispatch_queue_failure_pushes(notification_candidates)
      agents
    end

    def load_agents_with_events(on_poll_success: nil)
      @agent_store.load_with_poll_events(
        after_load: ->(agents) { @agent_list_cache.replace!(agents, signature: @agent_list_cache.signature) },
        on_poll_success:
      )
    end

    # Reuse a valid snapshot or read the latest committed file without maintenance.
    # Callers must not mutate these agents.
    def cached_all_agents
      RequestTiming.measure("agent_cache") do
        @agent_list_cache.readonly_agents(usage_metrics_store: @agent_store.usage_metrics_store)
      end || read_all_agents
    end

    def read_all_agents
      agents, signature = @agent_store.read_snapshot
      @agent_list_cache.replace!(agents, signature:)
      agents
    end

    # Cached lookup that skips the full load and its reconciliation; the push timer refreshes the snapshot.
    def cached_agent(key)
      RequestTiming.measure("agent_load") do
        RequestTiming.measure("agent_cache") do
          @agent_list_cache.fetch(key, usage_metrics_store: @agent_store.usage_metrics_store)
        end
      end
    end

    def agent_run_debug_payload(agent)
      run = agent.last_run
      {
        count: agent.run_count,
        last: run ? run.to_hash : nil,
        pid: agent.pid,
        running: agent.running?,
        started_at: agent.started_at&.iso8601,
        finished_at: agent.finished_at&.iso8601,
        last_exit_code: agent.last_exit_code,
        effective_status: agent.effective_status,
        summary: agent.last_summary,
        session_id: agent.session_id.to_s.empty? ? nil : agent.session_id
      }
    end

    def agent_debug_files(agent)
      {
        raw: file_debug_payload(agent.raw_log_path),
        memory: file_debug_payload(agent.memory_path),
        conversation: file_debug_payload(agent.conversation_log_path),
        system: file_debug_payload(agent.system_log_path),
        status: file_debug_payload(agent_private_log_path(agent, :status_file_path)),
        last_message: file_debug_payload(agent_private_log_path(agent, :last_message_file_path)),
        invalid_structured_output: file_debug_payload(
          agent_private_log_path(agent, :invalid_structured_output_file_path)
        ),
        attachments: file_debug_payload(agent.attachments_path)
      }
    end

    def file_debug_payload(path)
      exists = File.exist?(path)
      payload = {
        path: path,
        exists: exists
      }
      return payload unless exists

      stat = File.stat(path)
      payload.merge(
        size_bytes: stat.size,
        mtime: stat.mtime.iso8601
      )
    rescue StandardError => e
      {
        path: path,
        exists: false,
        error: e.message
      }
    end

    def agent_log_path(agent, type)
      case type
      when "raw"
        agent.raw_log_path
      when "memory"
        agent.memory_path
      when "conversation"
        agent.conversation_log_path
      when "system"
        agent.system_log_path
      when "status"
        agent_private_log_path(agent, :status_file_path)
      when "last_message"
        agent_private_log_path(agent, :last_message_file_path)
      when "attachments"
        agent.attachments_path
      when "app"
        LOG_FILE
      else
        raise Error.new("Unknown agent log type: #{type}", status: 400)
      end
    end

    def agent_private_log_path(agent, method_name)
      agent.send(method_name)
    end

    def bounded_tail(value, default:, max:)
      count = value.to_i
      count = default unless count.positive?
      [count, max].min
    end

    def file_tail(path, count)
      return [] unless File.file?(path)

      LogFileReader.tail_lines(path, count, chomp: true).map { |line| redact_log_line(line) }
    rescue StandardError
      []
    end

    def filtered_log_tail(path, agent_key, count)
      key = agent_key.to_s
      file_tail(path, [count * 5, 1_000].min).select { |line| line.include?(key) }.last(count)
    end

    def redact_log_line(line)
      line.to_s
          .gsub(/(Authorization:\s*Bearer\s+)[^\s]+/i, "\\1[REDACTED]")
          .gsub(/(Bearer\s+)[A-Za-z0-9._~+\/=-]{12,}/, "\\1[REDACTED]")
          .gsub(/(token["'=:\s]+)[A-Za-z0-9._~+\/=-]{12,}/i, "\\1[REDACTED]")
    end

    def count_values(values)
      values.each_with_object(Hash.new(0)) { |value, result| result[value] += 1 }.sort.to_h
    end

    def current_agent_run_lines(agent)
      return [] unless File.exist?(agent.raw_log_path)

      lines = LogFileReader.read_lines(agent.raw_log_path, chomp: true)
      marker = agent.started_at ? "=== [#{agent.started_at.strftime("%Y-%m-%d %H:%M:%S")}] start ===" : nil
      index = marker ? lines.rindex(marker) : nil
      index ||= lines.rindex { |line| line.start_with?("=== [") }
      return lines unless index

      lines[(index + 1)..] || []
    rescue StandardError
      []
    end

    def save_agent(target)
      agents = load_all_agents
      index = agents.index { |agent| agent.key == target.key }
      raise Error.new("Unknown agent: #{target.key}", status: 404) unless index

      agents[index] = target
      save_agents(sort_agents(agents))
    end

    def save_agents(agents)
      @agent_store.save(agents)
      replace_agent_activity_snapshot!(agents)
    end

    def sort_agents(agents)
      agents.sort_by(&:last_activity_at).reverse
    end

    def find_agent!(key)
      cached = cached_agent(key)
      return cached if cached.is_a?(ManagedAgent)

      active = cached == :unknown ? nil : load_all_agents.find { |agent| agent.key == key.to_s }
      return active if active

      if visible_archived_agent(key)
        raise Error.new("Archived agent is read-only: #{key}", status: 409)
      end

      raise Error.new("Unknown agent: #{key}", status: 404)
    end

    def record_archived_prompt_attempt!(key, attrs, actor:)
      text = attrs["prompt"] || attrs["message"] || attrs["content"]
      text = text.to_s.strip
      return :active if text.empty?

      request_id = prompt_client_request_id(attrs).to_s
      event_id = request_id.empty? ? "archived-arrival:#{SecureRandom.uuid}" : "archived-arrival:#{request_id}"
      metadata = {
        "archived_arrival" => true,
        "archive_abort_message" => ManagedAgent::ARCHIVE_ABORT_MESSAGE,
        "source" => actor&.parent? ? "parent" : "user",
        "authority" => actor&.parent? ? { "owner" => actor.agent_key } : nil
      }.compact
      @agent_store.record_archived_prompt_attempt!(key, prompt: text, actor:, event_id:, metadata:)
    rescue DelegationStore::Error => e
      raise Error.new(e.message, status: 403)
    rescue ArgumentError => e
      return :active if e.message.start_with?("Unknown agent") && !visible_archived_agent(key)

      raise
    end

    def find_agent_reference!(key)
      cached = cached_agent(key)
      return cached if cached.is_a?(ManagedAgent)

      (cached == :unknown ? nil : read_all_agents.find { |agent| agent.key == key.to_s }) ||
        readable_archived_agent(key) ||
        raise(Error.new("Unknown agent: #{key}", status: 404))
    end

    def readable_archived_agent(key)
      agent = @agent_archive_store.find(key)&.agent
      return nil unless agent && archived_agent_visible?(agent)

      agent
    end

    def visible_archived_agent(key)
      agent = @agent_archive_store.find(key)&.agent
      return nil unless agent && archived_agent_visible?(agent)

      agent
    end

    def pull_request_reference!(agent, id)
      agent_pull_request_references(agent).find { |reference| reference.id == id.to_s } ||
        raise(Error.new("Pull request not found: #{id}", status: 404))
    end

    def agent_pull_request_references(agent)
      pull_request_catalog(agent).references(PullRequestDiff.references_for_agent(agent))
    end

    def github_provider
      PullRequestDiff::GitHubProvider.new(client: @github_client)
    end

    def pull_request_reference_payload(reference, entry, snapshot)
      entry ||= {}
      metadata = entry["metadata"]
      freshness_metadata = metadata if entry["metadata_source"] == "github"
      payload = PullRequestDiff.reference_payload(reference, snapshot:, metadata:, freshness_metadata:)
      if metadata.is_a?(Hash)
        payload["metadata_refreshed_at"] = entry["metadata_refreshed_at"]
      end
      payload
    end

    def pull_request_catalog(agent)
      PullRequestDiff::Catalog.new(path: agent.pull_request_catalog_path)
    end

    def persist_pull_request_metadata(reference, metadata)
      return if reference.agent_key.to_s.empty?

      agent = load_agents.find { |candidate| candidate.key == reference.agent_key }
      pull_request_catalog(agent).save_metadata(reference, metadata) if agent
    end

    def refresh_pull_request_snapshot(reference)
      refresh_pull_request_snapshot_fetch(reference).fetch(:snapshot)
    end

    def refresh_pull_request_snapshot_fetch(reference)
      refreshed = coalesce_pull_request_fetch(reference, "snapshot") do
        metadata, pull = github_provider.metadata_with_pull(reference)
        { snapshot: save_pull_request_snapshot(reference, metadata), pull:, metadata: }
      end
      persist_pull_request_metadata(reference, refreshed.fetch(:metadata))
      refreshed
    end

    def save_pull_request_snapshot(reference, metadata)
      snapshot = @pull_request_diff_store.save(
        PullRequestDiff.snapshot_for(reference, provider: github_provider, metadata:)
      )
      snapshot
    end

    def coalesce_pull_request_fetch(reference, operation)
      key = [github_cache_scope, reference.id, operation].join("\0")
      leader = false
      @pull_request_fetch_lock.synchronize do
        fetch = @pull_request_fetches[key]
        unless fetch
          fetch = { condition: ConditionVariable.new, complete: false }
          @pull_request_fetches[key] = fetch
          leader = true
        end
        unless leader
          fetch[:condition].wait(@pull_request_fetch_lock) until fetch[:complete]
          raise fetch[:error] if fetch[:error]

          return fetch[:value]
        end
      end

      value = yield
      complete_pull_request_fetch(key, value:)
      value
    rescue StandardError => e
      complete_pull_request_fetch(key, error: e) if leader
      raise
    end

    def complete_pull_request_fetch(key, value: nil, error: nil)
      @pull_request_fetch_lock.synchronize do
        fetch = @pull_request_fetches.delete(key)
        return unless fetch

        fetch[:value] = value
        fetch[:error] = error
        fetch[:complete] = true
        fetch[:condition].broadcast
      end
    end

    def github_cache_scope
      return @github_client.base_url.to_s if @github_client.respond_to?(:base_url)

      @github_client.object_id.to_s
    end

    def ensure_github_enabled!
      return if @github_client.enabled?

      raise Error.new("Pull request diffs require an authenticated `gh` CLI session.",
                      status: 424)
    end

    def find_project!(key)
      visible_projects.find { |project| project.key == key.to_s } ||
        raise(Error.new("Unknown project: #{key}", status: 404))
    end

    def dispatch_agent_push_events(events, agents:)
      totals = { events: 0, sent: 0, failed: 0, attempted: 0 }
      unread_count = agents.count(&:unread?)
      event_agent_keys = Array(events).map(&:agent_key)
      candidate_keys = (event_agent_keys + agents.select(&:unread?).map(&:key)).uniq
      candidate_keys.each do |agent_key|
        agent = agents.find { |candidate| candidate.key == agent_key }
        payload = agent && agent_push_payload(agent, unread_count: unread_count)
        next unless payload

        result = deliver_agent_notification(payload)
        next unless result

        totals[:events] += 1
        totals[:sent] += result.fetch(:sent, 0)
        totals[:failed] += result.fetch(:failed, 0)
        totals[:attempted] += result.fetch(:attempted, 0)
      end
      totals
    end

    def dispatch_queue_failure_pushes(agents)
      totals = { events: 0, sent: 0, failed: 0, attempted: 0 }
      agents.each do |agent|
        error = agent.prompt_queue_dispatch_error
        batch = agent.active_queue_work
        claim = agent.prompt_queue_claim
        next unless error && (batch || claim)

        batch_id = batch&.fetch("id", nil) || claim&.fetch("id", nil)
        entry_ids = if batch
                      QueueWork.unresolved_ids(batch)
                    else
                      Array(claim&.fetch("entries", nil)).map { |entry| entry["id"].to_s }
                    end
        notification_id = queue_failure_notification_id(agent)
        url = "/#notification/#{notification_id}"
        title = "Queue processing failed"
        detail = error["message"].to_s.strip
        body = "#{agent.display_name}: #{truncate(detail.empty? ? "Queued work is retained." : detail, 120)}"
        recorded = @push_notification_store.record!(
          notification_id,
          kind: "queue_process_failed",
          target_type: "queue_work",
          target_state: "active",
          agent_key: agent.key,
          agent_name: agent.display_name,
          project_key: agent.project_key,
          queue_work_batch_id: batch_id,
          queue_entry_ids: entry_ids,
          event: "queue_process_failed",
          status: "failed",
          title: title,
          body: body,
          detail: detail,
          url: url
        )
        next unless recorded

        result = @web_push_notifier.send_payload!(
          {
            title: title,
            body: body,
            tag: "hq:queue-failure:#{notification_id}",
            renotify: false,
            silent: false,
            badge_count: [agents.count(&:unread?), 1].max,
            url: url
          },
          urgency: "high",
          ttl: 3600
        )
        totals[:events] += 1
        totals[:sent] += result.fetch(:sent, 0)
        totals[:failed] += result.fetch(:failed, 0)
        totals[:attempted] += result.fetch(:attempted, 0)
      end
      totals
    end

    def merge_push_totals(left, right)
      left.keys.to_h { |key| [key, left.fetch(key, 0) + right.fetch(key, 0)] }
    end

    def active_queue_failure_notification_ids(agents)
      Array(agents).filter_map do |agent|
        queue_failure_notification_id(agent) if agent.prompt_queue_dispatch_error &&
                                                (agent.active_queue_work || agent.prompt_queue_claim)
      end
    end

    def queue_failure_notification_id(agent)
      batch = agent.active_queue_work
      claim = agent.prompt_queue_claim
      return nil unless agent.prompt_queue_dispatch_error && (batch || claim)

      batch_id = batch&.fetch("id", nil) || claim&.fetch("id", nil)
      entry_ids = if batch
                    QueueWork.unresolved_ids(batch)
                  else
                    Array(claim&.fetch("entries", nil)).map { |entry| entry["id"].to_s }
                  end
      failed_at = agent.prompt_queue_dispatch_error["failed_at"].to_s
      Digest::SHA256.hexdigest(["queue-failure", agent.key, batch_id, failed_at, *entry_ids.sort].join(":"))
    end

    def notification_payload(event, agents: nil)
      payload = event.slice(
        "id", "kind", "target_type", "target_state", "agent_key", "agent_name", "project_key",
        "queue_work_batch_id", "queue_entry_ids", "event", "status", "run_count", "title", "body", "detail",
        "url", "created_at", "read_at", "resolved_at", "target_archived_at", "debug"
      )
      agent_key = event["agent_key"].to_s
      active = nil
      archived = nil
      unless agent_key.empty?
        agents ||= @agent_store.load_with_poll_events(process_delegations: false, dispatch_prompt_queues: false).first
        active = agents.find { |agent| agent.key == agent_key }
        archived = @agent_archive_store.find(agent_key) unless active
      end
      payload["target_state"] = if active
                                  "active"
                                elsif archived
                                  "archived"
                                else
                                  event["target_state"] == "archived" ? "archived_missing" : "missing"
                                end
      payload["target_url"] = "/#agent/#{URI.encode_www_form_component(agent_key)}" if active || archived
      payload
    end

    def agent_push_payload(agent, unread_count:)
      return nil if agent.respond_to?(:no_action_needed?) && agent.no_action_needed?
      delegation_stamp = @agent_store&.delegation_coordinator&.ownership_stamp(agent.key)
      if agent.respond_to?(:suppresses_operator_attention?) &&
         agent.suppresses_operator_attention?(delegation_stamp:)
        return nil
      end
      return nil if agent.last_run_from_prompt_queue?

      return nil unless AgentNotification::TYPES.key?(agent.status)

      AgentNotification.build(agent, status: agent.status, unread_count: unread_count,
                              id: agent_push_notification_id(agent, AgentNotification::TYPES.fetch(agent.status)[:event]))
    end

    def deliver_agent_notification(message, endpoint: nil)
      return nil unless @push_notification_store.record!(message.fetch(:id), message.fetch(:record))

      options = { urgency: message.fetch(:urgency), ttl: message.fetch(:ttl) }
      options[:endpoint] = endpoint if endpoint
      @web_push_notifier.send_payload!(message.fetch(:payload), **options)
    end

    def notification_debug_matches(attrs)
      identity = attrs["session_id"].to_s.strip
      raise Error.new("Enter a Tycho agent key or native harness session ID") if identity.empty? || identity.length > 512

      # Read retained identities without polling, queue dispatch, or lifecycle changes.
      active, = @agent_store.read_snapshot
      candidates = visible_agents(active).map { |agent| [agent, "active"] }
      archived = @agent_archive_store.all.map(&:agent).reject { |agent| active.any? { |live| live.key == agent.key } }
      candidates.concat(visible_agents(archived).map { |agent| [agent, "archived"] })
      matches = candidates.select do |agent, _state|
        ([agent.key, agent.session_id] + agent.runs.map(&:session_id)).compact.map(&:to_s).include?(identity)
      end
      selected = attrs["agent_key"].to_s
      matches = matches.select { |agent, _state| agent.key == selected } unless selected.empty?
      raise Error.new("No retained agent matches this ID on this server", status: 404) if matches.empty?
      matches
    end

    def agent_push_notification_id(agent, event)
      run = agent.last_run
      [
        agent.key,
        event,
        agent.run_count,
        run&.started_at&.iso8601 || agent.started_at&.iso8601,
        run&.finished_at&.iso8601 || agent.finished_at&.iso8601,
        agent.status
      ].join(":")
    end

    def project_list_payload(project, agents:)
      {
        key: project.key,
        name: project.name,
        group: empty_to_nil(project.group),
        path: project.path,
        status: project.status,
        agent_count: agents.length,
        unread_agent_count: agents.count(&:unread?),
        running_agent_count: agents.count(&:running?)
      }
    end

    def project_detail_payload(project, agents:)
      snapshot = @project_metadata_cache.request(project, demand: @project_metadata_demand)
      metadata = snapshot[:metadata]
      branch = metadata[:branch]
      commit_hash = metadata[:commit_hash]
      dirty_files = metadata[:dirty_files]
      recent_agent = agents.max_by(&:last_activity_at)
      project_list_payload(project, agents:).merge(
        pr_url: project.pr_url,
        pr_number: project.pr_number,
        branch: branch,
        branch_url: project.branch_url(branch),
        commit_hash: commit_hash,
        commit_url: project.commit_url(commit_hash),
        git_metadata_known: snapshot[:state] == "fresh",
        git_metadata_state: snapshot[:state],
        git_metadata_refreshing: snapshot[:refreshing],
        dirty: dirty_files.nil? ? nil : dirty_files.positive?,
        dirty_files: dirty_files,
        agent: project.config.agent,
        model: project.config.model,
        reasoning_effort: project.config.reasoning_effort,
        agent_template_summaries: agent_template_summaries(project),
        managed_agent_count: agents.length,
        recent_agent_summary: recent_agent ? recent_agent_payload(recent_agent) : nil
      )
    end

    def agent_template_summaries(project)
      project.agent_templates.map do |template|
        {
          key: template.key,
          name: template.name,
          agent: template.agent,
          model: template.model,
          reasoning_effort: template.reasoning_effort,
          response_style: template.response_style,
          sandbox_mode: template.sandbox_mode,
          skill_trigger: SkillDiscovery.trigger_for(template.agent),
          prompt: template.prompt,
          prompt_preview: truncate(template.prompt, 140)
        }
      end
    end

    def recent_agent_payload(agent)
      {
        key: agent.key,
        name: agent.display_name,
        status: agent.status,
        last_result: agent.last_result_label,
        summary: agent.last_summary,
        updated_at: agent.last_activity_at&.iso8601
      }
    end

    def archived_project_count
      path = File.join(File.dirname(@registry.path), Registry::DEFAULT_ARCHIVED_BASENAME)
      return 0 unless File.exist?(path)

      data = YAML.safe_load(File.read(path), permitted_classes: [Symbol], aliases: true) || {}
      Array(data["projects"]).length
    rescue StandardError
      0
    end

    def prompt_template_count
      return 0 unless File.exist?(@registry.system_prompts_path)

      data = YAML.safe_load(File.read(@registry.system_prompts_path), permitted_classes: [Symbol], aliases: true) || {}
      data.length
    rescue StandardError
      0
    end

    def harness_readiness
      jobs = HQ::BUILTIN_HARNESSES.map do |name|
        -> { harness_resolver_payload(name, ExecutableResolver.resolve_tool(name)) }
      end
      jobs += HQ.custom_harnesses.values.sort_by(&:key).map do |config|
        -> { custom_harness_payload(config) }
      end
      jobs.map { |job| Thread.new(&job) }.map(&:value)
    end

    def tool_readiness
      [
        resolver_payload("tailscale", ExecutableResolver.resolve_tool("tailscale"))
      ]
    end

    def resolver_payload(name, resolution)
      {
        name: name,
        ready: resolution.available?,
        detail: resolution.available? ? executable_detail(resolution) : "missing #{resolution.command}",
        commands: [resolution.command],
        path: resolution.path,
        source: resolution.source
      }
    end

    def harness_resolver_payload(name, resolution)
      merge_harness_catalog_config(name, resolver_payload(name, resolution).merge(
        HarnessCatalog.for_builtin(name, resolution)
      ))
    end

    def custom_harness_payload(config)
      execution = config.resolved_execution
      command = execution.fetch(:command)
      resolution = command.empty? ? nil : ExecutableResolver.resolve(command.first)
      available = resolution&.available?
      detail = if available
                 "adapter #{config.adapter}; #{command.join(" ")} #{executable_detail(resolution)}"
               else
                 "adapter #{config.adapter}; missing #{command.first || "execution command"}"
               end
      {
        name: config.key,
        ready: resolution&.available? ? true : false,
        detail: detail,
        commands: config.display_command_parts,
        adapter: config.adapter,
        path: resolution&.path,
        source: resolution&.source
      }.merge(
        merge_harness_catalog_config(
          config.key,
          HarnessCatalog.for_custom(config, execution:, resolution:)
        )
      )
    end

    def merge_harness_catalog_config(name, payload)
      snapshot = @registry.harness_auth_snapshot(name)
      config = @registry.harness_catalog(name)
      payload = payload.merge(auth_snapshot: snapshot) if snapshot
      HarnessCatalog.merge_config(payload, config)
    end

    def executable_detail(resolution)
      case resolution.source
      when "path"
        "available on PATH: #{resolution.path}"
      else
        "available at #{resolution.path}"
      end
    end

    def schema_readiness
      schema_file_readiness(AGENT_RESULT_SCHEMA)
    end

    def schema_file_readiness(path)
      JSON.parse(File.read(path))
      { valid: true, path: }
    rescue StandardError => e
      { valid: false, path:, error: e.message }
    end

    def config_readiness
      {
        loaded: true,
        path: @registry.path,
        system_prompts_path: @registry.system_prompts_path,
        prompt_template_count: prompt_template_count,
        schedule_system_message_template: AgentStore.scheduled_system_prompt_template,
        session_loop_settings: @registry.session_loop_settings,
        managed_prompts: @registry.managed_prompts,
        quick_agent_settings: quick_agent_settings,
        active_projects: @projects.length,
        archived_projects: archived_project_count
      }
    end

    def onboarding_payload
      {
        active: @projects.empty?,
        welcome_project_key: Onboarding::WELCOME_PROJECT_KEY,
        welcome_workspace_path: Onboarding.welcome_workspace_path,
        agent_cli_guides: Onboarding.agent_cli_guides
      }
    end

    def log_summary(agents)
      {
        root: LOGS_DIR,
        agent_runs: agents.sum(&:run_count),
        agent_log_files: Dir.glob(File.join(AGENT_LOGS_DIR, "*")).count { |path| File.file?(path) },
        project_archive_dir: PROJECT_ARCHIVE_DIR
      }
    rescue StandardError
      {
        root: LOGS_DIR,
        agent_runs: agents.sum(&:run_count),
        agent_log_files: 0,
        project_archive_dir: PROJECT_ARCHIVE_DIR
      }
    end

    def tailscale_payload
      {
        available: !@public_url.empty?,
        https: @public_url.start_with?("https://"),
        magic_dns: @public_url.include?(".ts.net"),
        url: empty_to_nil(@public_url)
      }
    end

    def ui_url(base)
      value = base.to_s
      return "" if value.empty?

      "#{value.sub(%r{/+\z}, "")}/"
    end

    def agent_attrs(target, attrs, project:, creating:, effective: nil)
      effective = effective.transform_keys(&:to_s) if effective.is_a?(Hash)
      template_key = attrs["template_key"].to_s
      template_key = target.template_key if template_key.empty?
      template = project.agent_templates.find { |candidate| candidate.key == template_key } ||
                 project.agent_templates.first
      prompt = attrs.key?("prompt") ? attrs["prompt"].to_s : target.prompt.to_s
      name = attrs.key?("name") ? attrs["name"].to_s : target.name.to_s
      name = target.name.to_s if creating && name.strip.empty?
      workspace = if effective&.key?("workspace")
                    effective["workspace"].to_s
                  elsif attrs.key?("workspace")
                    attrs["workspace"].to_s
                  else
                    target.workspace.to_s
                  end
      sandbox_mode = attrs.key?("sandbox_mode") ? attrs["sandbox_mode"].to_s : target.sandbox_mode.to_s
      sandbox_mode = template.sandbox_mode.to_s if sandbox_mode.empty?
      agent_value = if effective&.key?("agent")
                      effective["agent"]
                    elsif attrs.key?("agent") && !attrs["agent"].nil?
                      attrs["agent"]
                    else
                      target.agent
                    end
      model_value = if effective&.key?("model")
                      effective["model"]
                    elsif attrs.key?("model") && !attrs["model"].nil?
                      attrs["model"]
                    else
                      target.model
                    end
      effort_value = if effective&.key?("reasoning_effort")
                       effective["reasoning_effort"]
                     elsif attrs.key?("reasoning_effort") && !attrs["reasoning_effort"].nil?
                       attrs["reasoning_effort"]
                     else
                       target.reasoning_effort
                     end
      agent = agent_value.to_s.strip.downcase
      model = model_value.to_s.strip
      reasoning_effort = effort_value.to_s.strip.downcase
      response_style = agent_response_style_for(target, attrs, template:, creating:)
      workspace = project.path if workspace.empty? && creating

      raise Error.new("Name is required") if name.strip.empty?
      raise Error.new("Prompt is required") if prompt.strip.empty?
      raise Error.new("Workspace is required") if workspace.strip.empty?
      unless HQ.supported_harness?(agent)
        raise Error.new("Unsupported agent #{agent.inspect}. Supported agents: #{HQ.harness_keys.join(", ")}")
      end

      {
        name: name.strip,
        template_key: template.key,
        workspace: workspace.strip,
        prompt: prompt.strip,
        sandbox_mode: sandbox_mode,
        agent: agent,
        model: model.empty? ? nil : model,
        reasoning_effort: reasoning_effort.empty? ? nil : reasoning_effort,
        response_style: response_style
      }
    end

    def agent_response_style_for(target, attrs, template:, creating:)
      mode = attrs["response_style_mode"].to_s.strip.downcase
      return template.response_style if mode.empty?

      case mode
      when "global"
        nil
      when "template"
        template.response_style
      when "disabled"
        false
      when "current"
        raise Error.new("Current response style is unavailable for a new agent") if creating

        target.response_style
      else
        raise Error.new("Unsupported response style mode: #{mode.inspect}")
      end
    end

    def project_attrs(target, attrs)
      immutable_project_field!(attrs, "key", target.key)
      immutable_project_field!(attrs, "path", target.path)
      immutable_project_field!(attrs, "pr_url", target.pr_url.to_s)

      name = attrs.key?("name") ? attrs["name"].to_s.strip : target.name.to_s
      raise Error.new("Name is required") if name.empty?

      agent = attrs.key?("agent") ? attrs["agent"].to_s.strip.downcase : target.config.agent.to_s
      unless HQ.supported_harness?(agent)
        raise Error.new("Unsupported agent #{agent.inspect}. Supported agents: #{HQ.harness_keys.join(", ")}")
      end

      result = {
        "name" => name,
        "group" => attrs.key?("group") ? attrs["group"].to_s.strip : target.group.to_s,
        "agent" => agent,
        "model" => attrs.key?("model") ? attrs["model"].to_s.strip : target.config.model.to_s,
        "reasoning_effort" => attrs.key?("reasoning_effort") ? attrs["reasoning_effort"].to_s.strip.downcase : target.config.reasoning_effort.to_s
      }
      result["model"] = nil if result["model"].to_s.empty?
      result["reasoning_effort"] = nil if result["reasoning_effort"].to_s.empty?
      result
    end

    def immutable_project_field!(attrs, field, expected)
      return unless attrs.key?(field)

      value = attrs[field].to_s.strip
      return if value.empty? || value == expected.to_s

      raise Error.new("Project #{field} cannot be changed from Remote UI")
    end

    def required_text(attrs, key, fallback:)
      text = attrs[key].to_s
      text = attrs[fallback].to_s if text.strip.empty?
      raise Error.new("#{key} is required") if text.strip.empty?

      text
    end

    def prompt_text(attrs, attachments:)
      text = attrs["prompt"].to_s
      text = attrs["content"].to_s if text.strip.empty?
      return text unless text.strip.empty?
      return "Please review the attached files." if attachments.any?

      raise Error.new("prompt is required")
    end

    def prompt_uploads(attrs)
      return [] unless attrs.key?("attachments")

      uploads = attrs["attachments"]
      raise Error.new("attachments must be an array", status: 400) unless uploads.is_a?(Array)
      unless uploads.all? { |upload| upload.is_a?(Hash) }
        raise Error.new("attachments must contain only objects", status: 400)
      end

      uploads
    end

    def render_prompt_pull_request_contexts(target, attrs)
      contexts = attrs["pull_request_contexts"]
      return "" unless contexts.is_a?(Array) && contexts.any?
      rendered = contexts.map do |raw|
        raise Error.new("Pull request context must be an object.", status: 400) unless raw.is_a?(Hash)

        reference = pull_request_reference!(target, raw["pull_request_id"])
        snapshot = @pull_request_diff_store.fetch(reference.id)
        raise Error.new("Fetch the pull request diff before attaching lines.", status: 409) unless snapshot

        rendered = PullRequestSelection.render(snapshot, raw)
        comment = raw["comment"].to_s.strip
        if comment.bytesize > MAX_PROMPT_PULL_REQUEST_COMMENT_BYTES
          raise Error.new("Pull request comments must be at most 8 KB.", status: 400)
        end
        comment.empty? ? rendered : [rendered, "Comment on this range:\n#{comment}"].join("\n")
      rescue PullRequestSelection::Error => e
        raise Error.new(e.message, status: 409)
      end
      rendered.join("\n")
    end

    def inquiry_answer_with_feedback(answer, feedback, supplied:)
      parsed = JSON.parse(answer)
      return [answer, false] unless parsed.is_a?(Hash)

      if supplied || !parsed.key?("user_feedback")
        parsed["user_feedback"] = feedback.empty? ? nil : feedback
      end
      [JSON.pretty_generate(parsed), true]
    rescue JSON::ParserError
      [answer, false]
    end

    def truthy?(value)
      value == true || %w[true yes on 1].include?(value.to_s.downcase)
    end

    def import_prompt_attachments(target, attrs, dedupe_key: nil)
      uploads = attrs["attachments"]
      return [] unless uploads.is_a?(Array) && uploads.any?

      AgentAttachmentStore.new(target).import_remote_uploads!(uploads, dedupe_key:)
    rescue ArgumentError => e
      raise Error.new(e.message, status: 400)
    end

    def agent_payload(agent, reference_context: nil, relationship_context: nil)
      delegation = RequestTiming.measure("detail_relationships") do
        delegation_payload(agent, reference_context:, relationship_context:)
      end
      status = agent.status
      inquiry = RequestTiming.measure("detail_inquiry") { inquiry_payload(agent) }
      {
        key: agent.key,
        prompt_receipt_version: 1,
        inquiry_receipt_version: 1,
        name: agent.display_name,
        project_key: agent.project_key,
        template_key: agent.template_key,
        scheduled: agent.scheduled?,
        schedule_key: agent.schedule_key,
        workspace: agent.workspace,
        prompt: agent.prompt,
        sandbox_mode: agent.sandbox_mode,
        agent: agent.agent,
        model: agent.model,
        reasoning_effort: agent.reasoning_effort,
        response_style: agent.response_style,
        response_style_source: agent.last_run&.response_style_source || agent.effective_response_style_source,
        status: status,
        running: status == "running",
        unread: agent.unread?,
        awaiting_input: status == "awaiting-input" && !inquiry.nil?,
        blocked: status == "blocked",
        run_count: agent.run_count,
        current_run_id: agent.last_run&.run_id,
        archive_work_token: agent.archive_work_token,
        created_at: agent.created_at&.iso8601,
        started_at: agent.started_at&.iso8601,
        finished_at: agent.finished_at&.iso8601,
        updated_at: agent.last_activity_at&.iso8601,
        pid: agent.pid,
        last_exit_code: agent.last_exit_code,
        last_result: agent.last_result_label,
        summary: agent.last_summary,
        cost_snapshot: agent.cost_snapshot,
        context_pressure: agent.context_pressure,
        context_replacement_recovery: agent.context_replacement_recovery,
        latest_inquiry: inquiry,
        suspended_inquiry: suspended_inquiry_payload(agent),
        prompt_queue: prompt_queue_payload(agent),
        prompt_acceptances: prompt_acceptance_proofs(agent),
        attachments: RequestTiming.measure("detail_attachments") { attachment_payloads(agent) },
        focus: focus_payload(agent),
        skills: agent.skills,
        skill_trigger: SkillDiscovery.trigger_for(agent.agent),
        session_id: agent.session_id.to_s.empty? ? nil : agent.session_id,
        log_path: agent.raw_log_path,
        memory_path: agent.memory_path,
        revision: agent_revision(agent),
        state_revision: agent.store_state_revision,
        archived: agent.archived?,
        archive_path: agent.archive_path,
        archived_at: agent.archived_at&.iso8601,
        delegation: delegation
      }
    end

    def agent_list_payload(agent, reference_context: nil, relationship_context: nil)
      status = agent.status
      visible_queue_entries = agent.visible_prompt_queue_entries
      {
        key: agent.key,
        prompt_receipt_version: 1,
        inquiry_receipt_version: 1,
        name: agent.display_name,
        project_key: agent.project_key,
        template_key: agent.template_key,
        scheduled: agent.scheduled?,
        schedule_key: agent.schedule_key,
        agent: agent.agent,
        model: agent.model,
        reasoning_effort: agent.reasoning_effort,
        status: status,
        running: status == "running",
        unread: agent.unread?,
        awaiting_input: status == "awaiting-input",
        blocked: status == "blocked",
        run_count: agent.run_count,
        created_at: agent.created_at&.iso8601,
        started_at: agent.started_at&.iso8601,
        finished_at: agent.finished_at&.iso8601,
        updated_at: agent.last_activity_at&.iso8601,
        last_exit_code: agent.last_exit_code,
        last_result: agent.last_result_label,
        summary: agent.last_summary,
        context_pressure: agent.context_pressure,
        context_replacement_recovery: agent.context_replacement_recovery,
        prompt_queue_count: visible_queue_entries.length,
        prompt_queue_delegation_callback_count: visible_queue_entries.count do |entry|
          entry["source"] == "delegation_callback"
        end,
        prompt_queue_dispatch_error: agent.prompt_queue_dispatch_error,
        revision: agent_revision(agent),
        state_revision: agent.store_state_revision,
        archived: agent.archived?,
        archived_at: agent.archived_at&.iso8601,
        delegation: delegation_payload(agent, reference_context:, relationship_context:)
      }
    end

    def positive_integer(value, default:, name:)
      text = value.to_s.strip
      return default if text.empty?

      parsed = Integer(text, 10)
      raise ArgumentError unless parsed.positive?

      parsed
    rescue ArgumentError
      raise Error.new("#{name} must be a positive integer", status: 400)
    end

    def delegation_payload(agent, reference_context: nil, relationship_context: nil)
      reference_context ||= delegation_reference_context
      relationship_context ||= delegation_relationship_context
      relationships = {
        "parent" => relationship_context.fetch(:parents)[agent.key],
        "children" => relationship_context.fetch(:children).fetch(agent.key, [])
      }
      parent_relation = relationships.fetch("parent")
      {
        server_id: @agent_store.delegation_coordinator.delegation_store.server_identity.fetch("id"),
        parent: parent_relation ? delegation_reference_payload(parent_relation, "parent", reference_context:) : nil,
        children: relationships.fetch("children").map do |relation|
          delegation_reference_payload(relation, "child", reference_context:)
        end
      }
    end

    def delegation_reference_payload(relation, side, reference_context:)
      reference_payload(relation.fetch(side), reference_context:).merge(
        relationship_id: relation.fetch("id"),
        connected: relation["connected"] != false,
        owner: relation.fetch("owner", "parent"),
        ownership_generation: relation.fetch("ownership_generation", 1),
        ownership_changed_at: relation["ownership_changed_at"],
        connection_changed_at: relation["connection_changed_at"]
      ).compact
    end

    def delegation_relationship_context
      @agent_store.delegation_coordinator.relationship_index
    end

    def delegation_reference_context(active_agents = nil)
      active_agents ||= cached_all_agents
      active = active_agents.to_h { |agent| [agent.key, agent] }
      archived = Hash.new do |references, key|
        references[key] = @agent_archive_store.find(key, latest: true)&.agent
      end
      {
        active:,
        archived:,
        visible_keys: visible_agents(active_agents).to_h { |agent| [agent.key, true] }
      }
    end

    def reference_payload(reference, reference_context:)
      key = reference.fetch("agent_key")
      active = reference_context.fetch(:active)[key]
      archived = active ? nil : reference_context.fetch(:archived)[key]
      state = if active
                reference_context.fetch(:visible_keys)[key] ? "active" : "hidden"
              elsif archived
                archived_agent_visible?(archived) ? "archived" : "hidden"
              else
                "missing"
              end
      payload = {
        server_id: reference["server_id"],
        agent_key: key,
        state: state,
        archived: state == "archived"
      }
      unless state == "hidden"
        payload[:status] = active&.status || archived&.status
        payload[:name] = reference["name"]
        payload[:project_key] = reference["project_key"]
        payload[:run_id] = reference["run_id"]
        payload[:run_number] = reference["run_number"]
        payload[:native_session_id] = reference["native_session_id"]
      end
      payload.compact
    end

    def archived_agent_visible?(agent)
      hidden = agent.project_hidden_at_archive
      !hidden unless hidden.nil?
    end

    def associate_delegation_from_attrs!(target, attrs, agents: nil, creating: false,
                                         actor: DelegationActor.user_actor)
      parent_key = attrs["parent_agent_key"].to_s.strip
      if parent_key.empty?
        return target unless creating

        return @agent_store.persist_with_delegation!(agents: agents || load_all_agents, child: target, creating: true)
      end

      current = agents || load_all_agents
      validate_delegation_parent!(attrs, agents: current, actor:)
      @agent_store.persist_with_delegation!(
        agents: current,
        child: target,
        parent_key: parent_key,
        parent_server_id: attrs["parent_server_id"],
        creating:,
        actor:
      )
    rescue DelegationStore::Error => e
      raise Error.new(e.message, status: 409)
    end

    def validate_delegation_parent!(attrs, agents:, actor:)
      parent_key = attrs["parent_agent_key"].to_s.strip
      if actor.parent? && parent_key != actor.agent_key
        raise Error.new("An agent can delegate only as itself", status: 403)
      end

      parent = agents.find { |agent| agent.key == parent_key }
      return parent if parent && HQ::Visibility.agent_visible?(parent, @projects)

      raise Error.new("Unknown parent agent: #{parent_key}", status: 404)
    end

    def delegation_actor_from_attrs(attrs)
      parent_key = attrs["parent_agent_key"].to_s.strip
      return DelegationActor.user_actor if parent_key.empty?

      DelegationActor.parent_actor(parent_key)
    end

    def sanitized_delegation_block(content, metadata, reference_context:)
      data = metadata.is_a?(Hash) ? metadata.dup : metadata
      if data.is_a?(Hash) && data["delegated_actions"].is_a?(Array)
        data["delegated_actions"] = data["delegated_actions"].filter_map do |action|
          next unless action.is_a?(Hash) && action["agent_reference"].is_a?(Hash)

          action.merge("agent_reference" => reference_payload(action["agent_reference"], reference_context:).transform_keys(&:to_s))
        end
      end
      author = data.is_a?(Hash) ? data["message_author"] : nil
      if author.is_a?(Hash) && author["type"] == "agent" && !author["agent_key"].to_s.empty?
        payload = reference_payload(author, reference_context:)
        data["message_author"] = { "type" => "agent" }.merge(payload.transform_keys(&:to_s))
      end
      reference = data.is_a?(Hash) ? data["agent_reference"] : nil
      return [content, data] unless reference.is_a?(Hash)

      payload = reference_payload(reference, reference_context:)
      data["agent_reference"] = payload.transform_keys(&:to_s)
      return [content, data] unless payload[:state] == "hidden"

      data.delete("delegation_report")
      replacement = content.start_with?("Delegated agent report:") ?
        "Delegated agent report unavailable: hidden agent" : "Started hidden agent"
      [replacement, data]
    end

    def truncate(text, length)
      value = text.to_s.gsub(/\s+/, " ").strip
      return value if value.length <= length

      "#{value[0, length - 3]}..."
    end

    def time_text(time)
      time ? time.strftime("%Y-%m-%d %H:%M:%S") : "unknown time"
    end

    def empty_to_nil(value)
      text = value.to_s
      text.empty? ? nil : text
    end

    def attachment_payloads(agent)
      agent.attachments.map { |attachment| attachment_payload(agent, attachment) }
    end

    def attachment_payload(agent, attachment)
      payload = attachment.dup
      payload["id"] = attachment_id(agent, attachment)
      payload["agent_key"] = agent.key
      payload["type"] = AttachmentNormalizer.link_attachment?(payload) ? "link" : "file"
      payload["format"] = attachment_format(payload, workspace: agent.workspace)
      if payload["type"] == "file"
        payload["blob_path"] = "/attachments/#{payload["id"]}/blob"
        attach_file_version_metadata!(payload, agent)
      end
      payload
    end

    def attach_file_version_metadata!(payload, agent)
      path = attachment_file_path(payload, agent.workspace)
      return unless path && File.file?(path)

      stat = File.stat(path)
      payload["content_mtime"] = stat.mtime.iso8601
      payload["size_bytes"] = stat.size
    rescue SystemCallError
      nil
    end

    def attachment_id(agent, attachment)
      existing = attachment["id"].to_s.strip
      return existing if existing.match?(/\A[A-Za-z0-9_-]{8,80}\z/)

      Digest::SHA256.hexdigest(
        [
          agent.key,
          attachment["type"],
          attachment["kind"],
          attachment["title"],
          attachment["path"],
          attachment["url"],
          attachment["created_at"]
        ].map(&:to_s).join("\0")
      )[0, 20]
    end

    def find_attachment!(id)
      target_id = id.to_s
      # Reading an attachment must not wait for lifecycle reconciliation or dispatch work.
      visible_agents(cached_all_agents).each do |agent|
        attachments = RequestTiming.measure("attachment_history") { agent.attachments }
        attachments.each do |attachment|
          return [agent, attachment] if attachment_id(agent, attachment) == target_id
        end
      end

      raise Error.new("Attachment not found", status: 404)
    end

    def attachment_format(attachment, workspace: nil)
      return "link" if AttachmentNormalizer.link_attachment?(attachment)

      target = AttachmentNormalizer.attachment_target(attachment).downcase
      mime_type = attachment["mime_type"].to_s.downcase
      return "image" if mime_type.start_with?("image/") || target.match?(/\.(avif|gif|heic|jpe?g|png|svg|webp)\z/)

      path = attachment_file_path(attachment, workspace) unless workspace.to_s.empty?
      if path && File.file?(path)
        plain_text = plain_text_file?(path)
        return "html" if target.match?(/\.html?(?:[?#].*)?\z/) && plain_text
        return "markdown" if target.match?(/\.(md|markdown)(?:[?#].*)?\z/) && plain_text
        return plain_text ? "text" : "binary"
      end

      return "html" if mime_type == "text/html" || target.match?(/\.html?(?:[?#].*)?\z/)
      return "markdown" if target.match?(/\.(md|markdown)(?:[?#].*)?\z/)
      return "text" if mime_type.start_with?("text/") ||
                       mime_type.match?(/\Aapplication\/(json|x-ndjson)\z/) ||
                       target.match?(/\.(csv|json|jsonl|log|txt|tsv)(?:[?#].*)?\z/)

      "binary"
    end

    def plain_text_file?(path)
      sample = File.open(path, "rb") { |file| file.read(ATTACHMENT_TEXT_SNIFF_LIMIT) }.to_s
      return true if sample.empty?
      return false if sample.include?("\x00")

      utf8 = sample.dup.force_encoding(Encoding::UTF_8)
      return false unless utf8.valid_encoding?

      control_bytes = sample.bytes.count do |byte|
        byte < 32 && ![9, 10, 12, 13, 27].include?(byte)
      end
      control_bytes <= [sample.bytesize / 100, 8].max
    rescue SystemCallError
      false
    end

    def attachment_file_path(attachment, workspace)
      resolved_attachment_path(attachment["path"].to_s.empty? ? attachment["url"] : attachment["path"], workspace)
    end

    def resolved_attachment_path(target, workspace)
      value = target.to_s.strip
      return nil if value.empty?
      return resolved_file_uri_path(value) if value.match?(/\Afile:/i)
      return nil if value.match?(/\A[a-z][a-z0-9+.-]*:/i)

      base = workspace.to_s.empty? ? Dir.pwd : workspace.to_s
      value.start_with?("~") ? File.expand_path(value) : File.expand_path(value, base)
    end

    def resolved_file_uri_path(value)
      uri = URI.parse(value)
      return nil unless uri.scheme.to_s.downcase == "file"
      return nil unless uri.host.to_s.empty? || uri.host == "localhost"

      path = uri.path.to_s
      return nil if path.empty?

      File.expand_path(URI::DEFAULT_PARSER.unescape(path))
    rescue URI::InvalidURIError
      nil
    end

    def attachment_content_type(attachment, path)
      attachment["mime_type"].to_s.strip.empty? ? AttachmentNormalizer.mime_type_for_path(path) : attachment["mime_type"].to_s
    end

    def html_preview_assets(content, html_path, workspace)
      workspace_root = File.realpath(workspace.to_s)
      remaining = HTML_PREVIEW_ASSET_LIMIT
      references = content.scan(/\b(?:href|src)\s*=\s*(["'])(.*?)\1/i).map(&:last).uniq
      references.filter_map do |reference|
        next if reference.empty? || reference.start_with?("#", "/")
        next if reference.match?(/\A(?:[a-z][a-z0-9+.-]*:|\/\/)/i)

        relative = URI::DEFAULT_PARSER.unescape(reference.split(/[?#]/, 2).first.to_s)
        candidate = File.realpath(File.expand_path(relative, File.dirname(html_path)))
        next unless candidate.start_with?("#{workspace_root}#{File::SEPARATOR}")
        next unless File.file?(candidate)

        content_type = HTML_PREVIEW_ASSET_TYPES[File.extname(candidate).downcase]
        next unless content_type

        size = File.size(candidate)
        next if size > remaining

        remaining -= size
        bytes = File.binread(candidate)
        [reference, "data:#{content_type};base64,#{Base64.strict_encode64(bytes)}"]
      rescue SystemCallError, URI::InvalidURIError
        nil
      end.to_h
    rescue SystemCallError
      {}
    end

    def http_quoted_filename(value)
      name = value.to_s.empty? ? "attachment" : value.to_s
      name.gsub(/[\\"]/, "_").gsub(/[\x00-\x1f\x7f]/, "_")
    end

    def attachment_content_disposition(attachment, path)
      filename = AttachmentNormalizer.safe_filename(
        attachment["filename"].to_s.empty? ? legacy_attachment_filename(attachment, path) : attachment["filename"]
      )
      ascii = filename.encode(Encoding::US_ASCII, invalid: :replace, undef: :replace, replace: "_")
      encoded = filename.encode(Encoding::UTF_8).bytes.map do |byte|
        byte.between?(0x30, 0x39) || byte.between?(0x41, 0x5a) || byte.between?(0x61, 0x7a) || "!#$&+-.^_`|~".include?(byte.chr) ? byte.chr : format("%%%02X", byte)
      end.join
      "attachment; filename=\"#{http_quoted_filename(ascii)}\"; filename*=UTF-8''#{encoded}"
    end

    def legacy_attachment_filename(attachment, path)
      if attachment["source"].to_s == "remote_upload" && !attachment["title"].to_s.strip.empty?
        attachment["title"]
      else
        File.basename(path)
      end
    end

    def cleanup_uploaded_attachment_file(agent, attachment)
      return unless attachment["source"].to_s == "remote_upload"

      path = attachment_file_path(attachment, agent.workspace)
      return unless path

      asset_root = File.expand_path(File.join(AGENT_LOGS_DIR, "assets", agent.key.to_s))
      expanded = File.expand_path(path)
      return unless expanded.start_with?("#{asset_root}#{File::SEPARATOR}")

      FileUtils.rm_f(expanded)
      dir = File.dirname(expanded)
      FileUtils.rm_rf(dir) if dir.start_with?("#{asset_root}#{File::SEPARATOR}") && Dir.exist?(dir) && Dir.empty?(dir)
    rescue SystemCallError
      nil
    end

    def auth_status
      return "token required" if @auth_required
      return "token recommended" if token_recommended?

      "local access"
    end

    def auth_warning
      return nil unless token_recommended?

      "Set TYCHO_REMOTE_TOKEN before using non-local Remote UI URLs."
    end

    def token_recommended?
      return false if @auth_required

      public = @public_url.to_s
      return false if public.empty?
      return false if public.start_with?("http://127.") || public.start_with?("http://localhost")

      true
    end

    def safety_guidance
      lines = [
        "Running agents cannot be edited.",
        "Existing workspaces are read-only in the mobile UI."
      ]
      lines << auth_warning if auth_warning
      lines
    end

    def agent_revision(agent)
      paths = [agent.raw_log_path, agent.memory_path, agent.attachments_path, agent.pull_request_catalog_path, agent.focus_path]
      paths << HQ::AGENTS_FILE unless agent.archived?
      paths.filter_map do |path|
        File.mtime(path).to_f if path && File.exist?(path)
      rescue SystemCallError
        nil
      end.max.to_s
    end

    def inquiry_payload(agent)
      inquiry = agent.latest_inquiry
      return nil unless inquiry.is_a?(Hash)

      inquiry_payload_for(agent, inquiry, agent.latest_inquiry_id)
    end

    def suspended_inquiry_payload(agent)
      inquiry = agent.suspended_inquiry
      return nil unless inquiry.is_a?(Hash)

      inquiry_payload_for(agent, inquiry, agent.suspended_inquiry_id)
    end

    def inquiry_payload_for(agent, inquiry, inquiry_id)
      payload = deep_dup_hash(inquiry)
      id = inquiry_id.to_s
      payload["id"] = id unless id.empty?
      payload["session_id"] = agent.session_id.to_s unless agent.session_id.to_s.empty?
      payload["run_count"] = agent.run_count
      payload["run_started_at"] = agent.last_run&.started_at&.iso8601 || agent.started_at&.iso8601
      payload["run_finished_at"] = agent.last_run&.finished_at&.iso8601 || agent.finished_at&.iso8601
      payload
    end

    def prompt_queue_payload(agent)
      entries = agent.visible_prompt_queue_entries
      processing = prompt_queue_processing_payload(agent, entries)
      stopped_reason = agent.prompt_queue_stopped_reason unless %w[delayed ready running schedule].include?(processing["state"])
      {
        "entries" => entries.each_with_index.map do |entry, index|
          prompt_queue_entry_payload(agent, entry).merge("position" => index + 1)
        end,
        "pending_count" => entries.length,
        "processing" => processing,
        "queue_work" => agent.queue_work_payload,
        "unprocessed_reason" => agent.queue_work_unprocessed_reason || stopped_reason,
        "processing_stopped" => !stopped_reason.nil?,
        "dispatch_error" => agent.prompt_queue_dispatch_error,
        "blocked_by_inquiry" => agent.inquiry_blocking_prompt_queue?
      }
    end

    # Report eligibility only. Queue claims and launch decisions stay in AgentStore.
    def prompt_queue_processing_payload(agent, entries)
      processor = if @queue_processor_active.nil?
                    "unknown"
                  else
                    @queue_processor_active.call ? "active" : "inactive"
                  end
      state, message, not_before = prompt_queue_wait_state(agent, entries)
      if state == "ready"
        message = case processor
                  when "active" then "Next queue check in about #{RemoteServer::AGENT_PUSH_POLL_INTERVAL} seconds"
                  when "inactive" then "No recent automatic queue check"
                  else "Waiting for the next Tycho agent check"
                  end
      end
      manual_once = @agent_store.manual_schedule_queue_action(agent) if agent.scheduled? && !entries.empty?
      {
        "processor" => processor,
        "state" => state,
        "message" => message,
        "not_before" => not_before,
        "manual_once" => manual_once,
        "can_start" => state == "ready" && processor == "inactive" && entries.all? do |entry|
          due = ManagedAgent.parse_time(entry["not_before"])
          !due || due <= @clock.call
        end
      }
    end

    def prompt_queue_wait_state(agent, entries)
      return ["empty", "No queued work"] if entries.empty?
      return ["failed", "Queue dispatch failed. Retry queue to continue."] if agent.prompt_queue_dispatch_error
      return ["running", "Waiting for this agent to finish"] if agent.running?
      return ["inquiry", "Waiting for an inquiry answer or your next prompt"] if agent.inquiry_blocking_prompt_queue?
      if (reason = agent.queue_work_unprocessed_reason)
        return ["stopped", reason]
      end
      if agent.scheduled?
        schedule = ScheduleStore.new.load[agent.schedule_key.to_s]
        return ["schedule", "Waiting for the schedule to resume"] if schedule && !schedule.scheduled? && !schedule.stopped?
      end
      resume_pending = agent.active_queue_work&.fetch("resume_pending", false)
      if agent.active_queue_work && !resume_pending
        return ["stopped", "Waiting for you to process the remaining queue work"]
      end
      manual_state = ManagedAgent::UNPROCESSED_QUEUE_WORK_STATUSES.include?(agent.effective_status.to_s) && !resume_pending
      has_context = agent.last_run || entries.first&.fetch("source", nil) == "delegation_callback"
      if manual_state || !has_context || agent.context_replacement_recovery ||
         agent.archived?
        return ["stopped", agent.prompt_queue_stopped_reason || "Automatic queue processing is stopped"]
      end
      unless agent.prompt_queue_due?(@clock.call) || agent.prompt_queue_claim || resume_pending
        earliest = entries.filter_map { |entry| ManagedAgent.parse_time(entry["not_before"]) }.min
        return ["delayed", "Waiting for the scheduled queue time", earliest&.iso8601]
      end
      unless agent.prompt_queue_dispatchable?
        return ["stopped", agent.prompt_queue_stopped_reason || "Automatic queue processing is stopped"]
      end
      return ["stopped", "Queue workspace is unavailable"] unless File.directory?(agent.workspace) && File.readable?(agent.workspace)

      ["ready", nil]
    rescue Errno::ENOENT, Errno::EACCES
      ["stopped", "Queue workspace is unavailable"]
    end

    def queue_action_entry_ids(attrs, name, allow_empty: false)
      value = attrs[name]
      raise ArgumentError, "#{name} must be an array" unless value.is_a?(Array)

      ids = value.map { |item| item.to_s.strip }
      raise ArgumentError, "#{name} contains an empty queue entry ID" if ids.any?(&:empty?)
      raise ArgumentError, "#{name} contains duplicate queue entry IDs" if ids.uniq.length != ids.length
      raise ArgumentError, "#{name} must not be empty" if ids.empty? && !allow_empty

      ids
    end

    # Read-only proofs omit payloads and fingerprints. An incomplete schedule effect
    # still needs the original exact retry; a read must not skip that effect.
    def prompt_acceptance_proofs(agent)
      revision = agent_revision(agent)
      queued = agent.prompt_queue.to_h { |entry| [entry["client_request_id"], entry] }
      agent.prompt_receipts.filter_map do |event_id, metadata|
        next if metadata["rejected"] || !metadata["schedule_resume_complete"]
        next unless event_id.start_with?("prompt-arrival:")

        request_id = event_id.delete_prefix("prompt-arrival:")
        entry = queued[request_id]
        result = { status: entry ? :queued : :accepted, entry:, receipt_metadata: metadata, replayed: true }
        prompt_acceptance_receipt(agent, request_id, result, [], revision:)
      end
    end

    def prompt_acceptance_receipt(target, request_id, result, resumed_schedules, revision: nil)
      queued = result.fetch(:status) == :queued
      entry = result[:entry]
      metadata = entry&.dig("message_metadata", "prompt_receipt") || result.fetch(:receipt_metadata)
      queue_entry = if queued
                      entry.slice("id", "client_request_id", "accepted_at", "state", "source").merge(
                        "state" => "queued", "not_before" => entry["not_before"], "authority" => entry["authority"]
                      )
                    end
      {
        accepted: true,
        queued:,
        receipt: {
          version: 1, accepted: true, client_request_id: request_id, agent_key: target.key,
          server_id: @agent_store.delegation_coordinator.delegation_store.server_identity.fetch("id"),
          outcome: queued ? "queued" : result[:replayed] ? "replayed" : "accepted",
          replayed: result.fetch(:replayed), accepted_at: metadata.fetch("accepted_at"),
          source: metadata.fetch("source"), authority: metadata["authority"],
          queue_entry:, revision: revision || agent_revision(target), running: target.running?
        },
        resumed_schedules: resumed_schedules.map { |schedule| schedule.slice(:key, :name, "key", "name") }
      }
    end

    def prompt_client_request_id(attrs)
      value = attrs["client_request_id"].to_s.strip
      return nil unless value.match?(/\A(?:client-[a-zA-Z0-9-]{1,100}|[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})\z/i)

      value
    end

    def prompt_queue_entry_payload(_agent, entry)
      {
        "id" => entry["id"],
        "prompt" => entry["prompt"],
        "accepted_at" => entry["accepted_at"],
        "not_before" => entry["not_before"],
        "updated_at" => entry["updated_at"],
        "client_request_id" => entry["client_request_id"],
        "state" => entry["state"] || "queued",
        "source" => entry["source"] || "legacy",
        "authority" => entry["authority"]&.slice("owner", "generation"),
        "attachments" => Array(entry["attachments"]).map do |attachment|
          attachment.slice("id", "type", "kind", "title", "mime_type", "size_bytes", "created_at")
        end
      }.compact
    end

    def deep_dup_hash(value)
      JSON.parse(JSON.generate(value))
    rescue JSON::ParserError, JSON::GeneratorError
      value.dup
    end
  end
end
