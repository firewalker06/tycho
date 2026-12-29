# frozen_string_literal: true

module TnextAgentPanelBrowser
  STYLE = <<~CSS
    .task-side-controls { display: flex; width: fit-content; max-width: 100%; overflow-x: auto; scrollbar-width: none;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel); }
    .task-side-controls[data-action-strip] { gap: 0; padding: 0; scroll-padding-inline: 0; }
    .task-side-controls[data-action-strip][data-strip-scrolled] { mask-image: none; }
    .task-side-controls > :is(button, a) { display: inline-flex; flex: none; align-items: center;
      gap: 6px; min-height: 44px; padding: 0 10px; border: 0; border-radius: 0; text-decoration: none;
      background: transparent; color: var(--ink); font-weight: 700; }
    #app .task-side-controls > :is(button, a) { color: var(--ink); }
    #app .task-side-controls > :is(button, a):is([aria-pressed="true"], [aria-current="page"]) {
      background: var(--selected); color: var(--accent); }
    .task-side-controls > :is(button, a):focus-visible { outline-offset: -3px; }
    .task-side-controls > :is(button, a) .icon { width: 16px; height: 16px; }
    :root[data-appearance="light"] #app .task-side-controls > :is([aria-pressed="true"], [aria-current="page"]) {
      background: var(--canvas); }
    #agent-header-views:empty, #agent-header-layout:empty, #agent-header-schedule:empty { display: none; }
    #agent-header-views:has(> *) { flex: 0 1 auto; min-width: 0; margin-inline-start: auto; }
    #agent-header-layout { flex: none; }
    #agent-header-schedule { flex: none; }
    #agent-header-schedule summary { display: grid; width: 42px; height: 42px; place-items: center;
      border: 0; border-radius: 8px; color: var(--accent); background: transparent; list-style: none; }
    #agent-header-schedule summary::-webkit-details-marker { display: none; }
    #agent-header-schedule summary .icon { width: 18px; height: 18px; }
    #agent-header-schedule summary:is(:hover, :focus-visible), #agent-header-schedule details[open] summary { background: var(--selected); }
    #agent-header-schedule [data-status="paused"] summary { color: var(--theme-warning, var(--accent)); }
    #agent-header-schedule [data-status="stopped"] summary { color: var(--danger); }
    #agent-header-layout .agent-panel-menu > summary { border: 1px solid var(--border); border-radius: 8px; }
    [data-agent-extra-controls] { margin: 4px 0; }
    .agent-panel-grid { min-width: 0; }
    .agent-pane, [data-panel-scroll] { min-width: 0; min-height: 0; }
    [data-panel-scroll] { overflow: auto; overscroll-behavior: contain; }
    #task-summary { container-type: inline-size; }
    .agent-summary-heading { display: grid; grid-template-columns: minmax(0, 1fr) auto; align-items: start;
      gap: 12px; min-width: 0; min-height: 44px; margin-bottom: 24px; }
    .agent-summary-heading > div { display: flex; min-height: 44px; min-width: 0; gap: 8px; align-items: center; }
    #task-agent-view .agent-summary-heading h2 { flex: none; margin: 0 0 0 2px; font-size: 13px;
      text-transform: uppercase; white-space: nowrap; }
    .agent-summary-heading .task-summary-info { color: var(--muted); font-size: 13px; line-height: 1.35; }
    .task-summary-navigation { display: flex; gap: 4px; }
    #task-summary .task-summary-navigation > :is(a, button) { display: grid; place-items: center;
      width: 44px; height: 44px; padding: 0; border: 0; border-radius: 8px; background: transparent; color: var(--muted); }
    .task-summary-navigation .icon { width: 16px; height: 16px; }
    #task-summary .task-summary-navigation button:disabled { opacity: .35; }
    #task-summary #task-metrics { grid-template-columns: repeat(2, minmax(0, 1fr)); margin: 0; }
    #task-summary #task-metrics > div { min-height: 63px; padding: 8px 10px; border-radius: 8px;
      background: color-mix(in srgb, var(--muted) 18%, var(--panel)); }
    :root[data-theme="dracula"] #task-summary #task-metrics > div { background: #44475a; }
    :root[data-theme="nord"] #task-summary #task-metrics > div { background: #d8dee9; }
    #task-summary #task-result { margin-top: 0; }
    .task-summary-freshness { display: grid; grid-template-columns: auto minmax(0, 1fr); gap: 12px;
      margin-block-end: 12px; padding: 12px; border: 1px solid var(--border); border-radius: 12px;
      background: var(--panel); color: var(--muted); font-size: 13px; }
    .task-summary-freshness::before { content: "i"; display: grid; place-items: center; width: 24px; height: 24px;
      border: 1px solid currentColor; border-radius: 50%; color: var(--result-clip); font-weight: 700; }
    .task-summary-freshness[data-intent="warning"]::before { content: "!"; color: var(--theme-warning, var(--accent)); }
    .task-summary-freshness .ui-alert__title { display: block; margin-bottom: 4px; color: var(--ink); }
    .task-summary-freshness .ui-button { grid-column: 2; justify-self: start; display: inline-flex; align-items: center; min-height: 44px;
      padding-inline: 10px; border: 1px solid var(--border); border-radius: 8px; color: var(--ink); }
    .task-summary-freshness .ui-button:hover { background: var(--selected); }
    .task-summary-delegation { margin-block-start: 12px; }
    .task-summary-delegation h3 { margin: 0 0 8px; font-size: 13px; }
    :is(.task-summary-delegation, [aria-label="Summary delegated actions"]) ul { list-style: none; margin: 0; padding: 0; }
    .task-summary-delegated-row { display: flex; align-items: center; justify-content: space-between; gap: 8px;
      padding-inline: 10px; min-height: 44px; border-block-end: 1px solid var(--border); overflow-wrap: anywhere; }
    .task-summary-delegated-row a { display: inline-flex; align-items: center; min-height: 44px; }
    #task-summary .task-summary-text > :first-child { margin-top: 0; }
    #task-summary .task-summary-text > p + p { margin-top: 16px; }
    #task-summary #task-outcome { color: var(--muted); font-size: 13px; line-height: 22px; }
    @container (min-width: 400px) {
      #task-summary #task-metrics { grid-template-columns: repeat(3, minmax(0, 1fr)); }
    }
    .agent-summary-actions { display: flex; flex-wrap: wrap; justify-content: end; gap: 4px; }
    .agent-panel-menu { position: relative; }
    .agent-panel-menu > summary { display: flex; align-items: center; justify-content: center; gap: 4px; min-width: 44px; min-height: 44px; cursor: pointer; }
    .agent-panel-menu > summary::-webkit-details-marker { display: none; }
    .agent-panel-menu[open] > summary { background: var(--selected); border-radius: 8px; }
    .agent-panel-popover { position: absolute; inset: 100% 0 auto auto; z-index: 4; display: grid; gap: 4px;
      width: max-content; max-width: min(250px, 72vw); max-height: min(48dvh, 320px); overflow: auto; padding: 6px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel); box-shadow: var(--shadow); }
    .agent-panel-popover button { display: flex; align-items: center; gap: 8px; text-align: start; }
    .agent-panel-popover [aria-checked="true"] { background: var(--selected); }
    .agent-panel-popover .task-attachment { margin: 0; }
    #task-agent-dock { min-width: 0; }
    #task-dock-resources {
      display: grid; flex: none; place-items: center; width: 36px; height: 44px;
      padding: 0; border: 0; background: transparent; color: var(--muted);
    }
    #task-dock-resources .icon { width: 19px; height: 19px; }
    #task-dock-resources:hover { background: var(--selected); }
    #task-agent-resource-panel {
      position: fixed; inset: auto auto var(--agent-resource-bottom, 56px) var(--agent-resource-left, 12px);
      width: min(320px, calc(100vw - 24px)); margin: 0; padding: 8px; border-radius: 8px;
      border: 1px solid var(--border); background: var(--panel); color: var(--ink); box-shadow: var(--shadow); }
    #task-agent-resource-panel [data-agent-extra-controls] { flex-direction: column; align-items: stretch; }
    #task-agent-view:has(#task-composer:not([hidden]) #task-editor-attachments:not([hidden]))
      #task-agent-resource-panel .attachment-collection, #task-editor #task-dock-resources { display: none; }
    #task-agent-view[data-panel-workspace] { height: 100%; min-height: 0; display: flex; flex-direction: column; }
    #task-agent-view[data-panel-workspace] #task-agent-fragment,
    #task-agent-view[data-panel-workspace] [data-agent-result] { flex: 1; min-height: 0; display: flex; flex-direction: column; }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) {
      grid-template-columns: minmax(0, 1fr); max-width: none; height: 100dvh;
    }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) > main { min-height: 0; overflow: hidden; padding-bottom: 0; }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) .header-row {
      min-height: 66px; column-gap: 8px;
      padding-left: max(12px, calc(var(--left) + 4px));
      padding-right: max(12px, calc(var(--right) + 4px));
    }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) :is(#title, #connection-text) {
      min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) .header-text { position: relative; padding-bottom: 17px; transform: translateY(-2px); }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) #connection {
      position: absolute; top: 23px; left: 0; width: max-content; max-width: min(230px, calc(100vw - 145px)); }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) #task-copy-session {
      align-self: start; width: 24px; min-height: 24px; padding: 0; border: 0; background: transparent;
      color: var(--muted); margin: 3px 0 0; }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) #task-copy-session .icon { width: 18px; height: 18px; }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) #task-conversation-actions { margin-inline-start: auto; }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])):has(#agent-header-views > *, #agent-header-schedule > *) #task-conversation-actions {
      margin-inline-start: 0; }
    #app:has(#agent-header-views:empty) #agent-header-schedule { margin-inline-start: auto; }
    #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) #task-conversation-actions > summary {
      border-color: transparent; background: transparent; }
    [data-panel-workspace] .agent-panel-grid {
      flex: 1; min-height: 0; display: grid; grid-template-columns: repeat(var(--panel-slots, 1), minmax(0, 1fr));
      grid-template-rows: minmax(0, 1fr) auto; gap: 0 12px; padding-bottom: var(--bottom);
    }
    [data-panel-workspace] .agent-pane { grid-row: 1; display: grid; grid-template-rows: minmax(0, 1fr); }
    [data-panel-workspace] [data-agent-pane="conversation"] [data-panel-payload] {
      display: flex; flex-direction: column; height: 100%; min-height: 0;
    }
    [data-panel-workspace] #task-conversation-settings { max-height: 50%; overflow-y: auto; }
    [data-panel-workspace] #task-conversation:not(:has([data-inquiry-editor]:not([hidden]))) {
      flex: 1; display: flex; flex-direction: column; min-height: 0;
    }
    [data-panel-workspace] #task-conversation:not(:has([data-inquiry-editor]:not([hidden]))) .task-conversation-scroll {
      flex: 1; min-height: 0; max-height: none;
    }
    [data-panel-workspace] [data-agent-dock-slot] { min-width: 0; grid-column: 1; grid-row: 2; }
    [data-panel-workspace] #task-agent-dock { overflow: auto; max-height: min(43dvh, 360px); }
    [data-panel-workspace] .agent-panel-grid:has(> [data-agent-pane="conversation"]:not([hidden]))
      #task-agent-dock:has(#task-composer:not([hidden]) :is(#task-review-context:not([hidden]), #task-upload-list-group:not([hidden]),
        #task-missing-files:not(:empty), #task-upload-error:not(:empty))) { max-height: min(70dvh, 580px); }
    [data-panel-workspace] .agent-panel-grid:has(> [data-agent-pane="conversation"]:not([hidden]))
      #task-agent-dock:has(#task-composer:not([hidden]) #task-upload-list-group:not([hidden])) { max-height: min(85dvh, 720px); }
    [data-panel-workspace] #task-composer textarea { height: min(92px, 18dvh); max-height: 18dvh; font-size: 16px; padding: 10px 52px 10px 12px; resize: none; }
    [data-panel-workspace] #task-agent-dock { position: relative; padding: 8px 8px 6px; border: 1px solid var(--border); border-radius: 0 0 8px 8px; }
    [data-panel-workspace] .task-turn-actions:has(#task-stop:not([hidden])) { justify-content: flex-end; margin-bottom: 8px; }
    [data-panel-workspace] #task-stop { display: inline-flex; align-items: center; justify-content: center; gap: 8px;
      min-height: 38px; padding: 0 13px; border: 1px solid color-mix(in srgb, var(--theme-warning, #ffb86c) 55%, var(--border));
      border-radius: 999px; background: transparent; color: var(--theme-warning, #ffb86c); font-size: 13px; font-weight: 700; }
    [data-panel-workspace] #task-stop::before { content: ""; width: 12px; height: 12px; border: 1.5px solid currentColor; border-radius: 2px; }
    [data-panel-workspace] #task-composer { margin-top: 0; }
    [data-panel-workspace] #task-composer:has(#task-turn-prompt) { position: relative; }
    [data-panel-workspace] #task-composer [aria-label="Prompt actions"] { min-height: 44px; padding: 0; }
    [data-panel-workspace] #task-composer:has(:is(#task-review-context, #task-upload-list-group):not([hidden])) > [data-action-strip] {
      position: sticky; bottom: 0; z-index: 1; background: var(--canvas);
    }
    [data-panel-workspace] #task-queue-panel:not(:has([data-task-queue], [data-queue-error]:not(:empty), button:not([hidden]))) {
      display: none; }
    [data-panel-workspace] #task-composer :is(#task-editor-open, #task-speech) { position: absolute; inset-inline-end: 4px; min-height: 40px; }
    [data-panel-workspace] #task-composer #task-editor-open { inset-block-start: 3px; }
    [data-panel-workspace] #task-composer #task-speech { inset-block-start: 44px; color: var(--muted); }
    [data-panel-workspace] :is(#task-upload-error, #task-speech-status, #task-agent-status):empty { display: none; }
    [data-panel-workspace] #task-send-prompt { border-color: var(--accent); background: var(--accent);
      color: var(--canvas); font-weight: 700; flex: 0 0 auto; }
    @media (max-width: 899px) {
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) > main { padding-top: 14px; }
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) .header-row { min-height: 69px; gap: 10px; }
      #app:has(#task-agent-view[data-agent-selected="summary"]:not([hidden])) .header-row { min-height: 65px; }
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) .header-mark { flex-basis: 42px; }
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) .header-text { max-width: min(160px, calc(100vw - 215px)); }
      [data-panel-workspace] #task-agent-dock > nav { padding: 10px 6px 12px 0; }
      [data-panel-workspace] #task-agent-dock .task-side-controls > [data-panel-toggle] { padding-inline: 9px; }
      [data-panel-workspace] #task-agent-dock .task-side-controls > [data-panel-toggle="conversation"] { padding-inline-start: 10px; }
      [data-panel-workspace]:has([data-agent-pane="review"]:not([hidden])) #task-agent-dock #task-composer { display: none; }
      [data-panel-workspace] #task-agent-dock:has(#task-stop:not([hidden])) > nav .task-side-controls { width: calc(100% - 80px); }
      [data-panel-workspace] #task-agent-dock:has(#task-stop:not([hidden])) .task-turn-actions {
        position: absolute; right: 12px; top: 16px; margin: 0; }
      [data-panel-workspace] #task-agent-dock { margin-top: 12px; border: 0; border-top: 1px solid var(--border); padding: 0 6px 6px; background: var(--panel); }
    }
    @media (min-width: 900px) {
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) > main { padding-top: 8px; }
      [data-panel-workspace] .agent-panel-grid { padding-bottom: 12px; }
      [data-panel-workspace] .agent-pane[data-agent-pane="conversation"] { margin-top: -8px; }
      [data-panel-workspace] .agent-pane:not([data-agent-pane="conversation"]) { grid-row: 1 / span 2; }
      [data-panel-workspace] #task-focus:has(.focus-groups) { border: 0; border-radius: 0; }
      [data-panel-workspace] :is(#task-focus, #task-summary) { margin-inline-end: 4px; }
    }
    @media (min-width: 1100px) {
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) { grid-template-columns: 56px minmax(0, 1fr); }
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) #primary-nav a { grid-template-columns: 1fr; justify-items: center; }
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) #rail-settings { justify-content: center; }
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) :is(#primary-nav, #rail-settings) span {
        position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%);
      }
    }
    @media (min-width: 900px) and (max-width: 1099px) {
      #app:has(#task-agent-view[data-panel-workspace]:not([hidden])) > main { padding-bottom: 0; }
    }
    [data-panel-workspace] #task-agent-dock:has([data-task-queue][open]) { max-height: min(80dvh, 680px); }
  CSS

  SCRIPT = <<~'JS'
    window.TnextAgentPanels = {
      mount({ view, fragment, focusBoard }) {
        const dock = document.getElementById("task-agent-dock");
        const headerViews = document.getElementById("agent-header-views");
        const headerLayout = document.getElementById("agent-header-layout");
        const headerSchedule = document.getElementById("agent-header-schedule");
        const resources = document.getElementById("task-dock-resources");
        const resourceSlot = document.getElementById("task-agent-resource-panel");
        const narrow = matchMedia("(max-width: 899px)");
        const wide = matchMedia("(min-width: 1440px)");
        const states = new Map();
        const peers = new Map();
        const payloads = new Map();
        const modes = ["balanced", "wide", "full"];
        let state, route, managed = false, root, strip, nav, extras, layoutHome, mobileSelection;

        resourceSlot.addEventListener("beforetoggle", event => {
          if (event.newState !== "open") return;
          const anchor = resources.getBoundingClientRect();
          const style = getComputedStyle(document.documentElement);
          const viewport = window.visualViewport;
          const edge = name => Math.max(12, parseFloat(style.getPropertyValue(name)) || 0);
          const origin = viewport?.offsetLeft || 0;
          const left = origin + edge("--left");
          const right = origin + (viewport?.width || innerWidth) - edge("--right");
          const width = Math.min(right - left, 320);
          resourceSlot.style.width = width + "px";
          resourceSlot.style.setProperty("--agent-resource-left", Math.max(left, Math.min(anchor.x, right - width)) + "px");
          resourceSlot.style.setProperty("--agent-resource-bottom", innerHeight - anchor.top + 6 + "px");
        });

        function restoreState(key) {
          if (!states.has(key)) states.set(key, { open: [], conversation: true, mobileChat: false, scroll: new Map(), focusConsidered: false });
          return states.get(key);
        }
        const slots = () => narrow.matches ? 1 : wide.matches ? 3 : 2;
        const pane = kind => root?.querySelector('[data-agent-pane="' + kind + '"]');
        const port = kind => pane(kind)?.querySelector("[data-panel-scroll]");
        const visible = kind => pane(kind) && !pane(kind).hidden;
        const agentHref = () => "#agent/" + encodeURIComponent(route.key);
        const remove = kind => { state.open = state.open.filter(peer => peer !== kind); };
        const kindFor = selection => selection?.review ? "review" : selection?.attachment ? "attachment" : selection?.summary ? "summary" : "conversation";

        function paneScroll(element) {
          if (element.dataset.agentPane === "focus") return element.querySelector(".focus-groups") || element.firstElementChild;
          if (element.dataset.agentPane === "conversation") {
            return element.querySelector(".task-conversation-scroll") || element.firstElementChild;
          }
          return element.firstElementChild;
        }

        function recordScroll() {
          if (!root || !state) return;
          for (const element of root.querySelectorAll("[data-agent-pane]:not([hidden])")) {
            const scroll = paneScroll(element);
            state.scroll.set(element.dataset.agentPane, [scroll.scrollLeft, scroll.scrollTop]);
          }
        }

        function detach() {
          recordScroll();
          nav?.remove();
          headerViews.replaceChildren();
          headerLayout.replaceChildren();
          headerSchedule.replaceChildren();
          if (resourceSlot.matches(":popover-open")) resourceSlot.hidePopover();
          resources.hidden = true;
          resourceSlot.replaceChildren();
          view.append(dock);
          focusBoard.park();
          payloads.clear();
          root = null;
          strip = nav = extras = layoutHome = mobileSelection = null;
        }

        function select(next, inWorkspace) {
          const previous = route;
          // History can hide a pane without a toolbar action.
          if (previous?.key !== next?.key) detach();
          else recordScroll();
          route = next;
          managed = inWorkspace;
          view.toggleAttribute("data-panel-workspace", Boolean(next && inWorkspace));
          state = next ? restoreState(next.key) : null;
          if (!state) return;
          if (!managed) {
            update();
            return;
          }
          const kind = kindFor(next);
          const previousKind = kindFor(previous);
          if (previous?.key === next.key && kind === "conversation" && previousKind !== "conversation") {
            state.mobileChat = previousKind !== "attachment" || !state.open.includes("focus");
          }
          if (next.review) {
            state.conversation = true;
            open("review", true);
          } else if (kind !== "conversation") open(kind);
          update();
        }

        function open(kind, exclusive = false) {
          remove(kind);
          if (exclusive) state.open = [];
          state.open = [...state.open, kind].slice(-2);
          state.mobileChat = false;
        }

        function toggle(kind, link = null) {
          if (!state || !managed) return;
          recordScroll();
          if (kind === "conversation") {
            if (route.summary && visible("conversation")) {
              remove("summary");
              state.mobileChat = true;
              location.hash = agentHref();
            } else if (route.summary && narrow.matches) {
              state.mobileChat = true;
              location.hash = agentHref();
            } else if (narrow.matches) state.mobileChat = true;
            else if (state.open.length) {
              const showedChat = visible("conversation");
              state.conversation = !showedChat;
              if (!showedChat) restoreBalanced();
            }
            update();
            return;
          }
          if (visible(kind)) {
            const returned = (kind === "attachment" || kind === "review") && peers.get(kind)?.close?.() === true;
            remove(kind);
            if (!state.open.length) state.mobileChat = true;
            if (!returned && kind === kindFor(route)) navigateRemaining();
          } else {
            if (kind === "summary" && !route.summary) {
              // The hash change opens the pane. A rapid Back can skip that route.
              location.hash = link?.hash || agentHref() + "/summary";
              revealActiveButton(kind);
              return;
            }
            if (kind === "focus") {
              state.focusConsidered = true;
              focusBoard.opened();
            }
            if ((kind === "attachment" || kind === "review") && peers.get(kind)?.open?.(link) === false) return;
            open(kind);
          }
          update();
          revealActiveButton(kind);
        }

        function navigateRemaining() {
          if (state.open.includes("summary")) location.hash = agentHref() + "/summary" + (state.summary ? "/" + encodeURIComponent(state.summary) : "");
          else location.hash = agentHref();
        }

        function revealActiveButton(kind) {
          const control = strip?.querySelector('[data-panel-toggle="' + kind + '"]');
          if (!strip) return;
          const box = strip.getBoundingClientRect();
          const target = control.getBoundingClientRect();
          if (target.left < box.left) strip.scrollLeft -= box.left - target.left;
          else if (target.right > box.right) strip.scrollLeft += target.right - box.right;
        }

        function prepareSummaryRefresh(incoming) {
          if (!layoutHome) return;
          // The desktop header owns the live menu. Keep its return point in the refreshed pane.
          const menu = incoming.querySelector('[data-panel-layout="summary"]');
          if (menu) menu.replaceWith(layoutHome.cloneNode());
        }

        function restoreLayoutMenu() {
          if (!layoutHome) return;
          const menu = headerLayout.firstElementChild;
          if (menu && layoutHome.parentNode) layoutHome.replaceWith(menu);
          headerLayout.replaceChildren();
          layoutHome = null;
        }

        function focusArrived(hasItems) {
          if (!state || state.focusConsidered || !managed) return;
          state.focusConsidered = true;
          if (hasItems && !narrow.matches && kindFor(route) === "conversation" && !state.open.length) {
            open("focus");
            update();
          }
        }

        function modeFor(kind) {
          try {
            const value = localStorage.getItem("tycho-next.detail-layout:" + route.key + ":" + kind);
            if (modes.includes(value)) return value;
          } catch {}
          return "balanced";
        }

        function displayMode(menu, mode) {
          const active = menu.querySelector('[data-panel-mode="' + mode + '"]');
          if (!active) return;
          for (const item of menu.querySelectorAll("[data-panel-mode]")) item.setAttribute("aria-checked", String(item === active));
          const control = menu.querySelector("summary");
          const icon = active.querySelector("svg");
          const label = active.querySelector("span").textContent;
          control.replaceChildren(icon.cloneNode(true));
          control.setAttribute("aria-label", "View layout: " + label);
          control.title = "View layout: " + label;
        }

        function setMode(kind, mode) {
          if (!state || !modes.includes(mode)) return;
          recordScroll();
          try { localStorage.setItem("tycho-next.detail-layout:" + route.key + ":" + kind, mode); }
          catch {}
          if (kind !== "attachment" && state.open.includes("attachment")) {
            peers.get("attachment")?.close?.();
            remove("attachment");
          }
          if (mode !== "full") state.conversation = true;
          open(kind);
          update();
        }

        function restoreBalanced() {
          for (const kind of state.open) {
            if (modeFor(kind) === "full") {
              try { localStorage.setItem("tycho-next.detail-layout:" + route.key + ":" + kind, "balanced"); }
              catch {}
            }
          }
        }

        function update() {
          if (!root || !state || !route) return;
          const grid = root.querySelector("[data-agent-workspace]");
          if (!grid) return;
          const parent = managed && narrow.matches ? dock : root;
          if (nav && nav.parentElement !== parent) parent.prepend(nav);
          const tabHost = managed && !narrow.matches ? headerViews : nav;
          if (strip && tabHost && strip.parentElement !== tabHost) tabHost.prepend(strip);
          const count = managed ? slots() : 1;
          const active = state.open.at(-1);
          const full = state.open.some(kind => modeFor(kind) === "full");
          let kinds;
          if (!managed || !state.open.length || narrow.matches && state.mobileChat) kinds = ["conversation"];
          else if (narrow.matches) kinds = [active];
          else if (!state.conversation || full) kinds = state.open.slice(-count);
          else kinds = ["conversation", ...state.open.slice(-(count - 1))];

          grid.dataset.panelSlots = count;
          grid.style.setProperty("--panel-slots", count);
          for (const element of grid.querySelectorAll("[data-agent-pane]")) {
            const kind = element.dataset.agentPane;
            const index = kinds.indexOf(kind);
            const wasHidden = element.hidden;
            const scroll = element.firstElementChild;
            const payload = payloads.get(kind);
            element.hidden = index < 0;
            element.style.gridColumn = index < 0 ? "" : String(index + 1);
            if (payload && index < 0) payload.remove();
            if (index >= 0 && wasHidden) {
              if (payload) scroll.append(payload);
              const saved = state.scroll.get(kind);
              if (saved) paneScroll(element).scrollTo(...saved);
            }
          }
          dock.hidden = managed && !narrow.matches && !kinds.includes("conversation");
          view.dataset.agentSelected = kindFor(route);
          if (nav) nav.hidden = tabHost !== nav;
          if (extras && managed && extras.parentElement !== resourceSlot) resourceSlot.append(extras);
          resources.hidden = !managed || !extras?.childElementCount;
          if (narrow.matches || !managed || !kinds.includes("summary")) restoreLayoutMenu();
          else if (!layoutHome) {
            const menu = root.querySelector('[data-panel-layout="summary"]');
            if (menu) {
              layoutHome = document.createElement("span");
              layoutHome.hidden = true;
              layoutHome.dataset.refreshKey = "summary-layout-home";
              menu.replaceWith(layoutHome);
              headerLayout.replaceChildren(menu);
            }
          }
          for (const control of strip?.querySelectorAll("[data-panel-toggle]") || []) {
            const kind = control.dataset.panelToggle;
            if (control.matches("a")) {
              if (kinds.includes(kind)) control.setAttribute("aria-current", "page");
              else control.removeAttribute("aria-current");
            } else control.setAttribute("aria-pressed", String(kinds.includes(kind)));
            if (kind === "attachment") control.hidden = !state.open.includes(kind) && !peers.get(kind)?.canOpen();
            if (kind === "review") {
              control.hidden = !peers.has(kind);
              control.disabled = !document.documentElement.hasAttribute("data-github-review");
            }
          }
          for (const host of [root, headerLayout]) {
            for (const menu of host.querySelectorAll("[data-panel-layout]")) displayMode(menu, modeFor(menu.dataset.panelLayout));
          }
          if (narrow.matches && mobileSelection !== kinds[0]) revealActiveButton(kinds[0]);
          mobileSelection = narrow.matches ? kinds[0] : null;
        }

        function patch(next, current) {
          if (!next || !current || current.innerHTML === next.innerHTML) return;
          const disclosure = "details[id], [data-panel-menu], [data-attachment-disclosure], [data-attachment-collection]";
          const key = menu => menu.id || menu.dataset.panelLayout || menu.dataset.panelCollection ||
            menu.dataset.attachmentDisclosure || menu.dataset.attachmentCollection;
          const entries = new Set([...current.querySelectorAll(disclosure)].filter(menu => menu.open).map(key));
          const active = current.contains(document.activeElement) && document.activeElement.id;
          next.querySelectorAll(disclosure).forEach(menu => {
            menu.open = entries.has(key(menu));
          });
          const scroll = [current.scrollLeft, current.scrollTop];
          current.replaceChildren(...next.children);
          current.scrollTo(...scroll);
          if (active) document.getElementById(active)?.focus({ preventScroll: true });
        }

        function summaryId(selection) {
          if (!selection.summary) return state?.open.includes("summary") ? state.summary || "" : null;
          if (selection.id) return selection.id;
          return state?.summary === "" ? state.summarySnapshot || "" : "";
        }

        function render(result, selection, updateConversation) {
          if (managed) {
            const schedule = result.querySelector("[data-agent-schedule]");
            if (schedule) {
              if (!headerSchedule.firstElementChild?.open || !schedule.firstElementChild) patch(schedule, headerSchedule);
              schedule.remove();
            } else headerSchedule.replaceChildren();
          }
          if (!root?.isConnected) {
            root = result;
            nav = root.querySelector('nav[aria-label="Agent views"]');
            strip = nav?.querySelector("[data-agent-panel-controls]");
            extras = nav?.querySelector("[data-agent-extra-controls]");
            fragment.replaceChildren(root);
            root.querySelector("[data-agent-dock-slot]")?.append(dock);
            for (const kind of ["conversation", "summary"]) {
              const scroll = port(kind);
              const payload = document.createElement("div");
              payload.dataset.panelPayload = kind;
              payload.append(...scroll.children);
              scroll.append(payload);
              payloads.set(kind, payload);
            }
            focusBoard.attach(root, focusArrived);
          } else {
            recordScroll();
            const summary = result.querySelector("#task-summary-link");
            const currentSummary = strip?.querySelector("#task-summary-link");
            if (summary && currentSummary) currentSummary.setAttribute("href", summary.getAttribute("href"));
            for (const [key, value] of Object.entries(result.dataset)) root.dataset[key] = value;
            if (!extras?.querySelector("details[open]")) patch(result.querySelector("[data-agent-extra-controls]"), extras);
            for (const kind of ["conversation", "summary"]) {
              const incoming = result.querySelector('[data-agent-pane="' + kind + '"] [data-panel-scroll]');
              if (!incoming) continue;
              if (kind === "summary") {
                if (headerLayout.querySelector("details[open]")) continue;
                restoreLayoutMenu();
              }
              const scroll = port(kind);
              const position = [scroll.scrollLeft, scroll.scrollTop];
              const payload = payloads.get(kind);
              const updated = kind === "conversation" && updateConversation?.(payload, incoming);
              if (!updated) patch(incoming, payload);
              scroll.scrollTo(...position);
            }
          }
          if (selection.summary && port("summary")) {
            if (selection.id !== state.summary) {
              state.summary = selection.id;
              state.summarySnapshot = "";
              state.scroll.delete("summary");
              port("summary").scrollTop = 0;
            }
            if (!selection.id && !state.summarySnapshot) {
              state.summarySnapshot = payloads.get("summary")?.querySelector("[data-summary-id]")?.dataset.summaryId || "";
            }
          }
          if (selection.review) peers.get("review")?.mountDirect?.(port("review"));
          update();
          return root;
        }

        function register(kind, peer) {
          peers.set(kind, peer);
          if (route?.review && kind === "review") peer.mountDirect(port("review"));
          update();
        }

        function showPeer(kind, element, source) {
          const destination = port(kind);
          if (!managed || !destination || !state) return false;
          recordScroll();
          destination.append(element);
          element.hidden = false;
          if (source && ["summary", "focus", "review"].includes(source)) {
            state.open = state.open.filter(entry => entry !== kind && entry === source);
          }
          open(kind);
          if (narrow.matches) revealActiveButton(kind);
          update();
          return true;
        }

        function closePeer(kind) {
          if (!state) return;
          remove(kind);
          update();
        }

        document.addEventListener("click", event => {
          if (event.defaultPrevented) return;
          const control = event.target.closest("[data-panel-toggle]");
          if (control && strip?.contains(control) && !event.metaKey && !event.ctrlKey && !event.altKey && !event.shiftKey && managed) {
            event.preventDefault();
            toggle(control.dataset.panelToggle, control);
          }
          const choice = event.target.closest("[data-panel-mode]");
          if (!choice || !(view.contains(choice) || headerLayout.contains(choice))) return;
          const menu = choice.closest("[data-panel-layout]");
          setMode(menu.dataset.panelLayout, choice.dataset.panelMode);
          menu.open = false;
          menu.querySelector("summary").focus({ preventScroll: true });
        });

        document.addEventListener("keydown", event => {
          const menu = event.target.closest("[data-panel-menu]");
          if (!menu || !(view.contains(menu) || headerLayout.contains(menu))) return;
          const trigger = menu.querySelector("summary");
          if (event.key === "Escape" && menu.open) {
            event.preventDefault();
            menu.open = false;
            trigger.focus();
            return;
          }
          const items = [...menu.querySelectorAll("[role=menuitemradio]")];
          if (!items.length || !["ArrowUp", "ArrowDown", "Home", "End"].includes(event.key)) return;
          event.preventDefault();
          menu.open = true;
          const index = items.indexOf(event.target);
          const last = items.length - 1;
          const next = event.key === "Home" ? 0 : event.key === "End" ? last :
            event.key === "ArrowDown" ? (index + 1) % items.length : index <= 0 ? last : index - 1;
          items[next].focus();
        });

        document.addEventListener("click", event => {
          for (const menu of [...view.querySelectorAll("[data-panel-menu][open]"), ...headerLayout.querySelectorAll("[data-panel-menu][open]")]) {
            if (!menu.contains(event.target)) menu.open = false;
          }
        });
        function resize() {
          recordScroll();
          update();
        }

        narrow.addEventListener("change", resize);
        wide.addEventListener("change", resize);
        return { select, detach, render, summaryId, register, showPeer, closePeer, prepareSummaryRefresh, syncLayout: update,
          showConversation() { if (!visible("conversation")) toggle("conversation"); } };
      }
    };
  JS
end
