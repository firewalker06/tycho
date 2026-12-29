# frozen_string_literal: true

module TnextNowBrowser
  def self.loading(version)
    <<~HTML
      <section id="now-loading" class="empty-panel" role="status" aria-atomic="true" hidden>
        <img src="/remote-logo.png?v=#{version}" width="42" height="42" alt="">
        <strong>Loading agents</strong>
      </section>
    HTML
  end

  STYLE = <<~'CSS'
    #app[data-view="now"] main { display: flex; align-items: flex-start; padding: 12px 12px calc(88px + var(--bottom)); }
    #now-agents, #all-clear, #unavailable, #now-loading {
      font-family: "Plus Jakarta Sans", ui-sans-serif, system-ui, -apple-system, "system-ui", "Segoe UI", sans-serif;
    }
    #now-agents {
      flex: 1; display: grid; align-content: start; gap: 12px; min-width: 0;
      --now-warning: var(--theme-warning, #ffb86c);
      --now-danger: var(--theme-danger, #ff5555);
      --now-success: var(--theme-success, #50fa7b);
      --now-info: var(--theme-info, #8be9fd);
      --now-brand: var(--theme-accent, #bd93f9);
      --now-inverse: var(--theme-inverse, #282a36);
      --now-brand-border: var(--now-brand);
      --now-harness-color: white;
    }
    :root[data-appearance="light"] #now-agents {
      --now-warning: var(--theme-warning, #3b4252);
      --now-danger: var(--theme-danger, #2e3440);
      --now-success: var(--theme-success, #2e3440);
      --now-info: var(--theme-info, #4c566a);
      --now-brand: var(--theme-accent, #88c0d0);
      --now-inverse: var(--theme-inverse, #2e3440);
      --now-brand-border: var(--border);
      --now-harness-color: var(--muted);
    }
    #now-agents .attention-summary {
      display: grid; grid-template-columns: minmax(0, 1fr) auto; align-items: center; gap: 12px;
      padding: 10px 12px; border: 1px solid color-mix(in srgb, var(--now-warning) 35%, var(--border));
      border-radius: 8px; background: var(--panel); box-shadow: var(--shadow);
    }
    #now-agents .attention-summary-copy { min-width: 0; display: grid; gap: 2px; }
    #now-agents .attention-summary-copy strong { font-size: 15px; line-height: 1.25; }
    #now-agents .attention-summary-copy strong span { color: var(--accent); }
    #now-agents .attention-summary-copy small {
      overflow: hidden; color: var(--muted); font-size: 13px; text-overflow: ellipsis; white-space: nowrap;
    }
    #now-agents .attention-summary-action {
      min-height: 44px; border-color: var(--now-brand-border); background: var(--now-brand);
      color: var(--now-inverse); font-weight: 600; line-height: 1;
    }
    #now-agents .attention-summary-action:hover { background: color-mix(in srgb, var(--now-brand) 88%, white); }
    #now-agents .attention-summary-action:active { background: color-mix(in srgb, var(--now-brand) 80%, var(--panel)); }
    #now-agents .now-section { display: grid; gap: 12px; min-width: 0; }
    #now-agents .section-label {
      display: flex; align-items: center; justify-content: space-between; gap: 8px;
      margin: 0; padding: 2px 2px 0; color: var(--ink); font-size: 16px; font-weight: 400; line-height: 1.4;
    }
    #now-agents .section-label > * { font-size: 13px; }
    #now-agents .section-label strong { text-transform: uppercase; }
    #now-agents .section-label span { color: var(--muted); }
    #now-agents .now-grid { display: grid; grid-template-columns: minmax(0, 1fr); align-items: start; gap: 12px; min-width: 0; }
    #now-agents .agent-row {
      display: grid; grid-template-columns: auto minmax(0, 1fr) auto; align-items: center; gap: 10px;
      width: 100%; min-width: 0; min-height: 66px; padding: 10px; background: var(--panel); color: var(--ink); text-align: left;
    }
    #now-agents .agent-row:focus-visible, #now-agents .now-tree-toggle:focus-visible { outline-offset: -3px; }
    #now-agents .agent-row-status {
      position: relative; display: grid; width: 42px; height: 42px; place-items: center;
    }
    #now-agents .now-status { display: inline-flex; color: var(--muted); }
    #now-agents .now-status > .icon { width: 20px; height: 20px; }
    #now-agents .now-row-title { display: grid; min-width: 0; gap: 2px; color: var(--muted); }
    #now-agents .now-row-title span { font-size: 13px; }
    #now-agents .now-name { display: inline-flex; align-items: center; gap: 6px; min-width: 0; max-width: 100%; vertical-align: middle; }
    #now-agents .agent-name-label { min-width: 0; overflow-wrap: anywhere; }
    #now-agents .agent-block-subtitle { display: block; min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
    #now-agents .now-harness { display: inline-flex; align-items: center; gap: .35em; vertical-align: middle; }
    #now-agents .now-harness .server-icon { width: 14px; height: 14px; }
    #now-agents .now-harness-mark {
      width: 16px; height: 16px; flex: none; background: var(--now-harness-color);
      mask: var(--now-harness-url) center / contain no-repeat;
    }
    #now-agents .now-harness-mark[data-harness="opencode"] { mask-mode: luminance; }
    #now-agents .agent-role { display: inline-flex; flex: none; }
    #now-agents .agent-role > .icon { width: 14px; height: 14px; }
    #now-agents [data-intent="warning"], #now-agents time[data-age="recent"] { color: var(--now-warning); }
    #now-agents [data-intent="danger"] { color: var(--now-danger); }
    #now-agents [data-intent="active"] { color: var(--accent); }
    #now-agents [data-intent="success"], #now-agents time[data-age="fresh"] { color: var(--now-success); }
    #now-agents [data-intent="info"] { color: var(--now-info); }
    #now-agents .now-tree { min-width: 0; overflow: hidden; border: 1px solid var(--border); border-radius: 8px; background: var(--panel); }
    #now-agents .now-tree-parent { display: grid; grid-template-columns: minmax(0, 1fr) auto; }
    #now-agents .now-tree .agent-row { border: 0; border-radius: 0; }
    #now-agents .now-tree-children .agent-row { border-top: 1px solid var(--border); }
    #now-agents .now-tree-toggle {
      display: inline-flex; align-items: center; justify-content: center; gap: 4px; min-width: 44px; padding: 4px 8px;
      border: 0; border-left: 1px solid var(--border); border-radius: 0; color: var(--ink); font-weight: 600;
    }
    #now-agents .now-tree-toggle[aria-expanded="true"] .icon { transform: rotate(180deg); }
    #now-agents .now-running-count {
      position: absolute; top: 0; left: calc(50% + 11px); display: grid; place-items: center;
      min-width: 18px; height: 18px; padding: 0 3px; border-radius: 999px;
      background: var(--accent); color: var(--canvas); font-size: 11px; font-weight: 700; line-height: 1; white-space: nowrap;
    }
    #app[data-view="now"]:has(#all-clear:not([hidden])) { height: 100dvh; padding-bottom: calc(69px + var(--bottom)); }
    #app[data-view="now"] main:has(#all-clear:not([hidden])) {
      align-items: stretch; padding: 0 12px;
    }
    #all-clear {
      --now-mascot-height: clamp(24px, 100cqh - 80px, 128px);
      flex: 1; min-width: 0; container-type: size; position: relative; text-align: center;
    }
    #all-clear img {
      position: absolute; top: 50%; left: 50%; height: var(--now-mascot-height); width: auto;
      transform: translate(-50%, -50%);
    }
    #all-clear p {
      position: absolute; top: calc(50% + var(--now-mascot-height) / 2 + 8px); left: 50%;
      transform: translateX(-50%); width: max-content; max-width: calc(100% - 24px);
      color: var(--muted); font-size: 13px;
    }
    #unavailable, #now-loading { width: 100%; }
    #now-loading { justify-items: center; }
    #now-loading img { opacity: .86; }
    @media (prefers-reduced-motion: no-preference) {
      #now-loading img { animation: now-loading-pulse 1.35s ease-in-out infinite; }
      @keyframes now-loading-pulse {
        0%, 100% { opacity: .48; transform: scale(.96); }
        50% { opacity: 1; transform: scale(1.08); filter: drop-shadow(0 0 12px color-mix(in srgb, var(--accent) 44%, transparent)); }
      }
    }
    @media (max-width: 380px) {
      #app[data-view="now"] main { padding-inline: 8px; }
    }
    @media (min-width: 900px) {
      #now-agents .now-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    }
    @media (min-width: 1100px) {
      #app[data-view="now"]:has(#now-agents:not([hidden])) { max-width: none; }
      #app[data-view="now"] main { padding-inline: 0; padding-bottom: 24px; }
      #app[data-view="now"]:has(#all-clear:not([hidden])) { padding-bottom: var(--bottom); }
      #app[data-view="now"] main:has(#all-clear:not([hidden])) { padding: 0; }
    }
    @media (min-width: 1440px) {
      #now-agents .now-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); }
    }
  CSS

  SCRIPT = <<~'JS'
    function mountNowDashboard(root) {
      const expanded = new Set();

      function toggle(tree, open) {
        const control = tree.querySelector("[data-now-toggle]");
        control.setAttribute("aria-expanded", open);
        control.setAttribute("aria-label", (open ? "Hide " : "Show ") + control.dataset.nowToggle);
        document.getElementById(control.getAttribute("aria-controls")).hidden = !open;
      }

      function refresh() {
        root.querySelectorAll("[data-now-tree]").forEach(tree => toggle(tree, expanded.has(tree.dataset.nowTree)));
        root.querySelectorAll("[data-now-age]").forEach(time => {
          const seconds = Math.max(0, Math.round((Date.now() - Date.parse(time.dateTime)) / 1000));
          time.textContent = Number.isFinite(seconds) ? relativeTime(seconds) : "n/a";
          time.dataset.age = seconds < 900 ? "fresh" : seconds < 3600 ? "recent" : "";
        });
      }

      function relativeTime(seconds) {
        if (seconds < 60) return seconds + "s";
        const minutes = Math.round(seconds / 60);
        if (minutes < 60) return minutes + "m";
        const hours = Math.round(minutes / 60);
        if (hours < 24) return hours + "h";
        const days = Math.round(hours / 24);
        if (days < 30) return days + "d";
        const months = Math.round(days / 30);
        if (months < 12) return months + "mo";
        return Math.round(months / 12) + "y";
      }

      root.addEventListener("click", event => {
        const row = event.target.closest("[data-open-agent]");
        if (row) {
          location.hash = "#agent/" + encodeURIComponent(row.dataset.openAgent);
          return;
        }
        const control = event.target.closest("[data-now-toggle]");
        if (!control) return;
        const tree = control.closest("[data-now-tree]");
        const key = tree.dataset.nowTree;
        if (expanded.has(key)) expanded.delete(key);
        else expanded.add(key);
        root.querySelectorAll("[data-now-tree]").forEach(item => {
          if (item.dataset.nowTree === key) toggle(item, expanded.has(key));
        });
      });
      return { refresh };
    }
  JS
end
