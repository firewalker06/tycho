# frozen_string_literal: true

require "digest"
require "json"
require "uri"
require_relative "peer_http"
require_relative "agent_runs"

class TnextConnectedServers
  KEY = /\A[a-z0-9][a-z0-9-]{0,79}\z/
  TOKEN = /\A[A-Za-z0-9._~+\/-]+=*\z/
  ICONS = %w[server computer].freeze
  MAX_PEERS = 32
  RETRY_SECONDS = 30
  ARCHIVE_PAGE_SIZE = TnextAgentLedger::PAGE_SIZE
  PROJECT_FIELDS = %w[key name path group status agent model reasoning_effort agent_count unread_agent_count running_agent_count].freeze
  AGENT_FIELDS = %w[key project_key name status phase created_at updated_at finished_at started_at
                    unread running awaiting_input blocked last_result agent model reasoning_effort scheduled schedule_key].freeze
  REFERENCE_FIELDS = %w[name project_key state archived connected owner].freeze

  class Error < StandardError
    attr_reader :status

    def initialize(status, message)
      @status = status
      super(message)
    end
  end

  def initialize(state_dir, origin, lifecycle)
    @origin = origin
    @port = URI.parse(origin).port
    @lifecycle = lifecycle
    @state = TnextLocalState.new(state_dir)
    @client = TnextPeerHTTP.new(state_dir)
    @lock = Mutex.new
    @due = {}
    @refresh_tokens = {}
    @status = {}
    @generation = {}
    @peers = TnextConnectedServers.load_peers(@state, @port)
    @revision = 0
    @peers.each_key { |key| @due[key] = 0 }
  end

  def metadata
    @lock.synchronize { metadata_locked }
  end

  def resources(local)
    @lock.synchronize do
      servers = metadata_locked
      servers[0] = servers[0].merge(local)
      peers = servers.drop(1).map do |server|
        saved = @peers.fetch(server["key"])["snapshot"] || {}
        server.merge("projects" => saved.fetch("projects", []), "agents" => saved.fetch("agents", []))
      end
      { "schema_version" => 1, "revision" => @revision, "servers" => [servers[0]] + peers }
    end
  end

  def include_archives(snapshot, filter, query, positions, supplied = "")
    servers = snapshot.fetch("servers")
    requested = servers.select { |server| !server["local"] && positions.key?(server["key"]) }
    updates = {}
    workers = requested.map do |server|
      Thread.new do
        owner = server.fetch("key")
        update = if server["status"] == "online"
                   archive_page(server, query, positions.fetch(owner), filter == owner ? supplied : "")
                 else
                   { "archive_error" => "#{server['name']} is unavailable." }
                 end
        @lock.synchronize { updates[owner] = update }
      end
    end
    workers.each(&:join)
    snapshot.merge("servers" => servers.map { |server| server.merge(updates.fetch(server["key"], {})) })
  end

  def cached_projects(owner)
    @lock.synchronize { find(owner).dig("snapshot", "projects") || [] }
  end

  def cached_project(owner, key)
    cached_projects(owner).find { |project| project["key"] == key }
  end

  def native_fragments?(owner)
    @lock.synchronize { !find(owner).dig("snapshot", "instance").to_s.empty? }
  end

  def add(fields)
    url = TnextConnectedServers.base_url(fields["url"], true, @port)
    name = display_name(fields["name"], URI.parse(url).host)
    value = TnextConnectedServers.token(fields["token"], true)
    previous = @lock.synchronize { @peers.values.find { |peer| peer["url"] == url } }
    key = previous ? previous["key"] : initial_key(url)
    explicitly_supplied = !value.empty?
    peer = previous || { "key" => key, "url" => url, "icon" => "server" }
    if previous && peer["token_env"] && explicitly_supplied
      raise Error.new(409, "This peer uses a host environment token.")
    end
    value = TnextConnectedServers.credential(peer, value)
    snapshot = verify(peer, value)
    @lock.synchronize do
      raise Error.new(409, "A server with that key already exists.") if @peers[key] && @peers[key]["url"] != url
      raise Error.new(409, "The connected server limit was reached.") if !previous && @peers.length >= MAX_PEERS

      entry = peer.merge("name" => name, "snapshot" => snapshot)
      entry = with_token(entry, value) if explicitly_supplied
      save(@peers.merge(key => entry))
      reset(key, "online", RETRY_SECONDS)
      public_peer(entry)
    end
  end

  def edit(key, fields)
    @lock.synchronize do
      peer = find(key)
      name = display_name(fields.fetch("name", peer["name"]))
      icon = fields.fetch("icon", peer["icon"])
      raise Error.new(400, "Choose Server or Computer for the icon.") unless ICONS.include?(icon)

      entry = peer.merge("name" => name, "icon" => icon)
      save(@peers.merge(key => entry))
      public_peer(entry)
    end
  end

  def replace_token(key, supplied)
    value = TnextConnectedServers.token(supplied)
    peer = @lock.synchronize { find(key) }
    raise Error.new(409, "This peer uses a host environment token.") if peer["token_env"]

    snapshot = verify(peer, value)
    @lock.synchronize do
      entry = with_token(find(key), value).merge("snapshot" => snapshot)
      save(@peers.merge(key => entry))
      reset(key, "online", RETRY_SECONDS)
      public_peer(entry)
    end
  end

  def credential_statuses
    @lock.synchronize { @peers.keys.sort.map { |key| credential_metadata(find(key)) } }
  end

  def credential_status(key)
    @lock.synchronize { credential_metadata(find(key)) }
  end

  def verify_credential(key)
    peer = @lock.synchronize { find(key) }
    value = TnextConnectedServers.credential(peer)
    raise Error.new(409, "No active remote credential to verify.") if value.empty?

    verify(peer, value)
    credential_metadata(peer)
  rescue Error => error
    raise Error.new(409, error.message) if error.status == 401

    raise
  end

  def remove_credential(key)
    @lock.synchronize do
      peer = find(key)
      removed = peer.key?("credential") || peer.key?("token")
      if removed
        peer = peer.dup
        peer.delete("credential")
        peer.delete("token")
        peer.delete("snapshot") unless peer["token_env"]
        save(@peers.merge(key => peer))
        reset(key, "offline", 0) unless peer["token_env"]
      end
      { "removed" => removed, "server" => credential_metadata(peer) }
    end
  end

  def remove(key)
    @lock.synchronize do
      find(key)
      state = @peers.dup
      state.delete(key)
      save(state)
      reset(key, nil, nil)
    end
  end

  def forget(key)
    @lock.synchronize do
      entry = find(key).dup
      entry.delete("snapshot")
      save(@peers.merge(key => entry))
      reset(key, @status[key] == "token_required" ? "token_required" : "offline", RETRY_SECONDS)
    end
  end

  def refresh(key, tokens = {})
    @lock.synchronize do
      owners = key.nil? ? @peers.keys : [key]
      owners.each do |owner|
        next if owner == "local"

        find(owner)
        supplied = tokens[owner].to_s
        @refresh_tokens[owner] = TnextConnectedServers.token(supplied) unless supplied.empty?
        @due[owner] = 0
      end
    end
  end

  # One background request at a time. Cached list reads and local resources
  # don't wait for an unavailable peer.
  def tick
    return if @worker && @worker.alive?

    job = @lock.synchronize do
      key = @due.keys.select { |owner| @due[owner] <= clock }.min_by { |owner| @due[owner] }
      if key
        @due[key] = clock + RETRY_SECONDS
        [@peers.fetch(key), @generation[key], @refresh_tokens.delete(key).to_s]
      end
    end
    @worker = Thread.new { refresh_peer(job[0], job[1], job[2]) } if job
  end

  def forward(key, method, path, query, accept, body, supplied)
    peer = @lock.synchronize { find(key) }
    value = TnextConnectedServers.credential(peer, supplied)
    response = send_to(peer, value, method, path, query, accept, body, "5")
    if response.status == 401
      @lock.synchronize do
        if @peers[key] == peer
          @status[key] = "token_required"
          @revision += 1
        end
      end
      raise Error.new(502, "#{peer['name']} requires a valid remote token.")
    end
    refresh(key) if response.status < 300 && method != "GET" && method != "HEAD"
    return response if response.status < 400

    error = response.json
    if error["error"].is_a?(String)
      error["error"] = redact_bearer(error["error"], value)
    end
    TnextPeerHTTP::Response.new(response.status, "application/json", JSON.generate(error))
  rescue Error => error
    raise Error.new(502, error.message) if error.status == 401

    raise error
  rescue TnextPeerHTTP::Error
    raise Error.new(502, "#{peer['name']} is unavailable.")
  end

  def self.cli_target(state_dir, key)
    peers = load_peers(TnextLocalState.new(state_dir), nil)
    peer = peers.fetch(key) { raise Error.new(404, "Unknown connected server.") }
    [peer.fetch("url"), credential(peer)]
  end

  def self.export_settings(state, credentials)
    load_peers(state, nil).values.map do |peer|
      raise TypeError if peer["credential"] && !peer["credential"].is_a?(Hash)

      case credential_source(peer)
      when "external"
        name = peer["token_env"]
        # The host looks up the exact ENV key without shell expansion.
        unless name.is_a?(String) && !name.empty? && !name.include?("=") && !name.include?("\0")
          raise Error.new(500, "Invalid token environment name.")
        end

        credentials << name
      when "inline", "stored"
        credentials << "peer:#{peer["key"]}"
      end
      fields = peer.slice("key", "url", "name", "icon")
      raise Error.new(500, "Invalid connected server settings.") unless fields.values.all? { |value| value.is_a?(String) }

      fields
    end
  end

  def update(key, supplied)
    peer = @lock.synchronize do
      entry = find(key)
      raise Error.new(409, "Update is unavailable for this peer.") unless public_peer(entry).dig("update", "available")

      entry
    end
    value = TnextConnectedServers.credential(peer, supplied)
    response = send_to(peer, value, "POST", "/update", "", "application/json", "{}", "12")
    if response.status >= 300
      detail = redact_bearer(response.json["error"].to_s, value)
      detail = "The peer did not accept the update." if detail.empty?
      raise Error.new(response.status == 401 ? 502 : response.status, detail)
    end

    # Keep the old data visible as stale while the peer replaces its process.
    @lock.synchronize do
      reset(key, "stale", 0)
      @due[key] = clock + 0.5
    end
    response.json
  rescue TnextPeerHTTP::Error
    raise Error.new(502, "Could not reach the peer updater.")
  end

  private

  def self.load_peers(state, local_port)
    data = state.read("settings", "connected-servers")
    return {} unless data
    raise TypeError unless data.is_a?(Hash) && data["peers"].is_a?(Array)

    data.fetch("peers").to_h do |peer|
      raise TypeError unless peer.is_a?(Hash)

      key = peer.fetch("key")
      unless key.is_a?(String) && key.match?(KEY) && key != "local"
        raise Error.new(500, "Invalid connected server key.")
      end

      [key, peer.merge("url" => base_url(peer.fetch("url"), false, local_port))]
    end
  rescue JSON::ParserError, KeyError, TypeError
    raise Error.new(500, "Invalid connected server state.")
  end

  def save(next_peers)
    @state.write("settings", "connected-servers", { "peers" => next_peers.values })
    @peers = next_peers
    @revision += 1
  end

  def find(key)
    @peers.fetch(key) { raise Error.new(404, "Unknown connected server.") }
  end

  def metadata_locked
    host = { "key" => "local", "name" => "Host", "icon" => "home", "url" => @origin,
             "local" => true, "status" => "online", "stale" => false }.merge(@lifecycle.metadata)
    [host] + @peers.values.sort_by { |peer| [peer["name"].downcase, peer["key"]] }.map { |peer| public_peer(peer) }
  end

  def public_peer(peer)
    key = peer["key"]
    snapshot = peer["snapshot"] || {}
    health = @status[key] || (peer["snapshot"] ? "stale" : "offline")
    { "key" => key, "name" => peer["name"], "icon" => peer["icon"], "url" => peer["url"],
      "local" => false, "status" => health, "stale" => health != "online" && !snapshot.empty?,
      "version" => snapshot["version"], "instance" => snapshot["instance"], "archive_sort" => snapshot["archive_sort"] == true,
      "update" => { "available" => health == "online" && snapshot["update"] == true },
      "auth_configured" => !!(peer["token_env"] || peer["credential"] || peer["token"]) }
  end

  def credential_metadata(peer)
    source = TnextConnectedServers.credential_source(peer)
    present = case source
              when "external" then !ENV[peer["token_env"]].to_s.empty?
              when "none" then false
              else true
              end
    result = peer.slice("key", "url").merge("source" => source, "state" => present ? "configured" : "missing")
    result["token_env"] = peer["token_env"] if source == "external"
    result
  end

  def reset(key, health, delay)
    @generation[key] = (@generation[key] || 0) + 1
    @refresh_tokens.delete(key)
    health ? @status[key] = health : @status.delete(key)
    delay ? @due[key] = clock + delay : @due.delete(key)
    @revision += 1
  end

  def refresh_peer(peer, generation, supplied)
    snapshot = nil
    begin
      snapshot = fetch_snapshot(peer, TnextConnectedServers.credential(peer, supplied))
      health = "online"
    rescue Error => error
      health = error.status == 401 ? "token_required" : (peer["snapshot"] ? "stale" : "offline")
    end
    @lock.synchronize do
      key = peer["key"]
      return unless @peers[key] && @generation[key] == generation

      current = @peers.fetch(key)
      save(@peers.merge(key => current.merge("snapshot" => snapshot))) if snapshot && current["snapshot"] != snapshot
      @status[key] = health
      @revision += 1
    end
  rescue SystemCallError, IOError
    # Keep the previous snapshot if the private state is temporarily unwritable.
    nil
  end

  def verify(peer, value)
    fetch_snapshot(peer, value)
  rescue Error => error
    raise Error.new(502, error.message) if error.status == 401

    raise error
  end

  def archive_page(server, query, offset, supplied)
    owner = server.fetch("key")
    page = offset / ARCHIVE_PAGE_SIZE + 1
    params = URI.encode_www_form("page" => page.to_s, "per_page" => ARCHIVE_PAGE_SIZE.to_s,
                                 "q" => query["q"].to_s, "sort" => query["sort"].to_s, "include_total" => "false")
    response = forward(owner, "GET", "/agents/archived", params, "application/json", "", supplied)
    payload = response.json
    entries = payload["agents"]
    unless response.status == 200 && entries.is_a?(Array) && entries.size <= ARCHIVE_PAGE_SIZE
      return { "archive_error" => "#{server['name']} could not return archived agents." }
    end

    next_page = payload["pagination"].is_a?(Hash) ? payload["pagination"]["next_page"] : nil
    entries = entries.drop(offset % ARCHIVE_PAGE_SIZE)
    peer = @lock.synchronize { find(owner) }
    clean = rows(entries, AGENT_FIELDS + %w[archived_at], TnextConnectedServers.credential(peer, supplied))
    projects = clean.map { |row| row["project_key"] }.uniq.filter_map do |key|
      { "key" => key, "name" => key } if key.is_a?(String) && !key.empty?
    end
    { "archived_agents" => clean.map { |row| row.merge("archived" => true) },
      "archive_projects" => projects, "archive_more" => next_page == page + 1 }
  rescue Error, JSON::ParserError, IOError
    { "archive_error" => "#{server['name']} could not return archived agents." }
  end

  def fetch_snapshot(peer, value)
    response = send_to(peer, value, "GET", "/resources", "", "application/json", "", "2.5")
    payload = if response.status == 404
                { "schema_version" => 1, "agents" => read_collection(peer, value, "agents"),
                  "projects" => read_collection(peer, value, "projects") }
              else
                checked_json(response)
              end
    unless payload["schema_version"] == 1 && payload["agents"].is_a?(Array) && payload["projects"].is_a?(Array)
      raise Error.new(502, "The peer did not return a complete resource catalog.")
    end

    build = payload["build"].is_a?(Hash) ? payload["build"] : {}
    control = payload["server"].is_a?(Hash) ? payload["server"] : {}
    update = control["update"].is_a?(Hash) ? control["update"] : {}
    { "projects" => rows(payload["projects"], PROJECT_FIELDS, value),
      "agents" => rows(payload["agents"], AGENT_FIELDS + ["delegation"], value),
      "archive_sort" => payload["archive_sort"] == true,
      "version" => public_value(build["version"] || payload["version"] || control["version"], value).to_s,
      "instance" => public_value(control["instance"], value).to_s, "update" => update["available"] == true }
  rescue TnextPeerHTTP::Error
    raise Error.new(502, "Could not reach the peer server.")
  end

  def rows(list, fields, secret)
    result = list.map do |row|
      unless row.is_a?(Hash) && row["key"].is_a?(String) && !row["key"].empty? && !row["key"].match?(/[\/\x00-\x1f]/)
        raise Error.new(502, "The peer did not return a complete resource catalog.")
      end

      fields.to_h do |field|
        value = row[field]
        value = case field
                when "key", "project_key" then value
                when "delegation" then public_delegation(value, secret)
                else public_value(value, secret)
                end
        [field, value]
      end
    end
    raise Error.new(502, "The peer returned duplicate resource keys.") unless result.map { |row| row["key"] }.uniq.length == result.length

    result
  end

  def public_delegation(value, secret)
    return unless value.is_a?(Hash)

    children = value["children"].is_a?(Array) ? value["children"] : []
    { "parent" => public_reference(value["parent"], secret),
      "children" => children.filter_map { |reference| public_reference(reference, secret) } }
  end

  def public_reference(reference, secret)
    return unless reference.is_a?(Hash)

    key = reference["agent_key"] || reference["key"]
    return unless key.is_a?(String) && !key.empty? && !%w[. ..].include?(key) && !key.match?(/[\/\\%\x00-\x20\x7f]/)
    return unless public_value(key, secret) == key

    REFERENCE_FIELDS.to_h { |field| [field, public_value(reference[field], secret)] }.merge("agent_key" => key)
  end

  def public_value(value, secret)
    return redact_bearer(value, secret) if value.is_a?(String)

    value if value.is_a?(Integer) || value == true || value == false
  end

  def redact_bearer(text, secret)
    return text if secret.empty?

    masked = text.gsub("Bearer #{secret}", "Bearer [redacted]")
    masked = masked.gsub(secret, "[redacted]") if secret.bytesize >= 16 || masked == secret
    masked
  end

  def read_collection(peer, value, key)
    checked_json(send_to(peer, value, "GET", "/#{key}", "", "application/json", "", "2.5"))[key]
  end

  def checked_json(response)
    raise Error.new(401, "The peer requires a valid remote token.") if response.status == 401
    raise Error.new(502, "The peer did not return its resource catalog.") unless response.status == 200

    response.json
  end

  def send_to(peer, value, method, path, query, accept, body, timeout)
    suffix = query.empty? ? path : "#{path}?#{query}"
    @client.request(peer["url"] + suffix, value, method, accept, body, timeout)
  end

  def self.credential(peer, supplied = "")
    if peer["token_env"]
      value = ENV[peer["token_env"]].to_s
      raise Error.new(401, "The host environment token is unavailable.") if value.empty?

      return token(value)
    end
    return token(supplied) unless supplied.empty?

    return token(peer["credential"]["token"]) if credential_source(peer) == "stored"

    token(peer["token"], true)
  end

  def self.credential_source(peer)
    return "external" if peer["token_env"]

    stored = peer["credential"]
    return "stored" if stored && stored["url"] == peer["url"]
    return "inline" unless peer["token"].to_s.strip.empty?

    "none"
  end

  def with_token(peer, value)
    entry = peer.merge("credential" => { "url" => peer["url"], "token" => value })
    entry.delete("token")
    entry
  end

  def self.token(input, optional = false)
    value = input.to_s.strip
    return "" if optional && value.empty?
    raise Error.new(400, "Enter one valid remote token.") unless value.bytesize <= 4096 && value.match?(TOKEN)

    value
  end

  def display_name(input, fallback = "")
    value = input.to_s.strip
    value = fallback if value.empty?
    raise Error.new(400, "Enter a server name of up to 120 characters.") if value.empty? || value.length > 120

    value
  end

  def self.base_url(input, ad_hoc, local_port)
    uri = URI.parse(input.to_s.strip)
    host = uri.hostname.to_s.downcase
    loopback = %w[127.0.0.1 localhost ::1].include?(host)
    tailnet = host.end_with?(".ts.net", ".beta.tailscale.net") &&
              host.match?(/\A[a-z0-9-]+(?:\.[a-z0-9-]+)+\z/)
    unless %w[http https].include?(uri.scheme) && !host.empty? && !uri.userinfo && !uri.query && !uri.fragment &&
           uri.port && uri.port.between?(1, 65_535) && uri.path.match?(%r{\A(?:/[a-zA-Z0-9_~-]+)*/?\z})
      raise Error.new(400, "Enter an HTTP or HTTPS base URL without credentials, a query, or a fragment.")
    end
    if (ad_hoc && !loopback && !tailnet) || (loopback && uri.port == local_port)
      raise Error.new(400, "Enter the URL of another loopback or Tailscale server.")
    end

    "#{uri.scheme}://#{uri.host.downcase}:#{uri.port}#{uri.path.delete_suffix('/')}"
  rescue URI::InvalidURIError, ArgumentError
    raise Error.new(400, "Enter a valid HTTP or HTTPS server URL.")
  end

  def initial_key(url)
    uri = URI.parse(url)
    return "loopback-#{uri.port}" if %w[127.0.0.1 localhost ::1].include?(uri.hostname)

    "peer-#{Digest::SHA256.hexdigest(url)[0, 16]}"
  end

  def clock
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
