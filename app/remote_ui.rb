# frozen_string_literal: true

require "digest"
require "json"

require_relative "task_views"
require_relative "inquiry_browser"
require_relative "project_views"
require_relative "shell_navigation"
require_relative "settings_view"
require_relative "settings_design"
require_relative "server_browser"
require_relative "configuration_browser"
require_relative "shell_artwork"
require_relative "shell_surfaces"
require_relative "appearance_browser"
require_relative "appearance_artwork"
require_relative "catalog_views"
require_relative "now_browser"
require_relative "agent_lifecycle_views"
require_relative "agent_lifecycle_browser"
require_relative "agent_switcher_browser"
require_relative "schedule_browser"
require_relative "workspace_browser"
require_relative "project_change_browser"
require_relative "project_deletion_browser"
require_relative "project_visibility_browser"
require_relative "setup_browser"
require_relative "attachment_browser"
require_relative "mermaid_asset"
require_relative "mermaid_frame"
require_relative "focus_views"
require_relative "focus_browser"
require_relative "agent_panel_browser"
require_relative "live_browser"
require_relative "agent_panel_views"
require_relative "review_browser"
require_relative "notification_trace"
require_relative "browser_assets"
require_relative "code_highlight"

class TnextUI
  NOW_MASCOTS = [
    ["d", "All done. Hooray!"],
    ["e", "Nothing left? Thought so."],
    ["f", "And… relax. All done."]
  ].freeze

  def self.shell
    version = asset_version
    mascots = NOW_MASCOTS.map { |id, caption| [id, "/now-mascot/#{id}.webp?v=#{version}", caption] }
    <<~HTML
      <!doctype html>
      <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
          <meta name="theme-color" content="#282a36">
          <meta name="mobile-web-app-capable" content="yes">
          <meta name="apple-mobile-web-app-capable" content="yes">
          <meta name="apple-mobile-web-app-title" content="Tycho - Factorio for Agents">
          <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
          <title>Tycho - Factorio for Agents</title>
          <script>#{appearance_head}#{BOOT_ASSET_GUARD}</script>
          <style>
            :root { background: var(--canvas, #282a36); color: var(--ink, #f8f8f2); color-scheme: dark; }
            :root[data-appearance="light"] { background: var(--canvas, #e5e9f0); color: var(--ink, #2e3440); color-scheme: light; }
            [data-shell-asset-failed] .boot-emblem { display: none; }
            :root[data-shell-asset-failed] { font: 400 16px/1.4 system-ui, sans-serif; }
            [data-shell-asset-failed] body { margin: 0; }
            [data-shell-asset-failed] #boot:not([hidden]) { position: fixed; inset: 0; display: grid; place-items: center; padding: 24px; text-align: center; }
          </style>
          <link rel="manifest" href="/manifest.webmanifest?v=#{version}">
          <link rel="icon" href="/favicon.png?v=#{version}" type="image/png">
          <link rel="apple-touch-icon" href="/apple-touch-icon.png?v=#{version}">
          <link rel="stylesheet" href="/ui.css?v=#{version}" data-shell-asset>
        </head>
        <body>
          <section id="boot" role="status" aria-live="polite" aria-atomic="true">
            <div class="boot-card">
              <div class="boot-emblem" aria-hidden="true">
                <div class="boot-particles"></div>
                <svg class="boot-orbit" viewBox="0 0 128 128">
                  <circle cx="64" cy="64" r="58"></circle>
                  <circle cx="64" cy="64" r="58"></circle>
                  <circle cx="64" cy="64" r="58"></circle>
                  <circle cx="64" cy="64" r="58"></circle>
                </svg>
                <svg class="boot-mark" viewBox="0 0 64 64">
                  <path d="M7 27a25 25 0 0 1 20-20" stroke="currentColor"></path>
                  <path d="M37 7a25 25 0 0 1 20 20 M57 37a25 25 0 0 1-20 20" stroke="var(--boot-mark)"></path>
                  <path d="M27 57A25 25 0 0 1 7 37" stroke="var(--boot-muted)"></path>
                  <path d="M30 24h4v4h-4z M30 30h4v4h-4z M30 36h4v4h-4z" fill="var(--boot-mark)"></path>
                </svg>
              </div>
              <p id="boot-message">Loading Tycho…</p>
              <button id="retry" type="button" hidden>Retry</button>
              <noscript>JavaScript is required to open Tycho. Enable it, then reload this page.</noscript>
            </div>
          </section>
          <script>#{TnextStartupAppearance::INLINE}</script>
          <div id="appearance-backdrop" aria-hidden="true"></div>
          #{TnextLiveBrowser::PULL_INDICATOR}
          <div id="app" hidden>
            <header>
              <div class="header-row">
                <a id="project-back" href="#agents" aria-label="Back" title="Back" hidden>
                  #{icon("m12 19-7-7 7-7 M19 12H5")}
                </a>
                <a id="detail-close" href="#agents" aria-label="Close detail view" title="Close detail view" hidden>
                  #{icon("M4 4h16v16H4z M14 4v16 M7 9l3 3-3 3")}
                </a>
                <button id="agent-switcher-trigger" class="header-mark" type="button" aria-label="Open agent switcher"
                  aria-expanded="false" aria-controls="agent-switcher" aria-haspopup="dialog" aria-keyshortcuts="Meta+K Control+K" disabled>
                  <picture>
                    <source media="not all" srcset="/remote-logo-light.png?v=#{version}">
                    <img class="brand-logo" alt="" src="/remote-logo.png?v=#{version}" width="32" height="32">
                  </picture>
                  <span id="agent-switcher-badge" aria-hidden="true" hidden></span>
                  <kbd aria-hidden="true" hidden>K</kbd>
                </button>
                <div class="header-text">
                  <h1 id="title" tabindex="-1">Needs attention</h1>
                  <p id="connection" role="status">
                    <span id="now-icon">#{icon("M22 12h-4l-3 9L9 3l-3 9H2")}</span>
                    <span id="folder-icon" hidden>#{icon(FOLDER)}</span>
                    <span id="calendar-icon" hidden><span>#{TnextScheduleViews.icon(:calendar)}</span><span>#{TnextScheduleViews.icon(:file)}</span></span>
                    <span id="loop-icon" hidden>#{icon("M2 10a9 9 0 1 1 2.6 8 M2 4v6h6")}</span>
                    <span id="connection-text">Connecting</span>
                  </p>
                </div>
                <button type="button" id="task-copy-session" aria-label="Copy Session ID" title="Copy Session ID" hidden><svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><rect width="14" height="14" x="8" y="8" rx="2"></rect><path d="M4 16c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2h10c1.1 0 2 .9 2 2"></path></svg></button>
                <div id="agent-header-views"></div>
                <div id="agent-header-schedule"></div>
                <details id="task-conversation-actions" hidden>
                  <summary aria-label="Conversation actions" aria-haspopup="menu" title="More">⋯</summary>
                  <div class="workspace-menu" role="menu" aria-label="Conversation actions">
                    #{conversation_actions}
                  </div>
                </details>
                #{TnextWorkspaceBrowser.project_menu}
              </div>
              #{TnextTaskViews.create_menu}
              #{TnextScheduleBrowser.create_action}
              <details id="shell-more" hidden>
                <summary role="button" aria-label="More actions" title="More actions" aria-haspopup="menu" aria-controls="shell-more-items" aria-expanded="false">#{icon("", '<circle cx="5" cy="12" r="1"></circle><circle cx="12" cy="12" r="1"></circle><circle cx="19" cy="12" r="1"></circle>')}</summary>
                <div id="shell-more-items">
                  <div id="schedule-header-items"></div>
                  <a id="more-settings" href="#settings" aria-label="Settings">#{icon(SETTINGS)}<span>Settings<small>Open app settings</small></span></a>
                  <button id="shell-refresh" type="button" data-refresh aria-label="Refresh">#{icon("M3 11a9 9 0 0 1 15-6l3 3 M21 2v6h-6 M21 13a9 9 0 0 1-15 6l-3-3 M3 22v-6h6")}<span>Refresh<small>Reload app data</small></span></button>
                  <button id="more-notifications" type="button" aria-describedby="more-notifications-note" aria-label="Push notifications" hidden>#{icon("M5 10a7 7 0 0 1 14 0c0 5 2 6 2 7H3c0-1 2-2 2-7 M10 20a2 2 0 0 0 4 0")}<span>Push notifications<small id="more-notifications-note">Jump to browser alerts</small></span></button>
                  <a id="more-hidden-projects" href="#settings/hidden" aria-label="Hidden projects" aria-describedby="hidden-project-count" hidden>#{icon("M2 2l20 20 M9 5a11 11 0 0 1 13 7l-3 4 M5 7l-3 5a11 11 0 0 0 14 6 M9 9a4 4 0 0 0 6 6")}<span>Hidden projects<small id="hidden-project-count">Manage visibility</small></span></a>
                  <button id="more-catalogs" type="button" aria-describedby="more-catalogs-note" aria-label="Refresh harness catalogs" hidden>#{icon("M3 10a9 9 0 1 1 1 8 M3 4v6h6")}<span>Refresh harness catalogs<small id="more-catalogs-note">Reload models and efforts</small></span></button>
                  <button id="recheck-settings" type="button" aria-label="Recheck status" aria-describedby="recheck-note" hidden>#{icon("M22 12h-4l-3 9L9 3l-3 9H2")}<span>Recheck status<small id="recheck-note">Refresh readiness</small></span></button>
                  <div id="shell-host-actions" hidden>
                    <button type="button" data-shell-host="update" hidden>#{icon("M12 3v12 M6 10l6 6 6-6 M4 17v4h16v-4")}<span>Update Tycho<small>Homebrew installation</small></span></button>
                    <button type="button" data-shell-host="restart" disabled>#{icon("M22 12a5 5 0 0 1-10 0 5 5 0 0 0-10 0 M7 20.7a5 5 0 0 1 5-8.7 5 5 0 0 0 5-8.6 M7 3.3a5 5 0 0 1 5 8.6 5 5 0 0 0 5 8.6", '<circle cx="12" cy="12" r="10"/>')}<span>Restart server<small>This host does not support restart</small></span></button>
                  </div>
                </div>
              </details>
              <dialog id="shell-host-dialog" aria-labelledby="shell-host-title">
                <form method="dialog">
                  <h2 id="shell-host-title"></h2>
                  <p id="shell-host-message" role="status"></p>
                  <div>
                    <button value="cancel">Cancel</button>
                    <button type="button" id="shell-host-confirm"></button>
                    <button type="button" id="shell-host-reconnect" hidden>Reconnect</button>
                  </div>
                </form>
              </dialog>
              <form id="auth" method="post" hidden>
                <label for="token">Remote token</label>
                <input class="sr-only" type="text" autocomplete="username" value="hq-remote" tabindex="-1" aria-hidden="true">
                <input id="token" type="password" autocomplete="current-password" placeholder="Bearer token" autocapitalize="none" spellcheck="false">
                <button type="submit">Save</button>
              </form>
              #{TnextAgentSwitcherBrowser::PANEL}
            </header>
            <nav id="primary-nav" aria-label="Primary navigation">
              <a href="#now">#{icon("M22 12h-4l-3 9L9 3l-3 9H2")}<span>Now</span></a>
              <a href="#agents">#{icon("M12 8V4H8 M2 14h2 M20 14h2 M9 13v2 M15 13v2", '<rect width="16" height="12" x="4" y="8" rx="2"></rect>')}<span>Agents</span></a>
              <a href="#schedules">#{icon("M8 2v4 M16 2v4 M3 10h18 M9 15l2 2 4-4", '<rect x="3" y="4" width="18" height="18" rx="2"></rect>')}<span>Schedules</span></a>
            </nav>
            <a id="rail-settings" href="#settings">#{icon(SETTINGS)}<span>Settings</span></a>
            <main>
              <section id="feature-status" class="empty-panel" hidden>
                #{TnextNotificationBrowser::LOADER}
                <h2 id="feature-notification-error" hidden>Notification unavailable</h2>
                <p role="status"></p>
                <button type="button" id="retry-feature" hidden>Retry</button>
                <a href="/" id="reload-feature" hidden>Reload page</a>
              </section>
              #{TnextNowBrowser.loading(version)}
              <section id="unavailable" class="empty-panel" hidden>
                <strong>Cannot confirm all clear</strong>
                <p>Reconnect to check for agents that need attention.</p>
              </section>
              <section id="all-clear" class="now-empty" data-variants='#{JSON.generate(mascots)}' hidden>
                <img alt="" width="192" height="128" decoding="async">
                <p></p>
              </section>
              <div id="now-agents" hidden></div>
              <section id="onboarding" class="onboarding" hidden>
                <picture>
                  <source media="not all" srcset="/remote-logo-horizontal-light.png?v=#{version}">
                  <img alt="Tycho" src="/remote-logo-horizontal.png?v=#{version}">
                </picture>
                <h1>Coding agent orchestrations using your own harness</h1>
                #{TnextSetupBrowser::WELCOME}
              </section>
              #{TnextProjectViews::FORM}
              #{TnextCatalogViews.project}
              <section id="project-missing" class="empty-panel" hidden>
                <strong>Project not found</strong>
                <p>Return to the Agents tab and choose an active project.</p>
              </section>
              #{TnextCatalogViews.catalog}
              <section id="catalog-notice" class="empty-panel" hidden>
                <p id="catalog-status" class="catalog-pending" role="status"></p>
                <button id="catalog-retry" type="button" hidden>Retry</button>
              </section>
              #{TnextTaskViews.views}
              #{TnextSkillViews::DIALOG}
              #{TnextReviewBrowser.shell}
              #{TnextAgentLifecycleViews::SHELL}
              #{TnextNotificationBrowser::VIEW}
              #{TnextProjectChangeBrowser::SHELL}
              #{TnextProjectDeletionBrowser::SHELL}
              #{TnextScheduleBrowser.views}
              <section id="workspace" aria-label="Project workspace file browser" hidden></section>
              <div id="settings-view" class="ui-page" hidden></div>
              #{TnextProjectVisibilityBrowser::SHELL}
              <section id="settings-status" class="empty-panel" hidden>
                <p role="status"></p>
                <button type="button" id="retry-settings" hidden>Retry</button>
              </section>
            </main>
          </div>
          <div id="action-announcement" role="status" class="sr-only"></div>
          <script src="/ui-helpers.js?v=#{version}" data-shell-asset></script>
          <script src="/ui.js?v=#{version}" data-shell-asset></script>
        </body>
      </html>
    HTML
  end

  def self.icon(path, shape = "")
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="#{path}"></path>#{shape}</svg>)
  end

  FOLDER = "M20 20H4a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h4l2 2h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2Z"
  SETTINGS = "M10 2h4l1 3 3 1 3-1 2 4-2 2v2l2 2-2 4-3-1-3 1-1 3h-4l-1-3-3-1-3 1-2-4 2-2v-2L1 9l2-4 3 1 3-1z M15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0"

  def self.conversation_actions
    refresh = "M3 12a9 9 0 1 1 2 6M3 5v7h7"
    [
      ["conversation-refresh", "Refresh conversation", refresh],
      ["conversation-project", "Open project", FOLDER],
      ["conversation-new-agent", "New agent", "M12 5v14 M5 12h14"],
      ["conversation-diff", "See diff", "M5 3h9l5 5v13H5z M14 3v5h5 M8 12h8 M8 16h6"],
      ["review-menu", "Review", "m8 6-6 6 6 6m8-12 6 6-6 6"],
      ["conversation-settings", "Conversation settings", SETTINGS],
      ["conversation-loop", "Loop session", refresh],
      ["conversation-edit", "Edit agent", "M4 16 17 3l4 4L8 20l-5 1z M14 6l4 4"],
      ["conversation-clone", "Clone agent", "M8 8h12v12H8z M4 16V4h12"],
      ["agent-archive", "Archive agent", "#{FOLDER} M12 9v8m-4-4 4 4 4-4"]
    ].map do |action, label, path|
      tag = %w[conversation-refresh conversation-settings agent-archive].include?(action) ? "button" : "a"
      type = tag == "button" ? ' type="button"' : ""
      detail = action == "conversation-refresh" ? "" : %(<small id="#{action}-detail"></small>)
      description = detail.empty? ? "" : %( aria-describedby="#{action}-detail")
      %(<#{tag}#{type} role="menuitem" data-#{action} aria-labelledby="#{action}-label"#{description}>
          #{icon(path)}<span><strong id="#{action}-label">#{label}</strong>#{detail}</span>
        </#{tag}>)
    end.join
  end

  BOOT_ASSET_GUARD = <<~'JS'
    (() => {
      function assetFailure() {
        const root = document.documentElement;
        if (root.hasAttribute("data-shell-asset-failed")) return;
        root.setAttribute("data-shell-asset-failed", "");
        function showFailure() {
          document.getElementById("boot-message").textContent = "Tycho could not finish loading its browser files.";
          const retry = document.getElementById("retry");
          retry.hidden = false;
          retry.addEventListener("click", () => location.reload());
        }
        if (document.getElementById("retry")) showFailure();
        else document.addEventListener("DOMContentLoaded", showFailure, { once: true });
      }
      addEventListener("error", event => {
        if (event.target.hasAttribute?.("data-shell-asset")) assetFailure();
      }, true);
      const check = () => {
        if (!document.documentElement.hasAttribute("data-shell-script-ready")) assetFailure();
      };
      const watchdog = setTimeout(check, 15000);
      document.addEventListener("DOMContentLoaded", () => {
        clearTimeout(watchdog);
        check();
      }, { once: true });
    })();
  JS

  def self.appearance_head
    "const appearancePalettes = " + JSON.generate(TnextAppearanceView.palette_data) +
      "; const appearanceArtVersion = " + JSON.generate(TnextAppearanceArtwork::VERSION) + ";\n" + TnextAppearanceBrowser::HEAD
  end

  STYLE = <<~'CSS'
    :root {
      color-scheme: dark;
      --canvas: #282a36;
      --panel: #282a36;
      --ink: #f8f8f2;
      --muted: #bdc2db;
      --border: #6272a4;
      --subtle-border: rgb(98 114 164 / 58%);
      --accent: #bd93f9;
      --selected: #4c4365;
      --boot-accent: #ff8a00;
      --boot-mark: #f3f1ea;
      --boot-muted: #9c9c9c;
      --shadow: 0 14px 32px rgb(0 0 0 / 38%);
      --top: env(safe-area-inset-top, 0px);
      --bottom: env(safe-area-inset-bottom, 0px);
      --left: env(safe-area-inset-left, 0px);
      --right: env(safe-area-inset-right, 0px);
      background: var(--canvas);
      color: var(--ink);
      font: 400 16px/1.4 "Plus Jakarta Sans", system-ui, sans-serif;
      -webkit-text-size-adjust: 100%;
    }
    :root[data-appearance="light"] {
      color-scheme: light;
      --canvas: #e5e9f0;
      --panel: #eceff4;
      --ink: #2e3440;
      --muted: #4c566a;
      --border: #4c566a;
      --subtle-border: #4c566a;
      --accent: #2e3440;
      --selected: #bfd8e2;
      --boot-accent: #a64f00;
      --boot-mark: #2e3440;
      --boot-muted: #4c566a;
      --shadow: 0 14px 32px rgb(46 52 64 / 16%);
    }
    *, *::before, *::after { box-sizing: border-box; }
    [hidden] { display: none !important; }
    body, h1, p { margin: 0; }
    body { min-width: 0; }
    button, input { color: inherit; font: inherit; }
    button, input[type="password"], input[type="search"] {
      min-width: 0;
      border: 1px solid var(--border);
      border-radius: 8px;
    }
    button { min-height: 42px; padding: 0 12px; background: var(--panel); cursor: pointer; }
    button:disabled { cursor: wait; opacity: .5; }
    :focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
    [data-copy-confirmed] { box-shadow: inset 0 0 0 2px var(--theme-success, var(--accent)); }
    .sr-only {
      position: absolute;
      width: 1px;
      height: 1px;
      overflow: hidden;
      clip-path: inset(50%);
      white-space: nowrap;
    }
    .icon {
      display: block;
      width: 16px;
      height: 16px;
      fill: none;
      stroke: currentColor;
      stroke-width: 2;
      stroke-linecap: round;
      stroke-linejoin: round;
    }

    #boot {
      position: fixed;
      inset: 0;
      display: grid;
      place-items: center;
      overflow: auto;
      padding: max(24px, var(--top)) 24px max(24px, var(--bottom));
      text-align: center;
      background: var(--canvas);
    }
    .boot-card { display: grid; justify-items: center; gap: 32px; width: min(100%, 720px); }
    .boot-emblem { position: relative; display: grid; place-items: center; width: 128px; height: 128px; color: var(--boot-accent); }
    .boot-orbit { position: absolute; width: 100%; height: 100%; fill: none; stroke: currentColor; }
    .boot-orbit circle { opacity: .18; }
    .boot-orbit circle + circle {
      stroke-width: 2;
      stroke-dasharray: 52 312.43;
      opacity: .9;
      transform-origin: center;
      animation: orbit 1.2s cubic-bezier(.4, 0, .2, 1) infinite;
    }
    .boot-orbit circle:nth-child(3) { animation-delay: -.4s; opacity: .55; }
    .boot-orbit circle:nth-child(4) { animation-delay: -.8s; opacity: .3; }
    #boot[data-failed] .boot-orbit circle { animation-play-state: paused; }
    .boot-mark { width: 64px; height: 64px; }
    .boot-mark path[stroke] { fill: none; stroke-width: 5; }
    #boot-message { font-size: clamp(21px, calc(3.5vw - 5px), 35px); font-weight: 700; line-height: 1.35; text-wrap: balance; overflow-wrap: anywhere; }
    #retry { padding: 10px 20px; background: transparent; border-color: currentColor; }
    @keyframes orbit { to { transform: rotate(360deg); } }
    @media (prefers-reduced-motion: reduce) { .boot-orbit circle + circle { animation: none; } }

    #app {
      display: grid;
      grid-template-rows: auto minmax(0, 1fr);
      width: 100%;
      max-width: 820px;
      min-height: 100dvh;
      margin-inline: auto;
    }
    header {
      position: sticky;
      top: 0;
      z-index: 3;
      border-bottom: 1px solid var(--border);
      padding-top: var(--top);
      background: color-mix(in srgb, var(--panel) 95%, transparent);
      backdrop-filter: blur(10px);
    }
    .header-row { display: flex; gap: 10px; align-items: center; min-height: 64px; padding: 10px 12px; }
    #project-back {
      display: grid;
      flex: 0 0 44px;
      height: 44px;
      place-items: center;
      border-radius: 8px;
      color: var(--ink);
      text-decoration: none;
    }
    #project-back:hover { background: var(--selected); }
    #project-back .icon { width: 18px; height: 18px; }
    #app[data-view="project"] .header-row { gap: 9px; }
    #app[data-view="project"] .header-mark { flex-basis: 36px; }
    #app[data-view="project"] .brand-logo { transform: translateY(-3px); }
    .header-mark { flex: 0 0 44px; height: 44px; display: grid; place-items: center; }
    .brand-logo { display: block; border-radius: 6px; transform: translate(4px, -3px); }
    .header-text { min-width: 0; }
    .header-text h1 { font-size: 18px; line-height: 1.2; font-weight: 750; overflow-wrap: anywhere; }
    #connection {
      display: flex;
      gap: 6px;
      align-items: center;
      margin-top: 2px;
      color: var(--muted);
      font-size: 13px;
    }
    #connection .icon { width: 14px; height: 14px; }
    #calendar-icon > span:last-child, #app:has(#schedule-message-form) #calendar-icon > span:first-child { display: none; }
    #app:has(#schedule-message-form) #calendar-icon > span:last-child { display: inline; }
    #connection-text { overflow-wrap: anywhere; }
    #auth { display: grid; gap: 8px; padding: 0 12px 12px; }
    #auth label { color: var(--muted); font-size: 13px; }
    #token { width: 100%; background: var(--canvas); padding: 10px 12px; }
    #auth button { justify-self: start; }
    main { min-width: 0; padding: 12px max(12px, var(--right)) calc(88px + var(--bottom)) max(12px, var(--left)); }
    .empty-panel {
      display: grid;
      align-content: center;
      gap: 10px;
      min-height: 180px;
      padding: 12px;
      border: 1px solid var(--border);
      border-radius: 8px;
      background: var(--panel);
      box-shadow: var(--shadow);
      text-align: center;
    }
    .empty-panel p { color: var(--muted); font-size: 13px; }
    #project-details { display: grid; gap: 12px; }
    .project-summary-row {
      display: flex;
      gap: 10px;
      align-items: center;
      min-width: 0;
      padding: 12px;
      border: 1px solid var(--border);
      border-radius: 8px;
      background: var(--panel);
      overflow-wrap: anywhere;
    }
    #project-metadata-status:empty { display: none; }
    .project-summary-row p { color: var(--muted); font-size: 13px; }
    .project-summary-row:last-child strong { font-size: 13px; }
    .project-mark {
      display: grid;
      flex: 0 0 34px;
      height: 34px;
      place-items: center;
      border: 1px solid var(--border);
      border-radius: 8px;
      background: var(--selected);
      color: var(--accent);
    }
    #app[data-view="empty"] { display: block; }
    #app[data-view="empty"] main { padding: max(18px, var(--top)) 18px 18px; }
    .onboarding {
      width: min(100%, 520px);
      margin-inline: auto;
      padding: 30px;
      border: 1px solid var(--border);
      border-radius: 8px;
      background: var(--panel);
      box-shadow: var(--shadow);
    }
    .onboarding img { display: block; width: min(100%, 304px); height: auto; margin: 0 auto 32px; }
    .onboarding h1 { font-size: 28px; line-height: 1.16; }
    .onboarding p { margin-top: 18px; color: var(--muted); }

    #primary-nav {
      position: fixed;
      z-index: 4;
      left: 50%;
      bottom: 0;
      transform: translateX(-50%);
      width: 100%;
      max-width: 820px;
      display: grid;
      grid-template-columns: repeat(3, minmax(0, 1fr));
      gap: 4px;
      padding: 8px 8px calc(8px + var(--bottom));
      border-top: 1px solid var(--border);
      background: var(--panel);
    }
    #primary-nav a {
      display: grid;
      place-items: center;
      min-height: 52px;
      min-width: 0;
      border-radius: 8px;
      color: var(--muted);
      text-decoration: none;
    }
    #primary-nav a[aria-current="page"] { background: var(--selected); color: var(--accent); }
    #primary-nav a .icon { width: 28px; height: 28px; }

    @media (min-width: 760px) { #app { border: 1px solid var(--border); border-bottom: 0; } }
    @media (max-width: 1099px) {
      .header-row { padding-left: 18px; gap: 12px; }
      .brand-logo { transform: translate(2px, -3px); }
      #primary-nav a span { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
      #app[data-detail] #primary-nav { display: none; }
      #app[data-detail] main { padding-bottom: calc(24px + var(--bottom)); }
      #app[data-view="catalog"] { grid-template-columns: minmax(0, 1fr); }
      #app[data-view="catalog"] #connection-text {
        min-width: 0;
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
      }
    }
    @media (max-width: 380px) { main { padding-inline: 8px; } }
    @media (min-width: 1100px) {
      #app:not([data-view="empty"]) {
        grid-template-columns: 144px minmax(0, 1fr);
        column-gap: 12px;
        max-width: 1248px;
        padding-inline: 12px;
      }
      #app[data-view="catalog"] { max-width: none; }
      #app[data-view="now"] { padding-bottom: 0; }
      header { grid-column: 2; grid-row: 1; width: calc(100% + 12px); border-left: 1px solid var(--border); }
      main { grid-column: 2; grid-row: 2; padding-inline: 0; padding-bottom: 24px; }
      #app[data-view="project"] main:has(#project-missing:not([hidden])) { padding-top: 0; }
      #primary-nav {
        position: sticky;
        top: var(--top);
        left: auto;
        bottom: auto;
        align-self: start;
        grid-column: 1;
        grid-row: 1 / span 2;
        transform: none;
        grid-template-columns: 1fr;
        margin-top: calc(var(--top) + 12px);
        border: 0;
        padding: 6px;
        background: transparent;
      }
      #primary-nav a {
        grid-template-columns: 24px minmax(0, 1fr);
        justify-items: start;
        gap: 3px;
        min-height: 44px;
        padding: 8px 10px;
        font-size: 13px;
      }
      #primary-nav a .icon { width: 16px; height: 16px; }
    }
  CSS

  SCRIPT = <<~'JS'
    const announceAction = (() => {
      const region = document.getElementById("action-announcement");
      let timer;
      return text => {
        clearTimeout(timer);
        region.textContent = "";
        timer = setTimeout(() => {
          region.textContent = text;
          timer = setTimeout(() => { region.textContent = ""; }, 2400);
        }, 0);
      };
    })();

    const confirmCopy = (() => {
      const timers = new WeakMap();
      return (control, message = "Copied to clipboard") => {
        if (!control.isConnected) return;
        announceAction(message);
        clearTimeout(timers.get(control));
        control.setAttribute("data-copy-confirmed", "");
        timers.set(control, setTimeout(() => control.removeAttribute("data-copy-confirmed"), 1800));
      };
    })();

    (() => {
      const byId = (id) => document.getElementById(id);
      const tokenKey = "hq.remote.token";
      const boot = byId("boot");
      const bootMessage = byId("boot-message");
      const retry = byId("retry");
      const app = byId("app");
      const auth = byId("auth");
      const token = byId("token");
      const submit = auth.querySelector("button");
      const header = app.querySelector("header");
      const unavailable = byId("unavailable");
      const nowLoading = byId("now-loading");
      const allClear = byId("all-clear");
      const catalog = byId("catalog");
      const projectDetails = byId("project-details");
      const projectMissing = byId("project-missing");
      const projectMore = byId("project-more");
      document.addEventListener("click", event => {
        if (projectMore.open && !projectMore.contains(event.target)) projectMore.open = false;
      });
      projectMore.addEventListener("toggle", () => {
        if (projectMore.open) byId("project-workspace-link").focus({ preventScroll: true });
      });
      projectMore.addEventListener("keydown", event => {
        if (event.key !== "Escape" || !projectMore.open) return;
        event.preventDefault();
        projectMore.open = false;
        projectMore.querySelector("summary").focus();
      });

      let projects = null;
      let access = "Connecting";
      let pending = false;
      let sessionToken = "";
      let credentialVersion = 0;
      let bootRetryTimer;
      let bootFailures = 0;
      const backdrop = mountBackdropSettings(byId("settings-view"), requestTask);
      const displayTime = mountDisplayTime(requestTask);
      const shell = mountShellNavigation(requestTask, "/ui/fragments/settings", () => live.manual(), backdrop, checkAccess);
      const badge = mountUnreadBadge(byId("agent-switcher-trigger"));
      const createMenu = mountCreateMenu(() => runFeatureAction("agent", () => tasks.openQuickAgent()),
        () => !byId("agent-switcher").hidden);
      function dismissSwitcherMenus() {
        createMenu.close(true);
        const active = document.activeElement;
        const disclosures = "#shell-more[open], #project-more[open], #task-conversation-actions[open], [data-panel-menu][open]";
        for (const menu of app.querySelectorAll(disclosures)) {
          menu.open = false;
          if (menu.contains(active)) menu.querySelector(":scope > summary").focus({ preventScroll: true });
        }
        browse.dismissMenus(active);
      }
      const switcher = mountAgentSwitcher(requestTask, dismissSwitcherMenus, badge);
      async function refreshProjectList(removed = null) {
        const local = removed ? null : (await requestTask("/projects")).projects;
        if (!projects) return;
        if (removed) {
          projects = projects.filter(project => project.key !== removed.key);
          if (removed.server_key && removed.key.startsWith(removed.server_key + "/")) {
            const path = "/servers/" + encodeURIComponent(removed.server_key) + "/resources/refresh";
            await requestTask(path, { method: "POST", body: "{}" }).catch(() => {});
          }
        } else {
          const peers = projects.filter(project => project.resource_key && project.key !== project.resource_key);
          projects = [...local, ...peers];
        }
        if (!projects) return;
        tasks?.setProjects(projects.filter(project => !project.server_status || project.server_status === "online"));
        render();
        browse.refresh();
      }
      function addProject(project) {
        if (projects) projects = [...projects.filter(item => item.key !== project.key), project];
      }
      const showWelcome = mountWelcome(requestTask, addProject);
      const heading = byId("title");
      const subtitle = byId("connection-text");
      function agentChanged() {
        switcher.refresh();
        if (browse.selected()) browse.refresh(true);
      }

      let tasks, review, schedules, changes, lifecycle, showWorkspace, showProjectCreation, showProjectVisibility, notification;
      const featureMounts = {
        agent() {
          tasks = window.TnextTaskViews.mount({
            request: requestTask, rawRequest: requestResource, heading, subtitle,
            activityChanged: () => live.reschedule(), agentRead: switcher.refreshBadge, agentChanged,
            projectHref: projectHash, refreshShell: () => live.manual()
          });
          tasks.panels.register("review", {
            open() {
              openReview("#agent/" + location.hash.split("/")[1] + "/pr-diffs", document.activeElement);
              return false;
            }
          });
        },
        lifecycle() {
          lifecycle = mountAgentLifecycle({
            request: requestTask, agentChanged, invalidateArchive: browse.invalidateArchive, refreshAgent: () => tasks?.refresh(true),
            title: heading, subtitle
          });
          lifecycle.syncSelection();
        },
        review() {
          review = window.TnextReviewBrowser({
            request: requestTask, heading, subtitle, mount: byId("agent-review"),
            stageContext: tasks.stageReviewContext, focusDraft: tasks.focusReviewDraft, panels: tasks.panels
          });
        },
        settings() {
          const settings = byId("settings-view");
          mountConnectedServers(requestTask, shell.confirmHostChange);
          const refreshCatalogs = mountHarnessSettings(requestTask, settings, shell.setHarnessBusy);
          mountConfigurationSettings(requestTask, settings);
          const refreshPush = mountPushSettings(settings, requestTask);
          mountSkillSettings(requestTask, settings);
          const syncAppearance = mountAppearanceSettings(settings);
          const syncStartup = mountStartupSettings(settings);
          shell.setSettingsSync(() => { syncAppearance(); syncStartup(); }, refreshPush, refreshCatalogs);
        },
        schedules() {
          schedules = window.TnextScheduleBrowser({
            request: requestTask, heading, subtitle, displayTime, refreshAgent: () => tasks?.refresh(true)
          });
        },
        workspace() { showWorkspace = window.mountWorkspace(requestTask); },
        "project-changes"() {
          changes = window.TnextProjectChanges({
            request: requestTask, heading, subtitle, refreshProjects: refreshProjectList,
            update: project => { if (projects) projects = projects.map(item => item.key === project.key ? { ...item, ...project } : item); }
          });
        },
        "new-project"() { showProjectCreation = projectCreation(request, addProject); },
        hidden() { showProjectVisibility = mountProjectVisibility(requestTask, refreshProjectList); },
        notification() {
          notification = mountNotificationRoute(requestTask, (title, status) => {
            heading.textContent = title;
            subtitle.textContent = status;
          });
        },
        trace() {
          const trace = globalThis.TychoNotificationTrace;
          const id = trace.recordId(location.href);
          if (id) void trace.record("app.started", {}, id);
        }
      };

      const featureVersion = new URL(document.currentScript.src).searchParams.get("v");
      const readyFeatures = new Set();
      const readingFeatures = new Map();
      const failedFeatures = new Set();
      const featureStatus = byId("feature-status");
      const featureNotificationError = byId("feature-notification-error");
      const featureRetry = byId("retry-feature");
      const featureReload = byId("reload-feature");
      let routeFeatures = [];
      let pendingAction;

      function ensureFeature(name) {
        if (readyFeatures.has(name)) return Promise.resolve();
        if (readingFeatures.has(name)) return readingFeatures.get(name);
        // Review uses the agent panel. Notification views and Settings use the same trace.
        const dependency = name === "review" ? "agent" : ["settings", "notification"].includes(name) ? "trace" : "";
        const dependencies = dependency ? ensureFeature(dependency) : Promise.resolve();
        const reading = dependencies.then(() => fetchFeatureScript(featureVersion, name)).then(async () => {
          if (name === "agent") await window.TnextDraftAttachments.tab();
          featureMounts[name]();
          readyFeatures.add(name);
          failedFeatures.delete(name);
        }).catch(error => {
          failedFeatures.add(name);
          throw error;
        }).finally(() => {
          readingFeatures.delete(name);
          if (readyFeatures.has(name) && routeFeatures.includes(name)) {
            render();
            live.reschedule();
          }
        });
        readingFeatures.set(name, reading);
        return reading;
      }

      function paintFeatureStatus() {
        if (routeFeatures.includes("settings") && !readyFeatures.has("settings")) {
          shell.setSettingsFeaturePending(failedFeatures.has("settings"));
        }
        const names = pendingAction ? [...routeFeatures, pendingAction.name] : routeFeatures;
        const failed = names.some(name => failedFeatures.has(name));
        const notificationFailed = routeFeatures.includes("notification") && failedFeatures.has("notification");
        featureStatus.hidden = names.every(name => readyFeatures.has(name));
        featureNotificationError.hidden = !notificationFailed;
        const loadingNotification = routeFeatures.includes("notification") && !failed && !featureStatus.hidden;
        featureStatus.toggleAttribute("data-notification-loading", loadingNotification);
        featureStatus.querySelector("p").textContent = loadingNotification ? "Loading notification…" : notificationFailed ? "Could not load the notification view. Check your connection, then try again."
          : failed ? "Could not load the browser files for this view." : "Loading view…";
        featureRetry.hidden = featureReload.hidden = !failed;
        featureReload.href = location.href;
      }

      function requestRouteFeatures(names) {
        routeFeatures = names;
        for (const name of names) {
          if (readyFeatures.has(name) || failedFeatures.has(name) || readingFeatures.has(name)) continue;
          ensureFeature(name).catch(paintFeatureStatus);
        }
        paintFeatureStatus();
      }

      function runFeatureAction(name, open) {
        if (readyFeatures.has(name)) return open();
        const action = { name, open, hash: location.hash, authorization: credentialVersion };
        pendingAction = action;
        ensureFeature(name).then(() => {
          if (pendingAction !== action) return;
          pendingAction = null;
          if (projects && action.hash === location.hash && action.authorization === credentialVersion) {
            render();
            open();
          } else paintFeatureStatus();
        }, paintFeatureStatus);
        paintFeatureStatus();
      }

      function retryFeatures() {
        failedFeatures.clear();
        requestRouteFeatures(routeFeatures);
        if (pendingAction) runFeatureAction(pendingAction.name, pendingAction.open);
      }

      featureRetry.addEventListener("click", retryFeatures);
      featureReload.addEventListener("click", event => { event.preventDefault(); location.reload(); });
      addEventListener("online", () => {
        if (!featureRetry.hidden && featureNotificationError.hidden) retryFeatures();
      });
      function openReview(hash, trigger) {
        runFeatureAction("review", () => {
          if (review.openPeer(hash, trigger)) trigger?.closest("details")?.removeAttribute("open");
          else location.hash = hash;
        });
      }
      document.addEventListener("click", event => {
        const command = event.target.closest("[data-schedule-command]");
        if (command && projects && !event.defaultPrevented) {
          runFeatureAction("schedules", () => schedules.runCommand(command));
          return;
        }
        const trigger = event.target.closest("[data-review-menu]");
        if (review || !projects || !trigger || event.defaultPrevented ||
            event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
        event.preventDefault();
        openReview(trigger.hash, trigger);
      });
      function saved(key, session = false) {
        try { return (session ? sessionStorage : localStorage).getItem(key) || ""; }
        catch { return ""; }
      }

      function credential() {
        try { return localStorage.getItem(tokenKey) || ""; }
        catch { return sessionToken; }
      }

      const mascotVariants = JSON.parse(allClear.dataset.variants);
      const mascotImage = allClear.querySelector("img");
      const mascotCaption = allClear.querySelector("p");
      const mascotMotion = matchMedia("(prefers-reduced-motion: reduce)");
      let mascotTimer;
      let mascotPageActive = true;
      let lastMascot;

      function showMascot() {
        const choices = mascotVariants.filter(([id]) => id !== lastMascot);
        const [id, src, caption] = choices[Math.floor(Math.random() * choices.length)];
        lastMascot = id;
        mascotImage.src = src;
        mascotCaption.textContent = caption;
        allClear.dataset.nowMascot = id;
      }

      function mascotCanRotate() {
        return mascotPageActive && !app.hidden && !allClear.hidden && !document.hidden && !mascotMotion.matches;
      }

      function syncMascot() {
        if (allClear.hidden) delete allClear.dataset.nowMascot;
        else if (!allClear.dataset.nowMascot) showMascot();
        if (!mascotCanRotate()) {
          clearTimeout(mascotTimer);
          mascotTimer = undefined;
        } else if (mascotTimer === undefined) {
          mascotTimer = setTimeout(() => {
            mascotTimer = undefined;
            if (!mascotCanRotate()) return;
            showMascot();
            syncMascot();
          }, 30000);
        }
      }

      mascotMotion.addEventListener("change", syncMascot);
      document.addEventListener("visibilitychange", syncMascot);
      addEventListener("pagehide", () => { mascotPageActive = false; syncMascot(); });
      addEventListener("pageshow", () => { mascotPageActive = true; syncMascot(); });
      const projectName = (project) => project.name || project.key;
      token.value = saved(tokenKey);
      const browse = mountAgentCatalog({ request: requestTask, receive: receiveCatalog, state: catalogState });
      const catalogRows = { now: byId("now-agents"), agents: byId("catalog-results"), project: byId("project-agents") };
      const nowDashboard = mountNowDashboard(catalogRows.now);
      const notice = byId("catalog-notice");
      const back = byId("project-back");
      const lastRows = new Map();
      let serverOptions;
      let catalogSubtitle = "";
      let projectOverview;
      const live = mountLiveUpdates({ request: requestTask, refresh: refreshSurface, delay: refreshDelay });
      mountPullRefresh(() => live.manual());
      const working = () => tasks?.running() || projects?.some(project => project.running_agent_count > 0);
      function refreshDelay(connected) {
        if (!projects) return 0;
        if (schedules?.listActive()) return 3000;
        if (connected) return tasks?.running() || tasks?.onPeer() || changes?.metadataActive() ? 5000 : 0;
        if (/^#(?:now|agents|projects|search)?(?:[/?]|$)/.test(location.hash)) return 3000;
        return working() || changes?.metadataActive() ? 5000 : 10000;
      }

      let projectRefresh = 0;
      async function refreshProjects() {
        const revision = ++projectRefresh;
        const authorization = credentialVersion;
        const hash = location.hash;
        const key = projectRoute()?.key;
        const owned = /%2f/i.test(hash) || projects?.some(project => project.server_local === false);
        try {
          let path = owned ? "/ui/fragments/catalog?view=projects" : "/projects";
          if (app.dataset.view === "settings") path += (owned ? "&" : "?") + "include=hidden_count";
          const data = await requestTask(path);
          if (revision !== projectRefresh || authorization !== credentialVersion || hash !== location.hash ||
              !projects || !Array.isArray(data.projects)) return;
          const gainedProjects = projects.length === 0 && data.projects.length > 0;
          const changedProject = key && projects.some(project => project.key === key) !==
            data.projects.some(project => project.key === key);
          projects = data.projects;
          switcher.update(app.dataset.view === "empty" ? null : projects);
          if (Number.isSafeInteger(data.hidden_count)) shell.setHiddenCount(data.hidden_count);
          tasks?.setProjects(projects.filter(project => !project.server_status || project.server_status === "online"));
          if (changedProject || (gainedProjects && app.dataset.view === "empty")) render();
        } catch { /* Retain the last successful catalog during transport recovery. */ }
      }

      async function refreshSurface({ force, poll, live: connected, catalog, archive, schedules: scheduleChanged, catchUp } = {}) {
        if (!projects) return;
        if (force && !featureRetry.hidden) retryFeatures();
        const replace = Boolean(force || catalog || scheduleChanged);
        const focused = !document.hidden && document.hasFocus();
        const jobs = [];
        const archiveChanged = archive !== undefined && browse.archiveChanged(archive);
        if (force || archiveChanged) browse.invalidateArchive();
        if (browse.archived()) {
          if (force || archiveChanged) jobs.push(browse.reloadArchive());
        } else if (force || catalog || catchUp || (poll && !connected) || (scheduleChanged && app.dataset.view === "now")) {
          jobs.push(browse.selected() ? browse.refresh(replace) : refreshProjects());
        }
        // A heartbeat can become stale without any change to the schedule files.
        if (force || scheduleChanged || catchUp || (poll && schedules?.listActive())) {
          jobs.push(schedules?.refresh(replace));
        }
        if (force || (focused && (catalog || scheduleChanged || catchUp || poll))) {
          jobs.push(tasks?.refresh(replace, !force && !catalog && !scheduleChanged, !force));
          jobs.push(changes?.refresh(Boolean(force)));
        }
        if (force || catchUp || (poll && !connected && !checkingAccess)) jobs.push(checkAccess());
        if (force) jobs.push(shell.refreshSettings());
        await Promise.all(jobs);
        live.reschedule();
      }

      function showNotice(message = "", retry = false) {
        byId("catalog-status").textContent = message;
        byId("catalog-retry").hidden = !retry;
        notice.hidden = !message;
      }

      function catalogState(view, state) {
        catalogRows[view].hidden = true;
        if (view === "now") {
          allClear.hidden = true;
          unavailable.hidden = state !== "unavailable";
          nowLoading.hidden = state !== "loading";
          syncMascot();
          showNotice();
          return;
        }
        if (view === "agents") byId("results").textContent = "";
        if (view === "project") projectMissing.hidden = true;
        if (state === "loading") {
          showNotice(view === "project" ? "Loading project agents…" : "Loading agents…");
        } else {
          const messages = { agents: "Agents unavailable", project: "Project agents unavailable" };
          showNotice(messages[view], true);
        }
      }

      function agentReadingPosition(rows) {
        if (!scrollY || rows.hidden) return [];
        const top = app.querySelector("header").getBoundingClientRect().bottom;
        const visible = [];
        for (const link of rows.querySelectorAll(".catalog-agent > a")) {
          const bounds = link.getBoundingClientRect();
          if (bounds.bottom > top && bounds.top < innerHeight) visible.push({ link, top: bounds.top });
        }
        return visible;
      }

      function receiveCatalog(view, data) {
        projects = data.projects;
        switcher.update(projects);
        tasks?.setProjects(projects.filter(project => !project.server_status || project.server_status === "online"));
        const select = byId("catalog-server");
        if (data.server_options) {
          const selected = select.value;
          if (serverOptions !== data.server_options.html) {
            serverOptions = data.server_options.html;
            select.innerHTML = serverOptions;
            if (Array.from(select.options).some(option => option.value === selected)) select.value = selected;
            if (selected && !select.value) select.dispatchEvent(new Event("change"));
          }
          select.hidden = !data.server_options.visible;
        }
        const rows = catalogRows[view];
        const focusedRow = rows.contains(document.activeElement) ? document.activeElement : null;
        let readingPosition;
        if (lastRows.get(rows) !== data.html) {
          if (view === "agents") readingPosition = agentReadingPosition(rows);
          refreshMarkup(rows, data.html);
          lastRows.set(rows, data.html);
        }
        rows.hidden = !data.html;
        showNotice(data.archive_error, Boolean(data.archive_error));
        if (view === "agents") {
          lifecycle?.syncSelection();
          if (focusedRow?.isConnected && document.activeElement !== focusedRow) focusedRow.focus({ preventScroll: true });
          if (byId("results").textContent !== data.results) byId("results").textContent = data.results;
          catalogSubtitle = data.subtitle;
          if (subtitle.textContent !== catalogSubtitle) {
            const counts = catalogSubtitle.split(" / ");
            subtitle.replaceChildren();
            for (const [index, text] of counts.entries()) {
              if (index) subtitle.append(" / ");
              const count = document.createElement("span");
              count.textContent = text;
              subtitle.append(count);
            }
          }
          // Follow the first visible row that survived a removal or reorder.
          const anchor = readingPosition?.find(({ link }) => link.isConnected && link.getClientRects().length);
          if (anchor) {
            const shift = anchor.link.getBoundingClientRect().top - anchor.top;
            if (shift) scrollBy({ top: shift, behavior: "instant" });
          }
        } else if (view === "project") {
          const selected = projectRoute();
          if (selected?.kind !== "") return;
          projectOverview = data.project_overview && { key: data.project.key, details: data.project_overview };
          const [title, subtitle] = renderProject(data.project);
          setupProjectMenu(data.project);
          changes?.show(data.project, selected);
          if (byId("title").textContent !== title) byId("title").textContent = title;
          if (byId("connection-text").textContent !== subtitle) byId("connection-text").textContent = subtitle;
        } else {
          nowLoading.hidden = true;
          allClear.hidden = !data.all_clear;
          unavailable.hidden = data.all_clear || Boolean(data.html);
          nowDashboard.refresh();
          syncMascot();
        }
      }

      function setupProjectMenu(project) {
        projectMore.hidden = !project;
        if (!project) return;
        for (const [id, action] of [
          ["project-workspace-link", "files"],
          ["project-diff-link", "diff"],
          ["project-edit-link", "edit"],
          ["project-menu-new-agent", "agent/new"]
        ]) byId(id).href = projectHash(project.key, action);
        for (const id of ["project-edit-link-detail", "project-menu-new-agent-detail"]) byId(id).textContent = projectName(project);
        const known = project.git_metadata_known ?? (typeof project.dirty === "boolean");
        const count = project.dirty_files;
        byId("project-diff-link-detail").textContent = !known ? "Workspace status unknown" : project.dirty
          ? count + (count === 1 ? " dirty file" : " dirty files") : "Workspace clean";
      }

      function renderProject(project) {
        projectDetails.hidden = !project;
        projectMissing.hidden = !projects || Boolean(project);
        if (!projects) return ["Project", access];
        if (!project) {
          const peer = projectRoute()?.key.includes("/");
          projectMissing.querySelector("strong").textContent = peer ? "Peer project unavailable" : "Project not found";
          return peer ? ["Peer project unavailable", "Check the connected server"] : ["Project not found", "Not found"];
        }

        const overview = projectOverview?.key === project.key ? projectOverview.details : null;
        fillCatalogProject(overview, project.key);
        return [projectName(project), overview?.subtitle || access];
      }

      function render() {
        const [routePath] = location.hash.slice(1).split("?", 2);
        const route = routePath.replace(/^\/+|\/+$/g, "");
        const root = route.split("/")[0];
        const selected = projectRoute();
        const key = selected?.key;
        const showProject = Boolean(selected);
        const workspaceRoute = selected?.kind === "files";
        const diffRoute = selected?.kind === "diff";
        const editRoute = selected?.kind === "edit";
        const fullAgentForm = selected?.kind === "agent/new";
        const project = showProject ? projects?.find(item => item.key === key) : null;
        const projectBack = key ? projectHash(key, "", "", diffRoute ? null : selected.agent) : "#agents";
        const agentBack = selected?.agent ? "#agent/" + encodeURIComponent(selected.agent) : null;
        const showNewProject = Boolean(projects && route === "projects/new");
        const showSettings = Boolean(projects && ["settings", "setup"].includes(root));
        const showHidden = showSettings && (route === "settings/hidden" || route === "setup/hidden");
        const showSchedules = Boolean(projects && isScheduleRoute(location.hash));
        const wantsCatalog = ["agents", "projects", "search"].includes(root) && !showNewProject;
        const agentRoute = /^agent\/([^/]+)(\/(?:summary(?:\/[^/]+)?|attachment\/[^/]+|pr-diffs(?:\/[^/]+)?|edit|clone|archive))?$/.exec(route);
        const creating = /^#agent-create\/[^/?]+$/.test(location.hash);
        const noticeRoute = projects && /^notification\/([^/]+)$/.exec(route);
        const directAttachment = /^attachment\/[^/]+$/.test(route);
        const reviewRoute = matchReviewRoute(location.hash);
        const empty = !noticeRoute && !showProject && !showNewProject && !agentRoute && !directAttachment && !creating && !showSettings && !showSchedules && !wantsCatalog && projects?.length === 0;
        const showCatalog = Boolean(projects && wantsCatalog);
        const tab = showSettings ? "settings" : showSchedules ? "schedules" : wantsCatalog || showProject || showNewProject || agentRoute || directAttachment || noticeRoute || creating ? "agents" : "now";
        const lifecycleRoute = /^#agent\/[^/]+\/(edit|clone|archive)$/.test(location.hash);
        const agentDiff = Boolean(project && diffRoute && agentBack);
        if (pendingAction && (!projects || pendingAction.hash !== location.hash || pendingAction.authorization !== credentialVersion)) {
          pendingAction = null;
        }
        const features = [];
        if (projects) {
          if ((agentRoute && !lifecycleRoute) || directAttachment || creating || fullAgentForm || agentDiff) features.push("agent");
          if (showCatalog || lifecycleRoute || agentRoute || agentDiff) features.push("lifecycle");
          if (reviewRoute) features.push("review");
          if (showSchedules) features.push("schedules");
          if (workspaceRoute && project) features.push("workspace");
          if (editRoute || (project && ["", "diff"].includes(selected.kind))) features.push("project-changes");
          if (showNewProject) features.push("new-project");
          if (showSettings) features.push(showHidden ? "hidden" : "settings");
          if (noticeRoute) features.push("notification");
        }
        requestRouteFeatures(features);
        const scheduleDetail = showSchedules && root === "schedule";
        const detail = Boolean(projects && (showProject || showNewProject || agentRoute || directAttachment || scheduleDetail || showHidden || noticeRoute || creating));
        const showNow = tab === "now" && !empty;
        app.dataset.view = noticeRoute ? "notification" : showSettings ? "settings" : showSchedules ? "schedules" : showNewProject ? "project-form" : showProject ? "project" : empty ? "empty" : showCatalog ? "catalog" : showNow ? "now" : "connection";
        header.hidden = empty;
        shell.update(tab, { detail, empty, ready: Boolean(projects) });
        switcher.update(empty ? null : projects);

        const close = byId("detail-close");
        back.hidden = !detail;
        back.href = showHidden ? "#settings" : agentRoute?.[2] ? "#agent/" + agentRoute[1]
          : creating ? tasks?.creationBack() || "#agents"
          : scheduleDetail ? "#schedules"
          : workspaceRoute || editRoute || fullAgentForm ? projectBack
          : diffRoute ? agentBack || projectBack : agentBack || "#agents";
        close.hidden = !projects || !agentRoute?.[2];
        close.href = back.href;

        projectMore.open = false;
        setupProjectMenu(selected?.kind === "" || workspaceRoute ? project : null);
        app.toggleAttribute("data-agent-diff", Boolean(project && diffRoute && agentBack));
        byId("onboarding").hidden = !empty;
        showWelcome(empty);
        catalog.hidden = !showCatalog;
        if (!showNow || !projects) allClear.hidden = catalogRows.now.hidden = nowLoading.hidden = true;
        if (!showNow || !projects) unavailable.hidden = !showNow;

        let title = noticeRoute ? "Notification" : "Needs attention";
        let subtitle = access;
        if (showProject && !fullAgentForm && !editRoute && !(project && (workspaceRoute || diffRoute))) {
          [title, subtitle] = renderProject(project);
        } else {
          projectDetails.hidden = projectMissing.hidden = true;
          if (fullAgentForm) {
            title = "New agent";
            subtitle = project ? projectName(project) : "Project unavailable";
          } else if (workspaceRoute && project) {
            app.dataset.view = "workspace";
            title = "Workspace files";
            subtitle = projectName(project) + " / " + (project.server_name || "Host");
          } else if (project && (diffRoute || editRoute)) {
            title = editRoute ? "Edit project" : projectName(project) + " changes";
            subtitle = editRoute ? `${project.server_name || "Host"} / ${projectName(project)} / key ${project.resource_key || project.key}`
              : selected.scope[0].toUpperCase() + selected.scope.slice(1);
          } else if (showSettings || showSchedules) {
            title = showHidden ? "Hidden" : showSettings ? "Settings" : "Schedules";
            subtitle = showHidden ? "Project visibility settings" : showSettings ? `Host / ${access}` : access;
          } else if (showNewProject) {
            title = "New project";
            subtitle = "On this server";
          } else if (wantsCatalog) {
            title = "Agents";
            if (showCatalog && catalogSubtitle) subtitle = catalogSubtitle;
          }
        }
        byId("title").textContent = title;
        const status = projects ? subtitle : access;
        if (byId("connection-text").textContent !== status) byId("connection-text").textContent = status;
        byId("now-icon").hidden = tab !== "now";
        const scheduleLoop = showSchedules && root === "agent";
        byId("folder-icon").hidden = tab === "now" || showSchedules;
        byId("calendar-icon").hidden = !showSchedules || scheduleLoop;
        byId("loop-icon").hidden = !scheduleLoop;
        shell.showSettings(showSettings && !showHidden && readyFeatures.has("settings"));
        showProjectVisibility?.(showHidden);
        schedules?.show(Boolean(projects));
        showProjectCreation?.(showNewProject);
        showWorkspace?.(workspaceRoute ? project : null);
        changes?.show(project, projects ? selected : null);
        const lifecyclePage = lifecycle?.readRoute(Boolean(projects));
        const reviewing = review?.show(Boolean(projects));
        const taskProjects = projects && (!features.includes("lifecycle") || readyFeatures.has("lifecycle"))
          ? projects.filter(project => !project.server_status || project.server_status === "online") : undefined;
        const task = tasks?.route(taskProjects, {
          agentHash: agentDiff ? agentBack : null
        });
        createMenu.show(Boolean(projects?.some(project => !project.server_status || project.server_status === "online") &&
          !showProject && !showSettings && !showSchedules && !workspaceRoute && !diffRoute && !editRoute && !reviewRoute &&
          !task && !creating && !directAttachment && !(agentRoute && !lifecycleRoute) && !showNewProject));
        if (task || reviewing || lifecyclePage) app.dataset.view = "project";

        notification?.(noticeRoute?.[1] || null);
        const view = projects && !noticeRoute && !empty && !showNewProject && !showSettings && !showSchedules && !workspaceRoute && !diffRoute && !editRoute && !agentRoute && !directAttachment && !creating && !task && !reviewing && !lifecyclePage
          ? showProject ? "project" : showCatalog ? "agents" : "now" : "";
        if (!view) showNotice();
        browse.select(view, view === "project" ? key : "");
        syncMascot();
      }

      function requireToken() {
        const promptWasHidden = auth.hidden || app.hidden;
        clearTimeout(bootRetryTimer);
        live.stop();
        setSetupCapabilities(null);
        projects = null;
        failedFeatures.clear();
        catalogSubtitle = "";
        browse.invalidateArchive();
        projectOverview = null;
        access = "Token required";
        auth.hidden = false;
        boot.hidden = true;
        app.hidden = false;
        backdrop.hide();
        render();
        if (promptWasHidden) token.focus({ preventScroll: true });
      }

      async function request(path, { accept = "application/json", value = credential(), peerToken = "", promptForToken = true, ...options } = {}) {
        const headers = { Accept: accept };
        const version = credentialVersion;
        if (value) headers.Authorization = `Bearer ${value}`;
        if (peerToken) headers["X-Tycho-Remote-Server-Token"] = peerToken;
        if (options.body) headers["Content-Type"] = "application/json";
        const response = await fetch(path, { cache: "no-store", signal: AbortSignal.timeout(15000), ...options, headers });
        if (promptForToken && response.status === 401 && !options.signal?.aborted && version === credentialVersion && value === credential()) requireToken();
        return response;
      }

      function requestRouted(routed, accept) {
        const peerToken = routed.owner ? browserPeerToken(routed.owner) : routed.options.peerToken;
        return request(routed.path, { accept, ...routed.options, peerToken });
      }

      function requestResource(path, { accept = "application/json", ...options } = {}) {
        if (!path.startsWith("/") || path.startsWith("//")) throw new Error("Resource address unavailable.");
        return requestRouted(serverResourceRequest(path, options), accept);
      }

      async function requestTask(path, { accept = "application/json", ...options } = {}) {
        const routed = serverResourceRequest(path, options);
        const response = await requestRouted(routed, accept);
        if (response.ok && accept === "text/html" && response.headers.get("Content-Type")?.startsWith("text/html")) {
          const html = await response.text();
          return routed.scoped ? qualifyServerFragment(html, routed.owner, response.headers.get("X-Tycho-Owner-Scoped") === "1") : html;
        }
        if (response.ok && accept === "image/*" && response.headers.get("Content-Type")?.startsWith("image/")) {
          return response.blob();
        }
        const data = await response.json().catch(() => null);
        if (response.ok && data && accept === "application/json") {
          if (!routed.scoped) return data;
          const focusPanel = /^\/(?:ui\/fragments\/agents\/[^/]+\/focus|agents\/[^/]+\/focus\/operation)$/.test(path);
          if (focusPanel && typeof data.html === "string") {
            data.html = qualifyServerFragment(data.html, routed.owner, response.headers.get("X-Tycho-Owner-Scoped") === "1");
          }
          if (typeof data.content_html === "string") data.content_html = qualifyServerFragment(data.content_html, routed.owner, false);
          return qualifyServerJSON(data, routed.owner);
        }
        const error = new Error(data?.error || (response.ok
          ? "The server response could not be confirmed."
          : `Request failed (${response.status}).`));
        error.status = response.status;
        error.details = data?.details;
        throw error;
      }

      async function readStartup(path, value, signal) {
        const response = await request(path, { value, signal });
        if (response.ok) return response.json();
        const error = new Error(`${response.status} ${response.statusText}`);
        error.status = response.status;
        throw error;
      }

      async function load(value) {
        if (pending) return;
        clearTimeout(bootRetryTimer);
        pending = submit.disabled = true;
        retry.hidden = true;
        delete boot.dataset.failed;
        const signal = AbortSignal.timeout(15000);
        try {
          const data = await readStartup("/projects", value, signal);
          if (!Array.isArray(data?.projects) || !data.projects.every(project => typeof project?.key === "string")) {
            throw new Error("The server returned an invalid project list.");
          }
          const readiness = await readStartup("/setup/summary", value, signal);
          if (typeof readiness?.setup?.auth?.required !== "boolean") throw new Error("The server returned invalid connection details.");
          if (value !== credential()) return;
          projects = data.projects;
          if (readiness.setup.server && (data.projects.length === 0 || /%2f/i.test(location.hash))) {
            const combined = await readStartup("/ui/fragments/catalog?view=agents", value, signal);
            if (Array.isArray(combined.projects)) projects = combined.projects;
          }
          setSetupCapabilities(readiness);
          bootFailures = 0;
          access = "Connected / refreshed just now";
          const leavingAuth = !auth.hidden;
          auth.hidden = true;
          backdrop.show(true);
          boot.hidden = true;
          app.hidden = false;
          render();
          live.start();
          if (leavingAuth && document.activeElement === document.body) byId("title").focus({ preventScroll: true });
        } catch (error) {
          if (error.status === 401) return;
          const message = error.name === "TimeoutError" ? "The server is taking longer than expected." : error.message;
          app.hidden = true;
          boot.hidden = false;
          boot.dataset.failed = "";
          bootMessage.textContent = error instanceof TypeError || !navigator.onLine
            ? "You appear to be offline. Check your connection, then try again."
            : `Tycho could not finish loading: ${message}`;
          retry.hidden = false;
          if (canRetryShellRead(error)) {
            const delay = Math.min(30000, 2000 * 2 ** Math.min(bootFailures++, 4));
            bootRetryTimer = setTimeout(() => { if (!document.hidden) void load(credential()); }, delay);
          }
        } finally {
          pending = submit.disabled = false;
          if (value !== credential() && boot.hidden === false) void load(credential());
        }
      }

      auth.addEventListener("submit", (event) => {
        event.preventDefault();
        if (pending) return;
        const value = token.value.trim();
        sessionToken = value;
        credentialVersion += 1;
        switcher.invalidate();
        try { localStorage.setItem(tokenKey, value); } catch {}
        load(value);
      });
      retry.addEventListener("click", () => {
        if (document.documentElement.hasAttribute("data-shell-asset-failed")) return;
        bootMessage.textContent = "Retrying Tycho…";
        load(credential());
      });
      addEventListener("hashchange", () => {
        failedFeatures.clear();
        createMenu.close();
        render();
      });
      function setSetupCapabilities(readiness) {
        displayTime.apply(readiness?.setup?.display_time_zone || null);
        document.documentElement.toggleAttribute("data-github-review", readiness?.setup?.github?.enabled === true);
        shell.setHost(readiness?.setup?.server);
      }
      let checkingAccess = false;
      let accessRevision = 0;
      async function checkAccess() {
        if (!projects || pending) return;
        const revision = ++accessRevision;
        const authorization = credentialVersion;
        checkingAccess = true;
        const readiness = await requestTask("/setup/summary").catch(() => null);
        if (revision !== accessRevision) return;
        checkingAccess = false;
        if (authorization !== credentialVersion || !projects) return;
        if (readiness?.setup) setSetupCapabilities(readiness);
        else shell.setHost(null, "Cannot check restart permission. Recheck status.");
      }
      addEventListener("storage", event => {
        if (event.key !== tokenKey && event.key !== null) return;
        credentialVersion++;
        switcher.invalidate();
        live.stop();
        void load(credential());
      });
      function checkConnection() {
        if (!document.hidden && !boot.hidden && !retry.hidden && bootFailures) void load(credential());
      }
      addEventListener("online", checkConnection);
      document.addEventListener("visibilitychange", checkConnection);
      document.documentElement.setAttribute("data-shell-script-ready", "");
      if (!document.documentElement.hasAttribute("data-shell-asset-failed")) {
        if (location.hash.startsWith("#notification/")) void ensureFeature("trace").catch(() => {});
        load(credential());
      }
    })();
  JS

  NORMAL_FONT_PATH = "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-normal-153fc85b7029.woff2"
  ITALIC_FONT_PATH = "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-italic-bb113d8f5be8.woff2"

  def self.stylesheet
    fonts = <<~CSS
      @font-face {
        font-family: "Plus Jakarta Sans";
        font-weight: 200 800;
        font-display: swap;
        src: url("#{NORMAL_FONT_PATH}") format("woff2");
      }
      @font-face {
        font-family: "Plus Jakarta Sans";
        font-style: italic;
        font-weight: 200 800;
        font-display: swap;
        src: url("#{ITALIC_FONT_PATH}") format("woff2");
      }
    CSS
    fonts + STYLE + TnextInquiryBrowser::STYLE + TnextTaskViews::STYLE + TnextComposerFilesBrowser::STYLE +
      TnextComposerSkillsBrowser::STYLE + TnextComposerSpeechBrowser::STYLE + TnextSkillViews::STYLE + TnextProjectViews::STYLE + TnextCatalogViews::STYLE + TnextAgentLifecycleViews::STYLE +
      TnextScheduleBrowser::STYLE + TnextWorkspaceBrowser::STYLE + TnextProjectChangeBrowser::STYLE + TnextShellNavigation::STYLE +
      TnextSetupBrowser::STYLE + TnextConfigurationBrowser::STYLE + TnextAttachmentBrowser::STYLE + TnextFocusBrowser::STYLE + TnextAgentPanelBrowser::STYLE +
      TnextServerViews::STYLE + TnextLiveBrowser::STYLE + TnextAgentSwitcherBrowser::STYLE + TnextReviewBrowser::STYLE +
      TnextProjectVisibilityBrowser::STYLE + TnextProjectDeletionBrowser::STYLE +
      TnextAppearanceBrowser::STYLE + TnextBackdropBrowser::STYLE + TnextStartupAppearance::STYLE +
      TnextPushBrowser::STYLE + TnextNotificationBrowser::STYLE + TnextShellSurfaces::STYLE + TnextNowBrowser::STYLE +
      TnextSettingsDesign::STYLE + TnextCodeHighlight::STYLE
  end

  def self.helpers_script
    TnextBrowserAssets.shell + TnextScheduleBrowser::CONFIRMATION + TnextNowBrowser::SCRIPT + TnextBrowserAssets::LOADER + TnextCodeHighlight::SCRIPT
  end

  def self.asset_version
    @asset_version ||= Digest::SHA256.hexdigest(
      stylesheet + helpers_script + TnextBrowserAssets.fingerprint + appearance_head + TnextStartupAppearance::INLINE +
      BOOT_ASSET_GUARD + SCRIPT + TnextMermaidAsset::SHA256 + TnextMermaidFrame::SCRIPT +
      TnextPushBrowser::WORKER + "6375f0e62a3f5a901121e0cd232781de0b2c9854"
    )[0, 16]
  end

  def self.manifest
    version = asset_version
    JSON.generate({
      "name" => "Tycho - Factorio for Agents", "short_name" => "Tycho",
      "description" => "Remote control for managed HQ agents and projects.", "id" => "/", "start_url" => "/",
      "scope" => "/", "display" => "standalone", "background_color" => "#282a36", "theme_color" => "#282a36",
      "icons" => [
        { "src" => "/pwa-icon-192.png?v=#{version}", "sizes" => "192x192", "type" => "image/png" },
        { "src" => "/pwa-icon-512.png?v=#{version}", "sizes" => "512x512", "type" => "image/png" },
        { "src" => "/pwa-icon-maskable-512.png?v=#{version}", "sizes" => "512x512", "type" => "image/png", "purpose" => "any maskable" }
      ]
    })
  end

  def self.decoded(type, encoded)
    [type, encoded.unpack1("m0")]
  end

  def self.from_data_url(type, data_url)
    decoded(type, data_url.split(",", 2)[1])
  end

  def self.asset(path)
    if path.start_with?(TnextBrowserAssets::PREFIX)
      script = TnextBrowserAssets.versioned_script(path, asset_version)
      return script ? ["application/javascript; charset=utf-8", script] : nil
    end
    if path.start_with?("/theme-photos/")
      art = TnextAppearanceArtwork.encoded(path)
      return art ? [art[0], art[1].unpack1("m")] : nil
    end
    case path
    when "/", "/ui", "/ui/" then ["text/html; charset=utf-8", shell]
    when "/ui.css" then ["text/css; charset=utf-8", stylesheet]
    when "/ui-helpers.js" then ["application/javascript; charset=utf-8", helpers_script]
    when "/ui-mermaid.js" then ["application/javascript; charset=utf-8", TnextMermaidAsset::GZIP_BASE64.unpack1("m"), "gzip"]
    when "/ui-mermaid-frame" then ["text/html; charset=utf-8", TnextMermaidFrame.html(asset_version)]
    when "/notification-trace.js" then ["application/javascript; charset=utf-8", TnextNotificationTrace::SCRIPT]
    when "/service-worker.js" then ["application/javascript; charset=utf-8", TnextPushBrowser::WORKER]
    when "/ui.js" then ["application/javascript; charset=utf-8", SCRIPT]
    when "/manifest.webmanifest" then ["application/manifest+json; charset=utf-8", manifest]
    when "/favicon.png", "/favicon.ico", "/remote-logo.png" then from_data_url("image/png", BRAND)
    when "/favicon.svg" then ["image/svg+xml; charset=utf-8", FAVICON_SVG]
    when "/remote-logo-light.png" then from_data_url("image/png", BRAND_LIGHT)
    when "/remote-logo-horizontal.png" then from_data_url("image/png", WORDMARK)
    when "/remote-logo-horizontal-light.png" then from_data_url("image/png", WORDMARK_LIGHT)
    when "/now-mascot/d.webp" then from_data_url("image/webp", MASCOT_D)
    when "/now-mascot/e.webp" then from_data_url("image/webp", MASCOT_E)
    when "/now-mascot/f.webp" then from_data_url("image/webp", MASCOT_F)
    when NORMAL_FONT_PATH then from_data_url("font/woff2", FONT)
    when ITALIC_FONT_PATH then decoded("font/woff2", TnextShellArtwork::ITALIC_FONT)
    when "/focus-zen.png" then decoded("image/png", TnextShellArtwork::FOCUS_ZEN)
    when "/apple-touch-icon.png" then decoded("image/png", TnextShellArtwork::APPLE)
    when "/pwa-icon-192.png" then decoded("image/png", TnextShellArtwork::INSTALL_192)
    when "/pwa-icon-512.png", "/pwa-icon-maskable-512.png" then decoded("image/png", TnextShellArtwork::INSTALL_512)
    when "/harness-logos/antigravity-icon-one-color.svg" then decoded("image/svg+xml; charset=utf-8", TnextShellArtwork::ANTIGRAVITY)
    when "/harness-logos/claude-spark-clay.svg" then decoded("image/svg+xml; charset=utf-8", TnextShellArtwork::CLAUDE)
    when "/harness-logos/deepseek-icon.svg" then decoded("image/svg+xml; charset=utf-8", TnextShellArtwork::DEEPSEEK)
    when "/harness-logos/openai-blossom-dark.svg" then decoded("image/svg+xml; charset=utf-8", TnextShellArtwork::CODEX)
    when "/harness-logos/opencode-logo-dark.svg" then decoded("image/svg+xml; charset=utf-8", TnextShellArtwork::OPENCODE)
    when "/harness-logos/pi-logo-auto.svg" then decoded("image/svg+xml; charset=utf-8", TnextShellArtwork::PI)
    end
  end

  FAVICON_SVG = <<~SVG
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
      <path d="M7 27a25 25 0 0 1 20-20" fill="none" stroke="#ff8a00" stroke-width="5" stroke-linecap="butt"/>
      <path d="M37 7a25 25 0 0 1 20 20" fill="none" stroke="#f3f1ea" stroke-width="5" stroke-linecap="butt"/>
      <path d="M57 37a25 25 0 0 1-20 20" fill="none" stroke="#f3f1ea" stroke-width="5" stroke-linecap="butt"/>
      <path d="M27 57A25 25 0 0 1 7 37" fill="none" stroke="#9c9c9c" stroke-width="5" stroke-linecap="butt"/>
      <rect x="30" y="24" width="4" height="4" fill="#f3f1ea"/>
      <rect x="30" y="30" width="4" height="4" fill="#f3f1ea"/>
      <rect x="30" y="38" width="4" height="4" fill="#f3f1ea"/>
    </svg>
  SVG

  # Pinned Tycho artwork and the licensed Plus Jakarta Sans Latin variable font.
  # Keep the encoded source in the native executable.
  FONT = "data:font/woff2;base64," + (<<~DATA).delete("\n")
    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
  DATA

  BRAND = "data:image/png;base64," + (<<~DATA).delete("\n")
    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
  DATA

  BRAND_LIGHT = "data:image/png;base64," + (<<~DATA).delete("\n")
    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
    1/lcJR2wAAAAAElFTkSuQmCC
  DATA

  WORDMARK = "data:image/png;base64," + (<<~DATA).delete("\n")
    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
    EkUqvgY/rPp4juQcz0H9hQpWmbza1fNEg/9Xstm+e6KqVSyMjO/on8elTVHu1+iy2e41pdIjR3ql7RZJR05mjUlvLHW0fzeqWflPzrjf
    PgZzsoZDBa/Pdc1u6e/rZvZoZgq9H9H6wlAzd/YjwLbQvj2zs/c3sQSq0abxka0V7bjBD8PmHQMa3xl8V/Uj26aLR2zviGuTpI07/dr2
    OjyLIJi4t+q1nMNHAtLpvcee2KLjJX1z0osimpX/tBn3k2P6XajwiFyutZt7AEhafFfwXSbTkKRdPc+01v5JG+oRqVVkOnsOTzpDK0in
    9x4r5Ucfcfneu7h0SEk8NA6Q1NPT85i7v2FjfvQqNy2a5LInZ+W/Lpebfd+u7lksru1UGNwi6eWTXmT6mQXhSbl0H9/PAaDOYmvw7SIt
    lrTYr9R0Pa7nyXWwpP22f82V9AJJmWdYWvVVVWBXuXyVpL9u8F2bZVpjstVyrQkDrQlCu3/CU7/e9qAsIDlmVpF0TqEw/LC5XTbJZVXN
    yt/RjPtn49LNmY0Tb4v67D8A4JnF/aAr2XnaImn19q+/4J9Qt1I6UK45Mh0gaY5cd8adEVOY+21uVpHbA0HgD5qHD1h76g8zZ3aPJh0N
    2JlstndZKT886rIVktonseTJWflnZTp7/nNnL94+4/6bMt/ZGMyn+lwm2/0+yxmT0AAgJrE3+DtiH9aopFFJP0w6C6amTGfv5yV9Pukc
    QLXSud7rCoXRR839Rkkdk1jy5Kz8OZlc75Jne9G2Gfd+oyY/Dc0lv2RHNQEA9cG5YQBoMdls950K/FhJ6ya55MlZ+Z99pln5pfzwO8z9
    25p8c79VbmfQ3ANAMmjwAaAFZTK9d7vZEZI/sAvLzisWRr/ua9fu9uQvFArDF7jsWk3uyI+0bcb9KZnO7i/tUmAAQGRo8AGgRWWz3Wss
    VTlS0l2TXfPkrPyNG0dmFwvDV2+/aXeyD7AaDhUclWntB1gBQMNrqDP4AIBopdN7j42MjBy/2wx9Ta7XTWqR64iwrDWS7bELW91f8fC1
    nZ09f64uKbBLTiqNj+zq2O1YuWu/pDNg6qLBB4AWt31W/sm7OCt/8s399hn3ncy4R2z8UDcdmnQKoFFxRAcApgAzq6Q7e86R/GOR1pXf
    mM4/cUya5h4AGgYNPgBMIZlc7xKTnyVpIoJyn+vI9pxuz33u5ghqAQAiQoMPAFNMOtd7nZu9XtLGKku45B/L5HrOM+MBVgDQaGjwAWAK
    2j4r/zhJ63dxKTPuAaDBcZNtCyiNj6xw03N39jpzPZzu7FkYRyYAjS+T6f1FoTB6uHn4HcnmTGLJJoXBaYzBBIDGRoPfAtx0pKS5k3jd
    6hjiAGgi2Wz3mo0bR14ZlvU97fj7SCGUHZ3rmv2ruLIBAKpDgw8AU1xHR8+6Qn7kZ7aDBt+kP+Vy3TT3aBRDkg0nHWLHPCcxCx/JoMEH
    AABNxlZkct2RjnyNWqEwfLq5fTXpHJiauMkWAAAAaCE0+AAAAEALocEHAAAAWggNPgAAANBCaPABAACAFkKDDwAAALQQxmS2hqJk+Z2/
    zIv1jwIAAIAk0eC3gEyu5+VJZwAAAEBj4IgOAAAAdigVBpt39prQ9Nw4skQhtJ0/ZXgyf+ZG1VBX8AcGBrrN7EBJc8IwPEDSHEl3Lly4
    8PMJR8MUURwffpebvVpuDwSBP2gePmDtqT/MnNk9mnQ2AM3D3S8v5kcuTzrHdhsyuZ5ZSYdAcwtTPmK+49e49I1ifiSeQDXayR9FklQJ
    KkN1D1InsTf4V1555fQZM2Y8LwiCg8Mw3M/M9pM0V9ILJGXct/2Vm9mT/w0k0eAjHmavNelEmctdcgXShKs4PrJZpjUmWy3XmjDQmiC0
    +yc89euurq5S0rEBAKinTKZ7bakwOiapK+ksMRnLZnsfSTpEtWJr8AcGBpZKOlNSnyS5+/818Tvi7vPqHA34PyZ7sT/T53rTDEkHu/xg
    mWQuubnaLFQxPzJkpuvT2Z7FsQcGACAGZlYu5ke/Kfk7ks4SD7vVzCpJp6hWnGfwQ21v7nfRPsuXL98z6jDA05VKQ3u6fO8qlva51LTf
    BAAAmIygUlkmqZx0jhhUgjD8VNIhahHnEZ1V1S40sxdLWhlhFuCvuKcOndypvGdYK6v6/Y3Jceki2bN/ww0C3xRnnlbjCj8u09XP9vtB
    xZ6IM08T2CxpWtIhWlUoe5VZJfVsv98+0d4EZ6O33unWftiOXrHHrO6xuNJEoWPPvt8V8yNXSXpv0lnqyz/b0dW7OukUtYitwQ/DcFUQ
    VPcDgyAIaPBRd17xeZM4NfZsaPDrLJvteVjSw0nnaFW5XN+fJP0p6RzNwqR7XDom6RytKpebfV/SGWqVzT4nL+mepHNELZ3t/qdSfvT5
    Mh2fdJa6cL89neu5IOkYtYrtiM7ChQvXuHtVNyO6+w4/AQNRCMxeUuXSYiYzm8YTmEJCs0u17egpMKWYWTmdGzvJXANJZ4mauVakc+Mn
    m1nTH0OKrcE3Mzezaj+RH7tkyRJm9qNu3D1w+dHVrDVpldnOhocBaCXZbPdKyd4paWPSWYC4mc3dmu7sWWgevFKuO9Tc5/LLct1hob08
    3dmzyGzu1qQDRSHWMZlmtsrdj6pi6Z577bXXPLXgj7rQGEqlkcMkq2pOtHM8B5iSMrnuG/L5/K1mW49VA48ONFfTPqwHjS3dOfvHkk4o
    FP6Uk2YcZq5e3zZ1ruGZa7ObhqXNv8zmnpNPOk/U4p6DX0sjdIJo8FEvodVwlrDqn0wBaHK5XK4g6cakcwBJ2n6/wZ1J58D/F/exlx/U
    sPaEqEIAz+A11S6seOUHEeYAAACoSfUzQ6o0MDDwe0kHVrG0HIbhnosWLSpGnanZFfIj/x5Iz93Z60Lp4Wyu5+w4MjWTsbGxdFswsUFS
    +y4vNv0uk+05OPpUAAAA1Yn7iI4k3a7qGvw2M3uVpJsiztP0THqpS3Mn8bqqzpi3ulSq/Gp5Fc29JLlujzgOAABATWKfTGNmd9Sw9i1R
    ZgEkKXC9terFYUCDDwAAGkrsDf60adN+IGlLlctPufbaa7PRpcFUVyj8Kefyk6pa7Nr82JbyDyOOBAAAUJPYG/wzzzzzMUk/qXL5jHK5
    fGqUeTDFhTPeIml6VWtNP+rr63s82kAAAAC1SeThUWZWy7GGMyILginPzKt+P5lqeh8DAADURSINfrlcruVG2aOuvvrqfaPKgqmrUBjd
    X9IRVS730HRzlHkAAACikEiDf8455zwo6WdVLrf29vYzo8yDqck8fIeqHxV7Vzbb/VCUeQAAAKKQSIMvSe5+Qw1r333FFVfsFmUeTC3+
    8MMzJFtY9Xqzqt+/AAAA9ZRYgx8EwVdU/TSd2R0dHZzFR9VKmRlnS+qucvnWIJj4epR5AAAAopJYg79gwYJxd/9ODSU+uGTJksTyNxKX
    jUlav7Ov7a+b8tw9JbP3V7veZLek03vzdwkAABpSEk+y/T+27ZjDG6pcPqevr+8U8WRbZXPdf5d0hmZSLI68yWTPq75C9cfLAAAA6i3R
    K+CZTOabkqq+EmpmF0YYB1OEyT5Qw/KxjuzYbZGFAQAAiFiiDf7pp5++VdJ1NZR46eDg4LERxcEUUCiMvlquw6tdb26DZnO3RpkJAAAg
    SomfYS+Xy5+RVHXDFIbhpzmLj8lw98Bcl9VQYkuqElwZWSAAAIA6SLwxPvfccx+V9OVq15vZIX19fczFx05tLI6eLflLql3v0g17zJo1
    FGUmAACAqCXe4G+3TFJY7WIz+8T111+/R4R50GLWrVs3012X1FDCU6F/JrJAAAAAddIQDX5/f//vahyZ2bd169YPRhYILWd6e3iBpN4a
    StzS0dV7f1R5AAAA6qUhGvztLq9lsbuff8011/RFFQatY2zs0X0k1TI5R+bBpyKKAwAAUFcN0+AvXLjwf8zs5zWUmOnuV0cWCC2jLZX6
    gqTdayhxV7pz9o+jygMAAFBPDdPgS5K71zTX3t1PHhwcPCOqPGh+pfzI2XK9rpYabvrnqPIAAADUmyUd4OkGBgZukXRSDSWKkl7Q39//
    SESR0KQeW7++r9wW/lbyXLU1XLopm+t5U5S5AAAA6qmhruBLUhAE50uaqKFExt2/EFUeNK9yezhYS3MvaSJIpXhaMgAAaCoN1+DPnz//
    D+6+vJYaZvb6wcHBd0SVCc2nVBiZL/fX1ljm8+n0rAciCQQAABCThmvwJSkIgosljddSw93/bcWKFXMjioQmUtowdJC7apxZb3lLlT8e
    TSIAAID4NGSDv2DBgnFJl9VYZqaZ/ffy5cszUWRCc1i/fn2HtwU3SeqorZJ/PJ3eeyySUAAAADFqyAZfkp544okrJf2uxjJzgiD4D3dv
    uJuJET13D6a1Vf5TroNqqiP9Np0duyqqXAAAAHFq2Ab/vPPO2xKG4dtV2w23knTK4ODgRVFkQmMrFUb+WdKJNZYpW+Bnm83dGkUmAACA
    uDVsgy9JixYtutfMroig1CWDg4OviaAOGlRpfOREyT5acyHTskym9+4IIgEAACSioRt8SXr88ccvlvTbGssE7n7jihUrjowiExpLsTj8
    Ujd9WbW/n+9P55/4lygyAQAAJKUpzqYPDg7Oc/efS2qvsdRYKpU66uyzz74/ilxI3sax4blhYD+U1FljqbJbeEQ22/fLKHIBAAAkpeGv
    4EvSggULVrn7pyIo1VWpVO64+uqr942gFhI2NvboPmFg31btzb0kX0pzDwAAWkFTNPiStHnz5o9JujeCUit2bnoAAAjeSURBVHu1tbXd
    fvXVV8+OoBYSsnHjyOy2IPVdSX8TQblfprPjHM0BAAAtoWka/PPOO29LuVw+VVIUs8nnpFKpO2jym9OmTaPdXtYdkg6IoNz6ioenMjUH
    AAC0iqZp8CXp3HPP/aOZvUVSpdZaZnZIW1vbT5cvX75/BNEQk3x+6DmVifCHLh0SQbmKm729s7PvzxHUAgAAaAhN1eBL0oIFC75rFsE4
    xG32C4LgRwMDAy+KqB7qaOOGoeenlPqxZHOiqGdmF2az3XdEUQsAAKBRNMUUnadzdxscHPyqpNMiKpl39xMXLlx4V0T1ELFicfhvFdq3
    Je0ZRT2Xbspku081M4+iHgAAQKNouiv4kmRmHgTBfEm/j6hkzsxuHxgYeF1E9RCh0vjIiQrt+4qouZe0eutEcCbNPQAAaEVN2eBL0vz5
    8zea2UmSRiMqOVPSrQMDAx9196b8yUarcXcr5kcvdtM3JO0RUdlhNzt59uzZmyKqBwAA0FCavpFdvnz5C4Mg+B9Juahquvu32tvb337W
    WWcVoqqJXTM2NpZOBRPXmfTGCMsWQwVH53Kz74uwJgAAQENp+gZfkgYGBg6XtFLRXeWVpP81szcuWLDgtxHWxCSUNgwd5G3Bf8v1/AjL
    Pm4enJDunP3jCGsCAAA0nKY9ovNU/f39P9s+PnMiwrLPc/efDgwMnBVhTexEKT9ytqeCuyNu7rcqDE6luQcAAFNBS1zBf9LAwMDfS/qi
    ov/gcnsqleo/++yz10ZcF9s9tn59b7mt8gVJJ0dcOpTrHzKdPV+JuC4AAEBDaokr+E/q7+//spm9S1IYcekTKpXKr1esWPHOiOtCUik/
    fFa5rXK/6tDcu9m5NPcAAGAqaakr+E8aHBx8m7tfJ6k96tru/i0zO6e/v/+RqGtPNWNjj+7Tlkp9Qa56jCfdKtc7aO4BAMBU05INviQN
    Dg4e6+43a9v4y6g9bmafmzFjxqVvf/vbS3Wo39KGhoZ23313e4+5fVhSRx22eFzub8509n6nDrUBAAAaWss2+JI0ODj4Unf/tqSuOm0x
    JOljmUzmmtNPP71Spz1ahrsHpcK6t0t+maTeOm1TMLcT053dP6lTfQAAgIbW0g2+JA0MDLxI0u2Seuq4zX3ufv7ChQtX1nGPplYojL46
    cL/cpUPquM1wynXCzM6e39RxDwAAgIbW8g2+JC1fvnx/M7vFzA6u5z5m9vMwDC8fGhq6acmSJVHf6Nt03D0oFkfeZG7nS3ppnbdb7WYn
    Z7Pda+q8DwAAQEObEg2+JF111VUzp02b9u+STothuzXufqW7DyxatOjxGPZrKO4PTi8V0m+R+WK5Dophy1sqPu3Mzs7OYgx7AQAANLQp
    0+BLkrvbNddcc767XyopFcOW69z9C+5+/aJFix6KYb9EFQqj+5uH75DsHEmzYtiybOYXdWR6PmVmHsN+AAAADW9KNfhPWrFixd+Z2Vcl
    dce47T3ufoO7f2nRokUbYty3rsbHxzMpmzhF8jMkHav43lMb3Oxt2Wz3nTHtBwAA0BSmZIMvSYODg89x9xslHRrz1psl3SrpK7vtttvK
    ZhyzOT4+ngmCieMC11tdfpKk6TFHuLvi4Zs7O/v+HPO+AAAADW/KNviStHz58nYz+4CZXSJpWgIRKpLuM7OVYRiuHBoa+sGSJUvKCeTY
    oW03yw7Pk+w4cztO0lFK5u+rbG6f7siVLjY7YEsC+wMAADS8Kd3gP+maa645LAzDayW9IOEoGyR9393vMbN7wzBclcRxnlJpaM8wTM0L
    FM6TB4e5/BhJe8ad46lc+o0sPCub7bsnyRwAAACNjgZ/uyuvvHL6jBkzLjaz8yW1JZ3nKdZKuk/S7f39/VfVa5Pi+PC7ZXaCpBdL2qde
    +1ShLNOydGbsErO5W5MOAwAA0Oho8J/mmmuuOSQMw+u0rdFtGO5+88KFC99Yr/rF/MjNkk6pV/0qrVbgZ2UyvXcnHQQAAKBZBEkHaDTz
    58//VRiGL5W0SNuOzDSEIAj+UM/67lbX+rvG8m5+YTq78VCaewAAgF1Dg/8MFi1aNNHf37/CzA40s2WSEr+h090frGf9IKhv/UmaMNeK
    oM0PymZ7l3EjLQAAwK6jwd+BBQsWjC9YsODCSqXyQkn/lXCcB+pZ3Dysa/1JWBmEPi/d2bOoo6NnXcJZAAAAmhYN/iScc845D/b3958u
    6RhJP00oRn0b/PZUMkd0TD8N5Edncj2v7ujqXZ1IBgAAgBbCTbZVWL58+SuCIDhP0pskpWLYstjf35+t+yb5kYKkTL33keSSvuVmn81m
    u1fGsB8AAMCUwRX8KixatOjH/f39p5vZQZKu1Lan09ZTXMdn6n0Of6vkNwShvyCT6zmJ5h4AACB6NPg1WLBgwf/29/e/NwiC/d39k6rf
    1J24Gvx6HdPZYG7L2sqpfTO53jM7unrvr9M+AAAAU14jPdCpac2fP39I0gVf+9rXLioUCsdIOtPMTpW0exT1zSymBt8e3HZ6JhJbJN3p
    5tdnMuPf4CFVAAAA8aDBj9Dpp59ekbRS0sprr732vHK5fLKkMyQdqxrudwjDmCbcuD9Q+10Zdo/kN1gq/FI63dcwzxEAAACYKrjJNgaD
    g4PPk/QGdz9B0iskzdiV9WEYHrpo0aJ76xLuKQqFoZeYB/fs0iLXZpl+ZGZ3hNJN2Wz3Q3WKBwAAgEmgwY/ZFVdcsdvMmTNfHgTBce5+
    nKSXaMf/Dh4EQWb+/Pkb651t/fr1HdPaKsWd5JGkNeZaGQa+cmKi7bZZs2bVPRsAAAAmhwY/YcuXL/+bIAiONrOXuPuLJb1Yfzmqcqi/
    v3+vuPIU8yOPSup76i+ZtMql+yS7txyWf9DVtdfauPIAAABg19DgNxh3txUrVuwXBME8SfMkBf39/Yvj2r9UGFkqKQzlq6Tg3kxm9sNm
    FtmdtwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAMAu+H8y
    UlVsdYztpwAAAABJRU5ErkJggg==
  DATA

  WORDMARK_LIGHT = "data:image/png;base64," + (<<~DATA).delete("\n")
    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
  DATA

  MASCOT_D = "data:image/webp;base64," + (<<~DATA).delete("\n")
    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
  DATA

  MASCOT_E = "data:image/webp;base64," + (<<~DATA).delete("\n")
    UklGRnwdAABXRUJQVlA4WAoAAAAQAAAAfwEA/wAAQUxQSH8PAAABDMVt20by/nvnUIq+I0KB2zbKmA9fQYd5HclnsFrTzzPE4eTr0s32
    ivtyjN2bjw+PS7D6U+vVABkirtvvagGDzRiNqyQqCh1TvUiq/mzeOuNXnnS6UO0qwa00X/+fyNVV4oH+//Nt//97JqmxzLbtdS8Nx7Zt
    W51t27Zt23Y1tWO71fH98bif0yZpnsH9kTdPRDhiI8lRavbugIti2ZxmedKNAMm2nWhk/RKQqRhkU8RADPiYREAUYOMRBxngohD4Y72z
    TdXVOTM9PbOnhn9EwKJtJW51gknaZrBLIYDpG/op/R8vsWf/yzDZ+Ms8sccU1OM0TVh/LIVm1PKwZVR15K/b4OTRaAHzXpRd14faNYyA
    b10bJ8Y4YWFNLFa3mULomWsadYw2MDGbOmaeXZzqaUwTIQbR4sh3v8wIhm4KyUNTfsNYhQ4/GLd5vnnwqHnNLrUYtnkkY5NZewhm+cz6
    eM+SZ7QKmI9Ypu4sx9uMfDU6OJlSnHKIyIxuePmsEWdtM0Hj2G3hHMJyhWe6rHkKli5fKahS8cJ5c2UJ9PZUus2/fb981btN3nD4+tOQ
    91Ffv/34/vlj6MuHlw9tWzF5YLPqZXIHeincWXwLt1tw5l2cgSEiZ4xBqjBuIaBL+PbuyqHlozvXKpU90MMN9fSL9j36XsM4A6tiMll7
    Bpb6C0BEpkuIenFlz6KhTSvlVXu6jajKL4wwodkn1mHWXlmIuVPE1LtoY8JuHVwZ3LxCdn+V20fZZZ84WrFYlqYAs1EsLqf58vTclkkd
    /soXqHTbyDw6IuV85gCxGjQx3a+Qq9undvqzQLqB7frnOT2HlMVxxmSy9Ay5/lf4tS8//+Tdmxc2J7w+fe+vHUfNk47BPO2qi35xal1w
    07JZvd0hMsz6cfnlQYeJ89Tw6OvjQwt7V8vn596QfacuULXyEntn3BAbcmbJ4PrFM3i6KeTZZ0x1aX0n81O5KenTvX3T2wflC3A7yHrA
    KV4BgsOZxZD1MWGXlg9rUTGzyn0g3WojA9YBLMiuRtyo+f5gx9gmpTO6BYd6TNGmHOYc4LpBugOYxZE5suSoe9tG1S8q/ENbR6e8dhau
    GyAPgGWUABI+3t8+rFaRdOLm3XfraAUgjlLOIQpL/Hxjdf9qeXyFfNA36+nosa2KVOrK+Pv1scmNCgp3V9dfBUc8VLLiAqjzJsCQJYWd
    md0on7dAKfIAPmDbRLtZFcxaUMQS3h6e3ry4INPpvpvSeg2gdqcVIxbrvqD285npjfOqxEfLOFssTxvj1XeZRFXNbvNyU9dSvoLL7TuL
    EDeextoVNDHOTazVTDNPUB95vH8ZP4HRLSltGy0AEHpmFIILEUdD5MlRVUWVU5X9LjpDckNUm1qnmCOLOTeytEpEDDQwZwVIZUWKnoAP
    a+qohUMOh2xzrYxsVrA8cc5iL/bOLpjanV2TncWxAShtWmWaBHX3RxdTiiTH4zQDxyUwqIRfD/Lxf8qlV1RRCYOGvwEcVr7AydpkQoxa
    VFoQeG5MzfAjWABMYSOzCoES4QwYzQDTX2nkIQBGO+tr7PEE/l6Sg3wCLyE4paXtcjpgcLYK9QT9dE73so0DkJohEtZeRWjLOooJ4Jze
    GboLfIkZ6kU5mW6jnb0xCKXiiap3BDxhPI2GXdaO5XZyU7qhNKCvAPwb4okTPOnuMm4G2Cuship95LeJX4UW6uZASVwfsuvVqy/bL6ok
    ImoRBwA9HIlUyuVLQ+ruxvNPtHMlOkC2juhMgK6jkaktDKlCWIcmOSaYnA1KV6BBUDUg61Hg4UCSF/+z3AzdKH/FAAQLpZuCRTa7yDW9
    SOtOhqfSV2YzQVtUnCJxHzBCP8C7NOnvK44XTwtQPPxOMICNoWp0D11eIBntFJg3MVxdYT7BBRE+J5DZxopAttlAUB6OSz2A4IBV6aVQ
    hPVUGt+/zyvaWE6P4qmggekOhtt9yKWFVpbrCdVtA3Il9KZZ+K+a5O5YiPK+d9K9AapupfAUV5HMzm6K4CH8xVqKdueK+qociFYqv5Z4
    7lUhC4QfHRJRhNj3pSO5jS4osnGAxg9tPBCnVXN9V2LppJHjziCnT7sW9x/cRmsxtMdmDjbm6As+u8TFdRtO3lZeVSKK0lrb90maLBAf
    HLslmB3ch91J5e8YYEyWaTrC36mHcPB1SkrpZzA5B2vtC1WXh1kJRbmG2xTDrClbbsbb259BhJLpNgNGsbn4gyxgoPSipaNsre7bge5d
    xoV4p8DnEUo7rc2s+4SJBQGPeNOZ67HQfI+MD/x2vJPN/PwHkXkB4E+zkbl9fQGtgKTuVKsgFFoqPj4DXNinYmTyNpzbK3MBpaiG/Jv0
    ogux1eR4QsTwcbxcp9NlKZr1ug1Y01RWvUNa6P/UJvcGjrZVdEPXSUb1K2KMYuUfrJpUQEkNeUiRoVTie0JL41wFui0Y4FQqyf6EZQPH
    NeoH9QAImU8lVX9uEK+xet1ek3GZzCpwhNBLvyurO0AnS21JdWOfjAZ6ZU8QbYJLiHzje9KGPcA2hgtopqQhi4gkzxurGQjqMLrBZUZp
    XWuYSyRVoy0tRpv3aQfQkllE0k5n1SbFpcPYJESGDWXMJPKQMQyq6Dby3BE+QXYbGCpyPdajFbQtshdADab+NBJw0QrrvqjaTddC7hsq
    yPWWQ9OIr5NJwwepILEWjVSOZi5N6xn7UVFu+18FEY0O2ujA3sUFG6olUHN9Ah5RQG4jSCqYxO3AxrkkAOJlxCt5/UDRcYhiAwJleXmo
    zLAA3pbZKSwZZ/qdRwI7OFNH+A6HPWms8f7KmaCmdjCulEik1DduQ2acKOATaWx2WS2e21LgLAigJ42rNgabCpzFAE+uRyODmC0iCr6V
    pZE5rn0klBTUEGUkOxSUdPUnKTfRd2ZdBhKvBNqe4iDF+Byn8FplbFEpaEn0GSkZ75HBtXk73QEyTp4HpyCj7Uf+kDRKGwgM3Q8huraS
    gsQRVr+lVZZJn2d3HLI68pggGqkZ51qgRaJJBobkpbG/47YaRtEGD+o7EF7yp5GhRnChLI/auzoKcjO4UUFht7sKaRwASSloARLNHCFR
    tYqY7lqIg73yma4Zie8ViqU2Q3di3LmRL7oiifsVqk2MNlABLq+8yUlkf1u7HA5uaMzhwlkiB4f23G8HgHXLE66SiOSgXWpdED0Q3wAq
    NTs6goJaILYakficFBU8JC+VOi6cFhV4xs/Nhy+VqHxzSlQY+1KJ93ExwVh8TTKV2DzokDbHFCZEeGg+Mvub/pqBF07pG37ch0qef8XB
    fkTV7gA7w+ZIZMoXZOt0YeeX9F3o5LMnVmc4c0cpPysRquDX7/U2C/mXSjYtH3/FJ1no5KMf0JRoMHs/dqgI1XHqfQPT1JTqTQZQquXR
    t/0Dvx0PyeP+olSp3O0iSnjju1wSoTLcZn+fdvOjLqXUShAL3LzF61E/Qsn1mgOlZc0yH/tnEKU7NiLFVY+ythoAhlD6to3GUQB3Bi4l
    dci3RxwkwR2JfqMnxA56OJlBTQ4JwJ2xQaWgVLHxSHtVRGdkx3u1AVG+BWfQOubnGgZ2agigoNuQkU294fkgg7GbRKpU+GSfvLtb9QV4
    Qk1aUS5gduh6CwVJ2K3jefxYSKJVir1hJnClYSIVn2lyPDfI1Ri4Z6JV0B1Bu3bIk+NOFbUqBwVsB5NrjdLc/8FUcjVukgrfZUAytA01
    dqBL3SY5EzwI5VT0ryu9p+AMFZzE/UHXEbIUL4h3AoNycEZcQ1y7i1tl/FCAYKWbJI8JyVQ0QdMpaMaa4l01xSvJe2qCgw2agzTBlgeI
    1kDRq3eUjNHnO0RzDWwikwZLZZ2olubh6DBQZbuknCqowthJIluq3UYHlTDUklfpxAa87vLYvyW6pdBOLdLSpV/4t8uJeh5G5JcIF/+e
    LxmzV0EoekjWzgn+UjNKiSE114l0KbYl2aaaALHZJ0YEWgKsrACMAOAW6rUA9u9034R2zL7r4ymnO1qixqEAAA+WyJfcwx4YkIE8C8Nm
    v0xABszQNheC9umD72q4a3WJg2INde0wsB/lBDHvm87nEpG7Uqq7Aden+UthaEKevsn2KIbcNSmKfa57nvaRhCGeZYPvJiFyGliC6coK
    SSiSqfaUa7GI4NRTgAK65bJGSKIRdY15DxMYMnDWrFiwFIq2qZAmYVV/wolII6K9rQIyutnRb2VFNRuWUt3WPY4xITpjSQTL1p95pavU
    OnOVftuf/QbLOUi6dgldIu7Ho16CmxBX9hrjToQmmu9ymB8ItL6DCRdJ4hOffLVHbH8QY0KLgOg45FmOLoV9ydRXlJMhzRzUe+Xl73/F
    4yWZU9yLjCTUlAQqrwvUHbX19qckSL2NXU9t9Uq4Ajylyq9gRZm+eOMJBx5/TWaW0WLXdIKWC+CVACFPSNozS+mGozdfDtcgus6piENE
    i0KHqQKfEbYyoGCj4C03P8QZERGd3iMM3QhLWGQF8dir+veDKwLz/9lx0tZb4XFGbpk+AWdKlSAHgMm4QCUkTP/76pTqAjV7zz/65HOC
    WeTY0S3NaGtHFWB38onJZytTQq8sxWoPmLfvVmiMEe0RIB2F8Yq30eeGIvyzIPS9xUOdJ6jzpPVnn0fG6fDhcOfxec8iWp9MdVn+CcBM
    z5dPLel3YY37gcIna9G/mg9fsu/my6h4nYlx5JxbO9aUKg6KKFj56TDthZoCcFZyqfjzWTzU2UpWbzdk+sZj90KiYpJ0RuCcW7pFO9mz
    DZg9OGruDsxI/LnXFU0bW90fr2HlMRVeGXOXCKrdru+oWcvX7zx9+9nbiMhv0XEJSXoTyrNpSIFztBQOhqTorx+enF/Rlv55J0khKmDV
    71Xprc6aM2+xspX/rlG7ea8rKS/Smlw7s27R+uTE31GhLx9dOr579YxRvdvVrlSyQBY/0Ybr3hdj0fLXKGcdfi+JcUvHxY2apMSfn8Je
    Xj95ZO/qmcFD2tetXrVYrqwZ/TxVgvqLpGQQ4UivleaLj1+/e+fyqQPrZk/s37pezUpF82RT+3h6KNySP9HF0ger+vtavNNnyhjgk4ZF
    uxn/N4RZ+jf6VXlmTqaoi0jTgGa5b+6j0VkmQ0KcMlFx2/HUpvQXxBVVZNoL1z8Y9/fzYRlVs9kWh4zYZOVyrY+nUS5MMBMwurU/D1/e
    03U//SVpfH2mNowbpgWkHCpPG0VZIxteiccd9Jf5qwrO0QxGDNN9KPFzh30JelYSaEyziFed4/2ZwGyG53RiwZNVE88Gmho3+7vi6++c
    PzZ//sPqi7W1mvJv5uog45/9GXh6/ot/1U8SAFZQOCDWDQAA8E8AnQEqgAEAAT5RJo9GI6IhISRSOShwCglnbuFwDu58Kau8v+/8/RmQ
    /8rbmHeCr5CXgGY/ZD/3fq95cD1qf2P/seqb9wPWc6LPqhPQA6Zj/Cemd/Zsx66yNez/nuLn4e6gX4d/Nv81wwWXeLnS9aAHinfSvpj+
    mfYS/XUXChUu+HZZUWxyKi2ORUWx0B2y+2Ojf2QeS0KltoC2P/76Fda9fPMajEZgKgArQEubvh2WVFpJmCPGYN3SWF5sH3ik8wDTP/4U
    EC40yBH8pJ8iMplQlkDcoiEIqGPEnMmdH8IvLYqLY5FRP8L99twCkq6oAfEVnpa9Et3c1kK+JVE6gwo9qfQhGKNW4GLY5FRQAxsZHRZD
    cASZ2h6NHO4GcA8KOphrfZex6VmWzpQQbCrKi2NyTqgvvNoBVUT87YvJuhJIXovb3DiyI8Xz2rrrwGxsQYImNW8loL/DuKzi6UmIhjko
    e9jcYUKXVsp7DkwfTWFhbdFWEIPbvoNITGfG5skhpuSQKszaNbbdwhol8cHj5uzmYhSdv9+y2S9VDlRybwt9AtBicBIt6H9TI75Nu5lj
    ck3SNWH618EntTN9qjV4y6Idwm2DCsPt1lwwefM4MjU0t3q0Lidm6TMD8NGbtfH21g+Tmju3pDOPCpd8UJsIs8Y/YNdpGSCStbOqaD7J
    B46J8vorZlKvd6bo6l4uXK0DhbXv0X2hUepVhQjsw9TMpNhTE1JaPRXPBBabRfRUgHCpHL6ENaEr6ETXDU/ZQ7MAXOwq6fop+7xNRm4D
    b98aYm6b3r+Ct4wnhanXuLO5v7Mn00QOG+Qvhe+39kHsB808cJly0taIrEVOqFS74dmS1Sfd9xKeqdwgAP7/jd4AAAAAIKIB2WIk5cy1
    sckDu22p94TXHQXlOhOTX3SHW3WPgVBh+ZS82Byg/MYBHFn/f/x3MJZvIBLV2lTob+TsKvbVzMFJiUitY4xGru6/xQr8NMKuihmbj0Ug
    AuZPDbOlwEI3pG+uaFUXayofRPzIIBlc66db2qtRPffQ2VoQzd69mtN6SSs1VH51ThpYkX/7WeWbPuiLD3IIblndwtponoZNo+km+Kvn
    SrKWWDEbg2WSkwIh1/HR2yJ8wAAAGG2dXN8t0pMV19b36bihHsiLA9zMdplAOsf6NcoWbUA8gZHbEaotWjwbVzF3euh7L/ZprdJTvX+k
    k2M33TGfko8squyTaTq29coR45p2Kcu0xcAzicIi9q+OknqV2SGQhUqP3YXeiknEH4Ptm8fYKEj8OLsH7IqJG1ABplnioosvnBiUd35/
    FoTjL1C3D3R9cHA9rrsMJKRKM0nzHpk03MStRrPmm1hFrkwD6sp1OkTaYKTN1NQbLlh138TITbarvIjaWF3M4lqb1a4zwcMlEt/eAV+0
    Wox7J5Veap46+r+n69kfEKFnug00r36Y/Bl+K8LpA+BeYAHQdS1vUY+XiUXj21IkRGXh1aBcIm+vdqRkhdxepXDhdg2mgjPMCLVcG7fc
    e603OgAs2gl9/ICwIKF8Anmhk8XSK97z2tlh4FeMWnri5qC1AImhkl/PDngB9K0G6KOarUXhe0kR2IHxeaKJUzPHmQHqbwh1oEDt4Tzz
    gMmEpfj8fd0jC9Gi7LKh377yGts1mgjbctf3ONvg7E6tE2TCAXBfqABmQ8YF0DJ0zwWJx+oJU1Xv/GmlQdNVby5TpyUxy+8VhOgH/3xV
    0sJSLODGnej9AJi8ipIzvbMblKD8MKnqLNUuleULjK3HnTBpLWfjbY7JADjyywPeR/xtrwtasPhIVzFsPtjgX1MB8Zn/bLydKPwQ8c9B
    s1EOj8opFd94oXHWczFsxybPi4nuxPzcD4fOhnU0/7ZTTg3cwvC1DMkGAyWH26FPFunsIaax49xTSQUmrf64HkzdQM+3Z60tyLQIL8Tv
    87QIbX0ejzluUmXd9XdARP0OapkV/QHt3s8WtsbnMBw3DMHLFblBbChSQIroA//JP0egc6v0DtIwgToWrUCRtD/7od+AK0GZRmRUQ4Cm
    uud7LcCs/2tKis5VW/GIj5cGlvMC1mkzllt7aQvGYbsN2w0/obMU/nrF8n+MiFffFjDZIULv015X2xkf+5v4ab4WSTt1h5i30D/rqF7H
    +eqGVOFUzDB/DgyNsY2FEDdFxzqbYshVj5y4+fM9/zGukHu/bv6FUIttjc0WJHnn3si0tyaSccLZiEIp0xlVcZKelVWRjp98RoxchOs/
    o9ewrNkm6TxY2qySDxZ+IJELpquEvm96/wV+wkG5N7zkcHl/iU3J10J47cfWLRpD/ON2NOBU8TSe/Z9c2dSQF6EGlOgwjRHLU/C62DIB
    FVZVHxS5Dkp96piXDAUj/JToAV6D7t8Za1ZFTWSGjvRTVMgFdNze5nAwHoaqmjmuZp8fRBqzR4Lanuy36ZvhycKuM24l+sXqr/04kraN
    RjqXaQKfynaS9ABiPEYfBR4iI8VjtZG9Y5rXxGjwpISs/NwXXvOapZzZhmlKSQ8wW7y74i1E2ED5eW8cx+lbc4Mr/vuRkNymXTP66WF+
    m/CW7IqgmZ/fCQcyj9DeMT3s7S+qiXEgWuvREo/v6XZPLEl+ImXFmU07269m7fC378Mj+uohuEAN2WOgATjlJEFcufRzt6tj3mLYlx8W
    S5B60gPOtBGn/RIvbUnPpmkwfwHIW0oZ3sG4aWABZ07bjSRNx3+N4I9UrTK/pXOCqJhWOZe0lXWR3yyFZ2+8LsCn3LIKeUGYzkx5P42e
    M92nbMz6GT2L9K4zT07e0v/6vefsE/f/uGTAuB4syNhGVdDj74GXPzfF1kcHuwiXSmQ6qn6L2TmW6Gc5cTxgq4YK32CeQen/HcnqVcvI
    GzExJ/A2OjHfGfYs51pY3BbTq8OK626yrO3dZq/6v1g8jOT+lOmPIO7DgGnBvVY+rl1fjfeOYfrHdb+hj+ad083C73+5Pd4F0pWqH5d0
    ILSfqz2DbT2i7Frxj8Y1E17gena37/yzVZzj/3onoyfHfFac/M8ZFNCeeJ0fhN+fEAYzWcfnwWj2wDvOTYzdrJYuhOzTh3esbHKgogCS
    FAXJGDyjL5l3xcZtYRV8MHMSXpp1IC26VTaiYo0lC+eoG4B7lKHNMnxvztGBsY63B0LXmoz3V09sED81rlPkoV/QH3CA4bhMPmJBwwmJ
    NOjxNCw5lBL0gN5bKfhJ+eQkgqgu827CQRGVIKgdzOF9rQ3Nqs7ykirz285kEJakp5lAabsW67gmVYkoB3j4kNCTtb8k6vyyTHjkHroN
    9Lhom95JNzBHQuMwo5mXegSo5i+5S8WD1jzRG/wNlgAz2ptd9kKNsqtRit+9vKy517+y2K538XBJhJ4OqIiIPcBuQt7aJCmNwsamcE5z
    JsXJQEurySax24Pj/5YTh9/mTitF1I53WYlIz8EuiJd3xdxan/zO6THVlrMVrGjCSahd2dsO3qExTyy2vTvd8nXudtKs0u0G539HQXNd
    oc/Oknx6/+WpE+ttzeO0Y7WTsLBShFAfA7IdLV08jaTsy5MUuHBVEZ2+Hn8p8koLeG1PaO5F5YgnZYvwuP9plgVP3SkTgI9u7KyI0zFk
    kNywDaCZ411s7inhDfebs7lGemh46SemnI6bXUrVzMh/z0GpncjTdqKUetG2oxGH5/DVkvfBjZatfqx3uwUeYYgC/hO1fEvmOCQ9VwQm
    P2N0Aa41783coPpu/jn4QzAnJYJyEyVZ0ZCXYkJIanMJNBolQAiLsIAa9Dy2GD01hEzebsBlAhXg/o2wOyMI3piiihOqMsHTUtGDofT/
    5/jcqhM+VDxghzL2xPhANmd5p2LBXhT/cE4rp0bnmeYuhP27w3BbFoKtcAG6tPV5hhQf3I43OdsnufIzrlOhicDhd3vf6m7BdJjXfqUe
    0Fqt7wSMhIUuiZ9fCsVo8txT/ubq8y5cuosDzcL9VlXgPow68o1so95EVPXvIlp4KB1QXMT4qifML4Y5jXV6ZNPiHQtZJlw6dqplGz4J
    Wp6wgu6Hfu+gqs5tGpf5Ps0gEYPVWYxL59yVoD6UXF5liAK27X6+/xvcjEZsh0126ehAtGvmQyDz4n07Ll8jVgFP3WnN1IrDrmVAYPah
    KXoM9SfrUdHL2gveTt0RCn08jDKj8Ozw8ATY9FdY+8lgKDyhr+0BUIRYY8Gr3HYYtJElWz7D5S5nhwvLqTnCS+o9XWa2yG3RnrCYovXQ
    rJMUB5pTTjcYooRFr6iVdTUqLTAY2g2jVj41shZ0okXPWjxfKCuMfv/2yBmc76lRvenyEltegudFMlCZdQZqx5WFpHa0fSdANHJShcU1
    V/ewKvXxU0R75YXDj+t/XJlPUPLdW9Zdv57ESKSOQjMo+bCLUkk5KVze3PXz7+cLCfdnY7uhGAw4o5vkjgJgt35mGkvM+gAhX666YkXw
    MIERFgFJhD/3R3SOFfSz2b0XgAMkdPrcyA0323J+j94xVs7AoP/qsL+GHCGNCkQXwK6gcBW4GYhxVwAAGXVFXpIB8yEpKPBp2mbrZ/Bz
    fpd/nzpPOJKbBw7quaXTy1H1rP/vXIj0Hzxt4lj4ZqpN+A6HNGw4qN1vj9+fhGSOcPGPsfVdEy8N8Cl2DIEDci+Fdpiq/ygh+zOMa5/4
    a0wXGqqyFbnaK65B/nMj4YGLYxFOeaPgcAAf6BEx4ssI2KhRYyyogm+inwrsl8rigMgAAABccM6ULwH2riiw0zKQAAA=
  DATA

  MASCOT_F = "data:image/webp;base64," + (<<~DATA).delete("\n")
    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
  DATA

end
