# frozen_string_literal: true

module TnextWorkspaceBrowser
  def self.project_menu
    items = [
      ["project-workspace-link", "Browse workspace", TnextUI::FOLDER, "Read-only files"],
      ["project-diff-link", "See diff", "M5 3h9l5 5v13H5z M14 3v5h5 M8 12h8 M8 16h6", "Workspace status unknown"],
      ["project-edit-link", "Edit project", "m4 16-1 5 5-1L20 8l-4-4z M13 7l4 4", ""],
      ["project-menu-new-agent", "New agent", "M12 5v14 M5 12h14", ""]
    ].map do |id, label, path, detail|
      %(<a id="#{id}" aria-label="#{label}" aria-describedby="#{id}-detail">#{TnextUI.icon(path)}<span><strong>#{label}</strong><small id="#{id}-detail">#{detail}</small></span></a>)
    end
    <<~HTML
      <details id="project-more" hidden>
        <summary aria-label="Project actions" title="More">⋯</summary>
        <div class="workspace-menu">
          #{items.join}
        </div>
      </details>
    HTML
  end

  STYLE = <<~CSS
    :is(#project-more, #task-conversation-actions) { margin-inline-start: auto; position: relative; flex: none; }
    #app[data-view="workspace"] > header .header-row { gap: 9px; }
    :is(#project-more, #task-conversation-actions) > summary, .workspace-file-menu summary {
      display: grid; place-items: center; list-style: none; cursor: pointer;
      width: 44px; min-height: 44px; border: 1px solid var(--border); border-radius: 8px;
      background: var(--panel); font-size: 22px;
    }
    :is(#project-more, #task-conversation-actions) > summary::-webkit-details-marker, .workspace-file-menu summary::-webkit-details-marker { display: none; }
    .workspace-menu {
      position: absolute; z-index: 2; inset-inline-end: 0; top: calc(100% + 4px);
      min-width: 155px; background: var(--panel); border: 1px solid var(--border);
      border-radius: 8px; padding: 4px; box-shadow: 0 8px 24px #0004;
    }
    .workspace-menu > * {
      display: block; width: 100%; min-height: 42px; border: 0; border-radius: 5px;
      background: transparent; color: var(--ink); padding: 10px; text-decoration: none;
      font: inherit; white-space: nowrap; text-align: start;
    }
    .workspace-menu > *:hover, .workspace-entry:hover, .workspace-button:hover { background: var(--selected); }
    #project-more > summary { border: 0; background: transparent; color: var(--ink); }
    #project-more[open] > summary, #project-more > summary:is(:hover, :focus-visible) { background: var(--selected); }
    #project-more .workspace-menu {
      display: grid; gap: 2px; top: calc(100% + 18px); width: min(64vw, 240px);
      padding: 6px; background: color-mix(in srgb, var(--panel) 98%, transparent);
    }
    #project-more:not([open]) .workspace-menu { display: none; }
    #project-more .workspace-menu a {
      display: grid; grid-template-columns: 28px minmax(0, 1fr); align-items: center; gap: 10px;
      min-height: 50px; padding-block: 8px; font-size: 15px; line-height: 1.15;
    }
    #project-more .workspace-menu .icon { width: 20px; height: 20px; color: var(--muted); }
    #project-more .workspace-menu small {
      display: block; margin-top: 2px; color: var(--muted); font-size: 13px;
      overflow: hidden; text-overflow: ellipsis;
    }
    #project-more .workspace-menu a:focus-visible { background: var(--selected); }
    #project-menu-new-agent { border-top: 1px solid var(--border); }
    #workspace { min-width: 0; }
    #workspace .workspace-crumbs {
      display: flex; flex-wrap: wrap; align-items: baseline; gap: 6px;
      margin-bottom: 10px; padding: 0; width: auto; position: static;
      transform: none; background: none; border: 0; color: var(--muted);
      font-size: 13px; overflow-wrap: anywhere;
    }
    #workspace .workspace-crumbs a {
      display: inline; min-height: 0; padding: 5px; color: var(--ink);
      text-decoration: underline; font-size: inherit;
    }
    .workspace-grid { display: grid; grid-template-columns: minmax(0, 3fr) minmax(0, 5fr); gap: 12px; }
    .workspace-pane {
      min-width: 0; min-height: 220px; padding: 12px;
      background: var(--panel); border: 1px solid var(--border); border-radius: 8px;
    }
    .workspace-pane-head { display: flex; gap: 10px; flex-wrap: wrap; justify-content: space-between; align-items: start; }
    .workspace-pane-head > div:first-child { min-width: 0; overflow-wrap: anywhere; }
    .workspace-pane-head h2 { font-size: 16px; margin: 0; }
    .workspace-pane-head p, .workspace-entry small, .workspace-empty p, .workspace-search-status {
      color: var(--muted); font-size: 13px; overflow-wrap: anywhere;
    }
    .workspace-search { margin-top: 12px; }
    .workspace-search input { width: 100%; background: var(--canvas); padding: 10px 12px; }
    .workspace-search-status { margin-block: 6px; }
    .workspace-search-status:empty { display: none; }
    .workspace-entry-list {
      list-style: none; margin: 8px 0 0; padding: 0;
      max-height: 69dvh; overflow: auto;
    }
    .workspace-entry-list li + li { border-top: 1px solid var(--border); }
    .workspace-entry {
      display: flex; align-items: center; gap: 9px; padding: 8px 6px; min-height: 46px;
      color: var(--ink); text-decoration: none; overflow-wrap: anywhere;
    }
    .workspace-entry:focus-visible { outline-offset: -3px; }
    .workspace-entry[aria-current] { background: var(--selected); }
    .workspace-entry .icon { flex: 0 0 20px; color: var(--muted); }
    .workspace-entry > span:first-of-type { flex: 1; min-width: 0; }
    .workspace-entry small { display: block; }
    .workspace-more { margin-top: 10px; }
    .workspace-actions { display: flex; align-items: center; flex-wrap: wrap; gap: 6px; }
    .workspace-actions button, .workspace-pane-head > button { min-height: 40px; }
    .workspace-button {
      display: inline-flex; align-items: center; min-height: 40px; padding: 7px;
      border: 1px solid var(--border); border-radius: 6px; color: var(--ink); text-decoration: none;
    }
    .workspace-file-menu { display: none; position: relative; }
    .workspace-danger, .workspace-operation-error, .workspace-feedback { color: var(--workspace-danger); }
    #workspace { --workspace-danger: #ff9b9e; }
    html[data-appearance="light"] #workspace { --workspace-danger: #a32632; }
    .workspace-empty, .workspace-feedback { display: grid; gap: 6px; padding: 18px 0; overflow-wrap: anywhere; }
    .workspace-preview-pane > .workspace-empty:only-child { min-height: 180px; place-content: center; text-align: center; }
    .workspace-document {
      margin: 12px 0 0; max-height: 69dvh; overflow: auto; padding: 12px;
      background: var(--canvas); border-radius: 6px; overflow-wrap: anywhere;
    }
    .workspace-document pre { padding: 8px; overflow: auto; }
    pre.workspace-document { white-space: pre; }
    .workspace-document h3, .workspace-document h4, .workspace-document p { margin-block: 0 10px; }
    .workspace-document a { color: var(--ink); }
    .workspace-document table { border-collapse: collapse; }
    .workspace-document td, .workspace-document th { padding: 4px 8px; border: 1px solid var(--border); }
    .workspace-image { margin-top: 12px; }
    .workspace-image img { display: block; max-width: 100%; max-height: 69dvh; margin-inline: auto; object-fit: contain; }
    .workspace-editor { display: grid; gap: 8px; margin-top: 12px; }
    .workspace-editor textarea {
      width: 100%; min-width: 0; min-height: 140px; padding: 10px; resize: vertical;
      background: var(--canvas); color: var(--ink); border: 1px solid var(--border);
      border-radius: 6px; font: 14px/1.5 ui-monospace, monospace;
    }
    .workspace-editor-dialog {
      color: var(--ink); background: var(--panel); border: 1px solid var(--border);
      border-radius: 8px; margin: auto; padding: 16px; max-width: calc(100% - 24px);
      width: min(100%, 1050px); height: calc(100dvh - 32px);
    }
    #workspace dialog::backdrop { background: #0009; }
    .workspace-editor-dialog .workspace-editor { margin: 0; height: 100%; grid-template-rows: minmax(0, 1fr) auto auto; }
    .workspace-editor-dialog textarea { min-height: 0; resize: none; }
    .workspace-operation-error { margin-top: 6px; overflow-wrap: anywhere; }
    .workspace-operation-error button { margin-top: 8px; }
    @media (max-width: 899px) {
      .workspace-grid { grid-template-columns: minmax(0, 1fr); }
      .workspace-grid.has-preview .workspace-list-pane, .workspace-grid:not(.has-preview) .workspace-preview-pane,
      .workspace-desktop-action { display: none; }
      .workspace-file-menu { display: block; }
      .workspace-entry-list, .workspace-document { max-height: none; }
    }
    @media (max-width: 1099px) {
      #app[data-view="workspace"] > nav { display: none; }
      #app[data-view="workspace"] main { padding-bottom: calc(24px + var(--bottom)); }
    }
  CSS

  SCRIPT = <<~'JS'
    window.mountWorkspace = (request) => {
      const root = document.getElementById("workspace");
      let current;
      let term = "";
      let ticket = 0;
      let defaultList;
      let loaded = new Map();

      function remember(list) {
        if (!term) {
          defaultList = list.cloneNode(true);
          loaded.clear();
        }
        for (const row of list.querySelectorAll("[data-search-path]")) {
          loaded.set(row.dataset.searchPath, row.cloneNode(true));
        }
      }

      function score(path, query) {
        const value = [...path.toLowerCase()];
        const name = value.join("").split("/").pop();
        let cursor = 0;
        let points = 1000;
        for (const char of query) {
          const index = value.indexOf(char, cursor);
          if (index < 0) return -Infinity;
          if (cursor && index === cursor) points += 120;
          if (!index || "/_-. ".includes(value[index - 1])) points += 60;
          cursor = index + 1;
        }
        if (name === query || name.replace(/\.[^.]+$/, "") === query) points += 6000;
        if (name.startsWith(query)) points += 4000;
        if (value.join("").startsWith(query)) points += 2000;
        return points - cursor + 1;
      }

      function localList(view) {
        const list = root.querySelector("#workspace-list");
        if (!term && defaultList) {
          list.innerHTML = defaultList.innerHTML;
          updateDeleteRows(view);
          return;
        }
        const status = document.createElement("p");
        status.className = "workspace-search-status";
        status.setAttribute("role", "status");
        status.textContent = "Searching…";
        const rows = document.createElement("ul");
        rows.className = "workspace-entry-list";
        rows.ariaLabel = "Search results for " + term;
        const query = term.toLowerCase();
        const matches = [...loaded].map(([path, row]) => ({ path, row, score: score(path, query) }))
          .filter(match => Number.isFinite(match.score) &&
            (term || match.path.split("/").slice(0, -1).join("/") === view.path));
        const compare = (a, b) => a < b ? -1 : a > b ? 1 : 0;
        matches.sort((a, b) => b.score - a.score || compare(a.path.toLowerCase(), b.path.toLowerCase()) || compare(a.path, b.path));
        for (const { path, row } of matches) {
          const copy = row.cloneNode(true);
          const link = copy.querySelector("a");
          link.ariaLabel = (copy.hasAttribute("data-workspace-file") ? "Preview file " : "Open directory ") + path;
          copy.querySelector("small").textContent = path;
          rows.append(copy);
        }
        list.replaceChildren(status, rows);
        updateDeleteRows(view);
      }
      let timer;
      let imageUrl;
      let listingVersion = 0;
      const pendingDeletes = Object.create(null);

      function clearImage() {
        if (imageUrl) URL.revokeObjectURL(imageUrl);
        imageUrl = null;
      }

      function endpoint(view, action, params = {}) {
        const address = "/projects/" + encodeURIComponent(view.key) + "/workspace/" + action;
        const query = new URLSearchParams(params);
        return query.size ? address + "?" + query : address;
      }

      function fragment(view, part = "", offset = "") {
        const params = { path: view.path, file: view.file, query: term, part };
        if (offset !== "") params.offset = offset;
        return request(endpoint(view, "view", params), { accept: "text/html" });
      }

      async function readListing(view, part, offset, apply) {
        while (current === view) {
          const version = listingVersion;
          const html = await fragment(view, part, offset);
          if (current !== view) return;
          // A listing read before a completed delete can still contain the file.
          if (version !== listingVersion) continue;
          apply(html);
          return;
        }
      }

      function deleteKey(projectKey, file) {
        return JSON.stringify([projectKey, file]);
      }

      function updateDeleteRows(view, removedPath) {
        const list = root.querySelector("#workspace-list");
        if (!list) return;
        list.querySelectorAll("[data-workspace-file]").forEach(row => {
          const file = row.dataset.workspaceFile;
          if (file === removedPath) {
            row.remove();
          } else {
            row.hidden = Boolean(pendingDeletes[deleteKey(view.key, file)]);
            if (file === view.file) row.firstElementChild.setAttribute("aria-current", "true");
            else row.firstElementChild.removeAttribute("aria-current");
          }
        });
        const empty = list.querySelector("[data-workspace-empty-list]");
        if (empty) empty.hidden = Boolean(list.querySelector("li:not([hidden])"));
      }

      function updatePreviewActions(view, target) {
        const pending = Boolean(pendingDeletes[deleteKey(view.key, view.file)]);
        target.querySelectorAll("[data-workspace-edit], [data-workspace-delete]").forEach(action => {
          action.disabled = pending;
        });
      }

      function report(target, message) {
        const note = document.createElement("p");
        note.className = "workspace-feedback";
        note.setAttribute("role", "alert");
        note.textContent = message;
        target.replaceChildren(note);
      }

      async function image(view, target) {
        const img = target.querySelector("[data-workspace-image]");
        if (!img) return;
        const status = img.nextElementSibling;
        try {
          const blob = await request(endpoint(view, "image", { path: view.file }), { accept: "image/*" });
          if (current !== view || !img.isConnected) return;
          img.onload = () => status.remove();
          img.onerror = () => report(img.parentElement, "Image unavailable");
          if (blob.type === "image/svg+xml") {
            // A data URL keeps a user-opened SVG in an opaque origin.
            const reader = new FileReader();
            reader.onload = () => { if (img.isConnected) img.src = reader.result; };
            reader.onerror = () => { if (img.isConnected) report(img.parentElement, "Image unavailable"); };
            reader.readAsDataURL(blob);
          } else {
            imageUrl = URL.createObjectURL(blob);
            img.src = imageUrl;
          }
        } catch {
          if (img.isConnected) report(img.parentElement, "Image unavailable");
        }
      }

      async function show(project) {
        const [hash, query] = location.hash.split("?", 2);
        const route = project && /^#project\/[^/]+\/files\/?$/.test(hash);
        if (route && current?.hash === location.hash) return;
        const previous = current;
        current = null;
        const params = new URLSearchParams(query);
        if (previous?.key !== project?.key || previous?.path !== (params.get("path") || "")) {
          loaded.clear();
          defaultList = undefined;
        }
        clearTimeout(timer);
        clearImage();
        root.hidden = !route;
        root.replaceChildren();
        if (!route) {
          term = "";
          return;
        }

        if (previous?.key !== project.key) term = "";
        const view = { hash: location.hash, key: project.key, path: params.get("path") || "", file: params.get("file") || "" };
        current = view;
        const status = document.createElement("p");
        status.setAttribute("role", "status");
        status.textContent = "Loading workspace…";
        root.append(status);
        try {
          await readListing(view, "", "", html => {
            root.innerHTML = html;
            const list = root.querySelector("#workspace-list");
            if (list) remember(list);
            updateDeleteRows(view);
            updatePreviewActions(view, root);
            if (view.file && previous) focusHeading(root.querySelector("#workspace-preview h2"));
            image(view, root);
          });
        } catch (error) {
          if (current === view) report(root, error.message);
        }
      }

      function focusHeading(heading) {
        heading?.setAttribute("tabindex", "-1");
        heading?.focus({ preventScroll: true });
      }

      async function refreshList(view, offset = "") {
        if (current !== view) return;
        const list = root.querySelector("#workspace-list");
        const latest = ++ticket;
        try {
          await readListing(view, "list", offset, html => {
            if (latest !== ticket) return;
            const staged = document.createElement("template");
            staged.innerHTML = html;
            const rows = list.querySelector("ul");
            const nextRows = staged.content.querySelector("ul");
            let first;
            if (offset !== "" && rows && nextRows) {
              first = nextRows.querySelector("a");
              rows.append(...nextRows.children);
              list.querySelector("[data-workspace-more]")?.remove();
              const more = staged.content.querySelector("[data-workspace-more]");
              if (more) list.append(more);
            } else {
              list.replaceChildren(staged.content);
            }
            updateDeleteRows(view);
            remember(list);
            first?.focus({ preventScroll: true });
          });
        } catch (error) {
          if (current !== view || latest !== ticket) return;
          const status = list.querySelector(".workspace-search-status");
          if (status && term && !offset) status.textContent = "Incomplete results. " + error.message;
          else report(list, error.message);
        }
      }

      async function refreshPreview(view) {
        const target = root.querySelector("#workspace-preview");
        const file = view.file;
        clearImage();
        try {
          const html = await fragment(view, "preview");
          if (current !== view || view.file !== file || location.hash !== view.hash) return;
          target.innerHTML = html;
          updatePreviewActions(view, target);
          target.querySelector("[data-workspace-edit]")?.focus({ preventScroll: true });
          image(view, target);
        } catch (error) {
          if (current === view && view.file === file && location.hash === view.hash) report(target, error.message);
        }
      }

      function showMutationError(target, error) {
        const issue = target.querySelector(".workspace-operation-error");
        issue.textContent = error.message;
        issue.hidden = false;
        if (error.status === 409) {
          const reload = document.createElement("button");
          reload.type = "button";
          reload.dataset.workspaceReloadFile = "";
          reload.textContent = "Reload file";
          issue.append(document.createElement("br"), reload);
        }
      }

      async function saveFile(view, target, payload) {
        const controls = [...target.querySelectorAll("button"), ...root.querySelectorAll("[data-workspace-delete]")];
        controls.forEach(button => button.disabled = true);
        const textarea = target.querySelector("textarea");
        textarea.readOnly = true;
        target.querySelector(".workspace-operation-error").hidden = true;
        try {
          await request(endpoint(view, "file"), {
            method: "PUT", body: JSON.stringify({ path: view.file, ...payload })
          });
          if (current === view && location.hash === view.hash) await refreshPreview(view);
        } catch (error) {
          if (current === view && location.hash === view.hash) showMutationError(target, error);
        } finally {
          controls.forEach(button => button.disabled = false);
          textarea.readOnly = false;
        }
      }

      async function deleteFile(view, target, action) {
        const file = view.file;
        const selectedHash = view.hash;
        const key = deleteKey(view.key, file);
        if (pendingDeletes[key]) return;
        const params = new URLSearchParams();
        if (view.path) params.set("path", view.path);
        const listHash = `#project/${encodeURIComponent(view.key)}/files${params.size ? "?" + params : ""}`;
        const grid = target.closest(".workspace-grid");
        const preview = [...target.childNodes];
        const status = root.querySelector("[data-workspace-delete-status]");
        const menu = action.closest("details");
        if (menu) menu.open = false;
        status.hidden = true;
        pendingDeletes[key] = true;
        target.replaceChildren(grid.querySelector("[data-workspace-empty-preview]").content.cloneNode(true));
        grid.classList.remove("has-preview");
        view.file = "";
        location.hash = view.hash = listHash;
        updateDeleteRows(view);
        focusHeading(root.querySelector("#workspace-list-title"));

        try {
          await request(endpoint(view, "file"), {
            method: "DELETE", body: JSON.stringify({ path: file, version: action.dataset.workspaceDelete })
          });
        } catch (error) {
          delete pendingDeletes[key];
          if (current === view && location.hash === listHash) {
            view.file = file;
            location.hash = view.hash = selectedHash;
            grid.classList.add("has-preview");
            target.replaceChildren(...preview);
            showMutationError(target, error);
            focusHeading(target.querySelector("h2"));
          }
          if (current?.key === view.key) {
            updateDeleteRows(current);
            if (current.file === file) updatePreviewActions(current, root);
          }
          return;
        }

        ++listingVersion;
        if (current?.key === view.key) {
          loaded.delete(file);
          defaultList?.querySelectorAll("[data-workspace-file]").forEach(row => {
            if (row.dataset.workspaceFile === file) row.remove();
          });
        }
        delete pendingDeletes[key];
        if (current?.key === view.key) {
          updateDeleteRows(current, file);
          if (root.querySelector("[data-workspace-more]")) refreshList(current);
          if (current.file === file && root.querySelector("#workspace-preview")) refreshPreview(current);
        }
        if (current === view && location.hash === listHash) {
          status.textContent = "File deleted";
          status.hidden = false;
        }
      }

      function expand(form) {
        const button = form.querySelector("[data-workspace-expand]");
        const textarea = form.querySelector("textarea");
        const slot = form.parentElement;
        if (slot.matches("dialog")) {
          slot.close();
          return;
        }

        const dialog = document.createElement("dialog");
        dialog.className = "workspace-editor-dialog";
        dialog.setAttribute("aria-label", "Full-screen file editor");
        dialog.append(form);
        slot.append(dialog);
        dialog.addEventListener("close", () => {
          slot.append(form);
          dialog.remove();
          button.textContent = "Expand";
          button.setAttribute("aria-label", "Open full-screen editor");
          textarea.focus();
        }, { once: true });
        button.textContent = "Close full-screen";
        button.setAttribute("aria-label", "Close full-screen editor");
        dialog.showModal();
        textarea.focus();
      }

      root.addEventListener("input", event => {
        if (event.target.id !== "workspace-search") return;
        ++ticket;
        term = event.target.value.trim();
        const view = current;
        localList(view);
        clearTimeout(timer);
        timer = setTimeout(() => refreshList(view), 200);
      });

      root.addEventListener("click", event => {
        const action = event.target.closest("button, a");
        if (!action || !current) return;
        const view = current;
        const target = root.querySelector("#workspace-preview");
        const form = action.closest(".workspace-editor");
        if (action.hasAttribute("data-workspace-directory") && !event.metaKey && !event.ctrlKey &&
            !event.altKey && !event.shiftKey) {
          term = "";
        } else if (action.hasAttribute("data-workspace-refresh")) {
          clearTimeout(timer);
          refreshList(view);
        } else if (action.hasAttribute("data-workspace-more")) {
          clearTimeout(timer);
          action.disabled = true;
          refreshList(view, action.dataset.workspaceMore);
        } else if (action.hasAttribute("data-workspace-edit")) {
          const editor = target.querySelector("[data-workspace-editor]").content.cloneNode(true);
          target.querySelector(".workspace-pane-head").hidden = true;
          target.querySelector(".workspace-document").hidden = true;
          target.append(editor);
          target.querySelector("textarea").focus();
        } else if (action.hasAttribute("data-workspace-cancel") || action.hasAttribute("data-workspace-reload-file")) {
          refreshPreview(view);
        } else if (action.hasAttribute("data-workspace-expand")) {
          expand(form);
        } else if (action.hasAttribute("data-workspace-delete")) {
          deleteFile(view, target, action);
        }
      });

      root.addEventListener("submit", event => {
        const form = event.target;
        if (!form.matches(".workspace-editor")) return;
        event.preventDefault();
        if (!current || form.querySelector("button[type=submit]").disabled) return;
        let content = form.elements.content.value;
        if (form.dataset.crlf) content = content.replace(/\n/g, "\r\n");
        saveFile(current, form, { version: form.dataset.version, content });
      });

      return show;
    };
  JS
end
