# frozen_string_literal: true

require_relative "agent_ledger"

module TnextCatalogViews
  ICONS = {
    copy: '<path d="M8 8h12v12H8z M16 4H4v12"></path>',

    # Lucide (https://lucide.dev/icons/). See app/lucide_license.rb.
    chevron_left: '<path d="m15 18-6-6 6-6" />',
    chevron_right: '<path d="m9 18 6-6-6-6" />',
    refresh_cw: '<path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8" /><path d="M21 3v5h-5" /><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16" /><path d="M8 16H3v5" />',
    bot: '<path d="M12 8V4H8" /><rect width="16" height="12" x="4" y="8" rx="2" /><path d="M2 14h2" /><path d="M20 14h2" /><path d="M15 13v2" /><path d="M9 13v2" />',
    folder: '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z" />',
    archive: '<rect width="20" height="5" x="2" y="3" rx="1" /><path d="M4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8" /><path d="M10 12h4" />',
    search: '<path d="m21 21-4.34-4.34" /><circle cx="11" cy="11" r="8" />',
    arrow_down_a_z: '<path d="m3 16 4 4 4-4" /><path d="M7 20V4" /><path d="M20 8h-5" /><path d="M15 10V6.5a2.5 2.5 0 0 1 5 0V10" /><path d="M15 14h5l-5 6h5" />',
    arrow_down_z_a: '<path d="m3 16 4 4 4-4" /><path d="M7 4v16" /><path d="M15 4h5l-5 6h5" /><path d="M15 20v-3.5a2.5 2.5 0 0 1 5 0V20" /><path d="M20 18h-5" />',
    arrow_down_wide_narrow: '<path d="m3 16 4 4 4-4" /><path d="M7 20V4" /><path d="M11 4h10" /><path d="M11 8h7" /><path d="M11 12h4" />',
    arrow_up_wide_narrow: '<path d="m3 8 4-4 4 4" /><path d="M7 4v16" /><path d="M11 12h10" /><path d="M11 16h7" /><path d="M11 20h4" />',
    list_checks: '<path d="M13 5h8" /><path d="M13 12h8" /><path d="M13 19h8" /><path d="m3 17 2 2 4-4" /><path d="m3 7 2 2 4-4" />',
    list_filter: '<path d="M2 5h20" /><path d="M6 12h12" /><path d="M9 19h6" />',
  }.freeze

  SORT_ICONS = %i[
    list_filter arrow_down_a_z arrow_down_z_a arrow_down_wide_narrow arrow_up_wide_narrow
    arrow_down_a_z arrow_down_z_a
  ].freeze

  def self.sort_choices
    TnextAgentLedger::SORTS.each_with_index.map do |(value, label), index|
      %(<label><input type="radio" name="agent-sort" value="#{value}">
        #{icon(SORT_ICONS[index])}<span>#{label}<small>Current sort</small></span></label>)
    end.join
  end

  def self.icon(name)
    %(<svg class="icon" aria-hidden="true" viewBox="0 0 24 24">#{ICONS.fetch(name)}</svg>)
  end

  def self.catalog
    <<~HTML
      <section id="catalog" aria-label="Managed agents" hidden>
        <div class="catalog-tabs" role="group" aria-label="Browse">
          <button type="button" data-catalog-tab="agents" aria-pressed="true">#{icon(:bot)}Agents</button>
          <button type="button" data-catalog-tab="projects" aria-pressed="false">#{icon(:folder)}Projects</button>
          <button type="button" data-catalog-tab="archived" aria-pressed="false">#{icon(:archive)}Archived</button>
        </div>
        <div class="project-toolbar">
          <label class="project-filter">
            #{icon(:search)}
            <input type="search" id="filter" placeholder="Search agents" aria-label="Search agents and projects" aria-describedby="results">
          </label>
          <details class="project-sort">
            <summary aria-label="Sort agents" title="Sort agents">
              #{icon(SORT_ICONS.first)}
            </summary>
            <div class="catalog-toolbar-menu">
              <fieldset>
                <legend class="sr-only">Sort agents</legend>
                #{sort_choices}
              </fieldset>
            </div>
          </details>
          <button type="button" id="agent-select-toggle" aria-label="Select agents" title="Select agents"
                  aria-pressed="false" aria-controls="agent-catalog-actions">#{icon(:list_checks)}</button>
          <select id="catalog-server" aria-label="Filter by server" hidden><option value="">All servers</option></select>
        </div>
        <p id="results" role="status"></p>
        <nav class="archive-pages" aria-label="Archived agents" hidden>
          <button type="button" data-page="previous">#{icon(:chevron_left)}Previous</button>
          <button type="button" data-page="next">Next#{icon(:chevron_right)}</button>
          <button type="button" data-page="refresh">#{icon(:refresh_cw)}Refresh</button>
        </nav>
        #{TnextAgentLifecycleViews::CATALOG_CONTROLS}
        <p id="agent-bulk-result" role="status"></p>
        <div id="catalog-results"></div>
      </section>
    HTML
  end

  def self.server_options(servers)
    options = (servers.length < 2 ? [] : servers).map do |server|
      %(<option value="#{TnextResultHTML.escape(server['key'])}">#{TnextResultHTML.escape(server['name'])}</option>)
    end
    { "html" => '<option value="">All servers</option>' + options.join, "visible" => servers.length >= 2 }
  end

  def self.project_overview(project)
    health = project["server_status"]
    status = health && health != "online" ? health : project.fetch("status", "configured")
    status = status.to_s.tr("_-", " ").squeeze(" ")
    count = project["agent_count"].to_i
    activity = []
    running = project["running_agent_count"].to_i
    unread = project["unread_agent_count"].to_i
    activity << "#{running} running" if running.positive?
    activity << "#{unread} unread" if unread.positive?
    template_names = Array(project["agent_template_summaries"]).filter_map do |entry|
      name = entry["name"] if entry.is_a?(Hash)
      name if name.is_a?(String) && !name.empty?
    end
    template_names = ["Default"] if project["server_local"] && !project.key?("agent_template_summaries")
    {
      "status" => status[0].to_s.upcase + status[1..].to_s,
      "path" => project["path"],
      "count" => "#{count} #{count == 1 ? 'agent' : 'agents'} on this project",
      "activity" => activity.join(" / "),
      "server_name" => project["server_name"] || "Host",
      "server_health" => TnextServerViews.health(health || "online"),
      "templates" => template_names.join(", "),
      "subtitle" => "#{project['server_name'] || 'Host'} / #{project['group'] || 'ungrouped'} / key #{project['resource_key'] || project['key']}"
    }
  end

  def self.copyable_project_field(label, id)
    <<~HTML
      <dt>#{label}</dt>
      <dd>
        <span id="#{id}"></span>
        <button type="button" data-project-detail-copy="#{id}" aria-label="Copy #{label}" title="Copy #{label}" disabled>
          #{icon(:copy)}
        </button>
      </dd>
    HTML
  end

  def self.project
    <<~HTML
      <section id="project-details" aria-label="Project overview" hidden>
        <div class="catalog-project-overview">
          <div class="catalog-project-host">
            <span id="project-host-icon" class="catalog-project-chip" title="Host">#{TnextServerIcons.draw("home")}</span>
            <span id="project-server-health" class="catalog-project-chip"></span>
          </div>
          <div class="project-summary-row">
            <span class="project-mark catalog-project-configured">#{TnextCatalogIcons.draw(:folder)}</span>
            <div><strong id="project-status"></strong><p id="project-path"></p></div>
            <span id="project-status-chip" class="catalog-project-chip catalog-project-configured"></span>
          </div>
          <div id="project-metadata"></div>
        </div>
        <p id="project-metadata-status" role="status"></p>
        <section class="catalog-project-managed" aria-label="Managed agents">
          <div class="catalog-project-managed-heading">
            <div>
              <strong>Managed agents</strong>
              <p id="project-agent-count"></p>
              <p id="project-agent-activity" class="sr-only" hidden></p>
            </div>
            <a id="project-new-agent" class="task-project-action">#{TnextCatalogIcons.draw(:plus)} New agent</a>
          </div>
          <div id="project-agents"></div>
        </section>
        <details class="catalog-project-templates">
          <summary>Templates and workspace</summary>
          <dl>
            #{copyable_project_field("Templates", "project-template-names")}
            #{copyable_project_field("Path", "project-template-path")}
          </dl>
          <p id="project-detail-copy-status" role="status"></p>
        </details>
      </section>
    HTML
  end

  STYLE = <<~CSS
    #catalog #catalog-results > ul + ul { margin-top: 12px; }
    .catalog-agent-list { list-style: none; padding: 0; margin: 0; }
    .catalog-agent { border: 1px solid var(--subtle-border); border-radius: 8px; background: var(--panel); }
    .catalog-agent + .catalog-agent { margin-top: 6px; }
    .catalog-agent a { display: flex; gap: 10px; justify-content: space-between; align-items: center; min-height: 48px; padding: 8px 12px; color: var(--ink); text-decoration: none; overflow-wrap: anywhere; }
    .catalog-agent a:hover { background: var(--selected); }
    .catalog-agent-name, .catalog-agent-state { display: grid; gap: 3px; }
    .catalog-agent-name small, .catalog-agent-state { color: var(--muted); font-size: 12px; }
    .catalog-agent-state { flex: 0 0 auto; text-align: right; }
    .catalog-unread { color: var(--accent); font-weight: 700; }
    .catalog-project > .catalog-agent-list { margin: 0 12px 12px; }
    .catalog-now-section + .catalog-now-section { margin-top: 18px; }
    .catalog-now-section h2 { font-size: 15px; margin: 0 0 8px; }
    .catalog-pending { color: var(--muted); }
    :is(#catalog, #project-details) {
      --catalog-raised: color-mix(in srgb, var(--muted) 18%, var(--panel));
      --catalog-success: #50fa7b;
      --catalog-warning: #ffb86c;
      --catalog-danger: #ff5555;
      --catalog-info: #8be9fd;
    }
    :root[data-appearance="light"] :is(#catalog, #project-details) {
      --catalog-success: #3b672c;
      --catalog-warning: #834316;
      --catalog-danger: #992d40;
      --catalog-info: #245779;
    }
    #catalog { display: grid; gap: 12px; align-content: start; min-width: 0; }
    #catalog .catalog-tabs, #catalog #agent-catalog-actions:not([hidden]) { display: flex; flex-wrap: wrap; gap: 6px; align-items: center; }
    #catalog .catalog-tabs button, #catalog #agent-catalog-actions button, #catalog .project-toolbar button {
      min-height: 44px; padding: 0 12px; border: 1px solid var(--border); border-radius: 8px;
      background: var(--panel); color: var(--ink); cursor: pointer; font: inherit;
    }
    #catalog :is(.catalog-tabs, .project-toolbar) button[aria-pressed="true"] { background: var(--selected); border-color: var(--accent); }
    #catalog #agent-catalog-actions { position: sticky; top: 0; z-index: 5; background: var(--canvas); }
    #catalog #agent-selection { margin: 0; font-weight: 700; }

    #catalog .catalog-row-menu { position: relative; grid-column: 3; }
    #catalog .catalog-row-menu summary { display: grid; place-items: center; width: 44px; height: 44px; cursor: pointer; list-style: none; }
    #catalog .catalog-row-menu summary::-webkit-details-marker { display: none; }
    #catalog .catalog-row-menu .icon { width: 18px; height: 18px; stroke-width: 3; }
    #catalog .catalog-row-menu[open] { z-index: 6; }
    #catalog .catalog-row-menu[open] > summary { background: var(--catalog-raised); color: var(--ink); border-radius: 8px; }
    #catalog .catalog-row-menu > div { position: absolute; right: 0; top: 100%; z-index: 6; width: 170px;
      border: 1px solid var(--border); background: var(--panel); border-radius: 8px; box-shadow: var(--shadow); }
    #catalog .catalog-row-menu.above > div { top: auto; bottom: 100%; }
    #catalog .catalog-row-menu a { display: flex; align-items: center; padding: 0 12px; min-height: 44px; color: var(--ink); text-decoration: none; }
    @media (hover: hover) and (pointer: fine) {
      #catalog .catalog-row-menu :is(a, summary):hover { background: var(--selected); }
    }
    #catalog :is(.catalog-tabs, #agent-catalog-actions, .project-toolbar) button:active { transform: scale(.97); }
    #catalog .catalog-row-menu :focus-visible { outline: 2px solid var(--accent); outline-offset: -2px; }
    #catalog .project-toolbar {
      --toolbar-gap: 8px;
      display: flex; flex-wrap: wrap; align-items: center; gap: var(--toolbar-gap); padding-block: 8px; min-width: 0;
    }
    #catalog .project-filter { position: relative; display: flex; align-items: center; gap: 8px; flex: 1;
      min-width: 0; padding: 0 12px; min-height: 44px; border: 1px solid var(--border); border-radius: 8px;
      background: var(--canvas); color: var(--muted); }
    #catalog .project-filter .icon { width: 16px; height: 16px; flex: none; }
    #catalog .project-filter:focus-within { outline: 2px solid var(--accent); outline-offset: 2px; }
    #catalog #filter { width: 100%; min-width: 0; height: 42px; padding: 0; border: 0; border-radius: 0;
      outline: 0; background: transparent; color: var(--ink); font: inherit; }
    #catalog #filter::placeholder { color: var(--muted); opacity: .78; }
    #catalog-server { min-height: 44px; max-width: 220px; }
    #catalog .project-sort { position: relative; }
    #catalog .project-sort > summary {
      display: grid; place-items: center; width: 44px; height: 44px;
      list-style: none; border: 1px solid var(--border); border-radius: 8px; cursor: pointer;
      background: var(--panel); color: var(--ink);
    }
    #catalog .project-sort > summary::-webkit-details-marker { display: none; }
    #catalog #agent-select-toggle { display: grid; place-items: center; width: 44px; padding: 0; }
    #catalog:not([data-catalog-selectable], [data-selecting]) #agent-select-toggle { display: none; }
    #catalog :is(.project-sort > summary, #agent-select-toggle) .icon { width: 20px; height: 20px; }
    #catalog #agent-select-toggle[aria-pressed="false"]:hover,
    #catalog .project-sort:is([open], :hover) > summary { background: var(--catalog-raised); }
    #catalog .catalog-toolbar-menu {
      position: absolute; z-index: 12; top: calc(100% + 6px); right: 0; display: grid; gap: 2px;
      width: min(230px, calc(100vw - 24px)); padding: 4px; border: 1px solid var(--border);
      border-radius: 8px; background: var(--panel); box-shadow: var(--shadow);
    }
    #catalog:is([data-catalog-selectable], [data-selecting]) .project-sort .catalog-toolbar-menu {
      right: calc(-44px - var(--toolbar-gap));
    }
    #catalog .catalog-toolbar-menu label[hidden] { display: none; }
    #catalog .catalog-toolbar-menu fieldset { display: grid; gap: 2px; min-width: 0; border: 0; margin: 0; padding: 0; }
    #catalog .catalog-toolbar-menu label {
      position: relative; display: flex; align-items: center; gap: 8px; min-height: 44px; padding: 0 9px;
      border: 0; border-radius: 6px; background: transparent; color: var(--ink); text-align: left; cursor: pointer;
    }
    #catalog .catalog-toolbar-menu label:hover, #catalog #agent-catalog-actions button:hover,
    #catalog .catalog-toolbar-menu label:has(:checked) { background: var(--catalog-raised); }
    #catalog .catalog-toolbar-menu label:has(:focus-visible) { outline: 2px solid var(--accent); outline-offset: -2px; }
    #catalog .catalog-toolbar-menu input { appearance: none; position: absolute; inset: 0; margin: 0; opacity: 0; cursor: pointer; }
    #catalog .catalog-toolbar-menu label .icon { width: 14px; height: 14px; color: var(--accent); visibility: hidden; }
    #catalog .catalog-toolbar-menu label:has(:checked) .icon { visibility: visible; }
    #catalog .catalog-toolbar-menu label small { display: none; }
    #catalog #results { margin: -4px 0 0; color: var(--muted); font-size: 12px; line-height: 18px; }
    #catalog #agent-bulk-result:empty { display: none; }
    #catalog #projects { margin: 0; padding: 0; list-style: none; display: grid;
      grid-template-columns: repeat(auto-fill, minmax(min(100%, 305px), 1fr)); gap: 10px; align-items: start; }
    @media (max-width: 640px) { #catalog #projects { grid-template-columns: minmax(0, 1fr); } }
    #catalog .catalog-agent-grid { display: grid; list-style: none; grid-template-columns: minmax(0, 1fr); gap: 12px; min-width: 0; }
    #catalog-results > .catalog-agent-grid { padding: 12px; border: 1px solid var(--border); border-radius: 8px;
      background: var(--panel); box-shadow: 0 14px 42px rgb(0 0 0 / 14%); }
    #catalog .catalog-project { min-width: 0; border: 1px solid var(--border); border-radius: 10px; background: var(--panel); }
    #catalog .catalog-project-heading { display: flex; align-items: center; gap: 6px; padding: 3px 3px 3px 12px; min-height: 52px; }
    #catalog .catalog-project-heading .catalog-owner { display: inline-flex; flex-wrap: nowrap; max-width: 35%; overflow: hidden; }
    #catalog .catalog-project-count { font-size: 12px; color: var(--muted); }
    #catalog .catalog-project-link { display: flex; align-items: center; gap: .45em; min-width: 0; flex: 1; min-height: 44px;
      color: var(--ink); font-size: 13px; font-weight: 700; text-decoration: none; overflow-wrap: anywhere; }
    #catalog .catalog-project-link > span { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    #catalog .catalog-project-link .icon { width: 13px; height: 13px; flex: none; }
    #catalog .catalog-project-link:hover { text-decoration: underline; }
    #catalog .catalog-project-create { display: grid; place-items: center; width: 44px; flex: none; min-height: 44px;
      border-radius: 8px; color: var(--accent); }
    #catalog .catalog-project-create .icon { width: 20px; height: 20px; }
    #catalog .catalog-project-create:hover { background: var(--selected); }
    #catalog .catalog-project > .catalog-agent-list { margin: 0; grid-template-columns: minmax(0, 1fr); gap: 0; }
    #catalog .catalog-project .catalog-agent { border: 0; border-top: 1px solid var(--border); border-radius: 0; background: transparent; }
    :is(#catalog, #project-details) .catalog-agent { margin: 0; border-color: var(--border); min-width: 0; }
    :is(#catalog, #project-details) .catalog-agent > a {
      display: grid; grid-template-columns: 42px minmax(0, 1fr); align-items: center; gap: 10px; min-height: 58px;
      padding: 7px 10px 7px 12px; border-radius: inherit; text-align: left; }
    :is(#catalog, #project-details) .catalog-agent-name { gap: 2px; min-width: 0; padding-inline-end: 10px; }
    :is(#catalog, #project-details) .catalog-agent-name strong { font-size: 16px; font-weight: 700; line-height: 1.4; }
    :is(#catalog, #project-details) .catalog-agent-name strong > span { color: var(--muted); font-size: 13px; }
    :is(#catalog, #project-details) .catalog-agent-name small { display: block; color: var(--muted);
      font-size: 13px; line-height: 19.6px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .catalog-harness { display: inline; }
    .catalog-harness img { margin-right: 4px; vertical-align: -2px; }
    :root[data-appearance="light"] .catalog-harness img { filter: brightness(.28); }
    :is(.catalog-agent-name, .switcher-row) time.fresh { color: var(--theme-success, var(--catalog-success)); }
    :is(.catalog-agent-name, .switcher-row) time.recent { color: var(--theme-warning, var(--catalog-warning)); }
    :is(#catalog, #project-details) .catalog-row-mark { display: grid; width: 42px; height: 42px; place-items: center; color: var(--muted); }
    :is(#catalog, #project-details) .catalog-row-mark .icon { width: 21px; height: 21px; }
    :is(#catalog, #project-details) .catalog-row-mark[data-status="unread"],
    :is(#catalog, #project-details) .catalog-row-mark[data-status="waiting"] { color: var(--theme-warning, var(--catalog-warning)); }
    :is(#catalog, #project-details) .catalog-row-mark[data-status="failed"],
    :is(#catalog, #project-details) .catalog-row-mark[data-status="blocked"] { color: var(--theme-danger, var(--catalog-danger)); }
    :is(#catalog, #project-details) .catalog-row-mark[data-tone="success"] { color: var(--theme-success, var(--catalog-success)); }
    [data-appearance="light"] :is(#catalog, #project-details) .catalog-row-mark[data-tone="success"] { color: var(--ink); }
    :is(#catalog, #project-details) .catalog-row-mark[data-status="running"] { color: var(--accent); }
    #catalog mark { padding: 0 1px; border-radius: 3px; color: inherit; background: var(--selected); }
    #catalog .empty-panel { border: 1px solid var(--subtle-border); background: var(--panel); }
    #catalog .empty-panel a { color: inherit; text-decoration: none; }
    #catalog .empty-panel a:hover { text-decoration: underline; }
    #catalog [data-catalog-tab="archived"][aria-pressed="false"] { color: var(--muted); border-color: var(--subtle-border); }
    #catalog .archive-pages:not([hidden]) { display: flex; gap: 6px; }
    #catalog :is(.catalog-tabs, .archive-pages) button {
      display: inline-flex; align-items: center; justify-content: center; gap: 5px;
      min-width: 44px; min-height: 44px; white-space: nowrap;
    }
    #catalog :is(.catalog-tabs, .archive-pages) .icon { width: 16px; height: 16px; flex: none; }
    #catalog .archive-pages button { padding: 0 10px; }
    #catalog .archive-pages button:last-child { margin-left: auto; }
    #catalog .archive-pages button:disabled { color: var(--muted); cursor: default; }
    #catalog .catalog-agent-name strong > span:last-child { overflow-wrap: anywhere; }
    #catalog .catalog-agent:has(> .catalog-delegates) > a { padding-inline-end: 0; }
    #catalog .catalog-agent:has(> .catalog-delegates) .catalog-agent-name { padding-inline-end: 0; }
    #project-details { display: grid; gap: 12px; }
    .catalog-project-overview { display: grid; grid-template-columns: max-content minmax(0, 1fr); grid-template-rows: auto auto auto auto;
      align-items: center; min-width: 0; column-gap: 8px; }
    #project-metadata { display: contents; }
    #project-metadata-status:empty { display: none; }
    #project-details .catalog-project-host { display: flex; gap: 4px; padding-bottom: 12px; grid-area: 1 / 1; }
    #project-details .project-git-tags { grid-area: 1 / 2; align-self: start; padding-bottom: 12px; }
    #project-details .catalog-project-chip { display: inline-flex; gap: 4px; align-items: center; min-height: 28px;
      padding: 3px 8px; border: 1px solid var(--subtle-border); border-radius: 999px; color: var(--muted); font-size: 12px; line-height: 1.2; }
    #project-details .catalog-project-chip .server-icon { width: 14px; height: 14px; }
    #project-details #project-server-health { font-weight: 700; }
    #project-details #project-server-health[data-online="true"] { color: var(--theme-success, var(--catalog-success)); background: color-mix(in srgb, var(--theme-success, var(--catalog-success)) 15%, var(--panel)); }
    #project-details .catalog-project-host + .project-summary-row { grid-area: 2 / 1 / auto / -1; border-radius: 8px 8px 0 0; }
    #project-details .project-summary-row {
      display: grid; grid-template-columns: auto minmax(0, 1fr) auto; gap: 10px;
      align-items: center; min-height: 64px; min-width: 0; padding: 10px;
      border: 1px solid var(--border); background: var(--panel); overflow-wrap: anywhere;
    }
    #project-details .project-summary-row p { margin-top: 2px; color: var(--muted); font-size: 13px; line-height: 1.4; }
    #project-details #project-path { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; overflow: hidden; }
    #project-details .project-mark {
      display: grid; width: 34px; height: 34px; place-items: center; border: 1px solid var(--border);
      border-radius: 8px; color: var(--accent); background: var(--catalog-raised);
    }
    #project-details .project-mark .icon { width: 17px; height: 17px; }
    #project-details .catalog-project-configured { color: var(--theme-info, var(--catalog-info)); }
    #project-details #project-status-chip { font-weight: 700; background: color-mix(in srgb, var(--theme-info, var(--catalog-info)) 14%, var(--panel)); }
    #project-details .project-revision-row { grid-area: 3 / 1 / auto / -1; border-top: 0; }
    #project-details .project-changes-row { grid-area: 4 / 1 / auto / -1; border-top: 0; border-radius: 0 0 8px 8px; }
    #project-details .project-changes-row .project-mark { color: var(--muted); }
    #project-details .catalog-project-managed {
      overflow: hidden; border: 1px solid var(--border); border-radius: 8px; background: var(--panel);
    }
    #project-details .catalog-project-managed-heading { display: flex; align-items: center; justify-content: space-between;
      gap: 8px; min-height: 64px; padding: 10px 12px; font-size: 13px; }
    #project-details .catalog-project-managed-heading p { color: var(--muted); }
    #project-details #project-new-agent { gap: 6px; color: var(--ink); text-decoration: none; font-weight: 700; flex-shrink: 0; }
    #project-details #project-new-agent .icon { width: 14px; height: 14px; }
    #project-details #project-new-agent:hover { background: var(--selected); }
    #project-details .catalog-agent { border: 0; border-top: 1px solid var(--border); border-radius: 0; }
    #project-details .catalog-agent > a { min-height: 64px; padding-inline-start: 10px; }
    #project-details .catalog-project-templates { border: 1px solid var(--border); border-radius: 8px; background: var(--panel); }
    #project-details .catalog-project-templates summary { padding: 10px 12px; min-height: 44px; cursor: pointer; }
    #project-details .catalog-project-templates dl { display: grid; grid-template-columns: auto minmax(0, 1fr); align-items: center;
      gap: 6px 12px; margin: 0; padding: 0 12px 12px; }
    #project-details .catalog-project-templates dd { display: grid; grid-template-columns: minmax(0, 1fr) auto; align-items: center;
      gap: 8px; margin: 0; color: var(--muted); overflow-wrap: anywhere; }
    #project-details [data-project-detail-copy] { display: grid; place-items: center; width: 44px; min-height: 44px; padding: 0; }
    #project-details [data-project-detail-copy]:disabled { cursor: default; }
    #project-details [data-project-detail-copy] .icon { width: 16px; height: 16px; }
    #project-detail-copy-status { padding: 0 12px 12px; color: var(--muted); }
    #project-detail-copy-status:empty { padding: 0; }
    #project-details .catalog-project-overview > #project-metadata > .project-change-card { grid-column: 1 / -1; }
    @media (min-width: 1100px) { #project-details { margin-top: -12px; } }
    @media (min-width: 900px) { #catalog .catalog-agent-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
    @media (min-width: 1440px) { #catalog .catalog-agent-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); } }
    @media (max-width: 640px) {
      #catalog .project-toolbar { --toolbar-gap: 6px; padding-block: 6px; }
      #catalog .catalog-tabs button { padding-inline: 10px; }
      #catalog-results > .catalog-agent-grid { padding: 6px; }
      #catalog .catalog-agent > a { grid-template-columns: 28px minmax(0, 1fr); gap: 6px; padding-inline: 0 4px; }
      #catalog .catalog-row-mark { width: 28px; }
      #catalog .catalog-agent-name { padding-inline-end: 0; }
      #catalog .catalog-agent-name strong { line-height: 1.35; }
      #catalog .catalog-agent-name small { white-space: normal; overflow-wrap: anywhere; }
      #catalog:not([data-selecting]) .catalog-agent > a,
      #catalog .catalog-agent:not(:has(> .catalog-select)) > a { padding-inline-start: 10px; }
      #catalog .project-sort > summary { border-color: var(--border); }
      #catalog .catalog-toolbar-menu { width: min(300px, calc(100vw - 24px)); max-height: 70dvh; overflow-y: auto; }
      #catalog .catalog-toolbar-menu label, #catalog .catalog-toolbar-menu button { min-height: 44px; font-weight: 700; }
      #catalog .catalog-toolbar-menu label .icon { width: 18px; height: 18px; visibility: visible; color: var(--muted); }
      #catalog .catalog-toolbar-menu label:has(:checked) { background: transparent; }
      #catalog .catalog-toolbar-menu label:has(:checked) small { display: block; color: var(--muted); font-size: 13px; font-weight: 400; }
      #catalog .catalog-toolbar-menu label span { line-height: 1.1; }

      #catalog-server { flex-basis: 100%; max-width: none; font-size: 13px; }
      #catalog #agent-catalog-actions { font-size: 14px; }
      #catalog #agent-catalog-actions button { padding-inline: 8px; }
    }
    @media (max-width: 380px) {
      #catalog :is(.catalog-tabs, .archive-pages) button { padding-inline: 6px; gap: 4px; font-size: 14px; }
    }
  CSS

  SCRIPT = <<~'JS'
    function fillCatalogProject(overview, key) {
      const byId = id => document.getElementById(id);
      for (const [id, value] of [
        ["project-status", overview?.status], ["project-status-chip", overview?.status],
        ["project-path", overview && (overview.path || "workspace n/a")], ["project-agent-count", overview?.count],
        ["project-server-health", overview?.server_health]
      ]) byId(id).textContent = value || "";
      const details = document.querySelector(".catalog-project-templates");
      if (details.dataset.projectKey !== key) {
        details.dataset.projectKey = key;
        byId("project-detail-copy-status").textContent = "";
      }
      for (const [id, value] of [["project-template-names", overview?.templates], ["project-template-path", overview?.path]]) {
        byId(id).textContent = value || "n/a";
        const button = details.querySelector(`[data-project-detail-copy="${id}"]`);
        button.value = value || "";
        button.disabled = !value;
      }
      byId("project-host-icon").title = overview?.server_name || "Host";
      byId("project-server-health").dataset.online = String(overview?.server_health === "Online");
      const activity = byId("project-agent-activity");
      activity.textContent = overview?.activity || "";
      activity.hidden = !overview?.activity;
      byId("project-new-agent").href = "#project/" + encodeURIComponent(key) + "/agent/new";
    }

    function rankedCatalogRows(rows, query) {
      const matches = [];
      for (const row of rows) {
        const fields = JSON.parse(row.dataset.searchFields);
        const rank = query ? fields.findIndex(value => value?.toLowerCase().includes(query)) : 0;
        if (rank >= 0) matches.push({ row, rank });
      }
      matches.sort((a, b) => a.rank - b.rank || a.row.dataset.searchOrder - b.row.dataset.searchOrder);
      return matches.map(match => match.row);
    }

    function mountAgentCatalog({ request, receive, state }) {
      const byId = id => document.getElementById(id);
      const details = document.querySelector(".catalog-project-templates");
      const copyStatus = byId("project-detail-copy-status");
      details.addEventListener("click", async event => {
        const button = event.target.closest("[data-project-detail-copy]");
        if (!button || button.disabled) return;

        const key = details.dataset.projectKey;
        copyStatus.textContent = "";
        let message;
        try {
          await navigator.clipboard.writeText(button.value);
          message = "Copied to clipboard";
        } catch {
          message = "Copy failed";
        }
        if (details.dataset.projectKey === key) copyStatus.textContent = message;
      });
      const filter = byId("filter");
      const sort = document.querySelector(".project-sort");
      const sortTrigger = sort.querySelector("summary");
      const catalog = byId("catalog");
      let activeSort;
      const server = byId("catalog-server");
      const currentSort = () => sort.querySelector("input:checked").value;
      let directory = false;
      const storageKey = "hq.remote.agentSort";
      let saved = "";
      try { saved = sessionStorage.getItem(storageKey) || ""; } catch {}
      const aliases = { alphabetical: "agent_name_asc", updated_desc: "agent_updated_desc", updated_asc: "agent_updated_asc" };
      const options = Array.from(sort.querySelectorAll("input"));
      const agentSort = options.find(option => option.value === (aliases[saved] || saved) && !option.value.startsWith("project_"));
      let order = agentSort?.value || "agent_updated_desc";
      let projectOrder = "project_asc";
      function chooseOrder() {
        const restricted = archiveTab && servers.some(owner => !owner.local && !owner.archive_sort &&
          (!server.value || owner.key === server.value));
        const selected = restricted ? "agent_updated_desc" : directory ? projectOrder : order;
        for (const option of options) {
          option.parentElement.hidden = option.value.startsWith("project_") !== directory || (restricted && option.value !== selected);
          option.checked = option.value === selected;
        }
        sort.hidden = restricted;
      }
      let view = "";
      let key = "";
      let current;
      let inFlight;
      let timer;
      let archiveTab = false;
      let archiveQuery = "";
      let archivePage;
      let archiveRevision;
      let servers = [];
      const cursors = [""];
      const pages = catalog.querySelector(".archive-pages");
      const previous = pages.querySelector('[data-page="previous"]');
      const next = pages.querySelector('[data-page="next"]');
      const archived = () => view === "agents" && archiveTab;
      chooseOrder();

      function invalidateArchive() {
        archivePage = null;
        cursors.length = 1;
      }
      let baseline;
      let lastReply;
      const cachedRows = new Map();

      function remember(data) {
        lastReply = data;
        const source = document.createElement("template");
        source.innerHTML = data.html;
        if (!filter.value.trim()) {
          baseline = data;
          cachedRows.clear();
        }
        for (const row of source.content.querySelectorAll("[data-search-fields]")) {
          cachedRows.set(row.dataset.refreshKey, row);
        }
      }

      function localResults() {
        const query = filter.value.trim().toLowerCase();
        if (!query && baseline) return baseline;
        const eligible = [...cachedRows.values()].filter(row =>
          row.matches(directory ? ".catalog-project" : ".catalog-agent"));
        const matches = rankedCatalogRows(eligible, query);
        const output = document.createElement("div");
        if (matches.length) {
          const list = matches[0].closest("ul").cloneNode(false);
          for (const row of matches) list.append(row.cloneNode(true));
          output.append(list);
        }
        return { ...lastReply, html: output.innerHTML, results: "Searching…" };
      }
      function syncControls(data) {
        if (data?.servers) {
          servers = data.servers;
          chooseOrder();
        }
        if (data || directory || archiveTab) {
          catalog.toggleAttribute("data-catalog-selectable", Boolean(data?.selectable));
          if (!data?.selectable && document.activeElement === byId("agent-select-toggle")) {
            filter.focus({ preventScroll: true });
          }
        }
        const choices = sort.querySelectorAll('input[name="agent-sort"]');
        const active = [...choices].find(option => option.checked);
        activeSort = active.value;
        const label = active.nextElementSibling.nextElementSibling.firstChild.textContent;
        sortTrigger.setAttribute("aria-label", "Sort " + (directory ? "projects" : "agents") + ": " + label);
        filter.placeholder = directory ? "Search projects" : archiveTab ? "Search archived" : "Search agents";
        filter.setAttribute("aria-label", directory || archiveTab ? filter.placeholder : "Search agents and projects");
        sortTrigger.title = label;
        sortTrigger.querySelector(".icon").replaceWith(active.nextElementSibling.cloneNode(true));
        pages.hidden = !archiveTab;
        previous.disabled = cursors.length === 1;
        next.disabled = !data?.next_cursor;
      }
      syncControls();

      function url() {
        const params = new URLSearchParams({ view, sort: currentSort() });
        if (view === "agents") {
          if (directory) params.set("tab", "projects");
          params.set("q", filter.value);
          if (server.value) params.set("server", server.value);
          if (archived()) {
            params.set("archived", "true");
            params.set("page", cursors.length);
            if (cursors.length > 1) params.set("cursor", cursors.at(-1));
          }
        }
        if (view === "project") params.set("key", key);
        return "/ui/fragments/catalog?" + params;
      }

      function cancel() {
        clearTimeout(timer);
        inFlight?.controller.abort();
        inFlight = null;
      }

      function refresh(replace = false) {
        if (!view) return;
        const path = url();
        if (!replace && inFlight?.path === path) return inFlight.done;
        if (archived() && archivePage?.path === path) {
          current = archivePage;
          syncControls(current.data);
          receive(view, current.data);
          return current.data;
        }
        cancel();
        const controller = new AbortController();
        const flight = { path, controller };
        inFlight = flight;
        const peerToken = view === "agents" && archived() && server.value ? browserPeerToken(server.value) : "";
        flight.done = request(path, { peerToken, signal: AbortSignal.any([controller.signal, AbortSignal.timeout(8000)]) })
          .then(data => {
            if (inFlight !== flight || url() !== path) return;
            if (!Array.isArray(data.projects) || typeof data.html !== "string") throw Error("Invalid catalog reply");
            if (archived() && data.archive_revision < archiveRevision) {
              invalidateArchive();
              return change();
            }
            if (view === "agents" && !archived()) remember(data);
            current = { path, data };
            if (archived() && !data.archive_error) archivePage = current;
            if (view === "agents") syncControls(data);
            receive(view, data);
            return data;
          })
          .catch(() => {
            if (inFlight !== flight || url() !== path) return;
            if (view === "agents" && cachedRows.size) byId("results").textContent = "Incomplete results. Could not load agents.";
            else if (!current) state(view, "unavailable");
          })
          .finally(() => {
            if (inFlight !== flight) return;
            inFlight = null;
          });
        return flight.done;
      }

      function change(delay = 0) {
        cancel();
        if (archived()) syncControls();
        if (delay && lastReply && !archived()) {
          receive(view, localResults());
        } else {
          baseline = null;
          lastReply = null;
          cachedRows.clear();
          state(view, "loading");
        }
        current = null;
        if (delay) timer = setTimeout(refresh, delay);
        else return refresh();
      }

      server.addEventListener("change", () => {
        invalidateArchive();
        chooseOrder();
        syncControls();
        change();
      });
      filter.addEventListener("input", () => {
        if (archived()) invalidateArchive();
        change(120);
      });
      catalog.addEventListener("click", event => {
        const tab = event.target.closest("[data-catalog-tab]");
        const row = event.target.closest(".catalog-row-menu");
        if (row && !row.open) {
          const panel = row.querySelector("div");
          const bounds = row.getBoundingClientRect();
          const height = panel.childElementCount * 44 + 2;
          row.classList.toggle("above", bounds.bottom + height > innerHeight && bounds.top >= height);
        }
        if (row && event.target.closest("a")) row.open = false;
        for (const other of catalog.querySelectorAll(".catalog-row-menu[open]")) {
          if (other !== row) other.open = false;
        }
        if (tab && tab.getAttribute("aria-pressed") !== "true") {
          sort.open = false;
          if (archiveTab) archiveQuery = filter.value;
          directory = tab.dataset.catalogTab === "projects";
          archiveTab = tab.dataset.catalogTab === "archived";
          for (const button of catalog.querySelectorAll("[data-catalog-tab]")) {
            button.setAttribute("aria-pressed", String(button === tab));
          }
          filter.value = archiveTab ? archiveQuery : "";
          chooseOrder();
          syncControls();
          change();
          return;
        }
        const action = event.target.closest("[data-page]")?.dataset.page;
        if (!action || !archived()) return;
        if (action === "next") cursors.push(current.data.next_cursor);
        if (action === "previous") cursors.pop();
        archivePage = null;
        change();
      });
      filter.addEventListener("keydown", async event => {
        if (event.key !== "Enter" || event.isComposing || event.repeat || view !== "agents") return;
        event.preventDefault();
        const path = url();
        const hash = location.hash;
        const data = current?.path === path ? current.data : await refresh();
        if (data?.first_href && view === "agents" && url() === path && location.hash === hash) location.hash = data.first_href;
      });
      sort.addEventListener("click", event => {
        if (event.target.name !== "agent-sort" || activeSort !== event.target.value) return;
        sort.open = false;
        sortTrigger.focus();
      });
      sort.addEventListener("change", () => {
        if (directory) projectOrder = currentSort();
        else {
          order = currentSort();
          invalidateArchive();
          try { sessionStorage.setItem(storageKey, order); } catch {}
        }
        sort.open = false;
        syncControls();
        sortTrigger.focus();
        change();
      });

      function closeMenus(focus) {
        sort.open = false;
        focus?.focus({ preventScroll: true });
      }
      function dismissMenus(active) {
        for (const row of catalog.querySelectorAll(".catalog-row-menu[open]")) {
          row.open = false;
          if (row.contains(active)) row.querySelector("summary").focus();
        }
        if (sort.open && sort.contains(active)) closeMenus(sortTrigger);
        else closeMenus();
      }
      catalog.addEventListener("keydown", event => {
        const row = catalog.querySelector(".catalog-row-menu[open]");
        if (event.key === "Escape" && row) {
          row.open = false;
          row.querySelector("summary").focus();
          event.preventDefault();
          return;
        }
        if (event.key !== "Escape" || !sort.open) return;
        event.preventDefault();
        closeMenus(sortTrigger);
      });
      function closeOutside(event) {
        if (!sort.contains(event.target)) sort.open = false;
        for (const row of catalog.querySelectorAll(".catalog-row-menu[open]")) {
          if (!row.contains(event.target)) row.open = false;
        }
      }
      document.addEventListener("focusin", closeOutside);
      document.addEventListener("pointerdown", closeOutside);
      byId("catalog-retry").addEventListener("click", () => change());
      function select(next, projectKey = "") {
        if (next === view && key === projectKey) return;
        view = next;
        key = projectKey;
        if (!view) return cancel();
        change();
        if (view === "agents") filter.focus({ preventScroll: true });
      }
      return { select, refresh, dismissMenus, archived, invalidateArchive, reloadArchive: change,
        archiveChanged(revision) {
          archiveRevision = revision;
          // A partial page still needs live updates while it is visible.
          const page = archived() ? current : archivePage;
          return page && page.data.archive_revision < revision;
        },
        selected: () => Boolean(view) };
    }
  JS
end
