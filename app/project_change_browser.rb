# frozen_string_literal: true

module TnextProjectChangeBrowser
  SHELL = <<~HTML
    <section id="project-edit" aria-label="Project editor" hidden></section>
    <section id="project-diff" aria-label="Project changes" hidden>
      <div class="project-change-actions project-diff-toolbar">
        <div class="project-diff-scopes" role="group" aria-label="Diff scope">
          <a data-project-scope="worktree">Worktree</a>
          <a data-project-scope="staged">Staged</a>
          <a data-project-scope="all">All</a>
        </div>
        <button type="button" data-diff-expand disabled>Collapse all</button>
        <button type="button" data-diff-refresh>Refresh</button>
      </div>
      <div data-project-diff-content></div>
    </section>
  HTML

  STYLE = <<~CSS
    .project-change-card {
      min-width: 0; padding: 12px; border: 1px solid var(--border);
      border-radius: 8px; background: var(--panel); overflow-wrap: anywhere;
    }
    .project-change-card h2 { margin: 0 0 4px; font-size: 16px; }
    .project-change-card p { margin: 4px 0; }
    .project-change-card p:empty { display: none; }
    .project-revision { display: grid; gap: 10px; }
    .project-revision p, .project-change-card small, .project-fixed-fields dt { color: var(--muted); }
    .project-revision-row { display: flex; gap: 8px; align-items: start; justify-content: space-between; }
    .project-git-tags, .project-change-actions, .project-diff-scopes { display: flex; gap: 6px; flex-wrap: wrap; align-items: center; }
    .project-git-tags span { padding: 3px 8px; border: 1px solid var(--border); border-radius: 999px; font-size: 13px; }
    .project-change-actions a, .project-change-actions button, [data-project-copy] {
      display: inline-flex; align-items: center; min-height: 44px; padding: 0 10px;
      border: 1px solid var(--border); border-radius: 6px; color: var(--ink);
      background: var(--panel); text-decoration: none; font: inherit; cursor: pointer;
    }
    .project-change-actions [aria-current], #project-edit-form button[type="submit"] { color: var(--accent); background: var(--selected); }
    .project-fixed-fields { display: grid; gap: 8px; margin: 0 0 12px; font-size: 14px; }
    .project-fixed-fields div { display: grid; grid-template-columns: 6em minmax(0, 1fr); gap: 4px; }
    .project-fixed-fields dd { margin: 0; }
    #project-edit-form fieldset { display: grid; gap: 12px; padding: 0; margin: 0 0 14px; border: 0; min-width: 0; }
    #project-edit-form label, .project-edit-choice { display: grid; gap: 4px; }
    #project-edit-form legend { font-weight: 700; margin-bottom: 8px; }
    #project-edit-form input, #project-edit-form select {
      min-width: 0; min-height: 44px; font: inherit; color: var(--ink); background: var(--panel);
      border: 1px solid var(--border); border-radius: 6px; padding: 0 8px;
    }
    .project-diff-toolbar { justify-content: space-between; margin-bottom: 10px; }
    .project-diff-files { display: grid; gap: 8px; margin-top: 10px; }
    .project-diff-file { padding: 0; }
    .project-diff-file summary {
      display: grid; grid-template-columns: minmax(0, 1fr) auto; gap: 4px 8px;
      min-height: 44px; cursor: pointer; padding: 8px 12px; list-style: none;
    }
    .project-diff-file summary::-webkit-details-marker { display: none; }
    .project-diff-file summary strong::before { content: "▸ "; }
    .project-diff-file[open] summary strong::before { content: "▾ "; }
    .project-diff-file summary small { grid-column: 1; }
    .project-diff-file summary > span { grid-area: 1 / 2 / 3; align-self: center; font-size: 13px; }
    .project-diff-scroll { overflow-x: auto; border-top: 1px solid var(--border); font-size: 13px; }
    .project-diff-scroll section { min-width: max-content; }
    .project-diff-hunk { padding: 5px 8px; color: var(--muted); background: var(--selected); }
    .project-diff-line { display: grid; grid-template-columns: 4ch 4ch 1fr; gap: 4px; padding: 0 8px; line-height: 1.55; }
    .project-diff-line code, .project-diff-hunk code { white-space: pre; }
    .project-diff-line span { text-align: end; color: var(--muted); font-variant-numeric: tabular-nums; user-select: none; }
    .project-diff-line.added { background: color-mix(in srgb, #2f9d62 18%, transparent); }
    .project-diff-line.removed { background: color-mix(in srgb, #dd5d71 18%, transparent); }
    .project-diff-file .project-diff-note { margin: 8px 12px; }
    #app[data-agent-diff] #task-agent-view { display: none; }
    #app[data-agent-diff] #task-agent-view:not([hidden]):has(#task-conversation-settings:not([hidden])) {
      display: block; visibility: hidden;
    }
    @media (max-width: 999px) {
      #app[data-agent-diff]:has(#task-conversation-settings:not([hidden])) { visibility: hidden; }
      #app[data-agent-diff] #task-conversation-settings:not([hidden]) {
        position: fixed; z-index: 20; padding: 0 12px 12px;
      }
    }
    @media (min-width: 1000px) {
      #app[data-agent-diff] > main { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 16px; align-items: start; }
      #app[data-agent-diff] #task-agent-view:not([hidden]) { display: block; min-width: 0; }
      #app[data-agent-diff] #task-agent-view:has(#task-conversation-settings:not([hidden])) {
        position: sticky; top: var(--shell-header-height);
        height: calc(100dvh - var(--shell-header-height) - 24px);
      }
    }
  CSS

  ROUTES = <<~'JS'
    const decodeProjectKey = segment => {
      try { return decodeURIComponent(segment); } catch { return null; }
    };
    const projectRouteBase = key => "#project/" + encodeURIComponent(key);

    function projectHash(key, action = "", scope = "worktree", agent = null) {
      const query = new URLSearchParams();
      if (action === "diff") query.set("scope", scope);
      if (agent) query.set("back_to", "agent/" + encodeURIComponent(agent));
      return projectRouteBase(key) + (action ? "/" + action : "") + (query.size ? "?" + query : "");
    }

    function projectRoute() {
      const [path, query = ""] = location.hash.split("?", 2);
      const match = /^#project\/([^/]+)(?:\/(files|edit|diff(?:\/[^/]+)?|agent\/new))?\/?$/.exec(path);
      if (!match) return null;
      const key = decodeProjectKey(match[1]);
      if (!key) return null;
      const [action = "", legacy] = (match[2] || "").split("/", 2);
      const kind = action === "agent" ? "agent/new" : action;
      const params = new URLSearchParams(query);
      const selected = (params.get("scope") || legacy || "").trim();
      const target = /^(?:#)?agent\/(.+)$/.exec(params.get("back_to") || params.get("return_to") || "");
      return { key, kind, scope: ["worktree", "staged", "all"].includes(selected) ? selected : "worktree",
        agent: target ? decodeProjectKey(target[1]) : null };
    }

  JS

  SCRIPT = <<~'JS'
    window.TnextProjectChanges = ({ request, update, heading, subtitle, refreshProjects }) => {
      const edit = document.getElementById("project-edit");
      const diff = document.getElementById("project-diff");
      const metadata = document.getElementById("project-metadata");
      const feedback = document.getElementById("project-metadata-status");
      const content = diff.querySelector("[data-project-diff-content]");
      const expand = diff.querySelector("[data-diff-expand]");
      const refresh = diff.querySelector("[data-diff-refresh]");
      const collapse = new Map();
      let active = null;
      const deletion = mountProjectDeletion({ edit, request, active: () => active, heading, subtitle, refreshProjects });

      function endpoint(view, kind) {
        return "/ui/fragments/projects/" + encodeURIComponent(view.key) + "/" + kind;
      }

      function failure(root, title, message, retry) {
        const card = document.createElement("div");
        card.className = "project-change-card";
        const status = document.createElement("p");
        status.setAttribute("role", "alert");
        status.textContent = title + ". " + message;
        const button = document.createElement("button");
        button.type = "button";
        button.textContent = "Retry";
        button.addEventListener("click", retry);
        card.append(status, button);
        root.replaceChildren(card);
      }

      function loading(root, message) {
        const status = document.createElement("p");
        status.setAttribute("role", "status");
        status.textContent = message;
        root.replaceChildren(status);
      }

      async function loadMetadata(view, replace = false) {
        if (view.metadataRead && !replace) return;
        view.metadataRead?.abort();
        const controller = new AbortController();
        view.metadataRead = controller;
        const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(15000)]);
        try {
          const html = await request(endpoint(view, "metadata"), { accept: "text/html", signal });
          if (active !== view || view.metadataRead !== controller) return;
          if (html !== view.html) {
            refreshMarkup(metadata, html);
            view.html = html;
          }
        } catch (error) {
          if (active !== view || view.metadataRead !== controller) return;
          if (view.html === null && !metadata.querySelector("button")) {
            failure(metadata, "Git status unavailable", error.message, () => void loadMetadata(view));
            view.html = null;
          }
        }
        if (view.metadataRead === controller) view.metadataRead = null;
      }

      async function loadHarness(form) {
        const harness = form.elements.agent.value;
        try {
          const catalog = await request("/harnesses/" + encodeURIComponent(harness) + "/catalog");
          if (!form.isConnected || form.elements.agent.value !== harness) return;
          const label = form.querySelector("[data-project-model-choices]");
          const model = form.elements.model.value;
          const suggestions = catalog.model_suggestions;
          label.hidden = !suggestions.length;
          label.querySelector("select").replaceChildren(new Option("Choose a model", ""),
            ...suggestions.map(item => new Option(item.label, item.value)));
          label.querySelector("select").value = suggestions.some(item => item.value === model) ? model : "";
          const effort = form.elements.reasoning_effort;
          const selected = effort.value;
          const values = catalog.reasoning_effort_suggestions;
          effort.replaceChildren(new Option("Default", ""),
            ...values.map(value => new Option(value, value)));
          if (selected && !values.includes(selected)) effort.add(new Option(selected, selected));
          effort.value = selected;
        } catch {
          // Saved defaults and suggestions rendered by Ruby stay available.
        }
      }

      async function loadEdit(view) {
        if (!view) return;
        loading(edit, "Loading project settings…");
        try {
          if (await deletion.read(view) || active !== view) return;
          if (!view.project) {
            heading.textContent = "Project not found";
            subtitle.textContent = "Not found";
            loading(edit, "Return to the Agents tab and choose an active project.");
            return;
          }
          const html = await request(endpoint(view, "edit"), { accept: "text/html" });
          if (active !== view) return;
          edit.innerHTML = html;
          edit.querySelector("[data-project-edit-cancel]").href = projectHash(view.key, "", "", view.agent);
          const form = edit.querySelector("#project-edit-form");
          await loadHarness(form);
        } catch (error) {
          if (active === view) failure(edit, "Project settings unavailable", error.message, () => void loadEdit(view));
        }
      }

      function fileDetails() {
        return Array.from(content.querySelectorAll("[data-diff-file]"));
      }

      function updateExpansion() {
        const files = fileDetails();
        expand.disabled = files.length === 0;
        expand.textContent = files.some(file => file.open) ? "Collapse all" : "Open all";
      }

      function saveExpansion(view) {
        collapse.set(view.id, fileDetails().flatMap(file => file.open ? [] : [file.dataset.diffFile]));
      }

      async function loadDiff(view, retain = false) {
        if (view.pending) return;
        view.pending = refresh.disabled = true;
        if (!retain) expand.disabled = true;
        if (!retain) loading(content, "Loading diff…");
        const closed = new Set(collapse.get(view.id));
        content.setAttribute("aria-busy", "true");
        try {
          const html = await request(endpoint(view, "diff") + "?scope=" + view.scope, { accept: "text/html" });
          if (active !== view) return;
          content.innerHTML = html;
          view.subtitle = content.querySelector("[data-diff-subtitle]")?.dataset.diffSubtitle;
          if (!view.agent && view.subtitle) subtitle.textContent = view.subtitle;
          for (const file of fileDetails()) file.open = !closed.has(file.dataset.diffFile);
        } catch (error) {
          if (active === view) failure(content, "Diff unavailable", error.message, () => void loadDiff(view));
        } finally {
          view.pending = false;
          if (active === view) {
            content.removeAttribute("aria-busy");
            refresh.disabled = false;
            updateExpansion();
          }
        }
      }

      metadata.addEventListener("click", async event => {
        const button = event.target.closest("[data-project-copy]");
        if (!button || !button.dataset.projectCopy) return;
        feedback.textContent = "";
        try {
          await navigator.clipboard.writeText(button.dataset.projectCopy);
          confirmCopy(button);
        } catch {
          feedback.textContent = "Could not copy the revision.";
        }
      });

      edit.addEventListener("change", event => {
        const field = event.target;
        const form = field.form;
        if (field.name === "agent") {
          form.elements.model.value = form.elements.reasoning_effort.value = "";
          void loadHarness(form);
        } else if (field.closest("[data-project-model-choices]")) {
          form.elements.model.value = field.value;
        }
      });

      edit.addEventListener("submit", async event => {
        const form = event.target;
        if (form.id !== "project-edit-form") return;

        event.preventDefault();
        const view = active;
        const fields = form.querySelector("fieldset");
        const submit = form.querySelector("button[type=submit]");
        const errorMessage = form.querySelector("[data-project-edit-error]");
        const values = Object.fromEntries(new FormData(form));
        fields.disabled = submit.disabled = true;
        errorMessage.textContent = "";
        try {
          const { project } = await request("/projects/" + encodeURIComponent(view.key),
            { method: "PATCH", body: JSON.stringify(values) });
          update(project);
          if (active === view) location.replace(projectHash(view.key, "", "", view.agent));
        } catch (error) {
          if (active === view) errorMessage.textContent = error.message;
        } finally {
          fields.disabled = submit.disabled = false;
        }
      });

      expand.addEventListener("click", () => {
        const files = fileDetails();
        const open = !files.some(file => file.open);
        for (const file of files) file.open = open;
        saveExpansion(active);
        updateExpansion();
      });
      content.addEventListener("toggle", event => {
        if (!active || !event.target.matches("[data-diff-file]") || !event.target.isConnected) return;
        saveExpansion(active);
        updateExpansion();
      }, true);
      refresh.addEventListener("click", () => void loadDiff(active, true));

      function show(project, selected) {
        const editing = selected?.kind === "edit";
        const kind = editing || (project && ["", "diff"].includes(selected?.kind)) ? selected.kind : null;
        const id = kind === null ? null : JSON.stringify([selected.key, kind, selected.scope, selected.agent]);
        edit.hidden = kind !== "edit";
        diff.hidden = kind !== "diff";
        if ((active?.id ?? null) === id) {
          if (kind === "edit") deletion.restoreTitle(active);
          if (kind === "diff" && !selected.agent && active.subtitle) subtitle.textContent = active.subtitle;
          return;
        }

        active?.metadataRead?.abort();
        deletion.leave();
        if (kind !== "edit") edit.replaceChildren();
        const view = id && { ...selected, project, id, html: null };
        active = view;
        feedback.textContent = "";
        if (!view) return;
        if (kind === "edit") {
          void loadEdit(view);
        } else if (kind === "diff") {
          for (const link of diff.querySelectorAll("[data-project-scope]")) {
            link.href = projectHash(view.key, "diff", link.dataset.projectScope, view.agent);
            if (link.dataset.projectScope === view.scope) link.setAttribute("aria-current", "page");
            else link.removeAttribute("aria-current");
          }
          expand.disabled = true;
          void loadDiff(view);
        } else {
          loading(metadata, "Loading Git status…");
          void loadMetadata(view);
        }
      }

      return {
        show, metadataActive: () => active?.kind === "",
        refresh(force) {
          if (active?.kind === "") return loadMetadata(active, force);
          if (force && active?.kind === "diff") return loadDiff(active, true);
        }
      };
    };
  JS
end
