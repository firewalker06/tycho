# frozen_string_literal: true

module TnextShellNavigation
  STYLE = <<~'CSS'
    #primary-nav a, #rail-settings, #shell-more summary, #detail-close { touch-action: manipulation; }
    #rail-settings { display: none; }
    #shell-more { position: absolute; right: 12px; top: calc(10px + var(--top)); }
    #shell-more summary, #detail-close {
      display: grid; place-items: center; width: 44px; height: 44px; border-radius: 8px;
      color: var(--ink); cursor: pointer;
    }
    #shell-more summary::-webkit-details-marker { display: none; }
    #shell-more[open] summary, #shell-more summary:active, #detail-close:active { background: var(--selected); }
    #shell-more .icon, #detail-close .icon { width: 20px; height: 20px; }
    #detail-close { flex: 0 0 44px; }
    #shell-more-items {
      position: absolute; z-index: 5; top: calc(100% + 4px); right: 0;
      width: max-content; min-width: 140px; max-width: calc(100vw - 24px); padding: 5px;
      border: 1px solid var(--border); border-radius: 8px; background: var(--panel); box-shadow: var(--shadow);
    }
    #shell-more-items :is(a, button) {
      display: flex; align-items: center; gap: 8px; width: 100%; min-height: 44px;
      padding: 6px 10px; border: 0; border-radius: 6px; color: var(--ink); text-decoration: none;
    }
    #shell-more-items :is(a, button):focus-visible { outline-offset: -2px; }
    #shell-more-items [aria-current="page"] { background: var(--selected); color: var(--accent); }
    header:has(#shell-more:not([hidden])) .header-row { padding-right: 68px; }
    header:has(#shell-more:not([hidden])) #task-create { right: 64px; }
    header:has(#shell-more:not([hidden])):has(#task-create:not([hidden])) .header-row { padding-right: 120px; }
    header:has(#shell-more:not([hidden])) #schedule-create { right: 64px; }
    header:has(#shell-more:not([hidden])):has(#schedule-create:not([hidden])) .header-row { padding-right: 176px; }
    #settings-view { min-width: 0; }
    #app[data-view="settings"] #connection-text { overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
    #settings-status button { justify-self: center; }
    .settings-facts dt { color: var(--muted); }
    .settings-feedback {
      position: fixed; z-index: 4; pointer-events: none; right: 12px;
      bottom: calc(var(--bottom) + 68px); margin: 0; max-width: calc(100vw - 24px);
    }
    .settings-feedback:not(:empty) {
      padding: 8px 12px; background: var(--panel); color: var(--ink);
      border: 1px solid var(--border); border-radius: 8px; box-shadow: var(--shadow);
    }
    .settings-fact-copy {
      width: 100%; min-height: 36px; padding: 4px 0; overflow-wrap: anywhere;
      text-align: left; border: 0; background: transparent;
    }
    .settings-facts { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(140px, 100%), 1fr)); gap: 8px; margin: 8px 0; }
    .settings-facts div { padding: 8px; border: 1px solid var(--subtle-border); border-radius: 6px; }
    .settings-facts dd { margin: 0; }

    @media (max-width: 899px) { #detail-close { display: none; } }
    @media (min-width: 900px) { .header-row:has(#detail-close:not([hidden])) #project-back { display: none; } }

    @media (max-width: 1099px) {
      #primary-nav {
        padding-left: max(8px, env(safe-area-inset-left, 0px));
        padding-right: max(8px, env(safe-area-inset-right, 0px));
        transition: transform 180ms ease;
      }
      #primary-nav[data-scrolled]:not(:focus-within) { transform: translate(-50%, 100%); pointer-events: none; }
      #primary-nav a:focus-visible { outline-offset: -2px; }
      #app[data-view="settings"] {
        height: 100dvh;
        grid-template-rows: auto minmax(0, 1fr) auto;
        grid-template-columns: minmax(0, 1fr);
      }
      #app[data-view="settings"] main { grid-row: 2; overflow: auto; overscroll-behavior-y: contain; padding: 0 12px 12px; }
      #app[data-view="settings"] #primary-nav { position: static; grid-row: 3; transform: none; pointer-events: auto; }
    }
    @media (min-width: 1100px) {
      #app[data-view="settings"] main { padding-top: 0; }
      #rail-settings {
        --rail-bottom: max(180px, calc(100dvh - var(--bottom) - 56px));
        position: sticky; top: var(--rail-bottom); align-self: start; display: flex;
        grid-column: 1; grid-row: 1 / span 2; margin-top: var(--rail-bottom);
        gap: 10px; align-items: center; min-height: 44px; padding: 8px 16px;
        color: var(--muted); text-decoration: underline; font-size: 13px; border-radius: 8px;
      }
      #rail-settings[aria-current="page"] { color: var(--ink); }
    }
    @media (prefers-reduced-motion: reduce) { #primary-nav { transition: none; } }

    #schedule-header-items { display: none; }
    #app[data-main-tab="schedules"] #schedule-header-items:not(:empty) { display: contents; }
    #app[data-main-tab] { --header-inset: 12px; }
    #app[data-main-tab] > header .header-row {
      gap: 10px; padding-left: calc(var(--header-inset) + 8px);
      padding-right: calc(var(--header-inset) + 52px);
    }
    #app[data-main-tab] header:has(#task-create:not([hidden])) .header-row {
      padding-right: calc(var(--header-inset) + 102px);
    }
    #app[data-main-tab] header:has(#schedule-create:not([hidden])) .header-row {
      padding-right: calc(var(--header-inset) + 102px);
    }
    #app[data-main-tab] #shell-more { position: static; }
    #app[data-main-tab] #shell-more > summary {
      position: absolute; right: var(--header-inset); top: calc(10px + var(--top));
    }
    #app[data-main-tab] header #task-create, #app[data-main-tab] header #schedule-create { right: calc(var(--header-inset) + 50px); }
    #app[data-main-tab] .brand-logo { transform: none; }
    #app[data-main-tab] .header-text { display: grid; gap: 4px; min-width: 0; }
    #app[data-main-tab] .header-text h1 { width: fit-content; max-width: 100%; overflow: hidden; }
    #app[data-main-tab] #connection {
      display: grid; grid-template-columns: 14px minmax(0, 1fr); gap: 6px; align-items: center;
      margin: 0; min-height: 18.4px; line-height: 1.2;
    }
    #app[data-main-tab] #connection .icon { display: block; }
    #app[data-main-tab] #connection-text { overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
    #app[data-main-tab][data-view="catalog"] #connection-text { overflow: visible; white-space: normal; }
    #app[data-main-tab][data-view="catalog"] #connection { align-items: start; }
    #app[data-main-tab][data-view="catalog"] #connection-text span { white-space: nowrap; }
    #app[data-view="settings"] > header:has(#shell-more[open]) { z-index: 4; }
    #app:is([data-main-tab], [data-view="settings"]) #shell-more-items {
      display: grid; gap: 2px; top: calc(100% + 8px); min-width: 180px;
      padding: 6px; background: color-mix(in srgb, var(--panel) 98%, transparent);
    }
    #app[data-main-tab] #shell-more-items { right: 12px; max-width: min(64vw, 240px); }
    #app[data-view="settings"] #shell-more-items {
      width: min(260px, calc(100vw - 24px)); max-height: calc(100dvh - var(--top) - 66px);
      overflow-y: auto; overscroll-behavior: contain;
    }
    #shell-more:not([open]) > #shell-more-items { display: none; }
    #app:is([data-main-tab], [data-view="settings"]) #shell-more-items :is(a, button) {
      min-height: 42px; gap: 10px; text-align: left; background: transparent;
      font-size: 15px; font-weight: 700; line-height: 1.15;
    }
    #app[data-view="settings"] #shell-more-items :is(a, button) { min-height: 50px; padding-block: 8px; }
    #app:is([data-main-tab], [data-view="settings"]) #shell-more-items :is(a, button):is(:hover, :focus-visible, [aria-current="page"]) { background: var(--selected); }
    #app:is([data-main-tab], [data-view="settings"]) #shell-more-items .icon { width: 20px; height: 20px; color: var(--muted); flex: 0 0 28px; }
    #app[data-main-tab] #more-settings, #app[data-main-tab] #shell-host-actions button { min-height: 50px; }
    #shell-more-items small { display: block; margin-top: 2px; color: var(--muted); font-size: 13px; font-weight: 400; }
    #shell-host-actions {
      --restart-danger: var(--theme-danger, #ff5555);
      border-top: 1px solid var(--border); padding-top: 4px; margin-top: 4px;
    }
    :root[data-appearance="light"] #shell-host-actions { --restart-danger: var(--theme-danger, #8c3045); }
    #app:is([data-main-tab], [data-view="settings"]) #shell-host-actions [data-shell-host="restart"]:enabled,
    #app:is([data-main-tab], [data-view="settings"]) #shell-host-actions [data-shell-host="restart"]:enabled .icon { color: var(--restart-danger); }
    #shell-more-items button:disabled { color: var(--muted); opacity: 1; cursor: default; }
    #shell-host-dialog {
      width: min(420px, calc(100% - 24px)); padding: 18px; border: 1px solid var(--border);
      border-radius: 10px; color: var(--ink); background: var(--panel); box-shadow: var(--shadow);
    }
    #shell-host-dialog::backdrop { background: rgb(0 0 0 / 62%); }
    #shell-host-dialog h2 { margin: 0; font-size: 18px; }
    #shell-host-dialog p { margin: 10px 0 16px; color: var(--muted); font-size: 14px; }
    #shell-host-dialog form > div { display: flex; justify-content: flex-end; gap: 8px; }
    @media (max-width: 1099px) {
      #app[data-main-tab] .header-text h1 { display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; }
      #app[data-main-tab] #primary-nav { background: color-mix(in srgb, var(--panel) 96%, transparent); }
      :root[data-appearance="light"] #app[data-main-tab] #primary-nav a[aria-current="page"] { background: #e5e9f0; }
    }
    @media (max-width: 380px) {
      #app[data-main-tab] { --header-inset: 8px; }
      #app[data-main-tab][data-view="catalog"] #connection { display: block; }
      #app[data-main-tab][data-view="catalog"] #folder-icon { display: none; }
    }
    @media (min-width: 1100px) {
      #app[data-main-tab="schedules"] { max-width: none; }
      #app[data-main-tab] .header-mark { flex-basis: 36px; min-height: 36px; height: 36px; }
      #app[data-main-tab] #primary-nav a .icon { margin-left: 1px; }
      :root[data-appearance="light"] #app[data-main-tab] #primary-nav a[aria-current="page"] { background: color-mix(in srgb, #88c0d0 35%, #d8dee9); }
    }
  CSS

  SCRIPT = <<~'JS'
    function canRetryShellRead(error) {
      return error instanceof TypeError || error.name === "TimeoutError" || error.status >= 500 ||
        error.status === 408 || error.status === 429;
    }

    function mountShellNavigation(request, settingsPath, refresh, backdrop, checkAccess) {
      const byId = id => document.getElementById(id);
      const app = byId("app");
      const header = app.querySelector("header");
      const main = app.querySelector("main");
      const nav = byId("primary-nav");
      const railSettings = byId("rail-settings");
      const more = byId("shell-more");
      const moreButton = more.querySelector("summary");
      const menu = byId("shell-more-items");
      const hostActions = byId("shell-host-actions");
      const hostDialog = byId("shell-host-dialog");
      const hostConfirm = byId("shell-host-confirm");
      const hostMessage = byId("shell-host-message");
      const reconnect = byId("shell-host-reconnect");
      const cancelHost = hostDialog.querySelector('[value="cancel"]');
      let host;
      let hostFailure = "";
      let hostChangePending = false;
      let targetInstance;
      const moreSettings = byId("more-settings");
      const notifications = byId("more-notifications");
      const catalogs = byId("more-catalogs");
      const moreHiddenProjects = byId("more-hidden-projects");
      const hiddenCount = byId("hidden-project-count");
      const shortcuts = [notifications, catalogs].map(button => {
        const note = button.querySelector("small");
        return { button, note, description: note.textContent };
      });
      const recheck = byId("recheck-settings");
      const recheckNote = byId("recheck-note");
      let settingsReason = "";
      let harnessReason = "";
      const refreshButton = byId("shell-refresh");
      const settings = byId("settings-view");
      let syncSettings;
      let refreshNotificationSettings;
      let refreshCatalogs;
      const settingsStatus = byId("settings-status");
      const settingsRetry = byId("retry-settings");
      const mobile = matchMedia("(max-width: 1099px)");
      let lastScroll = 0;
      let activeSettings = false;
      let requestId = 0;
      let countRevision = 0;
      let retryTimer;
      let failures = 0;
      let selectedScroll;
      let copyTimer;
      let headerNavVisible = false;
      let scrollAfterNavigation;

      function closeMore(restore = false) {
        more.open = false;
        if (restore) moreButton.focus({ preventScroll: true });
      }

      function current(element, active, state) {
        if (active) element.setAttribute("aria-current", state);
        else element.removeAttribute("aria-current");
      }

      function syncMore() {
        more.hidden = !headerNavVisible;
        if (more.hidden) closeMore();
      }

      function hostBlocker(action) {
        if (hostFailure) return hostFailure;
        if (!host?.restartable) return "This host does not support restart";
        if (!host.instance) return "Cannot identify the host. Recheck status.";
        if (action === "update" && !host.update?.available) return "Update unavailable on this host";
        return "";
      }

      function updateHostConfirmation() {
        if (hostChangePending || !reconnect.hidden) return;
        const restart = hostConfirm.dataset.action === "restart";
        const reason = hostBlocker(hostConfirm.dataset.action) ||
          (host.instance !== targetInstance ? "The host has changed. Recheck status." : "");
        hostConfirm.disabled = Boolean(reason);
        hostMessage.textContent = reason || (restart
          ? "The connection will close briefly. The web GUI will reload when Host is ready and show the saved agent state."
          : "Update the host and reconnect to the Remote UI.");
      }

      function setHost(value, failure = "") {
        host = value;
        hostFailure = failure;
        const restart = hostActions.querySelector('[data-shell-host="restart"]');
        const reason = hostBlocker("restart");
        restart.disabled = Boolean(reason);
        const note = reason || "Host · Reload Remote UI";
        if (restart.querySelector("small").textContent !== note) restart.querySelector("small").textContent = note;
        hostActions.querySelector('[data-shell-host="update"]').hidden = !host?.update?.available;
        hostActions.hidden = (!host && !hostFailure) || (app.dataset.view !== "settings" && !app.hasAttribute("data-main-tab"));
        if (!host && !hostFailure) {
          hostConfirm.disabled = true;
          hostDialog.close();
        } else if (hostDialog.open) {
          updateHostConfirmation();
        }
      }

      function setHiddenCount(count) {
        countRevision++;
        hiddenCount.textContent = count == null ? "Manage visibility" : count + " hidden";
      }

      function setShortcutReason(reason) {
        settingsReason = reason;
        for (const { button, note, description } of shortcuts) {
          const unavailable = reason || (button === catalogs && harnessReason);
          button.disabled = Boolean(unavailable);
          note.textContent = unavailable || description;
        }
      }

      function setSettingsFeaturePending(failed) {
        const reason = failed ? "Settings script failed. Select Retry." : "Loading Settings…";
        recheck.disabled = true;
        recheckNote.textContent = reason;
        setShortcutReason(reason);
      }

      function update(tab, { detail, empty, ready }) {
        const inSettings = tab === "settings";
        app.toggleAttribute("data-detail", detail);
        nav.hidden = railSettings.hidden = empty || !ready;
        headerNavVisible = ready && !empty && !detail;
        const mainTab = headerNavVisible && !inSettings;
        if (mainTab) app.dataset.mainTab = tab;
        else delete app.dataset.mainTab;
        hostActions.hidden = (!host && !hostFailure) || (!mainTab && !inSettings);
        moreSettings.querySelector("small").textContent = inSettings ? "Current view" : "Open app settings";
        refreshButton.hidden = mainTab;
        const menuLabel = mainTab ? tab === "schedules" ? "Schedules actions" : "Settings actions" : "More actions";
        moreButton.setAttribute("aria-label", menuLabel);
        moreButton.title = menuLabel;
        if (inSettings) menu.removeAttribute("aria-label");
        else menu.setAttribute("aria-label", menuLabel);
        if (mainTab) {
          menu.setAttribute("role", "menu");
          moreSettings.setAttribute("role", "menuitem");
        } else {
          menu.removeAttribute("role");
          moreSettings.removeAttribute("role");
        }
        hostActions.querySelectorAll("button").forEach(button => {
          if (mainTab) button.setAttribute("role", "menuitem");
          else button.removeAttribute("role");
        });
        recheck.hidden = !inSettings;
        notifications.hidden = catalogs.hidden = !inSettings;
        moreHiddenProjects.hidden = !inSettings;
        nav.querySelectorAll("a").forEach(link => current(link, link.hash === "#" + tab, "page"));
        current(railSettings, inSettings, "page");
        current(moreSettings, inSettings, "page");
        syncMore();
        if (inSettings || detail) nav.removeAttribute("data-scrolled");
      }

      function preserveConfiguration(node) {
        const form = node.querySelector?.(":scope > #setup-quick-default");
        if (form) {
          const select = form.elements.default_project_key;
          return form.dataset.saving || !select.selectedOptions[0]?.defaultSelected ||
            node.querySelector("[data-harness-error]:not([hidden])");
        }
        if (node.matches?.("#managed-prompt-settings-form, [data-loop-defaults], [data-loop-templates]")) {
          return node.dataset.saving || node.dataset.draft || node.querySelector("[data-configuration-error]:not([hidden])");
        }
        return node.matches?.("[data-response-style]") && (node.dataset.saving || node.querySelector(
          "[data-style-form]:not([hidden]), [data-style-confirm]:not([hidden]), [data-configuration-error]:not([hidden])"));
      }

      async function readSettings(retain = false) {
        clearTimeout(retryTimer);
        const id = ++requestId;
        const countAtStart = countRevision;
        if (!retain || settings.hidden) settingsStatus.hidden = false;
        settingsRetry.hidden = true;
        settingsStatus.querySelector("p").textContent = "Loading Settings…";
        if (settings.hidden) setShortcutReason("Loading Settings…");
        try {
          const html = await request(settingsPath, { accept: "text/html" });
          if (id !== requestId) return;
          const template = document.createElement("template");
          template.innerHTML = html;
          if (!template.content.querySelector("#settings-connection")) throw new Error("Settings response is unavailable.");
          if (countAtStart === countRevision) {
            setHiddenCount(template.content.querySelector(".settings-section-nav")?.dataset.hiddenProjects);
          }
          const selected = settings.querySelector('[aria-current="location"]')?.dataset.settingsJump;
          const appearance = settings.querySelector("#settings-appearance");
          // These panels maintain browser state between Settings reads.
          refreshChildren(settings, template.content, node => node === appearance ||
            node.id === "settings-push-notifications" ||
            preserveConfiguration(node) ||
            node.matches?.("[data-server-form]:not([hidden]), [data-server-confirm][open]"));
          if (!appearance) {
            syncSettings();
            backdrop.show();
          }
          if (selected) markSection(selected);
          settings.hidden = false;
          setShortcutReason("");
          settingsStatus.hidden = true;
          failures = 0;
          byId("connection-text").textContent = "Host / Connected / refreshed just now";
          if (retain) refreshNotificationSettings?.();
        } catch (error) {
          if (id !== requestId) return;
          settingsStatus.querySelector("p").textContent = "Could not load Settings. " + error.message;
          settingsStatus.hidden = false;
          settingsRetry.hidden = false;
          if (settings.hidden) setShortcutReason("Settings unavailable. Select Retry.");
          if (canRetryShellRead(error)) byId("connection-text").textContent = "Host / Offline";
          if (canRetryShellRead(error)) {
            const delay = Math.min(30000, 2000 * 2 ** Math.min(failures++, 4));
            retryTimer = setTimeout(() => { if (activeSettings && !document.hidden) void readSettings(); }, delay);
          }
        }
      }

      function showSettings(active) {
        if (active === activeSettings) return;
        activeSettings = active;
        syncMore();
        if (active) {
          recheck.disabled = false;
          recheckNote.textContent = "Refresh readiness";
          return readSettings();
        }
        ++requestId;
        clearTimeout(retryTimer);
        clearTimeout(copyTimer);
        selectedScroll = undefined;
        failures = 0;
        settings.hidden = settingsStatus.hidden = true;
        setShortcutReason("Loading Settings…");
        setHiddenCount(null);
        settings.replaceChildren();
      }

      function markSection(key) {
        for (const control of settings.querySelectorAll("[data-settings-jump]")) {
          const selected = control.dataset.settingsJump === key;
          control.setAttribute("aria-current", selected ? "location" : "false");
          if (selected) revealSectionControl(control);
        }
      }

      function revealSectionControl(control) {
        const strip = control.parentElement;
        const bounds = strip.getBoundingClientRect();
        const button = control.getBoundingClientRect();
        if (button.left < bounds.left + 3) strip.scrollLeft += button.left - bounds.left - 3;
        else if (button.right > bounds.right - 3) strip.scrollLeft += button.right - bounds.right + 3;
      }

      settings.addEventListener("focusin", event => {
        if (event.target.matches("[data-settings-jump]")) revealSectionControl(event.target);
      });

      function closeOtherSettingsMenus(target) {
        settings.querySelectorAll("[data-settings-menu][open]").forEach(menu => {
          if (!menu.contains(target)) menu.open = false;
        });
      }

      settings.addEventListener("toggle", event => {
        const menu = event.target;
        if (menu.matches("[data-settings-menu][open]")) closeOtherSettingsMenus(menu);
      }, true);
      document.addEventListener("pointerdown", event => closeOtherSettingsMenus(event.target));
      settings.addEventListener("keydown", event => {
        const menu = event.target.closest("[data-settings-menu][open]");
        if (event.key !== "Escape" || !menu) return;
        event.preventDefault();
        menu.open = false;
        menu.querySelector("summary").focus({ preventScroll: true });
      });

      function syncSection() {
        const strip = settings.querySelector(".settings-section-nav");
        if (!activeSettings || !strip) return;
        const root = mobile.matches ? main : document.scrollingElement;
        const position = root.scrollTop;
        if (position === selectedScroll) return;
        selectedScroll = undefined;
        const offset = strip.getBoundingClientRect().bottom + 15;
        const sections = [...settings.querySelectorAll(".settings-section")];
        if (!sections.length) return;
        const bottom = position > 0 && position + root.clientHeight >= root.scrollHeight - 2;
        const visible = bottom ? sections.at(-1)
          : sections.filter(section => section.getBoundingClientRect().top <= offset).pop() || sections[0];
        markSection(visible.id.slice("settings-".length));
      }

      settings.addEventListener("click", async event => {
        const jump = event.target.closest("[data-settings-jump]");
        if (jump) {
          const key = jump.dataset.settingsJump;
          const target = byId(jump.getAttribute("aria-controls"));
          if (!target) return;
          target.scrollIntoView({ block: "start" });
          selectedScroll = mobile.matches ? main.scrollTop : scrollY;
          markSection(key);
          if (event.detail === 0) {
            byId(target.getAttribute("aria-labelledby"))?.focus({ preventScroll: true });
          }
          return;
        }
        const copy = event.target.closest("[data-settings-copy]");
        if (!copy) return;
        const status = settings.querySelector("[data-settings-feedback]");
        const value = copy.dataset.settingsCopy;
        clearTimeout(copyTimer);
        let message;
        if (!value) message = "Nothing to copy";
        else if (!navigator.clipboard?.writeText) message = "Copy unavailable in this browser";
        else {
          try {
            await navigator.clipboard.writeText(value);
            confirmCopy(copy);
            message = "";
          } catch { message = "Copy failed"; }
        }
        status.textContent = message;
        copyTimer = setTimeout(() => { status.textContent = ""; }, 2400);
      });
      settingsRetry.addEventListener("click", () => void readSettings());
      function resumeSettings() {
        if (activeSettings && failures && !settingsRetry.hidden && !document.hidden) void readSettings();
      }
      document.addEventListener("visibilitychange", resumeSettings);
      addEventListener("online", resumeSettings);
      refreshButton.addEventListener("click", () => { closeMore(true); void refresh(); });
      notifications.addEventListener("click", () => {
        closeMore();
        settings.querySelector('[data-settings-jump="notifications"]').click();
      });
      catalogs.addEventListener("click", () => {
        closeMore();
        settings.querySelector('[data-settings-jump="automation"]').click();
        refreshCatalogs();
      });
      recheck.addEventListener("click", () => {
        closeMore(true);
        void checkAccess();
        void readSettings(true);
      });
      moreSettings.addEventListener("click", () => closeMore(true));
      function confirmHostChange(action, instance = host?.instance) {
        if (hostChangePending || hostDialog.open) return;
        const restart = action === "restart";
        targetInstance = instance;
        hostConfirm.dataset.action = action;
        hostConfirm.textContent = restart ? "Restart server" : "Update Tycho";
        byId("shell-host-title").textContent = restart ? "Restart Host?" : "Update Tycho?";
        reconnect.hidden = true;
        hostConfirm.hidden = false;
        cancelHost.disabled = false;
        updateHostConfirmation();
        hostDialog.showModal();
      }

      hostActions.querySelectorAll("button").forEach(button => {
        button.addEventListener("click", () => {
          closeMore(true);
          confirmHostChange(button.dataset.shellHost);
        });
      });
      hostDialog.addEventListener("cancel", event => {
        if (hostChangePending) event.preventDefault();
      });
      reconnect.addEventListener("click", reloadHost);
      hostConfirm.addEventListener("click", async () => {
        const action = hostConfirm.dataset.action;
        if (!hostDialog.open || hostConfirm.disabled || hostChangePending || hostBlocker(action)) return;
        hostChangePending = hostConfirm.disabled = cancelHost.disabled = true;
        const restart = action === "restart";
        hostMessage.textContent = restart ? "Restarting Host…" : "Updating Tycho…";
        try {
          await applyHostChange(request, action, targetInstance, () => {
            hostMessage.textContent = "Waiting for Host to reconnect…";
          });
        } catch (error) {
          hostChangePending = false;
          cancelHost.disabled = false;
          if (restart) {
            hostMessage.textContent = "Restart failed. " + error.message;
            hostConfirm.hidden = true;
            reconnect.hidden = false;
            reconnect.focus();
          } else {
            hostMessage.textContent = error.message;
            hostConfirm.disabled = Boolean(hostBlocker(action));
          }
        }
      });
      const enabledItems = () => [...menu.querySelectorAll("a, button:not(:disabled)")].filter(el => el.checkVisibility());
      more.addEventListener("toggle", () => {
        moreButton.setAttribute("aria-expanded", String(more.open));
        if (more.open && document.activeElement === moreButton) enabledItems()[0]?.focus();
      });
      more.addEventListener("keydown", event => {
        if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(event.key)) return;
        event.preventDefault();
        more.open = true;
        const items = enabledItems();
        const index = items.indexOf(document.activeElement);
        const previous = event.key === "ArrowUp";
        const next = event.key === "Home" ? 0 : event.key === "End" || (previous && index < 0) ? items.length - 1
          : (index + (previous ? -1 : 1) + items.length) % items.length;
        items[next]?.focus();
      });
      document.addEventListener("keydown", event => {
        if (!event.defaultPrevented && event.key === "Escape" && more.open) {
          event.preventDefault();
          closeMore(true);
        }
      });
      document.addEventListener("click", event => {
        if (more.open && !more.contains(event.target)) closeMore();
      });
      nav.addEventListener("click", event => {
        const link = event.target.closest("a");
        if (!link || event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
        if (!app.hasAttribute("data-detail") && link.getAttribute("aria-current") === "page") {
          event.preventDefault();
          if (link.hash !== location.hash) history.replaceState(null, "", link.hash);
          window.scrollTo(0, 0);
          nav.removeAttribute("data-scrolled");
        } else scrollAfterNavigation = link.hash;
      });
      addEventListener("hashchange", () => {
        closeMore();
        if (scrollAfterNavigation === location.hash) window.scrollTo(0, 0);
        scrollAfterNavigation = undefined;
        lastScroll = 0;
        nav.removeAttribute("data-scrolled");
      });
      addEventListener("scroll", () => {
        if (activeSettings) { syncSection(); return; }
        if (!mobile.matches || app.hasAttribute("data-detail")) return;
        const y = Math.max(0, scrollY);
        if (y < 16) nav.removeAttribute("data-scrolled");
        if (Math.abs(y - lastScroll) < 8) return;
        nav.toggleAttribute("data-scrolled", y > 96 && y > lastScroll);
        lastScroll = y;
      }, { passive: true });
      main.addEventListener("scroll", syncSection, { passive: true });
      nav.addEventListener("focusin", () => nav.removeAttribute("data-scrolled"));
      mobile.addEventListener("change", () => { syncMore(); syncSection(); });
      new ResizeObserver(() => app.style.setProperty("--shell-header-height", header.offsetHeight + "px")).observe(header);
      return {
        update, setHost, confirmHostChange, setHiddenCount, showSettings, setSettingsFeaturePending,
        setHarnessBusy(reason) {
          harnessReason = reason;
          setShortcutReason(settingsReason);
        },
        setSettingsSync(sync, refreshNotifications, refreshHarnesses) {
          syncSettings = sync;
          refreshNotificationSettings = refreshNotifications;
          refreshCatalogs = refreshHarnesses;
        },
        refreshSettings: () => activeSettings && readSettings(true)
      };
    }
  JS
end
