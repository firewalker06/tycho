# frozen_string_literal: true

require "uri"
require_relative "schedule_views"

module TnextScheduleRoutes
  LIST_PATHS = ["/schedules", "/schedules/"].freeze
  VALIDATE_PATH = "/schedules/validate"
  RECORD_PATH = %r{\A/schedules/([^/]+)(?:/(message|message_file|run|pause|resume|resume-and-run|archive-session|refresh-session|archive))?/?\z}
  DAEMON_PATH = %r{\A/schedules/daemon/(start|stop|restart)/?\z}
  ARCHIVE_ALL_PATH = %r{\A/schedules/archive-sessions/?\z}
  LOOP_SETTINGS = %r{\A/settings/session-loops(?:/(defaults|prompt-templates))?\z}
  LOOP_PATH = %r{\A/agents/([^/]+)/loop-schedule/?\z}
  CONTROLS = %w[run pause resume resume-and-run].freeze
  ARCHIVE_CONTROLS = %w[archive-session refresh-session archive].freeze
  VIEW_PATHS = ["/schedule-view", "/schedule-view/"].freeze

  def self.handles?(method, path)
    return method == "GET" if VIEW_PATHS.include?(path)
    return %w[GET POST].include?(method) if LIST_PATHS.include?(path)
    if (settings = LOOP_SETTINGS.match(path))
      return %w[PATCH PUT].include?(method) || (method == "GET" && !settings[1])
    end
    return method == "POST" if LOOP_PATH.match?(path)
    return method == "POST" if DAEMON_PATH.match?(path)
    return true if method == "POST" && path == VALIDATE_PATH
    return true if method == "POST" && ARCHIVE_ALL_PATH.match?(path)

    match = RECORD_PATH.match(path)
    return false unless match
    return method == "POST" if CONTROLS.include?(match[2]) || ARCHIVE_CONTROLS.include?(match[2])
    return true if method == "DELETE" && match[2].nil?
    return %w[GET PUT].include?(method) if match[2] == "message_file"

    %w[GET PATCH PUT].include?(method)
  end

  def self.body_optional?(request)
    return true if request.method == "POST" && request.path == VALIDATE_PATH
    return true if DAEMON_PATH.match?(request.path) || ARCHIVE_ALL_PATH.match?(request.path)

    match = RECORD_PATH.match(request.path)
    match && (CONTROLS.include?(match[2]) || ARCHIVE_CONTROLS.include?(match[2]))
  end

  def self.needs_projects?(request, query)
    return false if DAEMON_PATH.match?(request.path) || LOOP_SETTINGS.match?(request.path)
    return request.method == "POST" if LIST_PATHS.include?(request.path)
    if VIEW_PATHS.include?(request.path)
      return !query["route"].to_s.match?(%r{\A#?/*schedules/?(?:\?|\z)})
    end

    true
  end

  def self.dispatch(store, method, path, query, body, projects)
    unless body.is_a?(Hash)
      raise TnextScheduleStore::Error.new("Schedule request must be a JSON object")
    end

    if VIEW_PATHS.include?(path)
      return [200, render(store, query["route"].to_s, projects)]
    end
    if (settings = LOOP_SETTINGS.match(path))
      data = method == "GET" ? store.loop_settings : store.save_loop_settings(body, settings[1])
      return [200, { "session_loops" => data }]
    end
    if (loop_route = LOOP_PATH.match(path))
      return [201, store.create_loop(decode(loop_route[1]), body, projects)]
    end
    if LIST_PATHS.include?(path)
      return [201, { "schedule" => store.save(nil, body, projects) }] if method == "POST"

      rows, daemon = store.list(query["include_archived"] == "true")
      return [200, { "schedules" => rows, "daemon" => daemon }]
    end
    if method == "POST" && path == VALIDATE_PATH
      store.validate_definitions(projects)
      return [200, { "ok" => true }]
    end
    if (daemon = DAEMON_PATH.match(path))
      return [202, store.daemon_control(daemon[1], body)]
    end
    return [200, store.archive_sessions(projects)] if method == "POST" && ARCHIVE_ALL_PATH.match?(path)

    match = RECORD_PATH.match(path)
    key = decode(match[1])
    if CONTROLS.include?(match[2])
      result = store.control(key, match[2], projects, body["client_request_id"])
      return [409, { "error" => "Schedule did not start: skipped" }] if result["skipped"]

      return [result["queued"] ? 202 : 200, result]
    end
    return [200, store.remove(key, false, projects)] if method == "DELETE"
    return [200, store.remove(key, true, projects)] if match[2] == "archive"
    return [200, store.session_action(key, match[2], projects)] if ARCHIVE_CONTROLS.include?(match[2])

    case match[2]
    when "message"
      [200, { "message" => store.message(key, method == "GET" ? nil : body) }]
    when "message_file"
      reference = method == "GET" ? query["path"] : body["message_file"].to_s.strip
      if reference == ""
        raise TnextScheduleStore::Error.new("message_file is required") unless method == "GET"
      end
      message = store.message(key, method == "GET" ? nil : body, reference, true)
      [200, { "message_file" => message["message_file"], "content" => message["content"] }]
    else
      schedule = method == "GET" ? store.find(key) : store.save(key, body, projects)
      [200, { "schedule" => schedule }]
    end
  rescue TnextScheduleStore::Expired => error
    [error.status, { "error" => error.message, "details" => { "ends_at" => error.ends_at } }]
  rescue TnextScheduleStore::Error => error
    [error.status, { "error" => error.message }]
  rescue TnextHarnessRegistry::Error => error
    [error.status, { "error" => error.message }]
  end

  def self.decode(value)
    label = URI::DEFAULT_PARSER.unescape(value).force_encoding(Encoding::UTF_8)
    raise TnextScheduleStore::Error.new("Invalid UTF-8 in schedule path") unless label.valid_encoding?

    label
  end

  def self.render(store, route, projects)
    path, query = route.delete_prefix("#").split("?", 2)
    parts = path.to_s.split("/").reject(&:empty?).map { |part| decode(part) }
    if parts == ["schedules"]
      rows, daemon = store.list
      return TnextScheduleViews.list(rows, daemon)
    end
    if parts == ["schedule", "new"]
      project = URI.decode_www_form(query.to_s).to_h["project"]
      return TnextScheduleViews.create_form(project, projects, store.list(true).first, store)
    end
    if parts.length == 3 && parts[0] == "schedule" && %w[edit message].include?(parts[2])
      return render_editor(store, parts[1], parts[2], projects)
    end
    if parts.length == 3 && parts[0] == "agent" && parts[2] == "loop"
      return TnextScheduleViews.loop_form(store.loop_definition(parts[1], projects))
    end

    raise TnextScheduleStore::Error.new("Unknown schedule view", 404)
  end

  def self.render_editor(store, key, action, projects)
    row = store.find(key)
    file = nil
    if row["message_source"] == "file"
      begin
        file = store.message(key)
      rescue TnextScheduleStore::Error => error
        title = action == "edit" ? "Edit schedule" : "Edit message sent each run"
        html = TnextScheduleViews.empty_state("Run message file unavailable", error.message)
        return TnextScheduleViews.view(title, html, row["name"])
      end
    end
    return TnextScheduleViews.form(row, projects, true, store, file) if action == "edit"
    return TnextScheduleViews.message_form(row, file) if file

    TnextScheduleViews.view("Message sent each run",
      TnextScheduleViews.empty_state("No Markdown file", "Messages written inline are edited from the schedule form."), row["name"])
  rescue TnextScheduleStore::Error => error
    raise unless error.status == 404

    TnextScheduleViews.view("Schedule not found",
      TnextScheduleViews.empty_state("Schedule not found", "Return to Now and choose an active schedule."), "It may have been deleted.")
  end
end
