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
      let timer;
      let baseline;
      const loaded = new Map();
      let settledPath = "";
      let rendered = "";
      let badgeVersion = 0;

      function restoreTree() {
        if (!baseline || owner || !baseline.delegated_count) {
          if (baseline) paint(baseline);
          return;
        }
        const tree = document.createElement("template");
        tree.innerHTML = baseline.tree || baseline.html;
        let hiddenBelow = Infinity;
        let allExpanded = true;
        for (const row of tree.content.querySelectorAll("[data-depth]")) {
          const depth = Number(row.dataset.depth);
          if (depth > hiddenBelow) {
            row.remove();
            continue;
          }
          hiddenBelow = Infinity;
          const branch = row.querySelector("[data-switcher-branch]");
          if (!branch) continue;
          const open = overrides.get(branch.dataset.switcherBranch) ?? expanded;
          branch.setAttribute("aria-expanded", String(open));
          branch.ariaLabel = branch.ariaLabel.replace(/^\w+/, open ? "Collapse" : "Expand");
          if (!open) {
            hiddenBelow = depth;
            allExpanded = false;
          }
        }
        paint({ ...baseline, html: tree.innerHTML, expanded: allExpanded });
      }

      function localSearch() {
        clearTimeout(timer);
        flight?.controller.abort();
        flight = null;
        settledPath = "";
        retry.hidden = true;
        const query = input.value.trim().toLowerCase();
        if (!query && baseline) {
          restoreTree();
        } else {
          const matches = new Set();
          let group;
          let first;
          let bestRank = Infinity;
          for (const row of loaded.values()) {
            if (!Number(row.style.getPropertyValue("--switcher-depth"))) group = row;
            const fields = JSON.parse(row.dataset.searchFields);
            const rank = fields.findIndex(field => field?.toLowerCase().includes(query));
            if (rank < 0) continue;
            matches.add(group);
            if (rank < bestRank || (rank === bestRank && Number(row.dataset.searchOrder) < Number(first.dataset.searchOrder))) {
              first = row;
              bestRank = rank;
            }
          }
          const output = document.createElement("div");
          let visible = false;
          for (const row of loaded.values()) {
            if (!Number(row.style.getPropertyValue("--switcher-depth"))) visible = matches.has(row);
            if (visible) {
              const copy = row.cloneNode(true);
              const branch = copy.querySelector("[data-switcher-branch]");
              if (branch) branch.disabled = true;
              output.append(copy);
            }
          }
          list.innerHTML = rendered = output.innerHTML;
          select(first?.querySelector("a").dataset.switcherAgent || "");
        }
        status.textContent = "Searching…";
        timer = setTimeout(load, 120);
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
          close(false);
        }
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

      function path() {
        const open = [], shut = [];
        for (const [key, value] of overrides) (value ? open : shut).push(key);
        return endpoint + "&" + new URLSearchParams({ q: input.value, linked: owner,
          expanded: String(Number(expanded)), open: open.join(","), shut: shut.join(",") });
      }

      function paint(reply) {
        ++badgeVersion;
        showBadge(reply.unread_count);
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
        clearTimeout(timer);
        timer = null;
        const url = path();
        if (flight?.url === url) return flight.done;
        flight?.controller.abort();
        const controller = new AbortController();
        const pending = { url, controller };
        flight = pending;
        retry.hidden = true;
        pending.done = request(url, { signal: AbortSignal.any([controller.signal, AbortSignal.timeout(8000)]) })
          .then(reply => {
            if (flight !== pending || panel.hidden || url !== path()) return;
            if (!input.value.trim()) baseline = reply;
            paint(reply);
            const previous = new Map(loaded);
            loaded.clear();
            const source = document.createElement("template");
            source.innerHTML = reply.tree || reply.html;
            for (const row of source.content.querySelectorAll("[data-search-fields]")) {
              loaded.set(row.querySelector("a").dataset.switcherAgent, row.cloneNode(true));
            }
            for (const [key, row] of previous) {
              if (!loaded.has(key) && input.value.trim()) loaded.set(key, row);
            }
            settledPath = url;
            status.textContent = "";
          })
          .catch(() => {
            if (flight !== pending || panel.hidden || url !== path()) return;
            status.textContent = input.value.trim() ? "Incomplete results. Could not load agents." : "Could not load agents.";
            retry.hidden = false;
          })
          .finally(() => { if (flight === pending) flight = null; });
        return pending.done;
      }

      function reset(nextOwner = owner) {
        if (owner !== nextOwner) {
          baseline = null;
          loaded.clear();
        }
        owner = nextOwner;
        input.value = "";
        clear.hidden = true;
        input.setAttribute("aria-label", owner ? "Search linked agents" : "Search agents");
        input.placeholder = input.getAttribute("aria-label");
        selected = "";
        navigated = false;
        settledPath = "";
        list.innerHTML = rendered = "";
        live.textContent = "";
        restoreTree();
        status.textContent = "Loading agents…";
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
        clearTimeout(timer);
        baseline = null;
        loaded.clear();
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

      function enter() {
        const url = path();
        const choose = () => {
          if (!panel.hidden && url === settledPath && url === path())
            rows().find(row => row.dataset.switcherAgent === selected)?.click();
        };
        if (url === settledPath) choose();
        else void load().then(choose);
      }

      trigger.addEventListener("click", () => {
        if (panel.hidden) open(true);
        else { close(); location.hash = "#now"; }
      });
      back.addEventListener("click", () => reset(""));
      clear.addEventListener("click", () => reset());
      retry.addEventListener("click", () => { input.focus({ preventScroll: true }); void load(); });
      input.addEventListener("input", () => {
        selected = "";
        navigated = false;
        clear.hidden = !input.value;
        localSearch();
      });
      byId("switcher-search").addEventListener("submit", event => { event.preventDefault(); enter(); });
      expand.addEventListener("click", () => {
        expanded = expand.getAttribute("aria-expanded") !== "true";
        overrides.clear();
        void load();
      });
      list.addEventListener("click", event => {
        const branch = event.target.closest("[data-switcher-branch]");
        const link = event.target.closest("[data-switcher-link]");
        const row = event.target.closest("[data-switcher-agent]");
        if ((branch || link || row) && settledPath !== path()) { event.preventDefault(); return; }
        if (branch) {
          overrides.set(branch.dataset.switcherBranch, branch.getAttribute("aria-expanded") !== "true");
          void load();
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
          if (input.value) reset();
          else close();
        } else if (!panel.hidden && event.altKey && event.key === "ArrowRight") {
          const row = event.target.closest("[data-switcher-agent]");
          const key = row?.dataset.switcherAgent || selected;
          const linked = [...list.querySelectorAll("[data-switcher-link]")].find(control => control.dataset.switcherLink === key);
          if (linked) { event.preventDefault(); reset(key); }
        } else if (!panel.hidden && event.target === input && ["ArrowDown", "ArrowUp"].includes(event.key)) {
          event.preventDefault();
          const visible = rows();
          if (!visible.length || settledPath !== path()) return;
          const index = visible.findIndex(row => row.dataset.switcherAgent === selected);
          const next = index + visible.length + (event.key === "ArrowDown" ? 1 : -1);
          select(visible[next % visible.length].dataset.switcherAgent, true);
        }
      });
      addEventListener("hashchange", () => close(false));
      setInterval(() => { if (!panel.hidden && !document.hidden && !timer) void load(); }, 2000);
      return { update, refreshBadge };
    }
  JS
end
