# frozen_string_literal: true

require_relative "local_state"
require_relative "project_catalog"

class TnextNotificationRecords
  TYPES = {
    "succeeded" => ["Done", "finished"],
    "partial" => ["Partial", "finished"],
    "failed" => ["Failed", "finished"],
    "stopped" => ["Stopped", "finished"],
    "blocked" => ["Blocked", "finished"],
    "awaiting-input" => ["Input needed", "input_required"]
  }.freeze
  TYPE_CHOICES = TYPES.map { |key, pair| { "key" => key, "title" => pair[0], "event" => pair[1] } }.freeze
  LIMIT = 500
  ID = /\A[A-Za-z0-9_.:-]{1,160}\z/

  def initialize(state_dir, runs, catalog_path)
    @state = TnextLocalState.new(state_dir)
    @runs = runs
    @catalog_path = catalog_path
  end

  def agents
    @runs.notification_targets(TnextProjectCatalog.read(@catalog_path).fetch("projects"))
  end

  def unread_count
    @runs.notification_unread_count(TnextProjectCatalog.read(@catalog_path).fetch("projects"))
  end

  def rows
    @state.read("settings", "push-notifications") || {}
  end

  def write(records)
    retained = records.sort_by { |_, row| row["created_at"].to_s }.last(LIMIT).to_h
    @state.write("settings", "push-notifications", retained)
  end

  def list
    targets = agents.to_h { |agent| [agent["key"], agent] }
    rows.values.reverse.map { |record| resolved_target(record, targets[record["agent_key"]]) }
  end

  def find(segment, read)
    id = URI.decode_www_form_component(segment)
    raise TnextPush::Error.new("Notification not found.", 404) unless id.match?(ID)

    records = rows
    record = records[id]
    raise TnextPush::Error.new("Notification not found.", 404) unless record

    if read && !record["read_at"]
      record["read_at"] = timestamp
      write(records)
    end
    target = agents.find { |agent| agent["key"] == record["agent_key"] }
    { "notification" => resolved_target(record, target) }
  rescue ArgumentError
    raise TnextPush::Error.new("Notification not found.", 404)
  end

  def preview(data)
    identity = data["session_id"].to_s.strip
    if identity.empty? || identity.length > 512
      raise TnextPush::Error.new("Enter a Tycho agent key or native harness session ID")
    end
    selected = data["agent_key"].to_s
    matches = agents.select do |agent|
      (selected.empty? || selected == agent["key"]) && ([agent["key"]] + agent["sessions"]).include?(identity)
    end
    raise TnextPush::Error.new("No retained agent matches this ID on this server", 404) if matches.empty?
    if matches.length > 1
      return { "choices" => matches.map { |agent| agent.slice("key", "name", "target_state") } }
    end
    type = data["type"].to_s
    raise TnextPush::Error.new("Choose a supported notification type") unless TYPES.key?(type)

    agent = matches.first
    _, payload, = agent_message(agent, type, "preview", 1)
    { "agent" => agent.slice("key", "name", "session_id", "harness", "target_state"),
      "server" => { "name" => "Host", "id" => "local" }, "type" => type, "event" => TYPES.fetch(type)[1],
      "payload" => payload, "target_url" => agent_route(agent["key"]),
      "build" => { "asset_version" => TnextUI.asset_version }, "delivery" => "Preview only; nothing sent" }
  end

  def debug_message(preview)
    id = "debug:#{SecureRandom.uuid}"
    agent = preview.fetch("agent")
    payload = preview.fetch("payload").merge("url" => record_route(id))
    record = base_record(agent, id, "agent", "agent", preview.fetch("type"), preview.fetch("event"), payload)
    record["debug"] = true
    retained = rows
    retained[id] = record
    write(retained)
    [id, payload]
  end

  def automatic_messages
    current = agents.reject { |agent| agent["target_state"] == "archived" }
    count = [current.count { |agent| agent["unread"] }, 1].max
    records = rows
    # Discard and manual completion resolve the queue error without starting a new run.
    # Its retained queue alert already represents that run's result.
    queue_runs = records.values.select { |row| row["kind"] == "queue_process_failed" }
      .to_h { |row| [[row["agent_key"], row["run_count"]], true] }
    queue_ids = []
    pending = []
    current.each do |agent|
      queue_alert = agent["queue_failure"] || queue_runs[[agent["key"], agent["run_count"]]]
      if agent["unread"] && !queue_alert && TYPES.key?(agent["status"])
        id = Digest::SHA256.hexdigest(["agent", agent["key"], agent["current_run_id"], agent["status"]].join(":"))
        add_message(records, pending, agent_message(agent, agent["status"], id, count))
      end
      if agent["queue_failure"]
        message = queue_message(agent, count, records)
        queue_ids << message[0]["id"]
        add_message(records, pending, message)
      end
    end
    changed = !pending.empty?
    records.each_value do |record|
      next unless record["kind"] == "queue_process_failed" && !record["resolved_at"] && !queue_ids.include?(record["id"])

      record["resolved_at"] = timestamp
      changed = true
    end
    write(records) if changed
    pending
  end

  def self.delivery_options(type)
    type == "awaiting-input" ? ["high", 3600] : ["normal", 900]
  end

  private

  def agent_message(agent, type, id, count)
    title, event = TYPES.fetch(type)
    summary = text_preview(agent["summary"])
    body = "#{agent["name"]}: #{summary}"
    body += " (#{count} unread agents)" if count > 1
    input = event == "input_required"
    payload = { "title" => title, "body" => body, "tag" => "hq:agents", "renotify" => input,
      "silent" => !input, "badge_count" => count, "url" => record_route(id) }
    record = base_record(agent, id, "agent", "agent", type, event, payload)
    [record, payload, *self.class.delivery_options(type)]
  end

  def queue_message(agent, count, records)
    failure = agent.fetch("queue_failure")
    entries = failure.fetch("unresolved_entry_ids")
    # Earlier versions included the unresolved entries in the ID. Reuse the retained
    # destination even if a partial completion has since changed those entries.
    existing = records.each_value.find do |row|
      row["kind"] == "queue_process_failed" && row["agent_key"] == agent["key"] &&
        row["run_count"] == agent["run_count"] && row["queue_work_batch_id"] == failure["id"] && !row["resolved_at"]
    end
    id = existing ? existing.fetch("id") : Digest::SHA256.hexdigest(["queue-failure", agent["key"], failure["id"], failure["run_id"]].join(":"))
    detail = failure.fetch("message")
    payload = { "title" => "Queue processing failed", "body" => "#{agent["name"]}: #{text_preview(detail)}",
      "tag" => "hq:queue-failure:#{id}", "renotify" => false, "silent" => false,
      "badge_count" => count, "url" => record_route(id) }
    record = base_record(agent, id, "queue_process_failed", "queue_work", "failed", "queue_process_failed", payload)
    record.merge!("queue_work_batch_id" => failure["id"], "queue_entry_ids" => entries, "failed_at" => failure["failed_at"], "detail" => detail)
    [record, payload, "high", 3600]
  end

  def add_message(records, pending, message)
    record, payload, urgency, ttl = message
    return if records.key?(record["id"])

    records[record.fetch("id")] = record
    pending << [payload, urgency, ttl]
  end

  def base_record(agent, id, kind, target_type, status, event, payload)
    { "id" => id, "kind" => kind, "target_type" => target_type, "target_state" => agent["target_state"],
      "agent_key" => agent["key"], "agent_name" => agent["name"], "project_key" => agent["project_key"],
      "run_count" => agent["run_count"], "status" => status, "event" => event, "title" => payload["title"],
      "body" => payload["body"], "url" => payload["url"], "created_at" => timestamp }
  end

  def resolved_target(record, target)
    state = target ? target["target_state"] : record["target_state"] == "archived" ? "archived_missing" : "missing"
    record.merge("target_state" => state, "target_url" => target ? agent_route(target["key"]) : nil)
  end

  def record_route(id)
    "/#notification/#{URI.encode_www_form_component(id)}"
  end

  def agent_route(key)
    "/#agent/#{URI.encode_www_form_component(key)}"
  end

  def text_preview(value)
    text = value.to_s.gsub(/\s+/, " ").strip
    text.length > 120 ? text[0, 117] + "..." : text
  end

  def timestamp
    Time.now.utc.iso8601
  end
end
