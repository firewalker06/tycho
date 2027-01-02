# frozen_string_literal: true

require_relative "result_markdown"

module TnextServerIcons
  PATHS = {
    "home" => '<path d="M3 10 12 3l9 7v10a1 1 0 0 1-1 1h-5v-7H9v7H4a1 1 0 0 1-1-1z"/>',
    "server" => '<rect x="3" y="3" width="18" height="8" rx="2"/><rect x="3" y="13" width="18" height="8" rx="2"/><path d="M7 7h.01M7 17h.01"/>',
    "computer" => '<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M12 17v4m-4 0h8"/>',
    "copy" => '<rect x="8" y="8" width="13" height="13" rx="2"/><path d="M4 16a1 1 0 0 1-1-1V5a2 2 0 0 1 2-2h10a1 1 0 0 1 1 1"/>',
    "more" => '<circle cx="5" cy="12" r="1"/><circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/>',
    "refresh" => '<path d="M3 12a9 9 0 1 1 3 6.7M3 12V5m0 7h7"/>',
    "add" => '<path d="M12 5v14M5 12h14"/>'
  }.freeze

  def self.draw(icon)
    %(<svg class="server-icon" width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">#{PATHS.fetch(icon, PATHS.fetch("server"))}</svg>)
  end
end

module TnextServerViews
  LIST = "/ui/fragments/servers"

  def self.health(status)
    { "online" => "Online", "stale" => "Stale", "offline" => "Offline", "token_required" => "Token required" }.fetch(status, "Offline")
  end

  def self.section(servers)
    <<~HTML
      <section id="settings-servers" class="settings-section ui-section-panel" aria-labelledby="settings-servers-heading">
        <div class="settings-section-heading">
          <h2 id="settings-servers-heading" class="ui-heading" tabindex="-1">Servers</h2>
        </div>
        <div class="settings-section-card ui-surface server-card">
          <details class="server-menu server-list-menu" data-server-menu data-settings-menu>
            <summary aria-label="Server actions" title="Server actions">#{TnextServerIcons.draw("more")}</summary>
            <div>
              #{button("refresh-all", "Refresh all", "refresh")}
              #{button("add", "Add server", "add")}
            </div>
          </details>
          <div data-server-list>#{list(servers)}</div>
          <p class="ui-alert" data-server-feedback role="status"></p>
          <form class="server-form server-add-form ui-form-layout" data-server-form="add" hidden>
            <div class="server-form-heading"><strong>Add server</strong><span>Loopback or tailnet peers</span></div>
            <div class="server-add-fields">
              <div>
                <label>Name <input class="ui-input" name="name" autocomplete="off" maxlength="120" placeholder="tycho-peer" aria-describedby="server-add-name-help"></label>
                <p id="server-add-name-help">Optional name shown in the server list.</p>
              </div>
              <div>
                <label>URL <input class="ui-input" name="url" inputmode="url" autocomplete="url" placeholder="http://127.0.0.1:7374/" aria-describedby="server-add-url-help" required></label>
                <p id="server-add-url-help">Loopback or Tailscale URL for the peer.</p>
              </div>
              <div>
                <label>Remote token <input class="ui-input" name="token" type="password" autocomplete="new-password" maxlength="4096" placeholder="Optional" aria-describedby="server-add-token-help"></label>
                <p id="server-add-token-help">Optional for an open server. Verified and stored on this host.</p>
              </div>
            </div>
            <div class="server-form-actions">
              <button type="button" data-server-action="cancel-form">Cancel</button>
              <button class="project-button" type="submit">Add server</button>
            </div>
          </form>
        </div>
        <dialog class="server-confirm settings-dialog" data-server-confirm aria-labelledby="server-confirm-title" aria-describedby="server-confirm-text">
          <form method="dialog">
            <h3 id="server-confirm-title"></h3>
            <p id="server-confirm-text"></p>
            <div class="server-form-actions">
              <button type="submit" value="cancel" autofocus>Cancel</button>
              <button class="project-button" type="submit" value="confirm" data-server-confirm-action></button>
            </div>
          </form>
        </dialog>
      </section>
    HTML
  end

  def self.list(servers)
    host_version = servers.find { |server| server["local"] }&.fetch("version", nil).to_s
    %(<p class="server-count">#{servers.length} connected</p><ul class="server-list">#{servers.map { |server| row(server, host_version) }.join}</ul>)
  end

  def self.row(server, host_version)
    key = h(server.fetch("key"))
    name = h(server.fetch("name"))
    url = h(server.fetch("url"))
    version = server["version"].to_s
    target = server["local"] ? "UI-serving broker" : url
    version_label = version.empty? ? "Version unknown" : h(version)
    difference = !server["local"] && !version.empty? && !host_version.empty? && version != host_version
    token = if !server["local"] && server["auth_configured"]
              '<span class="server-status-chip ui-badge" data-intent="success">Server token configured</span>'
            elsif !server["local"] && server["status"] == "token_required"
              '<span class="server-status-chip ui-badge" data-intent="warning">Server token needed</span>'
            else
              ""
            end
    actions = [button("refresh", "Refresh", "refresh")]
    if server["restartable"]
      actions << button("restart", "Restart server")
    elsif server["local"]
      actions << '<button type="button" disabled>Restart server</button><small>This host does not support restart.</small>'
    end
    actions << button("update", "Update Tycho") if server.dig("update", "available")
    unless server["local"]
      actions += [button("identity", "Edit identity"), button("token", "Edit token"),
                  button("forget", "Forget cached data"), button("remove", "Remove server")]
    end
    forms = server["local"] ? "" : editors(server)
    <<~HTML
      <li class="server-row" data-server-row="#{key}" data-refresh-key="settings-server-#{key}" data-instance="#{h(server['instance'])}">
        <div class="server-row-main">
          <span class="server-status-icon" data-health="#{h(server['status'])}">#{TnextServerIcons.draw(server['icon'])}</span>
          <div class="server-row-info">
            <strong>#{name}</strong>
            <span class="server-url" title="#{target} · #{version_label}"#{difference ? ' data-intent="warning"' : ""}>#{target} · <span>#{version_label}</span></span>
            <div class="server-status" data-health="#{h(server['status'])}"><strong class="server-status-chip ui-badge">#{health(server['status'])}</strong>#{token}</div>
          </div>
          <div class="server-row-actions">
            <button type="button" class="server-copy ui-icon-button" aria-label="Copy #{name} URL" title="Copy #{name} URL" data-server-action="copy" data-server-url="#{url}">#{TnextServerIcons.draw("copy")}</button>
            <details class="server-menu" data-server-menu data-settings-menu>
              <summary aria-label="#{name} actions" title="#{name} actions">#{TnextServerIcons.draw("more")}</summary>
              <div>#{actions.join}</div>
            </details>
          </div>
        </div>
        #{forms}
      </li>
    HTML
  end

  def self.editors(server)
    radios = %w[server computer].map do |icon|
      %(<label><input type="radio" name="icon" value="#{icon}"#{server["icon"] == icon ? " checked" : ""}> #{TnextServerIcons.draw(icon)} #{icon.capitalize}</label>)
    end
    <<~HTML
      <form class="server-form" data-server-form="identity" hidden>
        <label>Name <input value="#{h(server['name'])}" name="name" autocomplete="off" maxlength="120" required></label>
        <fieldset><legend>Icon</legend>#{radios.join}</fieldset>
        <div class="server-form-actions">
          <button type="submit" class="project-button">Save identity</button>
          <button type="button" data-server-action="cancel-form">Cancel</button>
        </div>
      </form>
      <form class="server-form" data-server-form="token" hidden>
        <label>Remote token <input name="token" type="password" autocomplete="new-password" required maxlength="4096"></label>
        <p>The host verifies and stores this token.</p>
        <div class="server-form-actions">
          <button type="submit" class="project-button">Save token</button>
          <button type="button" data-server-action="cancel-form">Cancel</button>
        </div>
      </form>
    HTML
  end

  def self.button(action, label, icon = nil)
    %(<button type="button" data-server-action="#{action}">#{TnextServerIcons.draw(icon) if icon}#{label}</button>)
  end

  def self.h(value)
    TnextResultHTML.escape(value)
  end

  STYLE = <<~CSS
    .catalog-owner { display: flex; align-items: center; flex-wrap: wrap; gap: 4px 8px; font-size: 12px; color: var(--muted); }
    .server-form-actions { display: flex; align-items: center; justify-content: flex-end; gap: 8px; }
    .server-form { display: grid; gap: 8px; border: 1px solid var(--subtle-border); border-radius: 8px; padding: 12px; margin: 8px 0; }
    .server-form label { display: grid; gap: 4px; min-width: 0; }
    .server-form input:not([type=radio]) { width: 100%; min-width: 0; padding: 9px; color: var(--ink); background: var(--page); border: 1px solid var(--subtle-border); border-radius: 6px; font: inherit; }
    .server-form fieldset { display: flex; gap: 12px; border: 0; padding: 0; min-width: 0; }
    .server-form fieldset label { display: flex; align-items: center; gap: 4px; }
    .server-form p { margin: 0; font-size: 13px; }
    .server-form-actions { flex-wrap: wrap; }
    .server-confirm { max-width: min(420px, calc(100vw - 28px)); background: var(--panel); color: var(--ink); border: 1px solid var(--subtle-border); border-radius: 10px; padding: 16px; }
    .server-confirm h3 { margin: 0; }
    .server-confirm::backdrop { background: rgb(0 0 0 / 60%); }
    .catalog-project-link .catalog-owner { display: inline-flex; margin-inline-start: 8px; }
    :is(.catalog-agent-name, .switcher-label, .now-row-title) .catalog-owner {
      display: inline-flex; flex-wrap: nowrap; font-size: inherit;
    }
    .catalog-owner .server-icon { width: 14px; height: 14px; }
    #catalog-server { max-width: 100%; font: inherit; color: var(--ink); background: var(--panel); border: 1px solid var(--subtle-border); border-radius: 6px; padding: 8px; }
  CSS
end
