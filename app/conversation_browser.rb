# frozen_string_literal: true

module TnextConversationBrowser
  STYLE = <<~CSS
    .delegation-send, .conversation-report { min-width: 0; overflow-wrap: anywhere; }
    .delegation-send { display: grid; gap: 10px; margin-inline-end: 28px; padding: 5px 8px; border-inline-start: 2px solid color-mix(in srgb, var(--accent) 64%, var(--border)); font-size: 12px; }
    .delegation-heading { display: flex; flex-wrap: wrap; align-items: baseline; gap: 6px; min-width: 0; color: var(--muted); font-size: 12px; }
    .delegation-brand, .delegation-prompt > span { font-size: 10px; font-weight: 800; letter-spacing: .06em; text-transform: uppercase; }
    .delegation-brand { color: var(--accent); }
    .delegation-heading time { font-size: 11px; }
    .delegation-card { display: flex; align-items: center; gap: 8px; width: min(100%, 420px); box-sizing: border-box; padding: 6px 8px; border: 1px solid var(--border); border-radius: 7px; color: var(--text); text-decoration: none; }
    .delegation-card > svg { flex: none; width: 34px; height: 30px; color: var(--accent); }
    .delegation-card > span, .delegation-prompt { display: grid; gap: 3px; min-width: 0; }
    .delegation-card strong { color: var(--text); }
    .delegation-card small { font-size: 11px; }
    .delegation-card[data-status="succeeded"] > svg { color: var(--result-success, var(--ok)); }
    .delegation-card[data-status="failed"] > svg { color: var(--danger); }
    .delegation-card[aria-disabled] { opacity: .72; }
    .delegation-card small, .delegation-prompt > span { color: var(--muted); }
    .delegation-prompt pre { margin: 0; white-space: pre-wrap; overflow-wrap: anywhere; font: inherit; }
    .conversation-report { display: grid; gap: 5px; margin-inline-start: 28px; padding: 10px 12px; border: 1px solid color-mix(in srgb, var(--accent) 70%, var(--border)); border-radius: 8px; background: color-mix(in srgb, var(--accent) 18%, var(--panel)); }
    #task-messages > * + .conversation-report { margin-block-start: 24px; }
    .conversation-report .delegation-heading { align-items: center; flex-wrap: nowrap; }
    [data-queue-read] > .delegation-heading { margin: 0; min-height: 24px; }
    [data-queue-read] > ol { display: grid; gap: 10px; margin: 0; padding: 0; list-style: none; }
    [data-read-entry] { min-width: 0; }
    .delegation-heading strong { min-width: 0; }
    .delegation-heading .delegation-brand { flex: none; }
    .delegation-open { display: grid; place-items: center; flex: none; width: 24px; height: 24px; margin-inline-start: auto; border-radius: 5px; color: var(--muted); }
    .delegation-open svg { width: 15px; height: 15px; }
    .delegation-open[aria-disabled] { opacity: .5; }
    a:is(.delegation-card,.delegation-open):is(:hover,:focus-visible) { background: var(--panel-soft); color: var(--text); }
    .conversation-report .task-markdown { min-width: 0; font-size: 14px; line-height: 1.55; }
    @media (max-width: 640px) {
      .delegation-send { margin-inline-end: 0; }
      .delegation-card { width: 100%; }
    }
    .conversation-report .task-markdown > :first-child { margin-top: 0; }
    .conversation-report .task-markdown > :last-child { margin-bottom: 0; }
    .task-context-warning { position: relative; padding: 12px; margin-block-end: 10px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel); }
    [data-context-pressure] { margin: 12px 0; padding: 14px; border-color: var(--theme-warning, #c58d4b);
      background: color-mix(in srgb, var(--theme-warning, #c58d4b) 10%, var(--panel)); display: grid; grid-template-columns: minmax(0, 1fr) auto; align-items: start; column-gap: 8px; }
    [data-context-pressure] > [data-context-action="dismiss"] { grid-column: 2; grid-row: 1; }
    .task-context-hint { grid-column: 1 / -1; margin: 8px 0 0; font-size: 13px; }
    .task-context-buttons > button { display: inline-flex; align-items: center; gap: 5px; }
    .task-context-warning .icon { flex: none; width: 17px; height: 17px; }
    .task-context-copy > .icon { color: var(--theme-warning); }
    .task-context-copy { display: flex; align-items: start; gap: 8px; grid-column: 1; grid-row: 1; overflow-wrap: anywhere; }
    [data-context-pressure] > .task-context-buttons { grid-column: 1 / -1; }
    .task-context-warning > strong { display: block; padding-inline-end: 40px; }
    .task-context-warning .task-context-buttons > button { background: var(--accent); color: var(--canvas); font-weight: 650; }
    .task-context-buttons { display: flex; align-items: center; flex-wrap: wrap; gap: 8px; }
    .task-context-menu summary { cursor: pointer; padding: 6px 12px; }
    .task-context-menu > div:popover-open { display: grid; gap: 4px; padding: 8px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel); }
    .task-context-menu button { white-space: normal; overflow-wrap: anywhere; }
    .task-conversation-scroll { max-height: max(148px, calc(100dvh - 210px)); overflow-y: auto; overflow-anchor: none; overscroll-behavior-y: contain; }
    #task-conversation:has([data-inquiry-editor]:not([hidden])) > .task-conversation-scroll { min-height: 0; }
    .task-conversation-scroll:focus-visible { outline-offset: -2px; }
    [data-older-messages] { display: block; margin: 0 auto 12px; }
    /* Keep the message viewport stable when the button crosses the 80 px boundary. */
    .task-catch-up-slot {
      position: sticky; bottom: 0; flex: none; height: 50px; display: grid; place-items: center; pointer-events: none;
    }
    #task-conversation [data-catch-up] {
      pointer-events: auto;
      display: inline-flex; align-items: center; justify-content: center; gap: 7px;
      min-height: 38px; max-width: 100%; padding: 0 12px; border-radius: 999px;
      border: 1px solid color-mix(in srgb, var(--accent) 45%, var(--border));
      background: var(--panel); color: var(--accent); box-shadow: 0 8px 24px rgb(0 0 0 / 26%);
      font-size: 13px; font-weight: 700; white-space: nowrap;
    }
    @media (max-width: 640px) {
      #task-conversation [data-catch-up] { min-height: 44px; }
    }
    [data-catch-up]:not([data-pending])::before {
      content: ""; box-sizing: border-box; width: 8px; height: 8px; margin: -3px 4px 0;
      border: solid currentColor; border-width: 0 1.5px 1.5px 0; transform: rotate(45deg);
    }
    [data-conversation-feedback] { margin: 4px 0; color: var(--muted); }
    [data-conversation-feedback]:empty { display: none; }
    .task-message { position: relative; }
    .task-settings-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 8px; margin: 0; }
    .task-setting { position: relative; display: grid; align-content: center; gap: 3px; min-height: 64px; box-sizing: border-box;
      padding: 8px 62px 8px 9px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel-soft, color-mix(in srgb, var(--panel), var(--muted) 19%)); overflow-wrap: anywhere; }
    .task-setting dt { font-size: 13px; color: var(--muted); }
    .task-setting dd { margin: 0; font-weight: 700; }
    .task-setting button { position: absolute; right: 9px; top: 50%; transform: translateY(-50%); display: grid; place-items: center;
      width: 44px; height: 44px; padding: 0; border: 1px solid var(--border); border-radius: 8px; background: var(--canvas); color: inherit; cursor: pointer; }
    .task-setting button:disabled { opacity: .45; cursor: default; }
    .task-setting button:enabled:hover { border-color: var(--accent); }
    .task-setting button:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
    .task-setting svg { display: block; width: 16px; height: 16px; fill: none; stroke: currentColor; stroke-width: 1.8; stroke-linecap: round; stroke-linejoin: round; }
    .task-setting [role="img"] { display: inline-block; vertical-align: middle; color: var(--accent); }
    .task-setting .settings-harness { display: inline-flex; align-items: center; gap: 4px; color: var(--muted); font-size: 13px; }
    .settings-harness-mark { width: 14px; height: 14px; background: currentColor; mask: var(--harness-mark) center / contain no-repeat; }
    @media (max-width: 380px) { .task-settings-grid { grid-template-columns: minmax(0, 1fr); } }
    #task-conversation-settings { margin-block-end: 12px; }
    #task-conversation-actions .workspace-menu {
      z-index: 6; overflow: auto; width: min(308px, calc(100vw - 32px - var(--left) - var(--right)));
      max-height: calc(100dvh - max(85px + var(--top), var(--shell-header-height, 65px) + 8px) - var(--bottom));
    }
    #task-conversation-actions { --archive-color: var(--danger, #ff777d); }
    [data-appearance="light"] #task-conversation-actions { --archive-color: var(--danger, #a73747); }
    #task-conversation-actions [role="menuitem"]:not([hidden]) {
      display: grid; grid-template-columns: 20px minmax(0, 1fr); align-items: center; gap: 10px;
      padding: 7px 10px; white-space: normal; line-height: 1.3;
    }
    #task-conversation-actions strong { font-weight: 600; }
    #task-conversation-actions small {
      display: block; color: var(--muted); font-size: 13px; overflow: hidden;
      white-space: nowrap; text-overflow: ellipsis;
    }
    #task-conversation-actions [data-agent-archive] {
      color: var(--archive-color); border-top: 1px solid var(--border);
      background: color-mix(in srgb, var(--archive-color) 8%, transparent);
    }
    #task-conversation-actions [data-agent-archive]:is(:hover, :focus-visible) {
      background: color-mix(in srgb, var(--archive-color) 16%, transparent);
    }
    #task-conversation-actions [aria-disabled="true"] { color: var(--muted); background: transparent; }
    #task-conversation-actions [role="menuitem"]:focus-visible { outline-offset: -2px; }
    #task-copy-session { margin-inline-start: auto; }
    .task-message > p:first-child { margin-top: 0; padding-right: 48px; }
    .task-message-group { display: grid; gap: 8px; margin-top: 8px; padding: 0; list-style: none; }
    .task-message-actions { position: absolute; z-index: 1; top: 6px; right: 8px; text-align: end; }
    .task-message-actions summary { cursor: pointer; list-style: none; padding: 2px 12px; }
    .task-message-actions button { background: var(--panel); }
    .task-message-content pre { white-space: pre-wrap; overflow-wrap: anywhere; }
    [data-panel-workspace] .task-conversation-scroll { min-width: 0; }

    #task-conversation, #task-summary { --result-success: #50fa7b; --result-danger: #ff777d; --result-clip: #8be9fd; }
    [data-appearance="light"] :is(#task-conversation, #task-summary) {
      --result-success: #246843; --result-danger: #a73747; --result-clip: #256977;
    }
    #task-conversation #task-messages { gap: 8px; padding-block-start: 0; }
    #task-messages > :is(.task-message-card, :has(> .task-event-group)) { margin-inline-end: 28px; }
    #task-messages > .task-message-card[data-message-role="user"] { margin-inline: 28px 0; }
    #task-conversation .task-message-card {
      display: grid; gap: 5px; padding: 10px 12px; border-color: var(--border); box-shadow: var(--shadow);
    }
    #task-conversation .task-message-card[data-message-role="user"] {
      border-color: color-mix(in srgb, var(--accent) 70%, var(--border));
      background: color-mix(in srgb, var(--accent) 18%, var(--panel));
    }
    #task-conversation .task-message-card[data-message-role="summary"] {
      border-color: color-mix(in srgb, var(--accent) 65%, var(--border));
      background: color-mix(in srgb, var(--accent) 12%, var(--panel));
    }
    .task-message-header { display: flex; align-items: center; gap: 6px; min-height: 29px; }
    .task-message-role { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; color: var(--muted); font-size: 12px; text-transform: uppercase; }
    .task-message-role .icon { width: 14px; height: 14px; }
    #task-conversation .task-message-role time { font-size: 11px; text-transform: none; opacity: .72; }
    .task-message-header .task-message-actions { position: relative; top: auto; right: auto; margin-inline-start: auto; flex: none; }
    .task-message-header .task-message-actions summary { display: grid; place-items: center; padding: 0; width: 28px; min-height: 28px; color: var(--muted); }
    [data-message-role="summary"] .task-message-actions summary { width: 44px; min-height: 44px; }
    .task-message-actions summary::-webkit-details-marker { display: none; }
    .task-message-actions .icon { width: 20px; height: 20px; stroke-width: 3; stroke-linecap: round; }
    .task-message-header .task-message-actions button { position: absolute; inset: 100% 0 auto auto; width: max-content; }
    .task-message-main { display: flex; align-items: start; gap: 10px; min-width: 0; }
    .task-message-main .task-message-content { flex: 1; min-width: 0; }
    .task-message-card:not([data-message-role="summary"]) .task-message-content { font-size: 14px; line-height: 1.65; }
    .task-message-content :is(h3, h4) { margin: 0 0 9px; font-size: 16px; line-height: 1.25; }
    .task-message-content :is(h5, h6) { margin: 14px 0 7px; font-size: 14px; }
    .task-message-content :is(p, ul, ol, blockquote, pre, table, hr) { margin-block: 0 10px; }
    .task-message-main .task-message-content > :first-child { margin-block-start: 0; }
    .task-message-main .task-message-content > :last-child { margin-block-end: 0; }
    .task-summary-card-actions { display: grid; gap: 8px; justify-items: center; }
    #task-agent-view .task-summary-open, #task-agent-view .task-card-attachments > summary {
      display: grid; place-items: center; position: relative; width: 44px; min-height: 44px; padding: 0; border: 0; border-radius: 8px; list-style: none;
    }
    #task-agent-view a.task-summary-open[href] { color: var(--canvas); background: var(--accent); scroll-margin-block: 5px; }
    #task-agent-view .task-card-attachments > summary { color: var(--result-clip); background: var(--panel); }
    .task-card-attachments > summary::-webkit-details-marker { display: none; }
    .task-card-attachments > summary > span { position: absolute; inset: -4px -4px auto auto; min-width: 16px; padding-inline: 3px;
      border-radius: 10px; background: var(--result-clip); color: var(--canvas); font-size: 10px; font-weight: 700; text-align: center; }
    .task-summary-card-actions .icon { width: 18px; height: 18px; }
    :is(.task-summary-status, #task-outcome)[data-tone="success"] { --result-tone: var(--result-success); }
    :is(.task-summary-status, #task-outcome)[data-tone="failure"] { --result-tone: var(--result-danger); }
    .task-summary-status[data-intent="success"] { --result-tone: var(--result-success); }
    .task-summary-status.ui-status { padding: 3px 8px; font-size: 12px; font-weight: 500; }
    .task-summary-status { padding: 0 6px; border: 1px solid color-mix(in srgb, var(--result-tone, var(--muted)) 50%, transparent);
      border-radius: 999px; color: var(--result-tone, var(--muted)); background: color-mix(in srgb, var(--result-tone, var(--muted)) 12%, transparent);
      font-size: 10px; font-weight: 700; text-transform: none; }
    .task-event-group > summary { display: grid; grid-template-columns: minmax(0, 1fr) auto minmax(0, 1fr); align-items: center;
      gap: 10px; min-height: 38px; padding: 9px 12px; color: var(--muted); opacity: .84; cursor: pointer;
      font-size: 10px; font-weight: 700; letter-spacing: .04em; text-transform: uppercase; }
    .task-event-group > summary::-webkit-details-marker { display: none; }
    .task-event-group > summary > span:first-child { grid-column: 2; text-align: center; }
    .task-event-group > summary > span:last-child { text-align: end; }
    .task-event-group .task-message-group { padding: 0 12px; }
    #task-conversation .task-event-group .task-message-card { border: 0; box-shadow: none; background: transparent; padding: 8px 0; }
    .conversation-marker { display: flex; flex-direction: column; align-items: center; justify-content: center;
      gap: 4px; min-height: 88px; margin-top: 24px; color: var(--muted); font-size: 12px; }
    .conversation-marker svg { flex: none; overflow: visible; }
    .task-conversation-end { display: grid; align-content: center; justify-items: center; gap: 8px; min-height: 88px; margin-block: 24px 0;
      color: var(--muted); opacity: .82; font-size: 12px; text-align: center; }
    .task-conversation-end svg { opacity: .36; }

    #task-summary { display: grid; gap: 12px; min-width: 0; }
    #task-summary .agent-summary-heading { display: grid; grid-template-columns: minmax(0, 1fr) auto; align-items: center;
      gap: 12px; min-height: 44px; margin-block-end: 12px; }
    .task-summary-label, .task-summary-nav { display: flex; align-items: center; gap: 4px; min-width: 0; }
    #task-agent-view #task-summary-title { flex: none; margin: 0 4px 0 2px; font-size: 13px; text-transform: uppercase; }
    #task-summary .task-summary-info { font-size: 13px; }
    .task-summary-nav > :is(a, button) { display: grid; place-items: center; width: 44px; min-height: 44px; padding: 0; border: 0; border-radius: 8px; background: transparent; }
    .task-summary-nav > button:disabled { color: var(--muted); opacity: .3; }
    .task-summary-nav .icon { width: 16px; height: 16px; }
    #task-summary .task-metrics { grid-template-columns: repeat(auto-fit, minmax(min(120px, 100%), 1fr)); margin: 0; }
    #task-summary .task-metrics > div { display: grid; align-content: start; gap: 2px; min-height: 62px; padding: 8px 9px;
      background: color-mix(in srgb, var(--panel), var(--muted) 19%); }
    #task-outcome { display: flex; align-items: center; gap: 6px; color: var(--muted); font-size: 13px; }
    #task-outcome .icon { width: 16px; height: 16px; color: var(--result-tone, var(--muted)); }
    #task-result { display: grid; align-content: start; gap: 10px; min-width: 0; }
    .task-summary-sections { display: grid; gap: 10px; min-width: 0; }
    #task-result .task-summary-text { min-width: 0; font-family: inherit; font-size: 14px; line-height: 1.65; }
    #task-result .task-summary-text > * { margin-block: 0 1.5em; }
    #task-result .task-summary-text > :last-child { margin-block-end: 0; }
    #task-result .task-attachment { margin: 0; }
    @media (min-width: 641px) {
      .task-summary-label { justify-content: space-between; }
    }
    @media (max-width: 640px) {
      .task-event-group > summary { grid-template-columns: minmax(0, 1fr); gap: 2px; }
      .task-event-group > summary > span:first-child { grid-column: 1; }
      .task-event-group > summary > span:last-child { text-align: center; }
      #task-summary .task-metrics { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    }
  CSS

  SCRIPT = <<~'JS'
    window.TnextConversationBrowser = {
      mount({ fragment, request, readingChanged }) {
        let path, pending, older, catching, mountedList;
        let scrollTop = 0;
        let followingSizeChanges = true;
        const resize = new ResizeObserver(() => {
          const pane = data();
          if (pane && followingSizeChanges && canFollow(pane)) scrollRecent();
          else syncButtons(pane);
          readingChanged();
        });
        const savedMarkup = new WeakMap();
        const data = () => fragment.querySelector(".task-conversation-scroll");
        const messages = scope => scope.querySelector("#task-messages");
        const section = () => fragment.querySelector("#task-conversation");
        const children = scope => Array.from(scope.children);
        function scrollRoot(pane) {
          if (pane.scrollHeight > pane.clientHeight + 1) return pane;
          const port = pane.closest("[data-panel-scroll]");
          return port && port.scrollHeight > port.clientHeight + 1 ? port : document.scrollingElement;
        }
        const atRecent = pane => {
          const root = scrollRoot(pane);
          return root.scrollHeight - root.clientHeight - root.scrollTop <= 80;
        };
        const readingMessage = pane => messages(pane).contains(document.activeElement) ||
          Boolean(pane.querySelector(".task-message-actions[open]"));
        const canFollow = pane => !pending && !older && !readingMessage(pane);
        const markup = node => savedMarkup.get(node) ?? node.outerHTML;
        const feedback = text => {
          const status = section()?.querySelector("[data-conversation-feedback]");
          if (status) status.textContent = text;
        };

        function syncButtons(pane = data()) {
          if (!pane) return;
          const list = messages(pane);
          const previous = pane.querySelector("[data-older-messages]");
          previous.hidden = Number(list.dataset.first) === 0;
          previous.disabled = Boolean(older || catching);
          previous.textContent = older ? "Loading older messages" : "Load older messages";
          const catchUp = pane.closest("#task-conversation").querySelector("[data-catch-up]");
          catchUp.disabled = Boolean(catching || older);
          const count = pending ? Number(pending.dataset.end) - Number(list.dataset.end) : 0;
          catchUp.textContent = count > 0 ? `Load ${count} new message${count === 1 ? "" : "s"}` : pending ? "Load conversation update" : "Go to recent";
          catchUp.toggleAttribute("data-pending", Boolean(pending));
          catchUp.hidden = !pending && atRecent(pane);
        }

        function reset(nextPath) {
          path = nextPath;
          pending = older = catching = mountedList = null;
          scrollTop = 0;
          followingSizeChanges = true;
          resize.disconnect();
        }

        function remember(node) {
          savedMarkup.set(node, node.outerHTML);
        }

        function ensureMounted() {
          const pane = data();
          const list = pane && messages(pane);
          if (!list || list === mountedList) return;
          mountedList = list;
          for (const item of list.children) remember(item);
          for (const element of fragment.querySelectorAll("[data-context-actions], [data-conversation-links], [data-inquiry-surface]")) remember(element);
          resize.disconnect();
          resize.observe(list);
          resize.observe(pane);
          scrollRecent();
        }

        function scrollRecent() {
          const pane = data();
          if (!pane || !path) return;
          followingSizeChanges = true;
          const root = scrollRoot(pane);
          root.scrollTop = root.scrollHeight;
          scrollTop = pane.scrollTop;
          syncButtons();
        }

        function anchor(pane, work) {
          const top = pane.getBoundingClientRect().top;
          const list = messages(pane);
          const block = children(list).find(item => item.getBoundingClientRect().bottom > top);
          const before = block?.getBoundingClientRect().top;
          const index = block?.dataset.block;
          work();
          if (block) {
            const restored = block.isConnected ? block : list.querySelector(`[data-block="${index}"]`);
            if (restored) pane.scrollTop += restored.getBoundingClientRect().top - before;
          }
          scrollTop = pane.scrollTop;
        }

        // Adjacent group wrappers can be pieces of a single group split by pagination.
        // Keep the label and count rules in sync with conversation_messages in
        // app/result_views.rb.
        function prependGroup(group, previous) {
          const rows = group?.querySelector(".task-message-group");
          const prefix = previous?.querySelector(".task-message-group");
          if (!rows || !prefix) return false;
          const first = Number(group.dataset.block);
          const start = Number(previous.dataset.block);
          if (start >= first || Number(previous.dataset.blockEnd) < first) return false;
          rows.prepend(...children(prefix).slice(0, first - start));
          group.dataset.block = previous.dataset.block;
          const events = children(rows).filter(row => row.dataset.messageRole !== "user").length;
          group.querySelector("[data-event-count]").textContent = events === 1 ? "1 event" : events + " events";
          const label = group.querySelector("[data-priority]");
          const oldLabel = previous.querySelector("[data-priority]");
          if (Number(oldLabel.dataset.priority) > Number(label.dataset.priority)) label.replaceWith(oldLabel);
          return true;
        }

        function restoreGroupStart(list, next) {
          const group = next.firstElementChild;
          if (!group?.querySelector(".task-message-group")) return;
          const first = Number(next.dataset.first);
          const split = children(list).find(block =>
            Number(block.dataset.block) < first && (Number(block.dataset.blockEnd) > first ||
              (Number(block.dataset.blockEnd) === first && first === Number(list.dataset.end))));
          if (!split) return;
          const template = document.createElement("template");
          template.innerHTML = markup(split);
          if (!prependGroup(group, template.content.firstElementChild)) return;
          next.dataset.first = split.dataset.block;
          if (split.dataset.block === list.dataset.first) next.dataset.firstVersion = list.dataset.firstVersion;
        }

        function differs(current, next) {
          if (current.dataset.end !== next.dataset.end) return true;
          const byIndex = new Map(children(current).map(block => [block.dataset.block, block]));
          return children(next).some(block => {
            const previous = byIndex.get(block.dataset.block);
            return !previous || markup(previous) !== markup(block);
          });
        }

        function retain(next, current) {
          remember(next);
          if (!current) return next;
          if (markup(next) === markup(current)) return current;
          const open = current.querySelectorAll("details");
          next.querySelectorAll("details").forEach((details, index) => {
            if (open[index]?.open) details.open = true;
          });
          return next;
        }

        function updateMessages(list, next) {
          const first = Number(next.dataset.first);
          const keepPrefix = Number(list.dataset.end) >= first;
          const current = children(list);
          const prefix = keepPrefix ? current.filter(block => Number(block.dataset.blockEnd) <= first) : [];
          const byIndex = new Map(current.map(block => [block.dataset.block, block]));
          const target = prefix.concat(children(next).map(block => retain(block, byIndex.get(block.dataset.block))));
          const keep = new Set(target);
          for (const block of current) if (!keep.has(block)) block.remove();
          let at = list.firstElementChild;
          for (const block of target) {
            if (block !== at) list.insertBefore(block, at);
            at = block.nextElementSibling;
          }
          if (!prefix.length) {
            list.dataset.first = next.dataset.first;
            list.dataset.firstVersion = next.dataset.firstVersion;
          }
          list.dataset.end = next.dataset.end;
        }

        function update(result, incoming) {
          const view = result.querySelector("#task-conversation");
          const replacement = incoming.querySelector("#task-conversation");
          // A narrow layout can park Conversation outside the document while Summary is open.
          const pane = view?.querySelector(".task-conversation-scroll");
          const nextPane = replacement?.querySelector(".task-conversation-scroll");
          if (!pane || !nextPane) return false;
          const following = pane.isConnected && atRecent(pane) && canFollow(pane);
          const list = messages(pane);
          const next = messages(nextPane);
          let changed = false;
          if (!next.hasAttribute("data-history-unchanged")) {
            restoreGroupStart(list, next);
            changed = differs(list, next);
            if (changed && (!following || Number(next.dataset.first) > Number(list.dataset.end))) {
              if (!catching || !pending || differs(pending, next)) pending = next;
            }
            if (!changed) pending = null;
            if (changed && following) {
              if (pending) void catchUp(false);
              else updateMessages(list, next);
            }
          }

          for (const selector of ["[data-context-actions]", "[data-conversation-links]", "[data-inquiry-surface]"]) {
            const current = result.querySelector(selector);
            const next = incoming.querySelector(selector);
            if (!next) {
              if (selector === "[data-inquiry-surface]") current?.remove();
              continue;
            }
            if (!current) {
              if (selector === "[data-inquiry-surface]") {
                remember(next);
                view.append(next);
              }
              continue;
            }
            const retained = retain(next, current);
            if (retained !== current) current.replaceWith(retained);
          }
          const settings = result.querySelector("#task-conversation-settings");
          const newSettings = incoming.querySelector("#task-conversation-settings");
          if (settings && newSettings && settings.innerHTML !== newSettings.innerHTML) {
            newSettings.hidden = settings.hidden;
            const focused = settings.contains(document.activeElement) ? document.activeElement.getAttribute("aria-label") : null;
            const position = settings.scrollTop;
            const titleFocused = document.activeElement?.id === "task-settings-title";
            settings.replaceWith(newSettings);
            newSettings.scrollTop = position;
            if (titleFocused) newSettings.querySelector("h2").focus({ preventScroll: true });
            if (focused) Array.from(newSettings.querySelectorAll("button")).find(button => button.getAttribute("aria-label") === focused)?.focus({ preventScroll: true });
          }
          const state = pane.querySelector("[data-conversation-state]");
          const newState = nextPane.querySelector("[data-conversation-state]");
          if (!state.isEqualNode(newState)) state.replaceWith(newState);
          if (following && changed && !pending) scrollRecent();
          if (!following && pane.isConnected) scrollTop = pane.scrollTop;
          syncButtons(pane);
          return true;
        }

        async function fetchPage(before, version) {
          const html = await request(path + "?before=" + before + "&version=" + encodeURIComponent(version), { accept: "text/html" });
          const template = document.createElement("template");
          template.innerHTML = html;
          const page = messages(template.content);
          if (!page || Number(page.dataset.end) !== before || Number(page.dataset.first) >= before) {
            throw new Error("Conversation history changed. Refresh and try again.");
          }
          return page;
        }

        async function catchUp(focus) {
          const pane = data();
          const list = pane && messages(pane);
          if (!list || !path || catching || older) return;
          if (!pending) {
            scrollRecent();
            if (focus) pane.focus({ preventScroll: true });
            return;
          }
          const source = pending;
          const attempt = catching = {};
          const next = source.cloneNode(true);
          const ending = Number(list.dataset.end);
          syncButtons(pane);
          feedback("");
          try {
            while (Number(next.dataset.first) > ending) {
              const before = Number(next.dataset.first);
              feedback(`Loading conversation updates: ${before - ending} messages remaining.`);
              const page = await fetchPage(before, next.dataset.firstVersion);
              if (catching !== attempt || pending !== source || !list.isConnected || Number(list.dataset.end) !== ending) return;
              if (prependGroup(next.firstElementChild, page.lastElementChild)) page.lastElementChild.remove();
              next.prepend(...children(page));
              next.dataset.first = page.dataset.first;
              next.dataset.firstVersion = page.dataset.firstVersion;
            }
            restoreGroupStart(list, next);
            updateMessages(list, next);
            pending = null;
            feedback("");
            scrollRecent();
            if (focus) pane.focus({ preventScroll: true });
            readingChanged();
          } catch (error) {
            if (catching === attempt) feedback(error.message || "Could not load conversation updates.");
          } finally {
            if (catching === attempt) {
              catching = null;
              syncButtons(pane);
              if (pending && pending !== source && list.isConnected) void catchUp(focus);
            }
          }
        }

        async function loadOlder() {
          const pane = data();
          if (!pane || !path || older || catching) return;
          const list = messages(pane);
          const before = Number(list.dataset.first);
          if (!before) return;
          const restoreFocus = document.activeElement?.matches("[data-older-messages]");
          const attempt = older = {};
          followingSizeChanges = false;
          syncButtons();
          feedback("");
          try {
            const page = await fetchPage(before, list.dataset.firstVersion);
            if (older !== attempt || !list.isConnected) return;
            anchor(pane, () => {
              const blocks = children(page);
              // Only the initial prompt can share a group with the preceding system messages.
              const prompt = list.firstElementChild;
              const context = blocks.at(-1);
              if (prompt?.querySelector('.task-message-group > [data-message-role="user"]') &&
                  context?.querySelector('.task-message-group > [data-message-role="system"]') &&
                  prependGroup(prompt, context)) {
                blocks.pop();
                remember(prompt);
              }
              for (const block of blocks) remember(block);
              list.prepend(...blocks);
              list.dataset.first = page.dataset.first;
              list.dataset.firstVersion = page.dataset.firstVersion;
              syncButtons();
            });
            if (restoreFocus && document.activeElement === document.body) pane.focus({ preventScroll: true });
          } catch (error) {
            if (older === attempt) feedback(error.message);
          } finally {
            if (older === attempt) {
              older = null;
              syncButtons();
            }
          }
        }

        async function fullBlock(index, version) {
          const url = path.replace("/ui/fragments", "");
          return request(url + "/conversation/blocks/" + index + "?version=" + encodeURIComponent(version));
        }

        async function copy(control) {
          feedback("");
          try {
            const text = control.dataset.copyText ?? (await fullBlock(control.dataset.copyBlock, control.dataset.blockVersion)).block.content;
            if (!control.isConnected) return;
            if (!navigator.clipboard?.writeText) {
              feedback("Copy unavailable in this browser");
              return;
            }
            await navigator.clipboard.writeText(text);
            const disclosure = control.closest(".task-message-actions");
            if (disclosure) {
              disclosure.open = false;
              disclosure.querySelector("summary").focus({ preventScroll: true });
            }
            confirmCopy(disclosure?.querySelector("summary") || control);
          } catch (error) {
            if (control.isConnected) feedback(error.message || "Could not copy to clipboard.");
          }
        }

        async function expand(control) {
          feedback("");
          control.disabled = true;
          try {
            const result = await fullBlock(control.dataset.showFull, control.dataset.blockVersion);
            if (!control.isConnected) return;
            const message = control.closest("[data-block]");
            const body = message.querySelector(".task-message-content");
            if (typeof result.content_html === "string") body.innerHTML = result.content_html;
            else {
              const full = document.createElement("pre");
              full.textContent = result.block.content;
              body.replaceChildren(full);
            }
            body.tabIndex = -1;
            body.focus({ preventScroll: true });
            control.remove();
          } catch (error) {
            if (control.isConnected) feedback(error.message);
          } finally {
            control.disabled = false;
          }
        }

        fragment.addEventListener("click", event => {
          const control = event.target.closest("button");
          if (!control) return;
          if (control.hasAttribute("data-older-messages")) void loadOlder();
          if (control.hasAttribute("data-catch-up")) void catchUp(true);
          if (control.hasAttribute("data-copy-text") || control.hasAttribute("data-copy-block")) void copy(control);
          if (control.hasAttribute("data-show-full")) void expand(control);
        });
        document.addEventListener("scroll", event => {
          const pane = data();
          if (!pane) return;
          const root = scrollRoot(pane);
          if ((event.target === document ? document.scrollingElement : event.target) !== root) return;
          if (root !== pane) {
            followingSizeChanges = atRecent(pane);
            syncButtons(pane);
            readingChanged();
            return;
          }
          if (pane.scrollTop !== scrollTop) followingSizeChanges = atRecent(pane);
          const approachingTop = pane.scrollTop < scrollTop && pane.scrollTop <= 240;
          scrollTop = pane.scrollTop;
          syncButtons();
          if (approachingTop && !document.activeElement?.matches("[data-older-messages]")) void loadOlder();
          readingChanged();
        }, true);
        fragment.addEventListener("keydown", event => {
          if (event.key !== "Escape") return;
          const disclosure = event.target.closest(".task-message-actions[open]");
          if (!disclosure) return;
          disclosure.open = false;
          disclosure.querySelector("summary").focus({ preventScroll: true });
        });
        addEventListener("resize", () => syncButtons());
        function holdReadingPosition() {
          const pane = data();
          const port = pane?.closest("[data-panel-scroll]");
          if (!port?.clientHeight || (atRecent(pane) && !readingMessage(pane))) return;
          const offset = () => pane.getBoundingClientRect().top - port.getBoundingClientRect().top;
          const outerTop = port.scrollTop;
          const readingTop = pane.scrollTop - offset();
          return () => {
            if (!pane.isConnected || !port.clientHeight) return;
            // The stopped run can give the outer pane more room. Use the inner
            // pane to keep the line in place when the outer scroll is clamped.
            port.scrollTop = outerTop;
            pane.scrollTop = readingTop + offset();
            scrollTop = pane.scrollTop;
            syncButtons(pane);
          };
        }

        function isReadingRecent() {
          const pane = data();
          return pane?.getClientRects().length && !pending && !older && atRecent(pane);
        }

        return { reset, ensureMounted, update, holdReadingPosition, isReadingRecent };
      }
    };
  JS
end
