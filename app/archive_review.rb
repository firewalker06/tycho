# frozen_string_literal: true

require "securerandom"
require_relative "connected_server_routes"

class TnextArchiveReview
  PATH = "/ui/fragments/agents/archive-review"
  MAX_REVIEWS = 32
  REVIEW_SECONDS = 900

  def initialize(catalog_path, runs, peers, schedules)
    @catalog_path = catalog_path
    @runs = runs
    @peers = peers
    @schedules = schedules
    @reviews = {}
  end

  def dispatch(client, request)
    return false unless request.method == "POST" && [PATH, PATH + "/confirm"].include?(request.path)

    body = TnextHost.read_json_body(client, request)
    raise TnextConnectedServers::Error.new(400, "Expected a JSON object.") unless body.is_a?(Hash)

    result = request.path == PATH ? preview(body) : confirm(body)
    TnextHost.write_json(client, 200, result)
    true
  # Keep each status read on its concrete exception type for Spinel.
  rescue TnextConnectedServers::Error => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue TnextAgentRuns::RequestError => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
    true
  rescue SystemCallError, IOError
    TnextHost.write_json(client, 503, { "error" => "Could not read the archive review. Try again." })
    true
  end

  private

  def preview(body)
    keys = validated_targets(body["keys"])
    targets = keys.group_by { |key| key.include?("/") ? key.split("/", 2).first : "local" }
    mode = body["mode"]
    unless mode == "bulk" || (mode == "single" && keys.length == 1)
      raise TnextConnectedServers::Error.new(400, "Specify an archive review mode.")
    end

    delegates = mode == "single" ? selected_delegates(body["delegates"], targets.keys.first) : []
    servers = @peers.metadata.to_h { |server| [server["key"], server["name"]] }
    groups = targets.map do |owner, scoped|
      name = servers[owner]
      raise TnextConnectedServers::Error.new(404, "Unknown connected server.") unless name

      [owner, name, scoped.map { |key| key.split("/", 2).last }]
    end
    previews = process(groups) do |owner, name, roots|
      data = if owner == "local"
               @runs.lifecycle_preview({ "keys" => roots }, TnextProjectCatalog.read(@catalog_path).fetch("projects"))
             else
               TnextConnectedServerRoutes.archive_candidates(@peers, owner, roots, credential(body, owner))
             end
      [owner, name, data]
    end
    previews.each_with_index do |value, index|
      if value.is_a?(String)
        raise TnextConnectedServers::Error.new(409, "Could not verify archive selection on #{groups[index][1]}. #{value}")
      end
    end

    visible = previews.map do |owner, name, data|
      [owner, name, data.merge("agents" => selection(data, mode, delegates, true, true))]
    end
    id = SecureRandom.hex(16)
    @reviews.shift while @reviews.length >= MAX_REVIEWS
    @reviews[id] = { mode: mode, previews: previews, delegates: delegates, expires_at: clock + REVIEW_SECONDS }
    { "review_id" => id, "html" => TnextAgentLifecycleViews.archive_review(visible, mode) }
  end

  def validated_targets(keys)
    unless keys.is_a?(Array) && !keys.empty? && keys.all? { |key| valid_target?(key) }
      raise TnextConnectedServers::Error.new(400, "Specify valid agent keys.")
    end

    keys.uniq
  end

  def valid_target?(key)
    return false unless key.is_a?(String)

    owner, resource = key.split("/", 2)
    if resource
      owner.match?(TnextConnectedServers::KEY) && owner != "local" && TnextConnectedServerRoutes.safe_segment?(resource)
    else
      key.match?(TnextAgentRuns::KEY)
    end
  end

  def selected_delegates(values, owner)
    unless values.is_a?(Array) && values.all? { |value| valid_target?(value) &&
        (owner == "local" ? !value.include?("/") : value.start_with?(owner + "/")) }
      raise TnextConnectedServers::Error.new(400, "Select delegated agents on this server.")
    end

    values.map { |value| value.split("/", 2).last }
  end

  def confirm(body)
    review = @reviews[body["review_id"]]
    unless review && review[:expires_at] > clock
      raise TnextConnectedServers::Error.new(409, "The archive review expired. Review and confirm again.")
    end

    choices = body.values_at("ignore_questions", "include_descendants")
    unless choices.all? { |choice| choice == true || choice == false }
      raise TnextConnectedServers::Error.new(400, "Specify both archive choices.")
    end
    if review[:result]
      raise TnextConnectedServers::Error.new(409, "This archive review already finished.") unless review[:choices] == choices

      return review[:result]
    end

    ignore, descendants = choices
    chosen = review[:previews].map do |owner, name, data|
      agents = selection(data, review[:mode], review[:delegates], ignore, descendants)
      [owner, name, [data, agents]]
    end
    results = process(chosen) do |owner, name, (data, agents)|
      keys = agents.map { |agent| agent["key"] }
      next outcome(owner, name, data, agents, {}) if keys.empty?

      intent = { "keys" => keys, "expected_work_states" => agents.to_h { |agent| [agent["key"], agent["archive_work_token"]] } }
      intent["expected_descendant_scope"] = data["scope"] if descendants || review[:mode] == "single"
      reply = commit(owner, intent, credential(body, owner))
      outcome(owner, name, data, agents, reply)
    end
    results = results.each_with_index.map do |result, index|
      next result unless result.is_a?(String)

      owner, name, (data, agents) = chosen[index]
      outcome(owner, name, data, agents, { "error" => result })
    end
    review[:choices] = choices
    review[:result] = {
      "archived" => results.flat_map { |result| result["archived"] },
      "failed_keys" => results.flat_map { |result| result["failed_keys"] },
      "messages" => results.flat_map { |result| result["messages"] }
    }
  end

  def selection(data, mode, delegates, ignore_questions, include_descendants)
    roots = data.fetch("scope").fetch("root_keys")
    data.fetch("agents").select do |agent|
      if mode == "single"
        roots.include?(agent["key"]) ||
          (delegates.include?(agent["key"]) && roots.include?(agent.dig("delegation", "parent", "key")))
      else
        (include_descendants || roots.include?(agent["key"])) &&
          (ignore_questions || !(agent["latest_inquiry"] || agent["suspended_inquiry"]))
      end
    end
  end

  def process(groups)
    groups.map do |owner, name, data|
      Thread.new do
        yield owner, name, data
      rescue TnextConnectedServers::Error, TnextAgentRuns::RequestError, TnextScheduleStore::Error => error
        error.message
      rescue SystemCallError, IOError, TnextProjectCatalog::InvalidData
        "Could not access the archive. Try again."
      end
    end.map(&:value)
  end

  def credential(body, owner)
    tokens = body["tokens"]
    value = tokens[owner] if owner != "local" && tokens.is_a?(Hash)
    value.is_a?(String) ? value : ""
  end

  def commit(owner, intent, supplied)
    if owner == "local"
      projects = TnextProjectCatalog.work_projects(@catalog_path)
      _, reply = @runs.lifecycle_request("POST", ["", "agents", "archive"], intent, projects, @schedules)
      return reply
    end

    reply = @peers.forward(owner, "POST", "/agents/archive", "", "application/json", JSON.generate(intent), supplied)
    payload = reply.json
    unless reply.status == 200
      # A scope conflict retains the reviewed roots for a fresh review.
      return payload if payload.dig("details", "scope_changed") == true

      raise TnextConnectedServers::Error.new(502, payload["error"].to_s.empty? ? "Could not confirm this archive." : payload["error"])
    end
    payload
  rescue TnextAgentRuns::RequestError => error
    raise unless error.details && error.details["scope_changed"]

    { "error" => error.message, "details" => error.details }
  end

  def outcome(owner, name, data, agents, reply)
    keys = agents.map { |agent| agent["key"] }
    archived = Array(reply["archived"]).filter_map do |item|
      item.merge("server_key" => owner) if item.is_a?(Hash) && keys.include?(item["agent_key"])
    end
    remaining = keys - archived.map { |item| item["agent_key"] }
    failed = Array(reply["failed"]).select { |item| item.is_a?(Hash) }
    messages = []
    if reply["error"]
      messages << "#{name}. #{reply["error"]}"
    else
      agents.each do |agent|
        next unless remaining.include?(agent["key"])

        item = failed.find { |entry| entry["agent_key"] == agent["key"] }
        messages << "#{name}, #{agent["name"]}. #{item && item["error"] || "Archive was not confirmed."}"
      end
    end
    retained = data["agents"] - agents
    messages << "Kept active on #{name}: #{retained.map { |agent| agent["name"] }.join(", ")}." unless retained.empty?
    remaining = data.dig("scope", "root_keys") if reply.dig("details", "scope_changed") == true
    { "archived" => archived, "messages" => messages,
      "failed_keys" => remaining.map { |key| owner == "local" ? key : "#{owner}/#{key}" } }
  end

  def clock
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
