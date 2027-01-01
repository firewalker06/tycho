# frozen_string_literal: true

module TnextAgentSwitcherBrowser
  PANEL = <<~HTML
    <section id="agent-switcher" role="dialog" aria-label="Agent switcher" hidden>
      <div class="switcher-header">
        <button id="switcher-back" type="button" hidden>Show all agents</button>
        <strong id="switcher-title">Agents</strong>
        <kbd id="switcher-shortcut"></kbd>
        <button id="switcher-expand" type="button" aria-expanded="false" aria-label="Expand delegated agents">
          <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><path d="m7 8 5-5 5 5 M5 12h14 M7 16l5 5 5-5"></path></svg>
        </button>
      </div>
      <form id="switcher-search" role="search">
        <svg class="icon" aria-hidden="true" viewBox="0 0 24 24"><circle cx="11" cy="11" r="8"></circle><path d="m17 17 4 4"></path></svg>
        <input id="switcher-search-input" type="search" aria-label="Search agents" placeholder="Search agents" autocomplete="off" aria-controls="switcher-results">
        <button id="switcher-clear" type="button" aria-label="Clear agent search" title="Clear agent search" hidden>×</button>
      </form>
      <p class="switcher-hint"><kbd>Alt+Right</kbd> Show linked agents</p>
      <p id="switcher-status" role="status"></p>
      <button id="switcher-retry" type="button" hidden>Retry</button>
      <div id="switcher-results"></div>
      <div id="switcher-selection" class="sr-only" role="status"></div>
    </section>
  HTML

  STYLE = <<~CSS
    #agent-switcher-trigger { position: relative; padding: 0; border: 0; background: transparent; }
    #agent-switcher-trigger:disabled { opacity: 1; }
    #agent-switcher-trigger kbd {
      position: absolute; right: -5px; bottom: -7px; min-width: 18px; line-height: 16px;
      border: 1px solid var(--accent); border-radius: 5px; background: var(--panel);
      color: var(--ink); font: 800 11px/16px system-ui; pointer-events: none;
    }
    #agent-switcher-badge {
      position: absolute; top: 0; right: -3px; min-width: 17px; padding: 0 3px; border-radius: 9px;
      background: var(--accent); color: var(--canvas); font-size: 10px; font-weight: 750;
    }
    #app:is([data-main-tab], [data-view="project"]) #agent-switcher-badge {
      top: -6px; right: -6px; display: inline-grid; place-items: center; min-width: 18px; height: 18px;
      padding: 0 5px; border: 1px solid var(--canvas); border-radius: 999px;
      background: var(--unread-badge, var(--theme-accent, var(--accent))); font-size: 11px; font-weight: 800; line-height: 16px;
    }
    :root[data-theme="dracula"] { --unread-badge: #ff79c6; }
    :root[data-theme="nord"] { --unread-badge: #4c566a; }
    #agent-switcher {
      position: absolute; top: calc(100% + 8px); z-index: 6; display: grid;
      left: max(12px, calc(var(--left) + 4px)); right: max(12px, calc(var(--right) + 4px));
      gap: 10px; max-height: min(70dvh, 460px, calc(100dvh - var(--shell-header-height, 65px) - 16px - var(--bottom)));
      overflow: auto; overscroll-behavior: contain; padding: 10px; border-radius: 8px;
      border: 1px solid var(--accent); background: var(--panel); box-shadow: 0 0 0 4px var(--selected), var(--shadow);
    }
    #agent-switcher :is(a, button, input):focus-visible { outline-offset: -2px; }
    .switcher-header, #switcher-search { display: flex; align-items: center; gap: 8px; min-width: 0; }
    .switcher-header { flex-wrap: wrap; }
    #switcher-title { min-width: 0; overflow-wrap: anywhere; }
    #agent-switcher kbd { padding: 2px 5px; border: 1px solid var(--border); border-radius: 5px; font: inherit; }
    #agent-switcher #switcher-shortcut { font-size: 11px; font-weight: 750; padding: 0 7px; line-height: 22px; }
    #switcher-expand {
      margin-inline-start: auto; width: 44px; height: 44px; padding: 0; display: grid; place-items: center;
      border: 0; background: transparent;
    }
    #switcher-search { position: relative; }
    #switcher-search > .icon { position: absolute; inset-inline-start: 11px; pointer-events: none; }
    #switcher-search-input { flex: 1; width: 0; min-height: 44px; padding: 8px 10px 8px 34px; background: var(--canvas); }
    #switcher-clear { width: 44px; padding: 0; }
    .switcher-hint, .switcher-empty, #switcher-status, .switcher-row small { color: var(--muted); font-size: 13px; }
    .switcher-hint { font-size: 12px; }
    #agent-switcher .switcher-hint kbd { border: 0; padding: 0; }
    #switcher-status:empty { display: none; }
    .switcher-rows { list-style: none; margin: 0; padding: 0; display: grid; grid-template-columns: minmax(0, 1fr); gap: 6px; }
    .switcher-row {
      display: flex; align-items: stretch; margin-inline-start: calc(var(--switcher-indent) * var(--switcher-depth));
      min-width: 0; border: 1px solid var(--border); border-inline-start-width: 3px; border-radius: 8px;
    }
    .switcher-rows { --switcher-indent: 12px; }
    @media (max-width: 360px) {
      .switcher-rows { --switcher-indent: 6px; }
    }
    .switcher-row a {
      flex: 1; min-width: 0; display: flex; align-items: center; justify-content: space-between;
      gap: 10px; padding: 10px; border-radius: 7px; text-decoration: none; color: var(--ink);
    }
    .switcher-row a:is(:hover, [aria-current]) { background: var(--selected); }
    .switcher-label { flex: 1; min-width: 0; display: grid; gap: 2px; overflow-wrap: anywhere; }
    .switcher-label strong { display: flex; align-items: center; gap: 4px; line-height: 1.25; }
    .switcher-label strong > span { min-width: 0; }
    .switcher-row .agent-role, .switcher-status-icon { flex: none; display: inline-flex; }
    .switcher-row .agent-role .icon { width: 14px; height: 14px; }
    .switcher-status-icon { width: 42px; height: 42px; align-items: center; justify-content: center; color: var(--muted); }
    .switcher-status-icon .icon { width: 20px; height: 20px; }
    .switcher-status { display: grid; text-align: end; max-width: 40%; overflow-wrap: anywhere; }
    .switcher-row [data-status="running"], .switcher-row [data-intent="active"] { color: var(--accent); }
    .switcher-row [data-status="waiting"], .switcher-row [data-status="unread"],
    .switcher-row [data-intent="warning"] { color: var(--theme-warning, var(--accent)); }
    .switcher-row [data-status="blocked"], .switcher-row [data-status="failed"],
    .switcher-row [data-intent="danger"] { color: var(--theme-danger, var(--muted)); }
    .switcher-row [data-intent="success"] { color: var(--theme-success, var(--accent)); }
    .switcher-row [data-intent="info"] { color: var(--theme-info, var(--muted)); }
    .switcher-row .switcher-unread { color: var(--accent); font-weight: 750; }
    .switcher-row button {
      width: 44px; min-width: 44px; padding: 2px; display: flex; align-items: center; justify-content: center;
      border: 0; border-inline-start: 1px solid var(--border); border-radius: 0; background: transparent;
    }
    .switcher-row button[data-switcher-branch] { width: 56px; min-width: 56px; padding: 6px 10px; gap: 6px; }
    .switcher-row button[aria-expanded="true"] svg { transform: rotate(180deg); }
    @media (max-width: 480px) {
      .switcher-row a:has(+ button) {
        container-type: inline-size;
        display: grid; grid-template-columns: 42px minmax(0, 1fr) auto; row-gap: 2px;
      }
      .switcher-row a:has(+ button) .switcher-label { display: contents; }
      .switcher-row a:has(+ button) strong { font-size: 14px; }
      .switcher-row a:has(+ button) .switcher-label small { grid-column: 2 / -1; overflow-wrap: anywhere; }
      .switcher-row a:has(+ button) .switcher-status-icon { grid-row: span 2; }
      .switcher-row a:has(+ button) .switcher-status { grid-column: 3; grid-row: 1; max-width: 64px; }
    }
    @container (max-width: 210px) {
      .switcher-row a:has(+ button) strong { grid-column: 2 / -1; flex-wrap: wrap; }
      .switcher-row a:has(+ button) strong > span:last-child { flex: 1 1 5em; }
      .switcher-row a:has(+ button) .switcher-status-icon { grid-row: span 3; }
      .switcher-row a:has(+ button) .switcher-status {
        grid-column: 2 / -1; grid-row: 3; max-width: none; text-align: start;
      }
    }
  CSS

  SCRIPT = <<~'JS'
    function mountAgentSwitcher(request, dismissMenus, onUnread) {
      const byId = id => document.getElementById(id);
      const trigger = byId("agent-switcher-trigger");
      const badge = byId("agent-switcher-badge");
      const panel = byId("agent-switcher");
      const input = byId("switcher-search-input");
      const clear = byId("switcher-clear");
      const list = byId("switcher-results");
      const expand = byId("switcher-expand");
      const back = byId("switcher-back");
      const status = byId("switcher-status");
      const retry = byId("switcher-retry");
      const live = byId("switcher-selection");
      const endpoint = "/ui/fragments/catalog?view=switcher";
      const shortcut = /Mac|iPhone|iPad|iPod/.test(navigator.platform) ? "Cmd+K" : "Ctrl+K";
      byId("switcher-shortcut").textContent = shortcut;
      const hint = trigger.querySelector("kbd");
      function showHint(event) {
        hint.hidden = trigger.disabled || !(event.metaKey || event.ctrlKey);
      }
      document.addEventListener("keydown", showHint, true);
      document.addEventListener("keyup", showHint, true);
      addEventListener("blur", () => { hint.hidden = true; });
      const overrides = new Map();
      let expanded = false;
      let owner = "";
      let selected = "";
      let navigated = false;
      let origin;
      let flight;
      const snapshots = new Map();
      let rendered = "";
      let badgeVersion = 0;

      function render() {
        const snapshot = snapshots.get(owner);
        if (!snapshot) return;
        const { reply, tree, roots } = snapshot;
        const query = input.value.trim().toLowerCase();
        const matches = query ? rankedCatalogRows(roots.keys(), query) : [];
        const groups = new Set(matches.map(row => roots.get(row)));
        const output = tree.cloneNode(roots.size === 0);
        let hiddenBelow = Infinity;
        let allExpanded = true;
        for (const [row, root] of roots) {
          if (query && !groups.has(root)) continue;
          const depth = Number(row.dataset.depth);
          if (depth > hiddenBelow) continue;
          hiddenBelow = Infinity;
          const copy = row.cloneNode(true);
          const branch = copy.querySelector("[data-switcher-branch]");
          if (branch) {
            const open = Boolean(query) || (overrides.get(branch.dataset.switcherBranch) ?? expanded);
            branch.disabled = Boolean(query);
            branch.setAttribute("aria-expanded", String(open));
            branch.ariaLabel = branch.ariaLabel.replace(/^\w+/, open ? "Collapse" : "Expand");
            if (!open) {
              hiddenBelow = depth;
              allExpanded = false;
            }
          }
          output.append(copy);
        }
        const html = query && !matches.length
          ? '<p class="switcher-empty" role="status">No matching agents</p>'
          : output.outerHTML;
        paint({ ...reply, html, expanded: allExpanded && reply.delegated_count > 0,
          first_key: matches[0]?.querySelector("a").dataset.switcherAgent });
      }

      function showBadge(count) {
        badge.hidden = !count;
        badge.textContent = count > 99 ? "99+" : count || "";
        const unread = count ? `${count} unread ${count === 1 ? "agent" : "agents"} / ` : "";
        onUnread(count);
        trigger.title = trigger.ariaLabel = `${unread}Open agent switcher (${shortcut})`;
      }

      function update(projects) {
        ++badgeVersion;
        trigger.disabled = !projects;
        showBadge(projects?.reduce((sum, project) => sum + (Number(project.unread_agent_count) || 0), 0) || 0);
        if (trigger.disabled) {
          hint.hidden = true;
          invalidate();
        }
      }

      function invalidate() {
        snapshots.clear();
        close(false);
      }

      function refresh() {
        snapshots.clear();
        if (panel.hidden) return refreshBadge();
        flight?.controller.abort();
        flight = null;
        load();
      }

      async function refreshBadge() {
        if (trigger.disabled) return;
        const version = ++badgeVersion;
        try {
          const reply = await request(endpoint + "&summary=1");
          if (version === badgeVersion) showBadge(reply.unread_count);
        } catch { /* Keep the badge from the last successful catalog read. */ }
      }

      function rows() { return Array.from(list.querySelectorAll("[data-switcher-agent]")); }

      function select(key, announce = false) {
        selected = key;
        if (announce) navigated = true;
        for (const row of rows()) {
          if (row.dataset.switcherAgent === key) {
            row.setAttribute("aria-current", "true");
            if (announce) {
              row.scrollIntoView({ block: "nearest" });
              live.textContent = row.innerText;
            }
          } else row.removeAttribute("aria-current");
        }
      }

      function paint(reply) {
        byId("switcher-title").textContent = reply.owner ? `${reply.title} / ${reply.owner}` : reply.title;
        expand.hidden = Boolean(reply.owner);
        back.hidden = !reply.owner;
        expand.setAttribute("aria-expanded", String(reply.expanded));
        expand.title = expand.ariaLabel = `${reply.expanded ? "Collapse" : "Expand"} delegated agents (${reply.delegated_count})`;
        expand.disabled = !reply.delegated_count || Boolean(input.value.trim());
        if (rendered !== reply.html) {
          const active = document.activeElement;
          const field = list.contains(active) && ["switcherAgent", "switcherLink", "switcherBranch"]
            .find(key => active.dataset[key]);
          list.innerHTML = rendered = reply.html;
          if (field) [...list.querySelectorAll("a, button")].find(control => control.dataset[field] === active.dataset[field])
            ?.focus({ preventScroll: true });
        }
        const visible = rows();
        const current = visible.find(row => row.dataset.switcherAgent === selected);
        if (!current) navigated = false;
        select((navigated && selected) || reply.first_key || current?.dataset.switcherAgent || visible[0]?.dataset.switcherAgent || "");
      }

      function load() {
        if (flight) return;
        const url = owner ? endpoint + "&" + new URLSearchParams({ linked: owner }) : endpoint + "&expanded=1";
        const controller = new AbortController();
        const pending = { controller };
        flight = pending;
        retry.hidden = true;
        request(url, { signal: AbortSignal.any([controller.signal, AbortSignal.timeout(8000)]) })
          .then(reply => {
            if (flight !== pending || panel.hidden) return;
            if (owner && reply.owner === null) {
              snapshots.delete(owner);
              snapshots.delete("");
              reset("");
              return;
            }
            if (Boolean(reply.owner) !== Boolean(owner)) throw new Error("Agent scope changed");
            const source = document.createElement("template");
            source.innerHTML = reply.html;
            const tree = source.content.firstElementChild;
            if (!tree || !tree.matches(".switcher-rows, .switcher-empty")) throw new Error("Invalid agent list");
            const roots = new Map();
            let root;
            for (const row of tree.children) {
              if (row.dataset.depth === "0") root = row;
              if (!root || !row.hasAttribute("data-search-fields")) throw new Error("Invalid agent row");
              roots.set(row, root);
            }
            snapshots.set(owner, { reply, tree, roots });
            ++badgeVersion;
            showBadge(reply.unread_count);
            render();
            status.textContent = "";
          })
          .catch(() => {
            if (flight !== pending || panel.hidden) return;
            status.textContent = "Could not load agents.";
            retry.hidden = false;
          })
          .finally(() => { if (flight === pending) flight = null; });
      }

      function reset(nextOwner) {
        flight?.controller.abort();
        flight = null;
        owner = nextOwner;
        input.value = "";
        clear.hidden = true;
        input.setAttribute("aria-label", owner ? "Search linked agents" : "Search agents");
        input.placeholder = input.getAttribute("aria-label");
        selected = "";
        navigated = false;
        list.innerHTML = rendered = "";
        live.textContent = "";
        expand.hidden = back.hidden = true;
        byId("switcher-title").textContent = owner ? "Linked agents" : "Agents";
        render();
        status.textContent = snapshots.has(owner) ? "" : "Loading agents…";
        input.focus({ preventScroll: true });
        void load();
      }

      function open(fromLogo = false) {
        if (trigger.disabled || !trigger.getClientRects().length || document.querySelector("dialog[open]")) return;
        if (!panel.hidden) return input.focus({ preventScroll: true });
        window.dismissEdgeFlyout();
        dismissMenus();
        origin = fromLogo ? trigger : document.activeElement;
        panel.hidden = false;
        trigger.setAttribute("aria-expanded", "true");
        reset("");
      }

      function close(restore = true) {
        if (panel.hidden) return;
        panel.hidden = true;
        status.textContent = "";
        list.innerHTML = rendered = "";
        trigger.setAttribute("aria-expanded", "false");
        flight?.controller.abort();
        flight = null;
        if (restore) {
          const fallback = trigger.disabled ? null : trigger;
          (origin?.isConnected && origin !== document.body && origin.getClientRects().length ? origin : fallback)
            ?.focus({ preventScroll: true });
        }
        origin = null;
      }

      function clearSearch() {
        input.value = "";
        clear.hidden = true;
        selected = "";
        navigated = false;
        render();
        input.focus({ preventScroll: true });
      }

      trigger.addEventListener("click", () => {
        if (panel.hidden) open(true);
        else { close(); location.hash = "#now"; }
      });
      back.addEventListener("click", () => reset(""));
      clear.addEventListener("click", clearSearch);
      retry.addEventListener("click", () => { input.focus({ preventScroll: true }); void load(); });
      input.addEventListener("input", () => {
        selected = "";
        navigated = false;
        clear.hidden = !input.value;
        render();
      });
      byId("switcher-search").addEventListener("submit", event => {
        event.preventDefault();
        rows().find(row => row.dataset.switcherAgent === selected)?.click();
      });
      expand.addEventListener("click", () => {
        expanded = expand.getAttribute("aria-expanded") !== "true";
        overrides.clear();
        render();
      });
      list.addEventListener("click", event => {
        const branch = event.target.closest("[data-switcher-branch]");
        const link = event.target.closest("[data-switcher-link]");
        const row = event.target.closest("[data-switcher-agent]");
        if (branch) {
          overrides.set(branch.dataset.switcherBranch, branch.getAttribute("aria-expanded") !== "true");
          render();
        } else if (link) reset(link.dataset.switcherLink);
        else if (row) close(row.hash === location.hash);
      });
      document.addEventListener("click", event => {
        const clickPath = event.composedPath();
        if (!panel.hidden && !clickPath.includes(panel) && !clickPath.includes(trigger))
          close(panel.contains(document.activeElement));
      });
      document.addEventListener("keydown", event => {
        if (event.defaultPrevented || event.isComposing) return;
        if (!trigger.disabled && (event.metaKey || event.ctrlKey) && !event.altKey && !event.shiftKey && event.key.toLowerCase() === "k") {
          event.preventDefault();
          open();
        } else if (!panel.hidden && event.key === "Escape") {
          event.preventDefault();
          if (input.value) clearSearch();
          else close();
        } else if (!panel.hidden && event.altKey && event.key === "ArrowRight") {
          const row = event.target.closest("[data-switcher-agent]");
          const key = row?.dataset.switcherAgent || selected;
          const linked = [...list.querySelectorAll("[data-switcher-link]")].find(control => control.dataset.switcherLink === key);
          if (linked) { event.preventDefault(); reset(key); }
        } else if (!panel.hidden && event.target === input && ["ArrowDown", "ArrowUp"].includes(event.key)) {
          event.preventDefault();
          const visible = rows();
          if (!visible.length) return;
          const index = visible.findIndex(row => row.dataset.switcherAgent === selected);
          const next = index + visible.length + (event.key === "ArrowDown" ? 1 : -1);
          select(visible[next % visible.length].dataset.switcherAgent, true);
        }
      });
      addEventListener("hashchange", () => close(false));
      setInterval(() => { if (!panel.hidden && !document.hidden) void load(); }, 2000);
      return { update, refreshBadge, refresh, invalidate };
    }
  JS
end
