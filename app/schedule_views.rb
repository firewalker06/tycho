# frozen_string_literal: true

require "uri"
require_relative "schedule_store"

module TnextScheduleViews
  def self.escape(value)
    value.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;").gsub('"', "&quot;").gsub("'", "&#39;")
  end

  def self.segment(value)
    URI.encode_www_form_component(value).gsub("+", "%20")
  end

  def self.view(title, html, subtitle = nil)
    { "title" => title, "subtitle" => subtitle, "html" => html }
  end

  def self.empty_state(title, description, action = "")
    <<~HTML
      <section class="empty-panel">
        <h2>#{escape(title)}</h2>
        <p>#{escape(description)}</p>
        #{action}
      </section>
    HTML
  end

  ICONS = {
    calendar: "M8 2v4 M16 2v4 M21 14V6a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h8 M3 10h18 M16 20l2 2 4-4",
    plus: "M12 5v14 M5 12h14",
    pause: "M9 15l6-6 M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Z",
    resume: "m20 6-11 11-5-5",
    robot: "M12 8V4H8 M2 14h2 M20 14h2 M9 13v2 M15 13v2 M6 8h12a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2Z",
    archive: "M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-8a2 2 0 0 1-1.7-.9L9.6 3.9A2 2 0 0 0 8 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z M12 10v6 m3-3-3 3-3-3",
    more: "M5 12h.01 M12 12h.01 M19 12h.01",
    run: "m15 10.4 4.8-5.1 M19 18h3 M9.5 22 21.4 9.4a2 2 0 0 0-.2-3l-5.6-4.2A1 1 0 0 0 14 3v2a2 2 0 0 1-1.4 1.9L8.7 8A1 1 0 0 0 8 9c-.2 6.4-2.1 9-4 9a2 2 0 0 0 0 4Z",
    refresh: "M9 20H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4a2 2 0 0 1 1.7 1l.8 1.2a2 2 0 0 0 1.7.8H20a2 2 0 0 1 2 2v.5 M12 10v4h4 m-4 0 1.5-1.6a5 5 0 0 1 8 1.5 M22 22v-4h-4 m4 0-1.5 1.6a5 5 0 0 1-8-1.5",
    edit: "m16 3 5 5 M3 21l2-6L17 3a2 2 0 0 1 3 0l1 1a2 2 0 0 1 0 3L9 19l-6 2Z",
    delete: "M3 6h18 M8 6V4h8v2 M5 6l1 14h12l1-14 M10 10v6 M14 10v6",
    start: "M22 12a1 1 0 0 1-10 0 1 1 0 0 0-10 0 M7 20.7a1 1 0 1 1 5-8.7 1 1 0 1 0 5-8.6 M7 3.3a1 1 0 1 1 5 8.6 1 1 0 1 0 5 8.6 M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0Z",
    restart: "M3 11a9 9 0 1 1 3 7 M3 4v7h7",
    stop: "m6 6 12 12 M18 6 6 18",
    file: "M6 2h8l5 5v15H5V3a1 1 0 0 1 1-1Z M14 2v6h5 M8 13h8 M8 17h8"
  }.freeze

  SEPARATOR = '<span class="schedule-menu-separator" role="separator" aria-hidden="true"></span>'
  DAEMON_SUMMARIES = {
    "running" => "Scheduler daemon is running",
    "starting" => "Scheduler daemon is starting",
    "stale" => "Scheduler daemon heartbeat is stale",
    "stopped" => "Scheduler daemon is stopped"
  }.freeze

  def self.icon(name)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{ICONS.fetch(name)}"></path></svg>)
  end

  def self.list(rows, daemon)
    needs_attention = %w[stopped stale untracked].include?(daemon["status"])
    attention, upcoming = rows.partition { |row| needs_attention || row["missing_message_file"] || %w[paused stopped].include?(row["status"]) }
    upcoming.sort_by! { |row| [time_number(row["next_due_at"]), row["key"].downcase, row["key"]] }
    html = rows.empty? ? first_schedule : list_rows(attention + upcoming)
    error = daemon["last_error"].to_s
    html = %(<p class="schedule-form-error" role="status">#{escape(error)}</p>) + html unless error.empty?
    view("Schedules", %(<section class="schedule-list" aria-label="Schedules">#{html}</section>)).merge(
      "can_create" => !rows.empty?,
      "daemon_status" => daemon["status"],
      "daemon_actions" => rows.empty? ? "" : daemon_controls(daemon)
    )
  end

  def self.first_schedule
    <<~HTML
      <section class="schedule-empty-state" aria-labelledby="schedule-empty-title">
        <h2 id="schedule-empty-title">Create your first schedule</h2>
        <p>Create a schedule to add it to this list. Choose when an agent runs and what it does.</p>
        <a class="schedule-primary" href="#schedule/new">#{icon(:plus)}<span>Create schedule</span></a>
      </section>
    HTML
  end

  def self.daemon_controls(daemon)
    status = daemon["status"]
    summary = DAEMON_SUMMARIES.fetch(status, "Scheduler daemon status is unavailable")
    actions = if %w[running stale untracked starting].include?(status)
                menu_command("/schedules/daemon/restart", "Restart daemon", :restart,
                  confirmation: ["Restart scheduler daemon?", "Schedules with missing message files will skip runs until you restore the files.", "warning"]) +
                  SEPARATOR + menu_command("/schedules/daemon/stop", "Stop daemon", :stop,
                    confirmation: ["Stop scheduler daemon?", "Scheduled runs will not start until the daemon is started again.", "danger"])
              else
                menu_command("/schedules/daemon/start", "Start daemon", :start)
              end
    %(<p class="schedule-daemon-summary" role="status">#{summary}</p>) + actions + SEPARATOR +
      menu_command("/schedules/archive-sessions", "Archive all sessions", :archive,
      sublabel: "Keep every schedule configured",
      confirmation: ["Archive all schedule sessions?",
        "Current sessions will move to the archive. Active work stops and queued work is recorded as unperformed. Every schedule stays configured.", "warning"]) +
      SEPARATOR
  end

  def self.list_rows(rows)
    rows.map do |row|
      key = segment(row["key"])
      status = row["status"]
      name = row["name"]
      count = row["session_run_count"]
      missing = row["missing_message_file"]
      waiting = missing && status == "scheduled"
      style = waiting ? "paused" : status
      label = waiting ? "Waiting for file" : status.capitalize
      warning = if missing
                  %(<span data-status="paused">Missing message file for #{escape(row["key"])}: #{escape(missing)}</span>)
                end
      count_style = count >= 50 ? "stopped" : count >= 30 ? "paused" : "info"
      target = row["last_target_key"].to_s
      session = if !target.empty?
                  %(<a class="schedule-control" href="#agent/#{segment(target)}" aria-label="Open scheduled session" title="Open scheduled session">#{icon(:robot)}<span>Session</span></a>)
                end
      confirmation = ["Archive #{name} session?",
        "The current session will move to the archive. Active work stops and queued work is recorded as unperformed. The schedule stays configured and its next run starts a fresh session.", "warning"]
      archive = button("/schedules/#{key}/archive-session", "Archive", :archive,
        accessible: "Archive #{name} session", confirmation: confirmation, confirm_label: "Archive session")
      <<~HTML
        <article class="schedule-row" data-live-row="schedule:#{escape(row["key"])}">
          <span class="schedule-mark" data-status="#{escape(style)}">#{icon(:calendar)}</span>
          <div class="schedule-row-main">
            <div class="schedule-row-title">
              <strong>#{escape(name)}</strong>
              <span class="schedule-pill" data-status="#{escape(style)}">#{escape(label)}</span>
              #{%(<span class="schedule-pill" data-status="info">Queued</span>) if row["last_status"] == "queued"}
              <span class="schedule-pill" data-status="#{count_style}" title="Runs in current session">#{count} #{count == 1 ? "run" : "runs"}</span>
            </div>
            <span>#{escape(row["project_key"] || "unknown project")} / next #{time_markup(row["next_due_at"])}#{row["ends_at"] ? " / ends #{time_markup(row["ends_at"])}" : ""}#{row["last_resume_reason"] == "user_message" ? " / resumed after your reply" : ""} / <span title="Schedule runs in #{row["timezone"] == "UTC" ? "UTC" : "server local time"}">#{escape(TnextScheduleCron.hint(row["cron"]))}</span></span>
            #{warning}
          </div>
          <div class="schedule-row-actions">
            #{toggle(row)}
            #{session}
            #{archive}
            #{row_menu(row, key)}
          </div>
        </article>
      HTML
    end.join
  end

  def self.row_menu(row, key)
    <<~HTML
      <details class="schedule-row-menu" data-refresh-key="schedule-actions">
        <summary data-refresh-key="schedule-actions" aria-label="Schedule actions" title="Schedule actions" aria-haspopup="menu">#{icon(:more)}</summary>
        <div class="schedule-menu" role="menu" popover="manual" data-edge-flyout="190">
          #{menu_command("/schedules/#{key}/run", "Run now", :run)}
          #{menu_command("/schedules/#{key}/refresh-session", "Refresh session", :refresh, sublabel: "Archive this session and run a fresh one")}
          <a class="schedule-menu-item" role="menuitem" href="#schedule/#{key}/edit">#{menu_face("Edit schedule", :edit)}</a>
          #{SEPARATOR}
          #{menu_command("/schedules/#{key}", "Delete schedule", :delete, method: "DELETE",
             confirmation: ["Delete #{row["name"]}?",
               "Future automatic runs will stop. The agent and its full session history will remain available for ordinary prompts and runs.", "danger"])}
        </div>
      </details>
    HTML
  end

  def self.time_markup(value)
    return "n/a" if value.to_s.empty?

    %(<time datetime="#{escape(value)}" data-schedule-local-time>#{escape(short_time(value))}</time>)
  end

  def self.menu_face(label, symbol, sublabel = nil, next_due: nil)
    return %(#{icon(symbol)}<strong>#{escape(label)}</strong><span>Next #{time_markup(next_due)}</span>) if next_due

    detail = sublabel ? %(<span>#{escape(sublabel)}</span>) : ""
    %(#{icon(symbol)}<strong>#{escape(label)}</strong>#{detail})
  end

  def self.menu_command(path, label, symbol, sublabel: nil, next_due: nil, confirmation: nil, method: "POST")
    style = "schedule-menu-item"
    style += " schedule-menu-detail" if sublabel || next_due
    style += " schedule-danger" if confirmation && confirmation[2] == "danger"
    button(path, label, symbol, style: style, role: ' role="menuitem"', confirmation: confirmation,
      method: method, content: menu_face(label, symbol, sublabel, next_due: next_due))
  end

  def self.button(path, label, symbol, accessible: label, confirmation: nil, confirm_label: label,
                  method: "POST", style: "schedule-control", role: "", content: nil)
    confirm = if confirmation
                title, description, intent = confirmation.map { |value| escape(value) }
                %( data-confirm-title="#{title}" data-confirm-description="#{description}" data-confirm-intent="#{intent}" data-confirm-label="#{escape(confirm_label)}")
              end
    content ||= %(#{icon(symbol)}<span>#{escape(label)}</span>)
    %(<button class="#{style}" type="button"#{role} aria-label="#{escape(accessible)}" data-method="#{method}" data-schedule-command="#{escape(path)}"#{confirm}>#{content}</button>)
  end

  def self.toggle(row)
    paused = %w[paused stopped].include?(row["status"])
    label = paused ? "Resume" : "Pause"
    action = paused ? "resume" : "pause"

    button("/schedules/#{segment(row["key"])}/#{action}", label, action.to_sym, accessible: "#{label} schedule")
  end

  def self.agent_menu(row)
    stopped = row["status"] == "stopped"
    paused = stopped || row["status"] == "paused"
    path = "/schedules/#{segment(row["key"])}"
    name = row["name"] || row["key"]
    <<~HTML
      <details class="schedule-agent-actions" data-local-schedule-control data-status="#{escape(row["status"])}" data-refresh-key="schedule-actions">
        <summary id="task-schedule-actions" aria-label="Schedule actions" title="Schedule actions" aria-haspopup="menu">#{icon(:calendar)}</summary>
        <div class="schedule-menu" role="menu" aria-label="Schedule actions for #{escape(name)}" popover="manual" data-edge-flyout="280">
          #{menu_command("#{path}/#{stopped ? "resume-and-run" : "run"}", stopped ? "Resume and run now" : "Run now", :run, sublabel: name)}
          #{menu_command("#{path}/#{paused ? "resume" : "pause"}", paused ? "Resume" : "Pause", paused ? :resume : :pause, sublabel: row["status"], next_due: row["next_due_at"])}
          #{SEPARATOR}
          <a class="schedule-menu-item schedule-menu-detail" role="menuitem" aria-label="Edit schedule" href="#schedule/#{segment(row["key"])}/edit">#{menu_face("Edit schedule", :edit, name)}</a>
          #{SEPARATOR}
          #{menu_command(path, "Remove schedule", :delete, method: "DELETE", sublabel: "Keep this conversation and its history",
             confirmation: ["Remove schedule from this session?", "Future automatic runs will stop. The full conversation will remain available.", "danger"])}
        </div>
      </details>
    HTML
  end

  def self.loop_form(definition)
    agent = definition.fetch("agent")
    name = agent["name"]
    if agent["running"]
      return view("Agent is running", empty_state("Stop before looping",
        "A session can enter a loop after its current run finishes."), name)
    end
    if definition["existing"] || agent["archived"]
      return view("Loop session unavailable", empty_state(
        agent["archived"] ? "Archived session" : "Already in a schedule",
        agent["archived"] ? "Archived sessions are read-only." : "Use the Schedule actions in the Conversation to manage this schedule."), name)
    end
    key = segment(agent["key"])
    settings = definition.fetch("settings")
    choices = settings.fetch("prompt_templates").map do |entry|
      %(<option value="#{escape(entry["key"])}" data-prompt="#{escape(entry["prompt"])}">#{escape(entry["name"])}</option>)
    end.join
    html = <<~HTML
      <form id="schedule-loop-form" class="schedule-form" action="/agents/#{key}/loop-schedule" data-method="POST">
        #{hidden("schedule_key", definition["key"])}
        #{hidden("name", "Loop #{name}")}
        <p>The first check starts immediately in this session. Later checks reuse it and stop at the selected end time.</p>
        <fieldset>
          <legend>Loop timing</legend>
          #{input("interval_minutes", "Run every", settings["interval_minutes"], 'required min="1" max="59" step="1"', "Minutes", "number")}
          #{input("ends_at", "Stop after", definition["ends_at"], %(required data-ends-at="#{Time.parse(definition["ends_at"]).utc.iso8601}"), "Display time zone", "datetime-local")}
        </fieldset>
        <div class="schedule-field">
          <label for="schedule-loop-template">Prompt template</label>
          <select id="schedule-loop-template" name="loop_template"><option value="">Start with an empty prompt</option>#{choices}</select>
        </div>
        #{textarea("message", "Prompt sent on every run", "", 10, "The schedule context is added before the first run.")}
        <p class="schedule-form-error" role="alert" tabindex="-1" hidden></p>
        <div class="schedule-form-actions">
          <p class="schedule-form-status" role="status" tabindex="-1"></p>
          <a href="#agent/#{key}" data-schedule-cancel>Cancel</a>
          <button class="schedule-primary" type="submit">Start loop now</button>
        </div>
      </form>
    HTML
    view("Loop session", html, name)
  end

  def self.time_number(value)
    value ? Time.iso8601(value).to_i : Float::INFINITY
  rescue ArgumentError
    Float::INFINITY
  end

  def self.short_time(value)
    Time.iso8601(value).getlocal.strftime("%b %-d, %H:%M")
  rescue ArgumentError
    value
  end

  def self.create_form(project_key, projects, rows, store)
    project = projects.find { |item| item["key"] == project_key } || projects.first
    project_key = project ? project["key"] : ""
    stem = "#{project_key.empty? ? "project" : project_key}-schedule".gsub(/[^a-zA-Z0-9_-]/, "-")
    keys = rows.map { |row| row["key"] }
    key = stem
    suffix = 2
    while keys.include?(key)
      key = "#{stem}-#{suffix}"
      suffix += 1
    end
    values = { "key" => key, "project_key" => project_key, "cron" => "0 9 * * 1-5", "timezone" => "local" }
    form(values, projects, false, store)
  end

  def self.form(row, projects, editing, store, file = nil)
    profiles = store.harnesses.profiles
    key = row["key"]
    title = editing ? "Edit schedule" : "Add schedule"
    action = editing ? "/schedules/#{segment(key)}" : "/schedules"
    project = projects.find { |item| item["key"] == row["project_key"] }
    harness = row["agent"].to_s
    effective_harness = harness.empty? ? (project && project["agent"] || "codex") : harness
    profile = profiles.find { |item| item["name"] == effective_harness } || {}
    harness_choices = profiles.map { |item| item["name"] }
    choices = projects.map { |item| [item["key"], item["name"]] }
    choices = [["", "No local projects available"]] if choices.empty?
    unless row["project_key"].to_s.empty? || project
      choices.unshift([row["project_key"], row["project_key"]])
    end
    system = row["system_message"].to_s
    system = store.system_prompt(row["agent_name"] || row["name"] || key) if system.empty?
    message = file ? file["content"] : row["message"]
    file_link = file ? %(<a href="#schedule/#{segment(key)}/message">Edit message file</a>) : ""
    previous_target = row["previous_target_key"].to_s
    previous_session = previous_target.empty? ? "" : %(<a href="#agent/#{segment(previous_target)}">Previous session</a>)
    versions = editing ? hidden("version", row["version"]) : ""
    versions += hidden("message_version", file["version"]) if file
    html = <<~HTML
      <form id="schedule-form" class="schedule-form" action="#{escape(action)}" data-method="#{editing ? "PATCH" : "POST"}">
        #{versions}
        #{section_heading("Identity")}
        #{input("key", "Key", row["key"], editing ? "readonly" : "required", editing ? "Schedule keys are fixed after creation." : "Use a short stable key, such as weekly-maintenance.")}
        #{input("name", "Name", row["name"], 'placeholder="Weekly maintenance"')}
        #{select("project_key", "Project", choices, row["project_key"], "required")}
        #{section_heading("Timing")}
        #{input("cron", "Cron", row["cron"], "required", TnextScheduleCron.hint(row["cron"]))}
        #{select("timezone", "Timezone", [["local", "Local"], ["UTC", "UTC"]], row["timezone"])}
        #{input("ends_at", "Ends at", "", %(data-ends-at="#{escape(row["ends_at"])}"), "Optional. Loop schedules stop automatically after this time.", "datetime-local")}
        #{section_heading("Agent")}
        #{input("agent_name", "Agent name", row["agent_name"], 'placeholder="Defaults to schedule name"')}
        #{select("agent", "Harness", default_choice + harness_choices, harness, "", "Optional override for new or refreshed schedule sessions.")}
        #{select("model", "Model", default_choice + models(profile), selected_model(profile, row["model"]))}
        #{select("reasoning_effort", "Reasoning effort", default_choice + profile.fetch("reasoning_effort_suggestions", []), row["reasoning_effort"], effort_disabled(profile) && row["reasoning_effort"].to_s.empty? ? "disabled" : "")}
        #{section_heading("Recurring messages")}
        #{textarea("system_message", "System message", system, 6, "Stable context for this schedule-owned agent session.")}
        #{textarea("message", "Run message", message, 8, "Sent as the user message every time this schedule runs.")}
        #{file_link}
        #{previous_session}
        #{form_actions(editing ? "Save schedule" : "Create schedule")}
        #{choice_templates(projects, profiles)}
      </form>
    HTML
    view(title, html, editing ? row["name"] : "Recurring agent")
  end

  def self.message_form(row, file)
    reference = file["message_file"]
    key = segment(row["key"])
    html = <<~HTML
      <form id="schedule-message-form" class="schedule-form" action="/schedules/#{escape(key)}/message" data-method="PATCH">
        #{hidden("version", file["version"])}
        <section class="schedule-file">
          <div class="schedule-file-row">
            <span class="schedule-file-mark">#{icon(:file)}</span>
            <div><strong>#{escape(reference)}</strong><p>#{escape(file["path"])}</p></div>
            <span class="schedule-pill">Markdown</span>
          </div>
        </section>
        #{textarea("content", "Message sent each run", file["content"], 18, "Sent as the user message every time this schedule runs.")}
        #{form_actions("Save message")}
      </form>
    HTML
    view("Edit message sent each run", html, "#{row["name"]} / #{reference}")
  end

  def self.models(profile)
    profile.fetch("model_suggestions", []).map { |model| [model["value"], model["label"]] }
  end

  def self.selected_model(profile, saved)
    return saved unless saved.to_s.empty?

    default = profile["default_model"].to_s
    profile.fetch("model_suggestions", []).any? { |model| model["value"] == default } ? default : ""
  end

  def self.effort_disabled(profile)
    %w[agy dsh].include?(profile["adapter"]) && profile.fetch("reasoning_effort_suggestions", []).empty?
  end

  def self.choice_templates(projects, profiles)
    templates = profiles.map do |item|
      key = escape(item["name"])
      disabled = effort_disabled(item) ? " data-effort-disabled" : ""
      %(<template data-harness="#{key}" data-field="model">#{option_markup(default_choice + models(item), selected_model(item, nil))}</template>) +
        %(<template data-harness="#{key}" data-field="reasoning_effort"#{disabled}>#{option_markup(default_choice + item.fetch("reasoning_effort_suggestions", []), "")}</template>)
    end
    defaults = projects.map do |project|
      %(<span data-project="#{escape(project["key"])}" data-harness-default="#{escape(project["agent"] || "codex")}" hidden></span>)
    end
    (templates + defaults).join
  end

  def self.default_choice
    [["", "Project default"]]
  end

  def self.field_id(name)
    case name
    when "project_key" then "schedule-project"
    when "agent" then "schedule-harness"
    when "content" then "schedule-message-content"
    else "schedule-#{name.tr("_", "-")}"
    end
  end

  def self.hidden(name, value)
    %(<input type="hidden" name="#{name}" value="#{escape(value)}">)
  end

  def self.input(name, label, value, attributes = "", help = nil, type = "text")
    id = field_id(name)
    field(id, label, %(<input id="#{id}" name="#{name}" type="#{type}" value="#{escape(value)}" autocomplete="off" #{description(id, help)} #{attributes}>), help)
  end

  def self.select(name, label, choices, value, attributes = "", help = nil)
    id = field_id(name)
    field(id, label, %(<select id="#{id}" name="#{name}" #{description(id, help)} #{attributes}>#{option_markup(choices, value)}</select>), help)
  end

  def self.option_markup(choices, selected)
    selected = selected.to_s
    pairs = choices.map { |choice| choice.is_a?(Array) ? choice : [choice, choice] }
    pairs << [selected, "Custom (#{selected})"] unless pairs.any? { |value, _label| value == selected }
    pairs.map do |value, label|
      %(<option value="#{escape(value)}"#{value == selected ? " selected" : ""}>#{escape(label)}</option>)
    end.join
  end

  def self.textarea(name, label, value, rows, help)
    id = field_id(name)
    field(id, label, %(<textarea id="#{id}" name="#{name}" rows="#{rows}" #{description(id, help)}>\n#{escape(value)}</textarea>), help)
  end

  def self.description(id, help)
    help ? %(aria-describedby="#{id}-help") : ""
  end

  def self.field(id, label, control, help)
    hint = help ? %(<span id="#{id}-help">#{escape(help)}</span>) : ""
    %(<div class="schedule-field"><label for="#{id}">#{label}</label>#{control}#{hint}</div>)
  end

  def self.section_heading(label)
    %(<div class="form-section-heading"><strong>#{label}</strong></div>)
  end

  def self.form_actions(label)
    <<~HTML
      <p class="schedule-form-error" role="alert" tabindex="-1" hidden></p>
      <div class="schedule-form-actions">
        <p class="schedule-form-status" role="status" tabindex="-1"></p>
        <button type="button" class="schedule-control" data-schedule-cancel>Cancel</button>
        <button class="schedule-primary" type="submit">#{icon(label == "Create schedule" ? :plus : :edit)}<span>#{label}</span></button>
      </div>
    HTML
  end
end
