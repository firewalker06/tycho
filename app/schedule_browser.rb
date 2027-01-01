# frozen_string_literal: true

module TnextScheduleBrowser
  def self.create_action
    %(<a id="schedule-create" class="schedule-primary" href="#schedule/new" aria-label="New schedule" title="New schedule" hidden>#{TnextScheduleViews.icon(:plus)}<span>New schedule</span></a>)
  end

  def self.views
    <<~HTML
      <div id="schedule-view" hidden></div>
      <span data-daemon-status hidden></span>
      <dialog id="schedule-confirmation" aria-labelledby="schedule-confirmation-title" aria-describedby="schedule-confirmation-description">
        <form method="dialog">
          <span class="schedule-confirmation-mark" aria-hidden="true">!</span>
          <div class="schedule-confirmation-copy">
            <h2 id="schedule-confirmation-title"></h2>
            <p id="schedule-confirmation-description"></p>
          </div>
          <div class="schedule-confirmation-actions">
            <button class="schedule-control" value="cancel" autofocus>Cancel</button>
            <button value="confirm"></button>
          </div>
        </form>
      </dialog>
      <p id="schedule-command-error" class="schedule-form-error" role="alert" hidden></p>
      <p id="schedule-command-status" role="status" hidden></p>
      <template id="schedule-loading"><p role="status">Loading schedules…</p></template>
      <template id="schedule-unavailable">
        <section class="empty-panel" role="status">
          <h2>Schedules unavailable</h2>
          <p>Could not load schedules. Check the connection and refresh to try again.</p>
        </section>
      </template>
    HTML
  end

  STYLE = <<~'CSS'
    #schedule-view { min-width: 0; }
    #schedule-view:empty { min-height: 1px; }
    #app[data-view="schedules"], #schedule-confirmation {
      --schedule-brand: var(--theme-accent, #bd93f9);
      --schedule-brand-text: var(--theme-inverse, #282a36);
      --schedule-info: var(--theme-info, #8be9fd);
      --schedule-success: var(--theme-success, #50fa7b);
      --schedule-warning: var(--theme-warning, #ffb86c);
      --schedule-danger: var(--theme-danger, #ff5555);
      --schedule-soft: color-mix(in srgb, var(--muted) 16%, var(--panel));
      --schedule-menu-focus: #44475a;
      --schedule-dialog-copy: #d7daf0;
      --schedule-dialog-surface: color-mix(in srgb, var(--sunken, #1f2029) 96%, transparent);
      --schedule-dialog-scrim: rgb(0 0 0 / 62%);
    }
    :root[data-theme="nord"] #app[data-view="schedules"], :root[data-theme="nord"] #schedule-confirmation {
      --schedule-brand: #88c0d0;
      --schedule-brand-text: var(--ink);
      --schedule-soft: #d8dee9;
      --schedule-menu-focus: #d8dee9;
      --schedule-success: #a3be8c;
      --schedule-warning: #ebcb8b;
      --schedule-dialog-copy: #3b4252;
      --schedule-dialog-surface: var(--panel);
      --schedule-dialog-scrim: rgb(46 52 64 / 22%);
      --schedule-danger: var(--ink);
    }
    :root[data-theme="nord"] .schedule-list [data-status] { color: var(--ink); }
    :root[data-theme="nord"] .schedule-list [data-status="info"] { color: var(--muted); }
    :root[data-theme="nord"] .schedule-row .schedule-pill[data-status] { border-color: var(--border); background: #d8dee9; }
    :root[data-theme="nord"] .schedule-row .schedule-pill:first-of-type[data-status="scheduled"] { background: var(--schedule-success); }
    :root[data-theme="nord"] .schedule-row .schedule-pill:first-of-type[data-status="paused"] { background: var(--schedule-warning); }

    header:has(#schedule-create:not([hidden])) .header-row { min-height: 68px; padding-right: 214px; }
    #app[data-view="schedules"] #schedule-create { position: absolute; top: calc(12px + var(--top)); right: 62px; padding-inline: 9px; }
    #app[data-view="schedules"] header:has(#schedule-create:not([hidden])) #shell-more > summary { top: calc(12px + var(--top)); }
    #app[data-main-tab="schedules"] #shell-more > #shell-more-items {
      width: 280px; max-width: calc(100vw - 32px); margin-top: 0;
      padding: 6px; max-height: calc(100dvh - 94px); overflow: auto;
      background: color-mix(in srgb, var(--panel) 98%, transparent);
    }
    .schedule-daemon-summary { margin: 0; padding: 6px 10px; color: var(--muted); font-size: 13px; }
    .schedule-row .schedule-menu { display: grid; gap: 2px; }
    #app[data-view="schedules"] #connection { min-width: 0; }
    #app[data-view="schedules"] #connection-text { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }

    @media (max-width: 1099px) {
      #app[data-view="schedules"] { grid-template-columns: minmax(0, 1fr); }
    }
    @media (min-width: 1100px) {
      #app[data-view="schedules"]:not([data-detail]) { max-width: none; }
      #app[data-view="schedules"][data-detail] main { padding-top: 0; }
    }

    .schedule-list { display: grid; grid-template-columns: minmax(0, 1fr); align-items: start; gap: 12px; }
    .schedule-list > :not(.schedule-row) { grid-column: 1 / -1; }
    @media (min-width: 900px) { .schedule-list { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
    @media (min-width: 1440px) { .schedule-list { grid-template-columns: repeat(3, minmax(0, 1fr)); } }

    .schedule-empty-state {
      display: grid; gap: 10px; align-content: center; min-height: 180px; padding: 12px; text-align: center;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel); box-shadow: var(--shadow);
    }
    .schedule-empty-state h2 { margin: 0; font-size: 16px; }
    .schedule-empty-state p { color: var(--muted); font-size: 13px; }
    .schedule-row {
      display: grid; grid-template-columns: auto minmax(0, 1fr); gap: 10px;
      min-width: 0; padding: 10px; border: 1px solid var(--border); border-radius: 8px;
      background: var(--panel); overflow-wrap: anywhere;
    }
    .schedule-mark { display: grid; align-self: center; }
    .schedule-mark .icon { width: 18px; height: 18px; }
    .schedule-row-main { display: grid; gap: 2px; min-width: 0; }
    .schedule-row-main > span { color: var(--muted); font-size: 13px; }
    .schedule-row-title { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; }
    .schedule-row-actions { grid-column: 1 / -1; display: flex; flex-wrap: wrap; align-items: center; gap: 6px; }
    .schedule-pill {
      display: inline-flex; align-items: center; width: max-content; min-height: 24px; padding: 2px 7px;
      border: 1px solid var(--border); border-radius: 999px;
      background: color-mix(in srgb, var(--muted) 15%, var(--panel)); font-size: 13px;
    }
    .schedule-list [data-status] { color: var(--schedule-status, var(--schedule-info)); }
    .schedule-list [data-status="paused"] { --schedule-status: var(--schedule-warning); }
    .schedule-list [data-status="stopped"] { --schedule-status: var(--schedule-danger); }
    .schedule-list [data-status="scheduled"] { --schedule-status: var(--schedule-success); }
    .schedule-row .schedule-pill[data-status] {
      border-color: color-mix(in srgb, var(--schedule-status, var(--border)) 50%, var(--border));
    }
    .schedule-row .schedule-pill:first-of-type[data-status] {
      background: color-mix(in srgb, var(--schedule-status) 11%, var(--schedule-soft));
      font-weight: 600;
    }
    .schedule-primary, .schedule-control, .schedule-confirmation-actions button {
      display: inline-flex; align-items: center; justify-content: center; gap: 8px; min-height: 44px;
      padding: 0 12px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel);
      color: var(--ink); font-size: 16px; font-weight: 600; line-height: 1; text-decoration: none;
    }
    .schedule-primary { background: var(--schedule-brand, var(--accent)); border-color: transparent; color: var(--schedule-brand-text, var(--canvas)); }
    .schedule-primary:hover { filter: brightness(1.08); }
    .schedule-control:hover { background: var(--schedule-soft); }
    .schedule-row-menu[open] summary, .schedule-row-menu summary:hover, .schedule-row-menu summary:focus-visible {
      background: var(--schedule-menu-focus);
    }
    .schedule-row-actions .schedule-control { padding-inline: 10px; }
    .schedule-row-actions .schedule-control span { font-size: 13px; color: var(--muted); font-weight: 600; }
    .schedule-row-actions .schedule-control .icon { width: 14px; height: 14px; }
    .schedule-row-menu summary {
      display: grid; place-items: center; width: 36px; min-height: 40px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel); cursor: pointer; list-style: none;
    }
    .schedule-row-menu summary::-webkit-details-marker { display: none; }
    .schedule-row-menu summary .icon { stroke-width: 3; }

    .schedule-menu { border: 1px solid var(--border); border-radius: 8px; padding: 6px; box-shadow: var(--shadow); }
    .schedule-row .schedule-menu[popover] { background: color-mix(in srgb, var(--panel) 98%, transparent); }
    .schedule-row .schedule-menu-item, :is(#schedule-header-items, #agent-header-schedule) .schedule-menu-item {
      display: grid; grid-template-columns: 24px minmax(0, 1fr); align-items: center; gap: 2px 10px;
      width: 100%; min-height: 42px; padding: 7px 10px; border: 0; background: transparent; color: var(--ink);
      border-radius: 6px; text-decoration: none; text-align: left;
    }
    .schedule-row .schedule-menu-detail, :is(#schedule-header-items, #agent-header-schedule) .schedule-menu-detail {
      grid-template-columns: 28px minmax(0, 1fr); min-height: 50px; padding-block: 8px;
    }
    .schedule-row .schedule-menu-detail { padding-right: 3px; }
    .schedule-menu-detail .icon { grid-row: span 2; }
    .schedule-menu-item strong { font-size: 15px; line-height: 1.15; font-weight: 700; }
    .schedule-menu-item span { color: var(--muted); font-size: 13px; line-height: 1.2; }
    .schedule-menu-item .icon { width: 18px; height: 18px; color: var(--muted); }
    .schedule-row .schedule-menu-item:is(:hover, :focus-visible),
    :is(#schedule-header-items, #agent-header-schedule) .schedule-menu-item:is(:hover, :focus-visible) { background: var(--schedule-menu-focus); }
    .schedule-menu-item:focus-visible { outline-offset: -2px; }
    .schedule-row .schedule-danger, .schedule-menu-item.schedule-danger .icon,
    :is(#schedule-header-items, #agent-header-schedule) .schedule-danger { color: var(--schedule-danger); }
    .schedule-menu-separator { height: 1px; margin: 4px 6px; background: var(--border); }

    .schedule-agent-actions { position: relative; margin-left: auto; }
    .schedule-agent-actions summary { padding: 8px; cursor: pointer; }
    .schedule-agent-actions .schedule-menu :is(a, button) { display: block; width: 100%; padding: 8px; text-align: left; }
    .schedule-agent-actions .schedule-menu button { border: 0; background: none; cursor: pointer; }
    .schedule-agent-actions .schedule-menu button:hover { background: var(--selected); }
    .schedule-form { display: grid; gap: 12px; min-width: 0; }
    #schedule-loop-form { gap: 16px; max-width: 720px; margin-inline: auto; }
    #schedule-loop-form fieldset { display: grid; gap: 12px; min-width: 0; margin: 0; padding: 12px; border: 1px solid var(--subtle-border); border-radius: 8px; }
    #schedule-loop-form legend { padding: 0 4px; font-weight: 700; }
    .schedule-form .form-section-heading {
      padding: 8px 2px 5px; border-bottom: 1px solid var(--subtle-border); font-size: 13px;
      font-weight: 700; text-transform: uppercase;
    }
    .schedule-field, .schedule-file, .schedule-file-row {
      display: grid; align-content: start; min-width: 0; gap: 10px; padding: 12px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel);
    }
    #schedule-loop-form .schedule-field { gap: 4px; padding: 0; border: 0; background: none; }
    #schedule-loop-form .schedule-field label { font-size: 16px; font-weight: 650; }
    #schedule-loop-form .schedule-field span { font-size: 13px; line-height: 1.4; }
    #schedule-loop-form .schedule-field :is(input, select, textarea) { min-height: 42px; padding: 8px; border-radius: 6px; }
    #schedule-loop-form .schedule-field select { appearance: auto; }
    .schedule-field label { font-size: 13px; font-weight: 700; }
    .schedule-field span { color: var(--muted); font-size: 12px; line-height: 1.5; overflow-wrap: anywhere; }
    .schedule-field :is(input, select, textarea) {
      width: 100%; min-width: 0; min-height: 46px; padding: 10px 12px;
      color: var(--ink); font: inherit; line-height: 1.5; border: 1px solid var(--border); border-radius: 8px; background: var(--canvas);
    }
    .schedule-field select { appearance: none; }
    .schedule-field input[readonly] { background: color-mix(in srgb, var(--schedule-soft) 48%, var(--canvas)); }
    .schedule-field input::placeholder { color: var(--muted); opacity: .78; }
    .schedule-field textarea { resize: vertical; }
    .schedule-form-actions { display: flex; justify-content: flex-end; align-items: center; gap: 8px; }
    .schedule-form-status { margin: 0; grid-column: 1 / -1; }
    .schedule-form-status:empty { position: absolute; }
    .schedule-file { padding: 28px; }
    .schedule-file-row { grid-template-columns: auto minmax(0, 1fr) auto; align-items: center; padding: 10px; overflow-wrap: anywhere; }
    .schedule-file-mark {
      display: grid; place-items: center; width: 34px; height: 34px;
      border: 1px solid var(--border); border-radius: 8px; color: var(--muted); background: var(--schedule-soft);
    }
    .schedule-file-row .schedule-pill { min-height: 28px; padding-inline: 8px; color: var(--ink); background: var(--sunken, #1f2029); }
    :root[data-theme="nord"] .schedule-file-row .schedule-pill { background: #d8dee9; }
    .schedule-file p { color: var(--muted); font-size: 13px; }
    .schedule-form-error { padding: 12px; border: 1px solid var(--schedule-danger, #d97084); border-radius: 8px; overflow-wrap: anywhere; }
    #schedule-command-status { color: var(--muted); margin-top: 8px; }
    @media (min-width: 760px) {
      #schedule-form { grid-template-columns: repeat(2, minmax(0, 1fr)); }
      #schedule-form > :is(.form-section-heading, :has(> textarea), .schedule-form-actions, .schedule-form-error, a) { grid-column: 1 / -1; }
    }

    #schedule-confirmation {
      width: min(100% - 32px, 480px); max-width: none; max-height: calc(100dvh - 32px);
      padding: 0; border: 0; background: transparent; color: var(--ink);
    }
    :root[data-appearance="light"] #schedule-confirmation {
      --schedule-dialog-copy: var(--ink);
      --schedule-dialog-surface: var(--panel);
      --schedule-dialog-scrim: rgb(46 52 64 / 22%);
      --schedule-danger: var(--ink);
    }
    #schedule-confirmation::backdrop { background: var(--schedule-dialog-scrim); }
    #schedule-confirmation form {
      display: grid; grid-template-columns: auto minmax(0, 1fr); gap: 12px; padding: 16px;
      border: 1px solid color-mix(in srgb, var(--ink) 64%, var(--border)); border-radius: 12px;
      background: var(--schedule-dialog-surface);
    }
    .schedule-confirmation-mark {
      display: grid; place-items: center; width: 32px; height: 32px; border: 1px solid currentColor;
      border-radius: 50%; color: var(--schedule-danger); font-weight: 700;
    }
    #schedule-confirmation[data-intent="warning"] .schedule-confirmation-mark { color: var(--schedule-warning); }
    .schedule-confirmation-copy { display: grid; gap: 8px; }
    .schedule-confirmation-copy h2 { margin: 0; font-size: 18px; font-weight: 750; line-height: 1.2; }
    .schedule-confirmation-copy p { color: var(--schedule-dialog-copy); font-size: 14px; line-height: 1.5; }
    .schedule-confirmation-actions { display: flex; justify-content: flex-end; grid-column: 1 / -1; gap: 8px; }
    .schedule-confirmation-actions .schedule-primary { background: var(--schedule-brand); color: var(--schedule-brand-text); }
    .schedule-confirmation-actions .schedule-danger { color: var(--schedule-danger); border-color: color-mix(in srgb, var(--schedule-danger) 52%, var(--border)); }

    @media (max-width: 759px) {
      #app[data-view="schedules"]:not([data-detail]) > header:has(#schedule-create:not([hidden])) .header-row {
        min-height: 64px; padding-right: 116px;
      }
      #app[data-view="schedules"]:not([data-detail]) .header-text h1 { white-space: nowrap; text-overflow: ellipsis; overflow: hidden; }
      #app[data-view="schedules"] #schedule-create { top: calc(10px + var(--top)); width: 44px; padding: 0; }
      #app[data-view="schedules"] header:has(#schedule-create:not([hidden])) #shell-more > summary { top: calc(10px + var(--top)); }
      #schedule-create .icon { width: 24px; height: 24px; stroke-width: 2.5; }
      #schedule-create span { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
      .schedule-form { gap: 10px; }
      .schedule-form .form-section-heading { padding-top: 5px; }
      .schedule-field { gap: 7px; padding: 10px 12px; }
      #schedule-form .schedule-form-actions, #schedule-message-form .schedule-form-actions {
        display: grid; grid-template-columns: auto minmax(0, 1fr); position: sticky; bottom: var(--bottom); z-index: 1;
        margin: 0 -12px -12px; padding: 10px 12px; border-top: 1px solid var(--border);
        background: color-mix(in srgb, var(--panel) 97%, transparent);
      }
      .schedule-confirmation-actions { flex-direction: column; }
    }
    @media (max-width: 380px) {
      #app[data-view="schedules"] #schedule-create { right: 58px; }
      #schedule-form .schedule-form-actions, #schedule-message-form .schedule-form-actions { margin-inline: -8px; padding-inline: 8px; }
    }
  CSS

  ROUTES = <<~'JS'
    const isScheduleRoute = (hash) => /^#\/*(?:schedules\/?(?:\?|$)|schedule\/+[^/?]|agent\/[^/?]+\/loop\/?$)/.test(hash);
  JS

  CONFIRMATION = <<~'JS'
    (() => {
      const confirmDialog = document.getElementById("schedule-confirmation");
      let pending = false;
      window.addEventListener("hashchange", () => {
        if (confirmDialog.open) confirmDialog.close("cancel");
      });
      confirmDialog.addEventListener("keydown", event => {
        // Keep native dialog cancellation ahead of the open header menu's Escape handler.
        if (event.key === "Escape") event.stopPropagation();
      });

      window.confirmTychoAction = (button, { confirmTitle, confirmDescription, confirmLabel, confirmIntent = "danger" }) => {
        if (pending) return false;
        button.focus({ preventScroll: true });
        confirmDialog.querySelector("h2").textContent = confirmTitle;
        confirmDialog.querySelector("p").textContent = confirmDescription;
        confirmDialog.dataset.intent = confirmIntent;
        const accept = confirmDialog.querySelector('button[value="confirm"]');
        accept.textContent = confirmLabel;
        accept.className = confirmIntent === "danger" ? "schedule-danger" : "schedule-primary";
        confirmDialog.returnValue = "cancel";
        pending = true;
        return new Promise(resolve => {
          confirmDialog.addEventListener("close", () => {
            pending = false;
            resolve(confirmDialog.returnValue === "confirm");
          }, { once: true });
          confirmDialog.showModal();
        });
      };
    })();
  JS

  SCRIPT = <<~'JS'
    window.TnextScheduleBrowser = ({ request, heading, subtitle, displayTime, refreshAgent }) => {
      const main = document.getElementById("schedule-view");
      const create = document.getElementById("schedule-create");
      const headerItems = document.getElementById("schedule-header-items");
      const headerMenu = headerItems.closest("details");
      const daemonStatus = document.querySelector("[data-daemon-status]");
      const isList = (hash) => /^#\/*schedules\/?(?:\?|$)/.test(hash);
      let route, reply, generation = 0, flight;
      let commanding = false;
      const commandError = document.getElementById("schedule-command-error");
      const commandStatus = document.getElementById("schedule-command-status");
      const pendingRequests = new Map();
      let warning;
      const draftKey = () => "tnext.schedule.draft:" + route;
      const clearDraft = (key) => { try { sessionStorage.removeItem(key); } catch {} };

      function choices(form, field, value) {
        const select = form.elements[field];
        if (!select) return;
        const options = [...select.options];
        if (options.every(option => option.value !== value)) {
          select.add(new Option("Custom (" + value + ")", value));
        }
        select.value = value;
      }

      const catalogReads = new WeakMap();
      const catalogs = new WeakMap();

      function effectiveHarness(form) {
        const project = Array.from(form.querySelectorAll("[data-project]"))
          .find(item => item.dataset.project === form.elements.project_key.value);
        return form.elements.agent.value || project?.dataset.harnessDefault || "codex";
      }

      function updateEfforts(form, profile) {
        const effort = form.elements.reasoning_effort;
        const selected = effort.value;
        const model = profile.model_suggestions.find(item => item.value === form.elements.model.value);
        const suggestions = model?.reasoning_efforts?.length ? model.reasoning_efforts : profile.reasoning_effort_suggestions;
        effort.replaceChildren(new Option("Project default", ""), ...suggestions.map(item => new Option(item, item)));
        effort.disabled = profile.adapter === "agy" || (!selected && profile.adapter === "dsh" && !suggestions.length);
        choices(form, "reasoning_effort", effort.disabled ? "" : selected);
      }

      async function discoverChoices(form, harness) {
        const loading = {};
        catalogReads.set(form, loading);
        try {
          const profile = await request("/harnesses/" + encodeURIComponent(harness) + "/catalog");
          if (!form.isConnected || form.dataset.pending || catalogReads.get(form) !== loading) return;
          catalogs.set(form, profile);
          const model = form.elements.model;
          const modelValue = model.value;
          model.replaceChildren(new Option("Project default", ""), ...profile.model_suggestions.map(item => {
            const label = item.label && item.label !== item.value ? item.label + " (" + item.value + ")" : item.value;
            return new Option(label, item.value);
          }));
          choices(form, "model", modelValue);
          updateEfforts(form, profile);
        } catch {
          // The stored and offline choices stay available.
        }
      }

      function updateChoices(form, harnessChanged = false) {
        if (!form.elements.agent) return;
        catalogs.delete(form);
        const harness = effectiveHarness(form);
        for (const field of ["model", "reasoning_effort"]) {
          const select = form.elements[field];
          const value = select.value;
          const template = form.querySelector(`template[data-harness="${harness}"][data-field="${field}"]`);
          if (template) select.replaceChildren(template.content.cloneNode(true));
          select.disabled = field === "reasoning_effort" && Boolean(template?.hasAttribute("data-effort-disabled")) && !value;
          if (field !== "model" || value || !harnessChanged) {
            choices(form, field, select.disabled ? "" : value);
          }
        }
        void discoverChoices(form, harness);
      }

      function restoreDraft(form) {
        const end = form.elements.ends_at;
        if (end?.dataset.endsAt) {
          end.value = displayTime.wall(new Date(end.dataset.endsAt)).slice(0, 16);
        }
        let draft;
        try { draft = JSON.parse(sessionStorage.getItem(draftKey())); } catch {}
        if (draft) {
          if (draft.ends_at_instant && end) {
            end.dataset.endsAt = draft.ends_at_instant;
            draft.ends_at = displayTime.wall(new Date(draft.ends_at_instant)).slice(0, 16);
          }
          for (const [name, value] of Object.entries(draft)) {
            const field = form.elements[name];
            if (field?.name === name && !field.readOnly && !["model", "reasoning_effort"].includes(name)) field.value = value;
          }
          const loopTemplate = form.elements.loop_template;
          if (loopTemplate && draft.loop_template) {
            const selected = loopTemplate.selectedOptions[0];
            if (!selected) loopTemplate.value = "";
            if (draft.loop_copied) form.elements.message.value = selected?.dataset.prompt || "";
          }
          for (const name of ["model", "reasoning_effort"]) {
            if (Object.hasOwn(draft, name) && !form.elements[name]?.disabled) choices(form, name, draft[name]);
          }
        }
        updateChoices(form);
      }

      function refreshDaemonActions(html) {
        const focused = document.activeElement;
        const hadCommandFocus = headerMenu.open && headerItems.contains(focused) &&
          focused.matches("[data-schedule-command]");
        refreshMarkup(headerItems, html);
        // Return to the trigger when the poll removes a command. Enter on the
        // trigger toggles the menu, and arrow keys can reach the new commands.
        if (hadCommandFocus && headerMenu.open && !focused.isConnected && document.activeElement === document.body) {
          headerMenu.querySelector("summary").focus({ preventScroll: true });
        }
      }

      function paint(data) {
        heading.textContent = data.title;
        if (data.subtitle) subtitle.textContent = data.subtitle;
        create.hidden = !data.can_create;
        const list = isList(route);
        if (list) {
          daemonStatus.textContent = data.daemon_status || "";
          if (reply?.daemon_actions !== data.daemon_actions) refreshDaemonActions(data.daemon_actions || "");
        }
        if (reply && (reply.html === data.html || !list)) {
          reply = data;
          return;
        }
        refreshMarkup(main, data.html);
        reply = data;
        const form = main.querySelector("form");
        if (form) restoreDraft(form);
      }

      async function refresh(replace = false, opening = false) {
        if (!route || (!opening && !isList(route)) || (flight && !replace)) return;
        flight?.abort();
        const controller = new AbortController();
        flight = controller;
        const observed = route;
        try {
          const data = await request("/schedule-view?route=" + encodeURIComponent(route), { signal: AbortSignal.any([controller.signal, AbortSignal.timeout(15000)]) });
          if (controller === flight && observed === location.hash) paint(data);
        } catch (error) {
          if (controller !== flight || observed !== location.hash || reply) return;
          create.hidden = true;
          if (isList(route)) main.replaceChildren(document.getElementById("schedule-unavailable").content.cloneNode(true));
          else main.textContent = error.message;
        } finally {
          if (controller === flight) flight = null;
        }
      }

      function show(authorized) {
        const schedule = authorized && isScheduleRoute(location.hash);
        const next = schedule ? location.hash : null;
        main.hidden = !schedule;
        if (next !== route) {
          route = next;
          generation++;
          flight?.abort();
          flight = null;
          reply = null;
          main.replaceChildren();
          create.hidden = true;
          headerItems.replaceChildren();
          daemonStatus.textContent = "";
          if (route && isList(route)) main.append(document.getElementById("schedule-loading").content.cloneNode(true));
          if (route) refresh(false, true);
        }
        if (schedule) {
          if (reply) paint(reply);
          else heading.textContent = isList(location.hash) ? "Schedules" : "Loading schedule";
        }
        return schedule;
      }

      async function runCommand(button) {
        if (commanding) return;
        const origin = location.hash;
        if (button.dataset.confirmTitle) {
          commanding = true;
          let confirmed;
          try { confirmed = await window.confirmTychoAction(button, button.dataset); }
          finally { commanding = false; }
          if (!confirmed || origin !== location.hash) return;
        } else if (button.dataset.confirm && !window.confirm(button.dataset.confirm)) {
          return;
        }

        const menu = button.closest("details");
        if (menu) {
          menu.open = false;
          menu.querySelector("summary").focus();
        }
        button.disabled = true;
        commanding = true;
        commandError.hidden = true;
        commandStatus.textContent = "Updating schedule…";
        commandStatus.hidden = false;
        const path = button.dataset.scheduleCommand;
        const occurrence = /\/(?:run|resume-and-run)$/.test(path);
        const storageKey = "tnext.schedule.request:" + path;
        if (occurrence && !pendingRequests.has(path)) {
          let stored;
          try { stored = sessionStorage.getItem(storageKey); } catch {}
          pendingRequests.set(path, stored || crypto.randomUUID());
          try { sessionStorage.setItem(storageKey, pendingRequests.get(path)); } catch {}
        }
        const clearRequest = () => {
          pendingRequests.delete(path);
          try { sessionStorage.removeItem(storageKey); } catch {}
        };
        try {
          const body = occurrence ? JSON.stringify({ client_request_id: pendingRequests.get(path) }) : undefined;
          const data = await request(path, { method: button.dataset.method, body });
          if (occurrence) {
            if (data.accepted !== true || !data.occurrence_id) throw Error("The schedule response could not be confirmed. Try again to check it.");
            clearRequest();
          }
          if (location.hash !== origin) return;
          let status;
          if (path.endsWith("/archive-sessions")) {
            const issues = [];
            for (const [label, entries] of [["skipped", data.skipped], ["failed", data.failed]]) {
              if (!entries?.length) continue;
              const details = entries.map(item => item.schedule_key + (item.error ? ": " + item.error : ""));
              issues.push(entries.length + " " + label + " (" + details.join("; ") + ")");
            }
            status = issues.join(" / ");
          } else if (path.endsWith("/archive-session") && !data.archived) {
            status = "No current session to archive.";
          }
          commandStatus.textContent = status || "";
          commandStatus.hidden = !status;
          if (!status) announceAction(data.queued ? "Schedule run queued." : "Schedule updated.");
        } catch (error) {
          if (occurrence && error.status >= 400 && error.status < 500) clearRequest();
          if (location.hash === origin) {
            commandStatus.hidden = true;
            commandStatus.textContent = "";
            const end = error.details?.ends_at;
            if (end && error.message.endsWith(end)) {
              const time = document.createElement("time");
              time.dateTime = time.textContent = end;
              commandError.replaceChildren(error.message.slice(0, -end.length), time);
            } else {
              commandError.textContent = error.message;
            }
            commandError.hidden = false;
          }
        } finally {
          commanding = false;
          button.disabled = false;
          if (location.hash === origin) {
            if (isList(route || "")) {
              refresh(true);
            } else {
              refreshAgent();
            }
          }
        }
      }
      function focusOpeningItem(event) {
        const disclosure = event.target;
        if (disclosure.open && document.activeElement === disclosure.querySelector("summary")) {
          disclosure.querySelector('[role="menuitem"]')?.focus({ preventScroll: true });
        }
      }
      main.addEventListener("toggle", event => {
        if (event.target.matches(".schedule-row-menu")) focusOpeningItem(event);
      }, true);
      window.addEventListener("hashchange", () => {
        commandError.hidden = true;
        commandStatus.hidden = true;
        commandStatus.textContent = "";
        if (warning && warning.hash === location.hash) {
          commandError.textContent = warning.message;
          commandError.hidden = false;
        }
        warning = null;
      });

      function saveDraft(event) {
        const form = event.target.closest("form");
        if (!form) return;
        const draft = Object.fromEntries(new FormData(form));
        if (draft.ends_at) {
          try { draft.ends_at_instant = displayTime.instant(draft.ends_at, form.elements.ends_at.dataset.endsAt); } catch {}
        }
        if (draft.loop_template) {
          draft.loop_copied = form.elements.loop_template.selectedOptions[0]?.dataset.prompt === draft.message;
        }
        try { sessionStorage.setItem(draftKey(), JSON.stringify(draft)); } catch {}
      }

      main.addEventListener("input", saveDraft);
      main.addEventListener("change", event => {
        if (["agent", "project_key"].includes(event.target.name)) updateChoices(event.target.form, true);
        if (event.target.name === "model") {
          const profile = catalogs.get(event.target.form);
          if (profile) updateEfforts(event.target.form, profile);
        }
        if (event.target.name === "loop_template") {
          event.target.form.elements.message.value = event.target.selectedOptions[0]?.dataset.prompt || "";
        }
        saveDraft(event);
      });
      main.addEventListener("click", event => {
        const cancel = event.target.closest("[data-schedule-cancel]");
        if (!cancel) return;
        clearDraft(draftKey());
        if (cancel.tagName === "BUTTON") location.hash = "#schedules";
      });
      main.addEventListener("submit", async event => {
        event.preventDefault();
        const form = event.target;
        if (form.dataset.pending) return;
        const error = form.querySelector("[role=alert]");
        const payload = Object.fromEntries(new FormData(form));
        const loop = form.id === "schedule-loop-form";
        if (loop && payload.message !== form.elements.loop_template.selectedOptions[0]?.dataset.prompt) {
          delete payload.loop_template;
        }
        if (form.id === "schedule-form") {
          payload.message_source = "inline";
          if (!Object.hasOwn(payload, "reasoning_effort")) payload.reasoning_effort = "";
        }
        const observed = generation;
        const key = draftKey();
        const inputs = [...form.elements].filter(item => !item.disabled && item.type !== "hidden");
        const status = form.querySelector(".schedule-form-status");
        status.textContent = loop ? "Starting loop…" : "Saving schedule…";
        status.focus({ preventScroll: true });
        for (const item of inputs) item.disabled = true;
        form.dataset.pending = "true";
        error.hidden = true;
        try {
          if (payload.ends_at) payload.ends_at = displayTime.instant(payload.ends_at, form.elements.ends_at.dataset.endsAt);
          const action = form.getAttribute("action");
          const data = await request(action, { method: form.dataset.method, body: JSON.stringify(payload) });
          if (observed !== generation) return;
          const agentKey = decodeURIComponent(action.split("/")[2] || "");
          const valid = loop
            ? data.schedule?.key === payload.schedule_key && data.agent?.key === agentKey
            : form.id === "schedule-form"
            ? data.schedule?.key === payload.key.trim() && typeof data.schedule.name === "string" &&
                typeof data.schedule.cron === "string" && typeof data.schedule.project_key === "string" &&
                ["inline", "file"].includes(data.schedule.message_source)
            : data.message?.key === agentKey && typeof data.message.content === "string";
          if (!valid) throw new Error("The saved response could not be confirmed. Check the saved version before trying again.");
          clearDraft(key);
          const destination = loop ? "#agent/" + encodeURIComponent(agentKey) : "#schedules";
          if (data.warning) warning = { hash: destination, message: data.warning };
          location.hash = destination;
        } catch (failure) {
          if (observed !== generation) return;
          error.textContent = failure.message;
          error.hidden = false;
          error.focus();
        } finally {
          status.textContent = "";
          delete form.dataset.pending;
          for (const item of inputs) item.disabled = false;
        }
      });
      return { show, refresh, runCommand, listActive: () => Boolean(route && isList(route)) };
    };
  JS
end
