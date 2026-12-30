# frozen_string_literal: true

require "uri"
require_relative "result_markdown"
require_relative "project_defaults"
require_relative "sandbox_view"

module TnextAgentLifecycleViews
  ROUTE = %r{\A/ui/fragments/agents/([^/]+)/(edit|clone|archive)\z}
  MODEL_CHOICES = '<label data-lifecycle-model-choices hidden>Suggested model <select data-lifecycle-model-suggestion></select></label>'
  CLONE_GUIDANCE = '<p data-clone-guidance>Clone agent keeps the source active. Clone and archive archives the source after Tycho creates the copy.</p>'

  CATALOG_CONTROLS = <<~HTML
    <details id="agent-catalog-actions" hidden>
      <summary aria-label="Bulk agent actions" title="Select agents">
        <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="M20 11v8a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1h11M8 11l4 4 9-9"></path></svg>
      </summary>
      <div class="lifecycle-menu">
        <button type="button" data-lifecycle="select">Select agents</button>
        <button type="button" data-lifecycle="visible" hidden>Select all visible agents</button>
        <button type="button" data-lifecycle="preview" hidden>Archive agents</button>
        <button type="button" data-lifecycle="clear" hidden>Clear selection</button>
        <button type="button" data-lifecycle="end" hidden>Cancel selection</button>
        <button type="button" data-catalog-state="archived">Archived agents</button>
      </div>
    </details>
  HTML

  SHELL = <<~HTML
    <section id="agent-lifecycle-view" aria-labelledby="title" hidden>
      <p data-lifecycle-status role="status"></p>
      <div data-lifecycle-fragment></div>
    </section>
    <template id="agent-lifecycle-model-template">#{MODEL_CHOICES}</template>
    <template id="agent-lifecycle-clone-guidance">#{CLONE_GUIDANCE}</template>
    <dialog id="agent-archive-confirmation" aria-labelledby="agent-archive-heading">
      <form data-archive-confirmation tabindex="-1">
        <div>
          <h2 id="agent-archive-heading">Archive selected agents?</h2>
          <p data-archive-status role="status"></p>
        </div>
        <div data-archive-preview role="region" aria-label="Archive details" tabindex="0"></div>
        <p data-archive-error role="alert"></p>
        <div class="lifecycle-actions">
          <button type="button" data-lifecycle="cancel" autofocus>Cancel</button>
          <button type="submit" class="lifecycle-danger">Archive agents</button>
        </div>
      </form>
    </dialog>
    <dialog id="agent-clone-confirmation" aria-labelledby="agent-clone-heading">
      <form method="dialog" class="lifecycle-card">
        <span class="clone-warning-mark" aria-hidden="true">!</span>
        <h2 id="agent-clone-heading">Clone and archive unanswered agent?</h2>
        <p>Tycho will cancel this inquiry and keep it and any delegated reports in the archive.</p>
        <div class="lifecycle-actions">
          <button value="cancel" autofocus>Cancel</button>
          <button value="archive" class="lifecycle-danger">Clone and archive</button>
        </div>
      </form>
    </dialog>
    <dialog id="agent-delegation-confirmation" aria-labelledby="agent-delegation-heading">
      <form method="dialog" class="lifecycle-card">
        <h2 id="agent-delegation-heading">Disconnect reports from this agent?</h2>
        <p>Tycho stops new and queued reports from reaching the parent. Reports already delivered stay in history. You can reconnect this agent later.</p>
        <div class="lifecycle-actions">
          <button value="cancel" autofocus>Cancel</button>
          <button value="disconnect">Disconnect</button>
        </div>
      </form>
    </dialog>
  HTML

  CATALOG_FILTER = <<~HTML
    <fieldset class="lifecycle-catalog-filter">
      <legend class="sr-only">Show agents</legend>
      <label id="agent-catalog-active-label"><input type="radio" name="agent-catalog-state" value="active" checked> Active</label>
      <label><input type="radio" name="agent-catalog-state" value="archived"> Archived</label>
    </fieldset>
  HTML

  def self.escape(text)
    TnextResultHTML.escape(text)
  end

  def self.options(field, choices, selected)
    options = choices.map do |value, label|
      marker = selected.to_s == value ? " selected" : ""
      %(<option value="#{escape(value)}"#{marker}>#{escape(label)}</option>)
    end
    %(<select name="#{field}">#{options.join}</select>)
  end

  def self.render(agent, mode, preview, registry, templates)
    base = "#agent/#{escape(URI.encode_www_form_component(agent['key']).gsub('+', '%20'))}"
    if agent["archived"]
      return %(<section class="empty-panel"><p>Archived read-only history</p><a href="#{base}">Open Conversation</a></section>)
    end
    if agent["running"] && mode != "archive"
      action = mode == "clone" ? "cloning" : "editing"
      run_id = agent["current_run_id"].to_s
      stop = if agent["stoppable"] && !run_id.empty?
               %(<button type="button" class="task-primary" data-lifecycle-stop="#{escape(run_id)}" data-agent-key="#{escape(agent['key'])}">Stop agent</button>)
             elsif agent["stopping"]
               %(<button type="button" disabled>Stopping…</button>)
             end
      return <<~HTML
        <section class="empty-panel" data-lifecycle-guard>
          <h2>Stop before #{action}</h2>
          <p>Running agents keep their current process state locked. Stop this agent before #{action} it.</p>
          <div class="lifecycle-actions"><a href="#{base}">Open agent</a>#{stop}</div>
        </section>
      HTML
    end
    return archive(agent, preview, base) if mode == "archive"

    cloning = mode == "clone"
    harness = agent["agent"] || TnextProjectDefaults::HARNESS
    profiles = registry.profiles
    harnesses = profiles.to_h { |item| [item["name"], item["label"]] }
    help = profiles.find { |item| item["name"] == harness }&.fetch("sandbox_help", nil)
    suggestions = harnesses.key?(harness) ? registry.catalog(harness)["reasoning_effort_suggestions"] : []
    harnesses[harness] ||= "#{harness} (saved)"
    efforts = { "" => "Default" }
    (suggestions + [agent["reasoning_effort"]]).compact.uniq.each do |effort|
      efforts[effort] = TnextProjectDefaults::EFFORTS.fetch(effort, effort) unless effort.empty?
    end
    template_key = agent["template_key"].to_s
    template_key = "custom" if template_key.empty?
    saved_template = templates.find { |entry| entry["key"] == template_key }
    styles = {
      "global" => "Global", "template" => template_style_label(saved_template), "disabled" => "Disabled"
    }
    style_mode = agent["response_style_mode"]
    styles["current"] = "Current custom style" if style_mode == "current"
    <<~HTML
      <form class="lifecycle-card lifecycle-editor" data-agent-settings="#{mode}" data-agent-key="#{escape(agent['key'])}">
        <label>Name <input name="name" value="#{escape(agent['name'])}" required autocomplete="off"></label>
        <div><strong>Workspace</strong><div>#{escape(agent['workspace'])}</div></div>
        #{TnextSandboxView.field(agent["sandbox_mode"], escape(help))}
        <details>
          <summary>Advanced</summary>
          <div class="lifecycle-fields">
            <label>Prompt Template #{template_options(templates, template_key, saved_template)}</label>
            <label>Response style #{options("response_style_mode", styles, style_mode)}</label>
            <label>Harness #{options("agent", harnesses, harness)}</label>
            <label>Model <input name="model" value="#{escape(agent['model'])}" placeholder="Default" maxlength="128"></label>
            #{MODEL_CHOICES}
            <label>Effort #{options("reasoning_effort", efforts, agent["reasoning_effort"])}</label>
          </div>
        </details>
        <label>Prompt <textarea name="prompt" rows="9" required>#{escape(agent['prompt'])}</textarea></label>
        #{cloning ? CLONE_GUIDANCE : ""}
        <p data-lifecycle-error role="alert"></p>
        <div class="lifecycle-actions"><a href="#{base}">Cancel</a>
          #{cloning ? '<button type="submit" data-clone-only>Clone agent</button>' : ""}
          <button type="submit" class="task-primary">#{cloning ? "Clone and archive" : "Save agent"}</button>
        </div>
      </form>
    HTML
  end

  def self.template_style_label(template)
    case template && template["response_style"]
    when false then "Prompt template (Disabled)"
    when String then "Prompt template (Custom)"
    else "Prompt template"
    end
  end

  def self.template_options(templates, template_key, saved_template)
    choices = saved_template ? templates : templates + [{ "key" => template_key, "name" => "#{template_key} (saved)" }]
    tags = choices.map do |template|
      key = template.fetch("key")
      marker = key == template_key ? " selected" : ""
      %(<option value="#{escape(key)}" data-style-label="#{escape(template_style_label(template))}"#{marker}>#{escape(template["name"] || key)}</option>)
    end
    %(<select name="template_key">#{tags.join}</select>)
  end

  def self.archive(agent, preview, base)
    delegates = preview.fetch("agents").select { |row| row.dig("delegation", "parent", "key") == agent["key"] }
    children = delegates.map do |child|
      %(<label><input type="checkbox" name="selected_delegate" value="#{escape(child['key'])}" checked> #{escape(child['name'])}</label>)
    end
    <<~HTML
      <form class="lifecycle-card" data-archive-agent="#{escape(agent['key'])}">
        <strong>#{escape(agent['name'])}</strong>
        <p>Archive this agent and every selected delegated agent. Cancel to keep them active.</p>
        <dl class="task-metrics">
          <div><dt>Template</dt><dd>#{escape(agent['template_key'])}</dd></div>
          <div><dt>Harness</dt><dd>#{escape(agent['agent'])}</dd></div>
          <div><dt>Model</dt><dd>#{escape(agent['model'] || 'Default')}</dd></div>
          <div><dt>Effort</dt><dd>#{escape(agent['reasoning_effort'] || 'Default')}</dd></div>
          <div><dt>Status</dt><dd>#{escape(agent['last_result'])}</dd></div>
          <div><dt>Runs</dt><dd>#{agent['run_count'].to_i}</dd></div>
        </dl>
        #{children.empty? ? "" : "<fieldset><legend>Active delegated agents</legend>#{children.join}</fieldset>"}
        <p data-lifecycle-error role="alert"></p>
        <div class="lifecycle-actions">
          <button type="submit" class="lifecycle-danger">Archive selected</button>
          #{agent["original_peer"] ? "" : %(<a href="#{base}/clone">Clone instead</a>)}<a href="#{base}">Cancel</a>
        </div>
      </form>
    HTML
  end

  def self.archive_review(previews, mode)
    additional = 0
    descendant_label = mode == "single" ? "Selected delegate" : "Descendant"
    groups = previews.map do |_, name, preview|
      roots = preview.fetch("scope").fetch("root_keys")
      agents = preview.fetch("agents")
      additional += agents.length - roots.length
      "<section><h3>#{escape(name)}</h3>#{archive_rows(agents, roots, descendant_label)}</section>"
    end
    archive_description + groups.join + (mode == "bulk" ? archive_choices(additional) : "")
  end

  def self.preview(preview, mode, server = nil)
    roots = preview.fetch("scope").fetch("root_keys")
    agents = preview.fetch("agents")
    owner = server ? "<p>Server <strong>#{escape(server)}</strong></p>" : ""
    owner + archive_description + archive_rows(agents, roots) +
      (mode == "bulk" ? archive_choices(agents.length - roots.length) : "")
  end

  def self.archive_description
    "<p>Selected agents leave the active workspace. Tycho keeps their Conversation and Summary in the archive.</p>"
  end

  def self.archive_rows(agents, roots, descendant_label = "Descendant")
    rows = agents.map do |agent|
      key = agent["key"]
      status = []
      status << descendant_label unless roots.include?(key)
      status << "The current run will stop" if agent["running"]
      count = agent.dig("prompt_queue", "pending_count").to_i
      status << "#{count} queued #{count == 1 ? 'entry' : 'entries'} will be marked as unperformed" if count > 0
      inquiry = agent["latest_inquiry"] || agent["suspended_inquiry"]
      status << "Tycho will cancel the unanswered inquiry" if inquiry
      status << "Tycho will archive the saved answer without running it" if agent["answer_saved"]
      %(<li><strong>#{escape(agent['name'])}</strong>#{status.empty? ? "" : "<small>#{status.join('. ')}.</small>"}</li>)
    end
    "<ul>#{rows.join}</ul>"
  end

  def self.archive_choices(additional)
    %(<fieldset>
        <label><input type="checkbox" data-archive-ignore-inquiry checked> Ignore unanswered questions</label>
        <label><input type="checkbox" data-archive-descendants checked> Archive all descendants (#{additional} additional agents)</label>
      </fieldset>)
  end

  STYLE = <<~CSS
    .lifecycle-card, #agent-archive-confirmation form { display: grid; gap: 14px; min-width: 0; overflow-wrap: anywhere; }
    .lifecycle-card { padding: 16px; border: 1px solid var(--border); border-radius: 12px; background: var(--panel); }
    .lifecycle-card label, .lifecycle-fields, .lifecycle-card fieldset { display: grid; gap: 6px; min-width: 0; }
    .lifecycle-card label[hidden] { display: none; }
    .lifecycle-card fieldset label, #agent-archive-confirmation label { display: flex; gap: 8px; align-items: baseline; }
    .lifecycle-editor :is(input, textarea, select) { width: 100%; min-width: 0; font: inherit; color: var(--ink); background: var(--canvas); border: 1px solid var(--border); border-radius: 8px; padding: 8px; }
    .lifecycle-editor textarea { resize: vertical; }
    .lifecycle-editor [data-sandbox-help]:empty { display: none; }
    .lifecycle-fields { margin-top: 12px; }
    .lifecycle-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
    .lifecycle-danger { color: var(--danger, #ff9d96); }
    #agent-delegation-confirmation { padding: 0; }
    :is(#agent-archive-confirmation, #agent-clone-confirmation, #agent-delegation-confirmation) { width: min(36rem, calc(100% - 24px)); max-height: calc(100dvh - 24px); overflow: auto; border: 1px solid var(--border); border-radius: 12px; background: var(--panel); color: var(--ink); }
    :is(#agent-archive-confirmation, #agent-clone-confirmation, #agent-delegation-confirmation)::backdrop { background: rgb(0 0 0 / 60%); }
    #agent-clone-confirmation { width: min(30rem, calc(100% - 32px)); padding: 0; }
    #agent-clone-confirmation form { grid-template-columns: auto minmax(0, 1fr); gap: 12px; border: 0; margin: 0; padding: 16px; }
    #agent-clone-confirmation h2 { font-size: 1.125rem; margin: 0; align-self: center; }
    #agent-clone-confirmation p { grid-column: 2; margin: 0; color: var(--muted); }
    .clone-warning-mark { display: grid; place-items: center; width: 32px; height: 32px; border: 1px solid currentColor;
      border-radius: 50%; color: var(--danger, #ff777d); font-weight: 700; }
    #agent-clone-confirmation .lifecycle-actions { grid-column: 1 / -1; justify-content: flex-end; }
    #agent-clone-confirmation .lifecycle-danger { border-color: currentColor; }
    @media (max-width: 520px) {
      #agent-clone-confirmation .lifecycle-actions { display: grid; grid-template-columns: 1fr; }
    }
    #agent-archive-confirmation[open] { display: flex; flex-direction: column; overflow: hidden; }
    #agent-archive-confirmation form { min-height: 0; grid-template-rows: auto minmax(0, 1fr) auto auto; gap: 8px; }
    #agent-archive-confirmation h2 { margin: 0; }
    [data-archive-preview] { min-height: 0; overflow: auto; overscroll-behavior: contain; padding: 4px; scroll-padding: 4px; }
    [data-archive-preview]:focus-visible { outline-offset: -2px; }
    [data-archive-error] { margin: 0; max-height: 25dvh; overflow: auto; }
    #agent-archive-confirmation small { display: block; }
    [data-archive-status] { margin: 0; }
    :is([data-lifecycle-error], [data-lifecycle-status], [data-archive-error], #agent-bulk-result):empty { display: none; }
    .lifecycle-catalog-filter { display: flex; gap: 12px; border: 0; padding: 0; margin: 0; }
    .lifecycle-catalog-filter label { display: flex; align-items: center; gap: 4px; min-height: 32px; cursor: pointer; }
    .lifecycle-catalog-filter input { margin: 0; }
    #agent-catalog-actions { position: relative; }
    #agent-catalog-actions summary { cursor: pointer; white-space: nowrap; }
    .lifecycle-menu { position: absolute; z-index: 4; inset-inline-end: 0; min-width: max-content; display: grid; gap: 4px; margin-top: 6px; padding: 8px; border: 1px solid var(--border); border-radius: 10px; background: var(--panel); }
    #catalog .catalog-agent { display: grid; grid-template-columns: auto minmax(0, 1fr) auto; align-items: center; }
    #catalog .catalog-agent > a { grid-column: 2; }
    .catalog-select { display: grid; place-items: center; width: 44px; align-self: stretch; cursor: pointer; }
    .catalog-select:has([hidden]) { display: none; }
    [data-agent-select] { width: 20px; height: 20px; margin: 0; accent-color: var(--accent); cursor: inherit; }
    [data-agent-select]:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }
    .catalog-delegates { display: contents; }
    .catalog-delegates::details-content { grid-column: 1 / -1; min-width: 0; }
    .catalog-delegates > summary {
      display: flex; align-items: center; justify-content: center; gap: 4px; align-self: stretch;
      min-width: 44px; min-height: 44px; padding: 4px 8px; border-left: 1px solid var(--border); cursor: pointer;
    }
    .catalog-delegates > summary::-webkit-details-marker { display: none; }
    .catalog-delegates > summary:hover { background: var(--selected); }
    .catalog-delegates > summary:focus-visible { outline: 2px solid var(--accent); outline-offset: -3px; }
    .catalog-delegates > summary .icon { width: 16px; height: 16px; }
    .catalog-delegates[open] > summary .icon { transform: rotate(180deg); }
    #catalog .catalog-agent:has(> .catalog-delegates) { overflow: hidden; align-self: start; }
    #catalog .catalog-delegates > ul { margin-left: 22px; border-left: 2px solid color-mix(in srgb, var(--accent) 48%, var(--border)); }
    #catalog .catalog-delegates li.catalog-agent { border: 0; border-top: 1px solid var(--border); border-radius: 0; }
    #catalog .catalog-delegates .catalog-delegates .catalog-delegates .catalog-delegates > ul { margin-left: 0; border-left: 0; }
    @media (max-width: 640px) { #catalog .catalog-delegates > ul { margin-left: 14px; } }
    #catalog .catalog-row-mark { position: relative; }
    .delegated-running-count { position: absolute; top: 0; left: calc(50% + 11px); display: grid; place-items: center;
      min-width: 18px; height: 18px; padding: 0 3px; border-radius: 999px; background: var(--accent); color: var(--canvas);
      font-size: 11px; font-weight: 700; line-height: 1; }
    #catalog .catalog-agent-name strong:has(.agent-role) { min-width: 0; display: flex; align-items: center; gap: 6px; }
    #catalog .catalog-agent-name strong > .agent-role { display: flex; color: var(--accent); }
    #catalog .agent-role .icon { width: 14px; height: 14px; }
    #catalog .agent-role ~ span:last-child { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    #catalog .catalog-agent:has(> .catalog-select :checked) > a { background: var(--selected); }
    [data-conversation-links]:has(.agent-linked-actions) { max-height: min(38dvh, 320px); overflow: auto; margin-bottom: 8px; }
    .agent-linked-actions { border: 1px solid var(--border); border-radius: 8px; font-size: 14px; }
    .agent-linked-actions strong { display: block; margin: 0 12px 4px; color: var(--muted); font-size: 13px; }
    .agent-linked-actions .linked-heading { display: flex; justify-content: space-between; align-items: center; margin-bottom: 8px; }
    .agent-linked-actions .linked-heading strong { margin: 0; color: var(--ink); font-size: 13px; }
    .agent-linked-actions .linked-heading span { color: var(--muted); font-size: 12px; }
    #task-linked-picker:popover-open { display: flex; flex-direction: column; overflow: hidden; }
    .linked-list { min-height: 0; overflow: auto; overscroll-behavior: contain; }
    .linked-list strong { margin: 0 0 6px; font-size: 10px; font-weight: 800; letter-spacing: .08em; text-transform: uppercase; }
    .linked-list ul { display: grid; gap: 6px; padding: 0; margin: 0 0 8px; list-style: none; }
    .linked-list ul:last-child { margin-bottom: 0; }
    .linked-list li { position: relative; display: grid; grid-template-columns: 34px minmax(0,1fr) auto; align-items: center; gap: 8px;
      padding: 6px 8px; border: 1px solid var(--border); border-radius: 7px; background: var(--panel); }
    .linked-list li[data-connected="false"] { border-style: dashed; }
    .linked-avatar, .linked-tools button { display: inline-grid; place-items: center; width: 34px; height: 34px; min-height: 34px;
      padding: 0; border: 1px solid var(--border); border-radius: 7px; }
    .linked-avatar { color: var(--accent); background: var(--selected); }
    .linked-avatar .icon, .linked-tools .icon { width: 18px; height: 18px; margin: 0; }
    .linked-copy { min-width: 0; display: grid; gap: 2px; color: var(--muted); font-size: 11px; }
    .linked-copy > * { line-height: 21px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    #task-linked-picker .linked-copy a[href], .agent-linked-actions .linked-copy a { color: var(--muted); text-decoration: none; font-weight: 700; }
    .linked-copy a::after { content: ""; position: absolute; inset: 0; }
    .linked-tools { position: relative; }
    .linked-copy .icon { display: inline-block; width: 14px; height: 14px; margin: 0; vertical-align: middle; }
    .linked-copy > span .icon { color: var(--accent); }
    .linked-copy small { font-size: 11px; }
    .linked-tools { display: flex; align-items: center; gap: 7px; }
    .linked-tools small { font-size: 10px; text-transform: uppercase; }
    .agent-linked-history > summary { padding: 10px 4px; font-weight: 700; }
    [data-delegation-error]:empty { display: none; }
  CSS
end
