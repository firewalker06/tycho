# frozen_string_literal: true

require_relative "result_markdown"
require_relative "settings_design"
require_relative "server_views"

module TnextHarnessSettingsView
  AUTH_LABELS = {
    "authenticated" => "Authenticated", "unauthenticated" => "Unauthenticated", "unknown" => "Unknown"
  }.freeze

  def self.automation(settings)
    begin
      profiles = settings.harness_profiles
      list = rows(profiles) + settings.automation_checks
      error = ""
    rescue TnextHarnessRegistry::Error => failure
      list = settings.automation_checks
      error = failure.message
      profiles = []
    end
    <<~HTML
      <div class="settings-control-row settings-list-heading settings-harness-heading">
        <div><h3>Automation readiness</h3><p data-harness-count>#{profiles.length} harnesses</p></div>
        <button class="settings-icon-action" type="button" data-harness-refresh>#{TnextServerIcons.draw("refresh")}<span>Refresh catalogs</span></button>
      </div>
      <p role="status" data-harness-status hidden></p>
      <p role="alert" data-harness-error#{error.empty? ? " hidden" : ""}>#{escape(error)}</p>
      <div data-harness-list>#{list}</div>
    HTML
  end

  def self.rows(profiles)
    profiles.map { |profile| row(profile) }.join
  end

  def self.checks(schema, lifecycle, tools)
    restartable = lifecycle["restartable"]
    tool_rows = tools.map do |tool|
      "<p><strong>#{escape(tool['name'])}</strong> · #{tool['ready'] ? 'Ready' : 'Missing'}<br>#{escape(tool['detail'])}</p>"
    end.join
    <<~HTML
      <h3>Server lifecycle</h3>
      <p><strong>Remote restart</strong> · #{restartable ? "Ready" : "Off"}</p>
      <h3>Optional tools</h3>
      #{tool_rows}
      <div data-result-schema>
        <p><strong>Agent result schema</strong> · <span>#{schema['valid'] ? 'Valid' : 'Invalid'}</span><br><code>#{escape(schema['path'])}</code></p>
      </div>
    HTML
  end

  def self.row(item)
    key = escape(item.fetch("name"))
    snapshot = item["auth_snapshot"] || {}
    problem = item["setup_problem"]
    auth = problem && !snapshot.empty? ? "Unknown" : AUTH_LABELS.fetch(snapshot["state"], "Not checked")
    status, intent = if !item["ready"]
                       ["Missing", "danger"]
                     elsif problem
                       ["Missing home", "danger"]
                     elsif auth == "Unauthenticated"
                       [auth, "danger"]
                     elsif auth == "Unknown"
                       ["Auth unknown", "warning"]
                     else
                       ["Ready", "success"]
                     end
    gaps = item.fetch("safety_gaps")
    auth_attention = !!problem || %w[Unknown Unauthenticated].include?(auth)
    attention = !item["ready"] || auth_attention || !gaps.empty?
    warnings = gaps.map { |value| "<li>#{escape(value)}</li>" }.join
    model_ids = item.fetch("model_suggestions").map { |model| model["value"] }.join(", ")
    custom_models = item.fetch("configured_model_suggestions")
    custom_efforts = item.fetch("configured_reasoning_effort_suggestions")
    count = custom_models.length + custom_efforts.length
    auth_detail = problem || snapshot["detail"].to_s
    guidance = case auth
               when "Not checked" then "Authentication has not been checked yet."
               when "Unauthenticated" then "Run the harness login flow, then check again."
               when "Unknown" then "The last check could not determine authentication."
               else ""
               end
    guidance = "" if item["adapter"] == "codex" && !auth_detail.empty?
    diagnostics = [
      ["Adapter", item["adapter"]], ["Command", item.fetch("commands").join(" ")],
      ["Path", item["path"]], ["Source", item["source"]], ["Version", item["version"]],
      ["Catalog", item["catalog_source"]], ["Models", model_ids],
      ["Efforts", item.fetch("reasoning_effort_suggestions").join(", ")],
      ["Auth providers", item.fetch("auth_providers").join(", ")],
      ["Last auth check", snapshot["checked_at"] || "Not checked"],
      ["Capabilities", item.fetch("capabilities").join(", ")]
    ].map do |label, value|
      text = escape(value.to_s.empty? ? "Unavailable" : value)
      text = %(<time datetime="#{text}">#{text}</time>) if label == "Last auth check" && snapshot["checked_at"]
      "<dt>#{label}</dt><dd>#{text}</dd>"
    end.join
    <<~HTML
      <article class="settings-harness-card" data-refresh-key="harness-#{key}">
        <details data-harness="#{key}" data-adapter="#{escape(item["adapter"])}"#{item["ready"] && auth_attention ? " data-auth-attention" : ""}#{attention ? " open" : ""}>
          <summary>
            #{TnextSettingsDesign.status_mark(intent)}
            <span class="settings-harness-identity"><strong>#{escape(item["label"])}</strong><span title="#{escape(item["detail"])}">#{escape(item["detail"])}</span></span>
            #{TnextSettingsDesign.status_badge(status, intent)}
          </summary>
          <div class="settings-harness-diagnostics">
            <p>#{escape(item["detail"])}</p>
            <p>Authentication: #{auth}</p>
            #{auth_detail.empty? ? "" : "<p>#{escape(auth_detail)}</p>"}
            #{guidance.empty? ? "" : "<p>#{escape(guidance)}</p>"}
            <dl>#{diagnostics}</dl>
            #{warnings.empty? ? "" : "<h3>Safety gaps</h3><ul>#{warnings}</ul>"}
            <details>
              <summary>Custom models and efforts · #{count.zero? ? "Optional" : count}</summary>
              <form data-catalog="#{key}">
                <label for="models-#{key}">Custom models</label>
                <textarea id="models-#{key}" name="models" rows="3" spellcheck="false">#{escape(custom_models.join("\n"))}</textarea>
                <label for="efforts-#{key}">Custom efforts</label>
                <textarea id="efforts-#{key}" name="reasoning_efforts" rows="3" spellcheck="false">#{escape(custom_efforts.join("\n"))}</textarea>
                <button type="submit">Save catalog</button>
              </form>
            </details>
          </div>
        </details>
        <details class="server-menu settings-harness-menu" data-settings-menu data-harness-actions="#{key}">
          <summary aria-label="#{escape(item["label"])} actions" title="#{escape(item["label"])} actions">#{TnextServerIcons.draw("more")}</summary>
          <div><button type="button" data-auth-check="#{key}">Check authentication</button></div>
        </details>
      </article>
    HTML
  end

  def self.quick_default(config)
    key = config["default_project_key"]
    projects = config.fetch("projects")
    options = projects.map do |project|
      option(project["key"], project["name"], project["key"] == key)
    end.join
    options += option(key, "#{key} · Unavailable", true) if key && projects.none? { |project| project["key"] == key }
    <<~HTML
      <form id="setup-quick-default" data-revision="#{config.fetch("revision")}">
        <h3>Quick Agent</h3>
        <label>Default project
          <select name="default_project_key">
            #{option("", "First available project", key.nil?)}#{options}
          </select>
        </label>
        <button type="submit">Save default</button>
      </form>
      <p role="status" data-harness-status hidden></p>
      <p role="alert" data-harness-error hidden></p>
    HTML
  end

  def self.option(value, label, selected)
    %(<option value="#{escape(value)}"#{selected ? " selected" : ""}>#{escape(label)}</option>)
  end

  def self.escape(value)
    TnextResultHTML.escape(value)
  end
end
