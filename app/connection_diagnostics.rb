# frozen_string_literal: true

require_relative "result_markdown"
require_relative "server_views"

class TnextConnectionDiagnostics
  SAFETY = "Running agents cannot be edited. Workspace files are read-only."
  ACTIVE_CHECK_MS = 5_000

  def initialize(address, catalog_path, runs)
    @address = address
    @catalog_path = catalog_path
    @runs = runs
  end

  def summary
    {
      "agent_recovery_holds" => @runs.agent_recovery_holds,
      "server_url" => @address.server_origin,
      "ui_url" => @address.server_origin + "/",
      "public_ui_url" => @address.public_origin && @address.ui_url,
      "auth" => { "required" => @address.protected_access, "status" => @address.auth_status, "warning" => @address.warning },
      "refresh_intervals" => { "active_ms" => ACTIVE_CHECK_MS, "idle_ms" => 10_000 }
    }
  end

  def connection
    url = escape(@address.ui_url)
    warning = @address.warning
    <<~HTML
      <div class="settings-connection-row">
        <div><strong>Remote UI #{@address.protected_access ? 'token protected' : 'connected'}</strong><p class="settings-url">#{url}</p></div>
        <button class="ui-button settings-copy-url" type="button" data-settings-copy="#{url}">#{TnextServerIcons.draw("copy")}<span>Copy URL</span></button>
      </div>
      #{note("Token recommended", warning, "settings-warning") if warning}
      <details id="settings-connection-details">
        <summary>Connection details</summary>
        #{facts([["Authentication", @address.auth_status], ["API", "Ready"], ["Transport", @address.transport], ["Naming", @address.naming]])}
      </details>
    HTML
  end

  def project_facts(state)
    count = TnextProjectCatalog.visible_projects(state).length
    facts([["Projects", "#{count} active"], ["Config", "SQLite database loaded"]], true)
  end

  def storage_details
    root = File.dirname(File.expand_path(@catalog_path))
    logs = @runs.logs.count("agent-runs/")
    <<~HTML
      #{note("Safety defaults", SAFETY, "settings-note")}
      <details id="settings-logs">
        <summary>Logs and storage</summary>
        #{facts([["Root", root], ["Agent runs", @runs.stored_run_count || "Unavailable"], ["Agent logs", logs]], true)}
      </details>
      <details id="settings-preferences">
        <summary>Refresh and preferences</summary>
        <p>Access credentials are saved for this browser at this address.</p>
        #{facts([["Active", "#{ACTIVE_CHECK_MS}ms"], ["Idle", "10000ms"], ["Hidden", "Paused"], ["Auth", @address.auth_status]], true)}
      </details>
    HTML
  end

  def facts(rows, copyable = false)
    items = rows.map do |pair|
      label, value = pair
      content = escape(value.to_s)
      if copyable && !content.empty?
        content = %(<button class="settings-fact-copy" type="button" aria-label="Copy #{escape(label)}" data-settings-copy="#{content}">#{content}</button>)
      end
      "<div><dt>#{escape(label)}</dt><dd>#{content}</dd></div>"
    end.join
    "<dl class=\"settings-facts\">#{items}</dl>"
  end

  private

  def note(title, detail, kind)
    intent = kind == "settings-warning" ? "warning" : "info"
    %(<div class="#{kind} ui-alert" data-intent="#{intent}"><strong>#{escape(title)}</strong><p>#{escape(detail)}</p></div>)
  end

  def escape(value)
    TnextResultHTML.escape(value)
  end
end
