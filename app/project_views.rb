# frozen_string_literal: true

module TnextProjectViews
  FORM = <<~HTML
    <section id="project-form-view" hidden>
      <form id="new-project-form">
        <p id="project-create-error" role="alert" hidden></p>
        <label class="project-field" for="new-project-name">Project Name</label>
        <input id="new-project-name" name="name" required autocomplete="off" placeholder="My project">
        <details id="new-project-options">
          <summary>Options</summary>
          <label class="project-field" for="new-project-key">Project Key</label>
          <input id="new-project-key" name="key" required pattern="[a-z0-9]([a-z0-9_]|-)*" autocomplete="off" title="Lowercase letters, numbers, hyphens or underscores">
          <button id="project-use-name" type="button" hidden>Use name</button>
          <label class="project-field" for="new-project-group">Group</label>
          <input id="new-project-group" name="group" autocomplete="off" placeholder="No group">
        </details>
        <button id="project-submit" class="project-button-primary" type="submit">Create project</button>
      </form>
    </section>
    <dialog id="project-created-dialog" aria-labelledby="project-created-title" aria-describedby="project-created-description">
      <h2 id="project-created-title">Project created</h2>
      <p id="project-created-description">Created on this server.</p>
      <dl>
        <dt>Project Name</dt><dd data-project-value="name"></dd>
        <dt>Project Key</dt><dd data-project-value="key"></dd>
        <dt data-project-group>Group</dt><dd data-project-group data-project-value="group"></dd>
        <dt>Location</dt><dd><code data-project-value="path"></code></dd>
      </dl>
      <p id="project-confirm-error" role="alert" hidden></p>
      <button class="project-button-primary" type="button" autofocus>Okay</button>
    </dialog>
  HTML

  STYLE = <<~CSS
    .project-button { display: inline-flex; align-items: center; min-height: 42px; padding: 0 14px; border: 1px solid var(--border); border-radius: 8px; color: var(--ink); text-decoration: none; }
    .project-button:hover { background: var(--selected); }
    .project-button-primary { background: var(--accent); color: var(--canvas); font-weight: 700; }
    #new-project-form { width: min(100%, 640px); margin: 0 auto; padding: 12px 0; }
    #new-project-form input { width: 100%; min-height: 44px; padding: 8px 12px; background: var(--canvas); }
    .project-field { display: block; margin: 12px 0 6px; font-size: 13px; font-weight: 700; }
    #new-project-options { margin: 16px 0; padding: 10px 12px; border: 1px solid var(--border); border-radius: 8px; }
    #new-project-options summary { cursor: pointer; }
    #project-use-name { margin-top: 6px; }
    #project-create-error, #project-confirm-error { margin: 8px 0; color: var(--ink); overflow-wrap: anywhere; }
    #project-created-dialog { width: min(calc(100% - 32px), 480px); padding: 20px; color: var(--ink); background: var(--canvas); border: 1px solid var(--border); border-radius: 12px; box-shadow: var(--shadow); }
    #project-created-dialog::backdrop { background: rgb(0 0 0 / 58%); }
    #project-created-dialog dl { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 8px 14px; }
    #project-created-dialog dd { margin: 0; overflow-wrap: anywhere; }
    #project-created-dialog dt { color: var(--muted); }
  CSS

  SCRIPT = <<~'JS'
    function projectCreation(request, acceptProject) {
      const byId = id => document.getElementById(id);
      const view = byId("project-form-view");
      const form = byId("new-project-form");
      const fields = ["name", "key", "group"];
      const input = key => form.elements.namedItem(key);
      const options = byId("new-project-options");
      const reset = byId("project-use-name");
      const submit = byId("project-submit");
      const error = byId("project-create-error");
      const dialog = byId("project-created-dialog");
      const okay = dialog.querySelector("button");
      const draftKey = "hq.remote.project-draft";
      const intentKey = "hq.remote.project-creation";
      const retry = "Creation awaits confirmation. Select Create project to retry safely.";
      let setup;
      let waiting = false;
      let manual = false;
      let focusVersion = 0;
      let viewVersion = 0;

      function read(key) {
        return JSON.parse(sessionStorage.getItem(key) || "null");
      }

      function write(key, value) {
        if (value) sessionStorage.setItem(key, JSON.stringify(value));
        else sessionStorage.removeItem(key);
      }

      function message(text) {
        error.textContent = text;
        error.hidden = !text;
      }

      function valid(project, intent) {
        return project?.creation_request_id === intent.id && project.key === intent.payload.key &&
          typeof project.name === "string" && typeof project.path === "string";
      }

      function savedIntent() {
        const intent = read(intentKey);
        if (intent && (typeof intent.id !== "string" ||
            !fields.every(key => typeof intent.payload?.[key] === "string") ||
            (intent.project && !valid(intent.project, intent)))) {
          throw new Error("Saved creation could not be read. Check Projects before creating another project");
        }
        return intent;
      }

      function setLocked(locked) {
        for (const key of fields) input(key).disabled = locked;
        reset.disabled = locked;
        submit.disabled = waiting;
        form.setAttribute("aria-busy", String(waiting));
      }

      function values() {
        return Object.fromEntries(fields.map(key => [key, input(key).value]));
      }

      function saveDraft() {
        try { write(draftKey, { values: values(), manual, options: options.open }); } catch {}
      }

      function applyValues(values) {
        for (const key of fields) input(key).value = values[key] || "";
      }

      function useName() {
        input("key").value = input("name").value.normalize("NFKD").toLowerCase()
          .replace(/[\u0300-\u036f]/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
      }

      function showConfirmation(intent) {
        if (view.hidden || dialog.open) return;
        const project = intent.project;
        for (const key of fields) dialog.querySelector(`[data-project-value="${key}"]`).textContent = project[key] || "";
        for (const group of dialog.querySelectorAll("[data-project-group]")) group.hidden = !project.group;
        dialog.querySelector('[data-project-value="path"]').textContent = intent.location || project.path;
        byId("project-confirm-error").hidden = true;
        dialog.showModal();
        okay.focus({ preventScroll: true });
      }

      document.addEventListener("focusin", () => { focusVersion += 1; });

      form.addEventListener("input", event => {
        if (event.target === input("key")) manual = true;
        if (!manual) useName();
        reset.hidden = !manual;
        saveDraft();
      });
      options.querySelector("summary").addEventListener("click", () => {
        try { write(draftKey, { values: values(), manual, options: !options.open }); } catch {}
      });
      reset.addEventListener("click", () => {
        manual = false;
        useName();
        input("key").focus();
        reset.hidden = true;
        saveDraft();
      });
      form.addEventListener("invalid", event => {
        if (event.target === input("key")) options.open = true;
      }, true);
      dialog.addEventListener("cancel", event => event.preventDefault());
      dialog.addEventListener("keydown", event => {
        if (event.key === "Tab") {
          event.preventDefault();
          okay.focus();
        }
      });
      okay.addEventListener("click", () => {
        try {
          const intent = savedIntent();
          write(draftKey, null);
          write(intentKey, null);
          dialog.close();
          location.hash = "#project/" + encodeURIComponent(intent.project.key);
        } catch (failure) {
          const alert = byId("project-confirm-error");
          alert.textContent = failure.message;
          alert.hidden = false;
        }
      });

      form.addEventListener("submit", async event => {
        event.preventDefault();
        if (waiting) return;
        const control = document.activeElement;
        const selection = fields.some(key => input(key) === control)
          ? [control.selectionStart, control.selectionEnd, control.selectionDirection] : null;
        const focus = focusVersion;
        const route = viewVersion;
        message("");
        try {
          let intent = savedIntent();
          if (intent?.project) return showConfirmation(intent);
          if (!intent) {
            const bytes = crypto.getRandomValues(new Uint8Array(16));
            bytes[6] = (bytes[6] & 15) | 64;
            bytes[8] = (bytes[8] & 63) | 128;
            const hex = Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
            const id = [hex.slice(0, 8), hex.slice(8, 12), hex.slice(12, 16), hex.slice(16, 20), hex.slice(20)].join("-");
            const payload = Object.fromEntries(fields.map(key => [key, input(key).value.trim()]));
            saveDraft();
            intent = { id, payload };
            write(intentKey, intent);
          }
          waiting = true;
          setLocked(true);
          const response = await request("/projects", {
            method: "POST",
            body: JSON.stringify({ ...intent.payload, creation_request_id: intent.id })
          });
          const data = await response.json();
          if (!response.ok && data.details?.creation_rejected === true) {
            write(intentKey, null);
            message(data.error);
            setLocked(false);
            if (selection && focus === focusVersion && route === viewVersion) {
              control.focus({ preventScroll: true });
              control.setSelectionRange(...selection);
            }
            return;
          }
          if (!response.ok || !valid(data.project, intent)) throw new Error("The server reply did not confirm project creation");
          const project = data.project;
          const home = (await setup)?.home?.replace(/\/$/, "");
          const location = home && project.path.startsWith(home + "/") ? "~" + project.path.slice(home.length) : project.path;
          intent = { ...intent, project, location };
          write(intentKey, intent);
          acceptProject(project);
          showConfirmation(intent);
        } catch (failure) {
          message(waiting ? retry : failure.message);
        } finally {
          waiting = false;
          try { setLocked(Boolean(savedIntent())); } catch { setLocked(true); }
        }
      });

      return function show(active) {
        if (view.hidden === !active) return;
        viewVersion += 1;
        view.hidden = !active;
        if (!active) {
          if (dialog.open) dialog.close();
          return;
        }
        setup = request("/setup/project-creation", { signal: AbortSignal.timeout(3000) })
          .then(response => response.ok ? response.json() : null).then(data => data?.project_creation).catch(() => null);
        message("");
        try {
          const draft = read(draftKey);
          const intent = savedIntent();
          manual = draft?.manual === true;
          options.open = draft?.options === true;
          reset.hidden = !manual;
          applyValues(intent?.payload || draft?.values || {});
          setLocked(Boolean(intent));
          if (intent?.project) showConfirmation(intent);
          else if (intent && !waiting) {
            message(retry);
            submit.focus({ preventScroll: true });
          } else input("name").focus({ preventScroll: true });
        } catch (failure) {
          message(failure.message);
          setLocked(true);
        }
      };
    }
  JS
end
