# frozen_string_literal: true

module TnextSetupBrowser
  WELCOME = <<~HTML
    <section class="setup-guide" aria-labelledby="setup-guide-title">
      <p class="setup-step">Step 1 · Choose an agent CLI</p>
      <h2 id="setup-guide-title">Install or confirm your agent CLI</h2>
      <div id="setup-guide-choices" class="setup-actions" role="group" aria-label="Agent CLI"></div>
      <div id="setup-guide-content" aria-live="polite"></div>
    </section>
    <section class="setup-project" aria-labelledby="setup-project-title">
      <h2 id="setup-project-title" class="setup-step">Step 2 · Choose a project</h2>
      <div class="setup-actions">
        <a class="project-button" href="#projects/new">New project</a>
        <button type="button" id="welcome-create" class="project-button-primary">Create Welcome Sandbox</button>
      </div>
      <p>Use New project to create or register a folder in your server home.</p>
      <p>The Welcome Sandbox is an isolated starter project at <code id="welcome-path"></code>.</p>
      <p id="welcome-error" role="alert" hidden></p>
      <button id="welcome-retry" type="button" hidden>Retry setup</button>
    </section>
    <p><a href="#settings">Settings</a></p>
  HTML

  STYLE = <<~CSS
    .setup-guide, #settings-automation { min-width: 0; overflow-wrap: anywhere; }
    .setup-guide { margin: 20px 0; padding: 14px; border: 1px solid var(--border); border-radius: 12px; }
    .onboarding .setup-step { margin: 0 0 8px; color: var(--muted); font-size: .8rem; font-weight: 700; }
    .setup-project { overflow-wrap: anywhere; }
    .setup-project p { margin-top: 10px; }
    .setup-guide strong { color: var(--ink); }
    .setup-guide summary { cursor: pointer; padding-block: 8px; }
    .setup-guide code { color: var(--ink); }
    .setup-guide a { display: inline-block; margin-top: 8px; }
    .setup-guide h2, #settings-automation h2 { margin: 0; font-size: 1rem; }
    .setup-guide p { margin: 8px 0; }
    .setup-actions { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
    #setup-guide-choices { margin: 12px 0; }
    #setup-guide-choices button { padding: 4px 10px; }
    #setup-guide-choices button[aria-pressed="true"] { color: var(--accent); background: var(--selected); }
    #settings-automation details, #setup-quick-default { border: 1px solid var(--border); border-radius: 8px; padding: 12px; margin: 10px 0; }
    #settings-automation summary { cursor: pointer; min-height: 28px; }
    #settings-automation details details { border-color: var(--subtle-border); }
    #settings-automation dl { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 8px 12px; }
    #settings-automation dd { margin: 0; overflow-wrap: anywhere; }
    #settings-automation :is(textarea, select) { font: inherit; color: var(--ink); background: var(--canvas); border: 1px solid var(--border); border-radius: 6px; padding: 8px; }
    #settings-automation textarea { width: 100%; resize: vertical; }
    #settings-automation form label { display: block; margin: 10px 0; }
    #settings-automation :is(p, li) { overflow-wrap: anywhere; }
    @media (max-width: 600px) {
      .onboarding { padding: 18px; }
      .onboarding img { width: min(100%, 184px); margin-bottom: 14px; }
      .onboarding h1 { font-size: 24px; }
      .onboarding p { margin-top: 12px; }
      .onboarding .setup-guide { margin: 14px 0; }
      .onboarding .setup-guide p:not(.setup-step) { margin: 8px 0; }
    }
    #task-harness-help:empty { display: none; }
    #task-harness-help { margin: 0; color: var(--muted); }
  CSS

  SCRIPT = <<~'JS'
    function mountWelcome(request, addProject) {
      const byId = id => document.getElementById(id);
      const welcome = byId("welcome-create");
      const welcomeError = byId("welcome-error");
      const retry = byId("welcome-retry");
      const path = byId("welcome-path");
      const choices = byId("setup-guide-choices");
      const guide = byId("setup-guide-content");
      const esc = value => String(value ?? "").replace(/[&<>"']/g, char => ({
        "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
      })[char]);
      const change = (url, method, data = {}) => request(url, { method, body: JSON.stringify(data) });
      const showMessage = (field, text) => { field.hidden = !text; field.textContent = text; };
      let setup;
      let visible = false;
      let requestNumber = 0;
      let selected = "";

      function renderGuide() {
        if (!setup?.onboarding) return;
        const { agent_cli_guides: guides, welcome_workspace_path: workspace } = setup.onboarding;
        const profiles = new Map(setup.harnesses.map(item => [item.name, item]));
        const item = guides.find(item => item.key === selected) ||
          guides.find(item => !profiles.get(item.key)?.ready) || guides[0];
        if (!item) return;
        selected = item.key;
        path.textContent = workspace;
        path.title = workspace;
        choices.innerHTML = guides.map(item =>
          `<button type="button" data-guide="${esc(item.key)}" aria-pressed="${item.key === selected}">${esc(item.name)}</button>`
        ).join("");
        const profile = profiles.get(selected);
        const instructions = `<p>Install on the server in a terminal.</p><code>${esc(item.install_command)}</code>
          <p>Verify the installation.</p><code>${esc(item.verify_command)}</code>
          <p>${esc(item.setup)} Keep credentials out of Tycho.</p>`;
        const auth = {
          authenticated: "Authentication confirmed.",
          unauthenticated: "Authentication failed.",
          unknown: "Authentication status is unknown."
        }[profile?.auth_snapshot?.state] || "Account authentication has not been checked.";
        const setupSteps = profile?.ready ?
          `<p><strong>${esc(item.name)} CLI found</strong> at <code>${esc(profile.path)}</code></p>
           <p>${auth}</p>
           <details><summary>Installation, verification and sign-in help</summary>${instructions}</details>` :
          `<p><strong>${esc(item.name)} CLI not found</strong></p>${instructions}`;
        const docs = item.documentation_url.startsWith("https://") ?
          `<a href="${esc(item.documentation_url)}" target="_blank" rel="noreferrer">Open official ${esc(item.name)} documentation</a>` : "";
        guide.innerHTML = setupSteps + docs;
      }

      async function loadWelcome() {
        const current = ++requestNumber;
        retry.hidden = true;
        if (!setup) welcome.disabled = true;
        try {
          const data = await request("/setup/onboarding");
          if (current !== requestNumber) return;
          setup = data.setup;
          renderGuide();
          welcome.disabled = !setup.onboarding.active;
          showMessage(welcomeError, setup.onboarding.active ? "" : "Projects are configured. Open Agents to choose a project.");
        } catch (failure) {
          if (current !== requestNumber) return;
          showMessage(welcomeError, failure.message);
          retry.hidden = false;
          welcome.disabled = false;
        }
      }
      retry.addEventListener("click", () => void loadWelcome());
      choices.addEventListener("click", event => {
        const choice = event.target.closest("[data-guide]");
        if (!choice) return;
        selected = choice.dataset.guide;
        renderGuide();
        choices.querySelector('[aria-pressed="true"]')?.focus();
      });
      welcome.addEventListener("click", async () => {
        if (welcome.disabled) return;
        welcome.disabled = true;
        welcome.textContent = "Creating Welcome Sandbox…";
        showMessage(welcomeError, "");
        try {
          const { project } = await change("/setup/welcome", "POST");
          if (!project?.key) throw Error("The server response could not be confirmed. Select Create Welcome Sandbox to retry.");
          addProject(project);
          location.hash = "#project/" + encodeURIComponent(project.key);
        } catch (failure) {
          showMessage(welcomeError, failure.message);
          welcome.focus();
        } finally {
          welcome.disabled = false;
          welcome.textContent = "Create Welcome Sandbox";
        }
      });

      return active => {
        if (active && !visible) void loadWelcome();
        visible = active;
      };
    }

  JS

  SETTINGS = <<~'JS'
    function mountHarnessSettings(request, root, setHarnessBusy) {
      let busy = false;
      const showMessage = (field, text) => {
        if (!field) return;
        field.hidden = !text;
        field.textContent = text;
      };

      async function apply(url, method, data, control, message, refresh) {
        if (busy) return;
        const section = control.closest("section");
        const status = section.querySelector("[data-harness-status]");
        const alert = section.querySelector("[data-harness-error]");
        busy = true;
        setHarnessBusy(control.dataset.authCheck ? "Checking authentication…" : "Updating settings…");
        control.disabled = true;
        if (url === "/settings/quick-agent") control.form.dataset.saving = "true";
        showMessage(alert, "");
        showMessage(status, "Working…");
        try {
          const result = await request(url, { method, body: JSON.stringify(data) });
          if (refresh) {
            const list = section.querySelector("[data-harness-list]");
            const open = new Map(Array.from(list.querySelectorAll("details[data-harness]"), node =>
              [node.dataset.harness, [node.open, node.querySelector("details").open]]));
            const focused = control.dataset.authCheck || control.form?.dataset.catalog;
            const html = await request("/ui/fragments/harnesses", { accept: "text/html" });
            if (!list.isConnected) return;
            list.innerHTML = html;
            const rows = list.querySelectorAll("details[data-harness]");
            section.querySelector("[data-harness-count]").textContent = rows.length + " harnesses";
            for (const row of rows) {
              const state = open.get(row.dataset.harness);
              if (state) [row.open, row.querySelector("details").open] = state;
              if (row.dataset.harness !== focused) continue;
              if (control.dataset.authCheck && row.dataset.adapter === "codex" &&
                  row.hasAttribute("data-auth-attention")) row.open = true;
              if (control.dataset.authCheck) row.parentElement.querySelector("[data-harness-actions] > summary")?.focus({ preventScroll: true });
              else row.querySelector("form button")?.focus({ preventScroll: true });
            }
          }
          if (result.quick_agent) {
            control.form.dataset.revision = result.quick_agent.revision;
            const select = control.form.elements.default_project_key;
            const draft = select.value;
            for (const option of select.options) {
              option.defaultSelected = option.value === (result.quick_agent.default_project_key || "");
            }
            select.value = draft;
          }
          if (typeof message === "function") {
            showMessage(status, message(result));
          } else if (method === "GET") {
            showMessage(status, message);
          } else {
            showMessage(status, "");
            announceAction(message);
          }
        } catch (error) {
          showMessage(status, "");
          showMessage(alert, error.message);
          if (error.status === 409 && url === "/settings/quick-agent") {
            const reload = document.createElement("button");
            reload.type = "button";
            reload.textContent = "Reload saved settings";
            alert.append(" ", reload);
            reload.onclick = () => apply(url, "GET", undefined, control, "Saved settings loaded. Review your draft before saving.", false);
          }
        } finally {
          if (url === "/settings/quick-agent") delete control.form.dataset.saving;
          control.disabled = false;
          busy = false;
          setHarnessBusy("");
        }
      }

      function refreshCatalogs() {
        const button = root.querySelector("[data-harness-refresh]");
        if (button) void apply("/setup/harnesses/refresh", "POST", {}, button, "Harnesses refreshed.", true);
      }

      root.addEventListener("click", event => {
        const button = event.target.closest("[data-harness-refresh], [data-auth-check]");
        if (!button) return;
        if (button.dataset.authCheck) {
          const key = button.dataset.authCheck;
          const menu = button.closest("[data-harness-actions]");
          menu.open = false;
          menu.querySelector("summary").focus({ preventScroll: true });
          void apply("/setup/harnesses/" + encodeURIComponent(key) + "/auth-check", "POST", {}, button, result => {
            const state = result.setup?.harnesses?.find(profile => profile.name === key)?.auth_snapshot?.state;
            if (state === "authenticated") return "Authentication confirmed.";
            if (state === "unauthenticated") return "Authentication failed.";
            return "Could not determine authentication status.";
          }, true);
        } else {
          refreshCatalogs();
        }
      });

      root.addEventListener("submit", event => {
        const form = event.target;
        if (!form.matches("form[data-catalog], #setup-quick-default")) return;
        event.preventDefault();
        const data = Object.fromEntries(new FormData(form));
        if (form.dataset.catalog) {
          void apply("/setup/harnesses/" + encodeURIComponent(form.dataset.catalog) + "/catalog",
            "PATCH", data, event.submitter, "Catalog saved.", true);
        } else {
          data.revision = form.dataset.revision;
          void apply("/settings/quick-agent", "PATCH", data, event.submitter, "Default project saved.", false);
        }
      });
      return refreshCatalogs;
    }
  JS
end
