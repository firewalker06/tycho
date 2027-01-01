# frozen_string_literal: true

module TnextReviewQueueBrowser
  STYLE = <<~CSS
    .review-queue { min-width: 0; container: review / inline-size; }
    .review-progress { margin: 0; padding: 8px 12px; font-weight: 700; background: var(--selected); }
    .review-grid { display: grid; grid-template-columns: minmax(132px, 23%) minmax(0, 1fr); }
    .review-files { display: grid; align-content: start; gap: 4px; border-right: 1px solid var(--border); padding: 8px; }
    .review-files button { width: 100%; text-align: left; white-space: normal; overflow-wrap: anywhere; }
    .review-files button[aria-current], .review-toolbar button[aria-pressed="true"] { border-color: currentColor; font-weight: 650; }
    .review-files button[data-reviewed]::before { content: "✓ "; }
    .review-source { min-width: 0; padding: 8px 12px; }
    .review-source h3 { margin-block: 6px; overflow-wrap: anywhere; }
    .review-recovery { padding: 10px 12px; border-bottom: 1px solid var(--border); overflow-wrap: anywhere; }
    .review-recovery p, .review-recovery ul { margin-block: 4px; }
    .review-recovery a { display: inline-block; padding-block: 6px; }
    .review-source .review-toolbar { margin-block: 8px; }
    .review-file-picker { display: none; }
    .review-file-picker select { width: 100%; min-height: 44px; padding: 8px; font: inherit;
      color: var(--ink); background: var(--panel); border: 1px solid var(--border); border-radius: 8px; }
    .review-file-title { display: flex; align-items: center; gap: 12px; margin-block: 10px; }
    .review-file-title strong { font-size: 22px; color: var(--accent); }
    .review-file-title h3 { font-size: 15px; margin: 0; }
    .review-file-title small { color: var(--muted); }
    .review-queue [data-review-private] { --destination: var(--theme-success, #50fa7b); }
    .review-queue :is([data-review-compose], [data-review-submit]) { --destination: #8be9fd; }
    [data-appearance="light"] .review-queue [data-review-private] { --destination: #246843; }
    [data-appearance="light"] .review-queue :is([data-review-compose], [data-review-submit]) { --destination: #185b75; }
    #agent-review .review-queue :is([data-review-private], [data-review-compose], [data-review-submit]) {
      color: var(--destination); border-color: color-mix(in srgb, currentColor 55%, var(--border));
      background: color-mix(in srgb, currentColor 10%, var(--panel)); font-weight: 650;
    }
    .review-tabs button[aria-pressed=true], .review-files button[aria-current] { background: var(--selected); }
    .review-tabs [data-review-reload-comments] { display: inline-flex; align-items: center; justify-content: center; gap: 6px; }
    .review-tabs .icon { width: 16px; height: 16px; }
    [data-review-jumps]:empty { display: none; }
    .review-code {
      max-height: min(60vh, 680px); overflow: auto; border: 1px solid var(--border); border-radius: 8px;
      --review-patch-deleted: #ff9ea6;
      --review-patch-inserted: #8fe5a8;
    }
    :root[data-appearance="light"] .review-code {
      --code-keyword: #5f318b;
      --review-patch-deleted: #842b34;
      --review-patch-inserted: #305740;
    }
    [data-full="true"] .review-code { max-height: none; }
    [data-review-line-path] { position: sticky; inset-inline-start: 0; width: fit-content; max-width: 100%;
      padding: 4px 8px; overflow-wrap: anywhere; font-weight: 650; }
    .review-hunk, .review-line { display: flex; align-items: stretch; width: max-content; min-width: 100%; }
    .review-hunk { padding: 4px 8px; background: var(--selected); }
    .review-line code { white-space: pre; padding: 4px 8px; }
    .review-line.added { background: color-mix(in srgb, #39865e 24%, transparent); }
    .review-line.removed { background: color-mix(in srgb, #bd5259 23%, transparent); }
    /* A patch line can be inside an outer Review row of either kind. */
    .review-code.syntax-code .token.deleted { color: var(--review-patch-deleted); }
    .review-code.syntax-code .token.inserted { color: var(--review-patch-inserted); }
    .review-gutter { display: flex; flex: 0 0 108px; align-items: center; position: sticky; left: 0; background: var(--panel); }
    .review-gutter button[data-review-line] { display: grid; grid-template-columns: repeat(2, 1fr); width: 76px; padding: 2px; font: inherit; }
    .review-gutter button[data-review-line][aria-pressed="true"] { color: var(--ink); background: var(--selected); border-color: var(--accent); font-weight: 650; }
    .review-gutter button[data-review-line]:focus-visible { outline-offset: -2px; }
    .review-gutter [data-review-marker] { padding: 2px 5px; }
    .review-thread, .review-private, [data-review-editor], .review-deferred, .review-unconfirmed { border: 1px solid var(--border); border-radius: 8px; padding: 10px; margin-top: 10px; }
    .review-unconfirmed summary { cursor: pointer; overflow-wrap: anywhere; padding-block: 4px; }
    .review-unconfirmed details + details { margin-top: 6px; }
    [data-review-compose="reply"] { scroll-margin: 6px; }
    .review-comment-text { white-space: pre-wrap; overflow-wrap: anywhere; }
    [data-review-editor] label { display: grid; gap: 6px; }
    [data-review-editor] textarea { width: 100%; padding: 8px; color: var(--ink); border: 1px solid var(--border); border-radius: 8px; background: var(--panel); font: inherit; }
    [data-review-comments-status]:empty, [data-review-post-error]:empty,
    [data-review-post-status]:empty, [data-review-private-status]:empty { display: none; }
    @container review (max-width: 720px) {
      .review-file-picker { display: block; }
      .review-source { padding-inline: 4px; }
      .review-source .review-toolbar { gap: 6px; }
      .review-code { font-size: 13px; }
      #agent-review .review-gutter button { min-height: 30px; border: 0; border-radius: 4px; }
      .review-gutter [data-review-marker] { min-width: 28px; color: var(--accent); background: var(--selected); }
      .review-tabs button { padding-inline: 6px; font-size: 14px; min-height: 44px; }
      .review-tabs [data-review-reload-comments] { width: 44px; }
      .review-tabs [data-review-reload-comments] span { position: absolute; clip-path: inset(50%); width: 1px; height: 1px; overflow: hidden; }
      .review-grid { display: block; }
      .review-files { display: none; }
      .review-gutter { flex-basis: 80px; }
      .review-gutter button[data-review-line] { width: 52px; }
    }
  CSS

  SCRIPT = <<~'JS'
    window.TnextReviewQueue = function ({ request, mount, chooseFile, stageContext }) {
      let current;
      const uuid = () => crypto.randomUUID();
      const memory = new Map();
      const preferred = new Map();
      const storageKey = "tycho-next.review:";
      const segment = encodeURIComponent;
      const query = (root, selector) => root.querySelector(selector);

      function saved(key) {
        try { return JSON.parse(sessionStorage.getItem(storageKey + key)); } catch { return null; }
      }

      function persist(key, value) {
        try { sessionStorage.setItem(storageKey + key, JSON.stringify(value)); } catch {}
      }

      function preferredFile(agent, id) {
        const key = agent + "/" + id;
        return preferred.get(key) || saved(key)?.file;
      }

      function attach(agent) {
        const root = query(mount, "[data-review-queue]");
        if (!root) { current = null; return; }
        const { pr, snapshot, file } = root.dataset;
        const prKey = agent + "/" + pr;
        const key = prKey + "/" + snapshot;
        const restored = !memory.has(key);
        const state = memory.get(key) || { reviewed: [], tab: "code", lines: {}, draft: null, unconfirmed: [],
          ...saved(key), posting: false };
        // Only unconfirmed submissions need a persistent status across reloads.
        if (state.postStatus && !state.unconfirmed.length) state.postStatus = "";
        memory.set(key, state);
        if (root.dataset.full !== "true" || root.dataset.current === "true") {
          preferred.set(prKey, file);
          persist(prKey, { file });
        }
        const unavailable = Boolean(query(mount, "[data-review-workspace-error]"));
        const view = { root, agent, pr, prKey, snapshot, file, state, key, unavailable, thread: -1, commentsVersion: 0 };
        current = view;
        const target = root.dataset.reviewTarget &&
          query(root, '[data-review-line="' + CSS.escape(root.dataset.reviewTarget) + '"]');
        if (target) {
          state.tab = "code";
          state.lines[file] = target.dataset.reviewLine;
          requestAnimationFrame(() => {
            if (current === view) revealCommentLine(view, target);
          });
        }
        paint(view);
        if (restored && state.draft?.body.trim()) void post(view, true);
        paintRecovery(view);
        void highlightCode(root);
        void readThreads(view);
      }

      function clear() { current = null; }

      function paintRecovery(view) {
        const prefix = view.prKey + "/";
        const keys = new Set(memory.keys());
        try {
          for (const key of Object.keys(sessionStorage)) {
            if (key.startsWith(storageKey + prefix)) keys.add(key.slice(storageKey.length));
          }
        } catch {}
        const panel = query(view.root, "[data-review-recovery]");
        const list = query(panel, "ul");
        for (const key of keys) {
          if (!key.startsWith(prefix) || key === view.key) continue;
          const snapshot = key.slice(prefix.length);
          if (!/^[a-f0-9]{24}$/.test(snapshot)) continue;
          const state = memory.get(key) || saved(key);
          const active = state?.draft?.body.trim() ? state.draft : null;
          const stored = state?.unconfirmed?.[0];
          const draft = active || stored?.draft;
          if (!draft) continue;
          const file = (active ? state.draftFile : stored.file) || "";
          const revision = active ? state.draftRevision : stored.revision;
          const params = new URLSearchParams({ file: draft.path || file, snapshot });
          const link = document.createElement("a");
          link.href = "#agent/" + segment(view.agent) + "/pr-diffs/" + segment(view.pr) + "?" + params;
          link.dataset.reviewRecoverDraft = snapshot;
          if (!active) link.dataset.reviewRecoverSubmission = "";
          const label = active ? "Open saved draft" : "Open saved submission";
          link.textContent = label + " · " + draft.label + " · " + (revision || snapshot).slice(0, 7);
          const item = document.createElement("li");
          item.append(link);
          list.append(item);
        }
        panel.hidden = !list.children.length;
      }

      function editorFocus() {
        const draft = current?.state.draft;
        if (!draft) return null;
        const field = editor(current).querySelector("textarea");
        if (document.activeElement !== field) return null;
        return { prKey: current.prKey, snapshot: current.snapshot, requestId: draft.client_request_id,
          start: field.selectionStart, end: field.selectionEnd, direction: field.selectionDirection };
      }

      function restoreEditorFocus(position) {
        if (!position || current?.prKey !== position.prKey) return;
        if (current.snapshot !== position.snapshot) {
          query(current.root, '[data-review-recover-draft="' + position.snapshot + '"]')?.focus();
        } else if (current.state.draft?.client_request_id === position.requestId) {
          const field = editor(current).querySelector("textarea");
          field.focus({ preventScroll: true });
          field.setSelectionRange(position.start, position.end, position.direction);
        }
      }

      function paint(view) {
        const { root, state, file } = view;
        const files = Array.from(root.querySelectorAll("[data-review-file]"));
        const paths = files.map(button => button.dataset.reviewFile);
        const count = state.reviewed.filter(entry => paths.includes(entry)).length;
        query(root, "[data-review-progress]").textContent = count + "/" + paths.length + " files reviewed" +
          (paths.length && count === paths.length ? " · Review complete" : "");
        for (const button of files) button.toggleAttribute("data-reviewed", state.reviewed.includes(button.dataset.reviewFile));
        const reviewed = state.reviewed.includes(file);
        query(root, "[data-review-mark]").hidden = reviewed;
        query(root, "[data-review-unmark]").hidden = !reviewed;
        const index = paths.indexOf(file);
        query(root, '[data-review-step="-1"]').disabled = index <= 0;
        query(root, '[data-review-step="1"]').disabled = index < 0 || index >= paths.length - 1;
        for (const tab of root.querySelectorAll("[data-review-tab]")) tab.setAttribute("aria-pressed", tab.dataset.reviewTab === state.tab);
        for (const panel of root.querySelectorAll("[data-review-panel]")) panel.hidden = state.tab !== panel.dataset.reviewPanel;

        const lines = Array.from(root.querySelectorAll("[data-review-line]"));
        const active = lines.find(el => el.dataset.reviewLine === state.lines[file]) || lines[0];
        if (active) selectLine(view, active, false);
        const inline = query(root, '[data-review-compose="inline"]');
        if (inline) inline.disabled = !active || root.dataset.current !== "true";
        paintEditor(view);
      }

      function selectLine(view, button, focus = true) {
        const { root, state, file } = view;
        if (state.lines[file] !== button.dataset.reviewLine) view.linePath?.remove();
        state.lines[file] = button.dataset.reviewLine;
        for (const line of root.querySelectorAll("[data-review-line][aria-pressed=true]")) line.setAttribute("aria-pressed", "false");
        button.setAttribute("aria-pressed", "true");
        const { old, new: right } = button.dataset;
        query(root, "[data-review-selection]").textContent = "Selected line " + (right || old) + " · " + button.title;
        if (focus) button.focus({ preventScroll: true });
        persist(view.key, state);
      }

      function revealCommentLine(view, line) {
        view.linePath?.remove();
        selectLine(view, line);
        const center = { block: "center", inline: "nearest", behavior: "instant" };
        line.scrollIntoView(center);

        const heading = query(view.root, "[data-review-file-heading]");
        const pane = view.root.closest("[data-panel-scroll]");
        const paneBounds = pane?.getBoundingClientRect();
        const viewport = window.visualViewport;
        const viewportTop = viewport?.offsetTop || 0;
        const headerBottom = query(document, "#app > header").getBoundingClientRect().bottom;
        const top = Math.max(viewportTop, headerBottom, paneBounds?.top ?? 0) + 8;
        const bottom = Math.min(viewportTop + (viewport?.height ?? innerHeight), paneBounds?.bottom ?? Infinity) - 8;
        const shift = Math.max(0, top - heading.getBoundingClientRect().top);
        if (line.getBoundingClientRect().bottom + shift <= bottom) {
          if (shift) (pane || document.scrollingElement).scrollBy({ top: -shift, behavior: "instant" });
          return;
        }

        const path = view.linePath ||= document.createElement("p");
        path.setAttribute("data-review-line-path", "");
        path.textContent = view.file;
        line.closest("[data-review-row]").before(path);
        line.scrollIntoView(center);
      }

      function threads(view) {
        return Array.from(view.root.querySelectorAll("[data-review-inline-threads] [data-review-thread]"));
      }

      function lineFor(view, thread) {
        if (view.root.dataset.current !== "true" || thread.dataset.commit !== view.root.dataset.head) return null;
        const coordinate = { LEFT: "old", RIGHT: "new" }[thread.dataset.side];
        const line = thread.dataset.currentLine;
        return coordinate && Number(line) > 0 ?
          query(view.root, '[data-review-line][data-' + coordinate + '="' + CSS.escape(line) + '"]') : null;
      }

      function renderMarkers(view) {
        const { root } = view;
        root.querySelectorAll("[data-review-marker]").forEach(node => node.remove());
        root.querySelectorAll("[data-review-line][data-thread]").forEach(node => delete node.dataset.thread);
        const jumps = query(root, "[data-review-jumps]");
        jumps?.replaceChildren();
        const marked = new Map();
        for (const thread of threads(view)) {
          const line = lineFor(view, thread);
          const id = thread.dataset.reviewThread;
          const jump = query(thread, "[data-review-line-jump]");
          if (jump) jump.hidden = !line;
          const unavailable = query(thread, "[data-review-line-unavailable]");
          if (unavailable) unavailable.hidden = Boolean(line);
          if (!jumps || !line) continue;
          const number = thread.dataset.currentLine;
          if (!marked.has(line)) {
            line.dataset.thread = id;
            const marker = document.createElement("button");
            marker.type = "button";
            marker.dataset.reviewMarker = id;
            marked.set(line, marker);
            marker.textContent = "1";
            marker.setAttribute("aria-label", "Open thread on line " + number);
            line.parentElement.append(marker);
          } else {
            const marker = marked.get(line);
            marker.textContent = String(Number(marker.textContent) + 1);
          }
          const link = document.createElement("button");
          link.type = "button";
          link.dataset.reviewJump = id;
          link.textContent = "Thread on line " + number;
          jumps.append(link);
        }
      }

      function attributeSelector(name, value) {
        return "[" + name + '="' + CSS.escape(value) + '"]';
      }

      function commentControl(focused) {
        const thread = focused.closest("[data-review-thread]");
        if (!thread) {
          const action = ["data-review-marker", "data-review-jump", "data-review-thread-step"]
            .find(name => focused.hasAttribute(name));
          return action && attributeSelector(action, focused.getAttribute(action));
        }
        const scope = "#" + CSS.escape(thread.id);
        if (focused === thread) return scope;
        if (focused.matches("details[data-review-comment] > summary")) {
          return scope + " " + attributeSelector("data-review-comment", focused.parentElement.dataset.reviewComment) + " > summary";
        }
        const action = ["data-review-compose", "data-review-private", "data-review-line-jump", "data-review-full-jump"]
          .find(name => focused.hasAttribute(name));
        return action && scope + " " + attributeSelector(action, focused.getAttribute(action));
      }

      function preserveCommentFocus(view, update) {
        const focused = document.activeElement;
        const inView = view.root.contains(focused);
        const selector = inView && commentControl(focused);
        const keepPosition = inView && (selector || editor(view).contains(focused) ||
          focused.matches("[data-review-reload-comments], [data-review-unconfirmed-items] > details > summary"));
        const top = keepPosition ? focused.getBoundingClientRect().top : null;
        update();
        if (top === null) return;
        let target = focused;
        // Restore only focus that this render removed, using the action that owned it at render time.
        if (selector && !focused.isConnected && document.activeElement === document.body) {
          target = query(view.root, selector);
          if (!target?.getClientRects().length || target.matches(":disabled")) {
            const tab = query(view.root, '[data-review-tab][aria-pressed="true"]');
            tab.focus({ preventScroll: true });
            tab.scrollIntoView({ block: "center", inline: "nearest" });
            return;
          }
          target.focus({ preventScroll: true });
        }
        if (target !== document.activeElement) return;
        const shift = target.getBoundingClientRect().top - top;
        if (shift) {
          const scroller = view.root.closest("[data-panel-scroll]") || document.scrollingElement;
          scroller.scrollBy({ top: shift, behavior: "instant" });
        }
      }

      function disclosureKey(details) {
        return details.closest("[data-review-thread]").id + "/" + details.dataset.reviewComment;
      }

      async function readThreads(view) {
        const version = ++view.commentsVersion;
        const status = query(view.root, "[data-review-comments-status]");
        const button = query(view.root, "[data-review-reload-comments]");
        const params = new URLSearchParams({ pr: view.pr, file: view.file });
        if (view.root.dataset.current === "true" && query(view.root, "[data-review-full-link]")) {
          params.set("snapshot", view.snapshot);
        }
        status.textContent = "Loading GitHub comments…";
        button.setAttribute("aria-disabled", "true");
        try {
          const html = await request("/ui/fragments/agents/" + segment(view.agent) + "/review/comments?" + params, { accept: "text/html" });
          if (current !== view || version !== view.commentsVersion) return;
          const expanded = new Set(Array.from(view.root.querySelectorAll("details[data-review-comment][open]"), disclosureKey));
          const activeThread = threads(view)[view.thread]?.id;
          preserveCommentFocus(view, () => {
            const fragment = document.createElement("template");
            fragment.innerHTML = html;
            for (const [name, target, tab] of [
              ["inline", "[data-review-inline-threads]", "code"],
              ["discussion", "[data-review-discussion]", "discussion"]
            ]) {
              const source = query(fragment.content, '[data-review-thread-template="' + name + '"]');
              for (const details of source.content.querySelectorAll("details[data-review-comment]")) {
                details.open = expanded.has(disclosureKey(details));
              }
              query(view.root, target).replaceChildren(source.content);
              const count = query(view.root, "[data-review-thread-count]");
              if (count && name === "inline") {
                count.textContent = " · " + source.dataset.fileCount + (source.dataset.fileCount === "1" ? " thread" : " threads");
              }
              const label = tab === "code" ? "Code & threads" : "PR discussion";
              query(view.root, '[data-review-tab="' + tab + '"]').textContent = label + " (" + source.dataset.count + ")";
            }
            view.thread = threads(view).findIndex(thread => thread.id === activeThread);
            renderMarkers(view);
            status.textContent = fragment.content.querySelector("p")?.textContent || "";
            button.title = query(button, "span").textContent = "Reload comments";
          });
        } catch (error) {
          if (current !== view || version !== view.commentsVersion) return;
          preserveCommentFocus(view, () => {
            status.textContent = error.message;
            button.title = query(button, "span").textContent = "Retry comments";
          });
        } finally {
          if (current === view && version === view.commentsVersion) button.removeAttribute("aria-disabled");
        }
      }

      function moveThread(view, id, step) {
        const list = threads(view);
        if (!list.length) return;
        if (id) view.thread = list.findIndex(item => item.dataset.reviewThread === id);
        else if (view.thread < 0) view.thread = step < 0 ? list.length - 1 : 0;
        else view.thread = (view.thread + step + list.length) % list.length;
        const target = list[view.thread];
        target?.focus({ preventScroll: true });
        target?.scrollIntoView({ block: "nearest" });
      }

      function filePaths(view) {
        return Array.from(view.root.querySelectorAll("[data-review-file]"), item => item.dataset.reviewFile);
      }

      function mark(view, reviewed) {
        const { state, file } = view;
        if (reviewed === state.reviewed.includes(file)) return;
        state.reviewed = reviewed ? [...state.reviewed, file] : state.reviewed.filter(item => item !== file);
        persist(view.key, state);
        paint(view);
        if (reviewed) {
          const paths = filePaths(view);
          const index = paths.indexOf(file);
          const next = [...paths.slice(index + 1), ...paths.slice(0, index)].find(item => !state.reviewed.includes(item));
          if (next) chooseFile(next, "[data-review-mark]");
          else query(view.root, "[data-review-unmark]").focus();
        } else {
          query(view.root, "[data-review-mark]").focus();
        }
      }

      function lineReference(view) {
        const key = view.state.lines[view.file];
        if (!key) return null;
        const [hunk_index, line_index] = key.split(":").map(Number);
        return { snapshot_id: view.snapshot, path: view.file, hunk_index, line_index };
      }

      function api(view, action) {
        return "/agents/" + segment(view.agent) + "/pull-requests/" + segment(view.pr) + "/" + action;
      }

      async function privateReference(view, button) {
        const kind = button.dataset.reviewPrivate;
        const source = kind === "code" ? lineReference(view) : { comment_id: Number(button.dataset.comment) };
        if (!source || button.disabled) return;
        button.disabled = true;
        const status = query(view.root, "[data-review-private-status]");
        status.textContent = "Adding reference…";
        try {
          const result = await request(api(view, "draft-context"), {
            method: "POST", body: JSON.stringify({ kind, ...source })
          });
          stageContext(view.agent, result.context);
          status.textContent = "";
          announceAction(kind === "code" ? "Code reference added to the Tycho draft." : "Reference added to the Tycho draft.");
        } catch (error) {
          status.textContent = error.message;
        } finally {
          button.disabled = false;
        }
      }

      function editor(view) { return query(view.root, "[data-review-editor]"); }
      function staleLineDraft(view, draft) { return draft.kind === "inline" && view.root.dataset.current !== "true"; }

      function paintEditor(view) {
        const panel = editor(view);
        const draft = view.state.draft;
        paintUnconfirmed(view);
        query(view.root, "[data-review-post-status]").textContent = view.state.postStatus || "";
        panel.hidden = !draft;
        if (!draft) return;
        const field = panel.querySelector("textarea");
        if (field.value !== draft.body) field.value = draft.body;
        const stale = staleLineDraft(view, draft);
        const uncertain = Boolean(draft.ambiguous);
        field.readOnly = stale || uncertain || draft.restoreFailed || Boolean(view.state.posting);
        query(panel, "[data-review-destination]").textContent = draft.label;
        query(panel, "[data-review-stale-draft]").hidden = !stale || uncertain;
        query(panel, "[data-review-post-error]").textContent = draft.error ||
          (uncertain && !view.state.posting ? "Delivery is not confirmed. Check the previous submission." : "");
        const submit = query(panel, "[data-review-submit]");
        const checking = view.state.posting === "comments-confirmation" || view.state.posting === "comments-restore";
        const posting = view.state.posting === "comments";
        submit.textContent = checking ? "Checking delivery…" : posting ? "Posting…" :
          draft.restoreFailed ? "Retry restore" : uncertain ? "Check delivery" :
          view.unavailable ? "Workspace unavailable" : draft.error ? "Retry post" : "Post to GitHub";
        submit.disabled = (stale || view.unavailable) && !uncertain && !draft.restoreFailed;
        // Keep keyboard focus while post() blocks repeat requests.
        if (view.state.posting) submit.setAttribute("aria-disabled", "true");
        else submit.removeAttribute("aria-disabled");
        query(panel, "[data-review-cancel]").disabled = uncertain || Boolean(view.state.posting);
        query(panel, "[data-review-set-aside]").hidden = !uncertain || !draft.checked || Boolean(view.state.posting);
      }

      function paintUnconfirmed(view) {
        const panel = query(view.root, "[data-review-unconfirmed]");
        const list = query(panel, "[data-review-unconfirmed-items]");
        const template = query(panel, "[data-review-unconfirmed-item]");
        const saved = view.state.unconfirmed;
        const entries = new Map(Array.from(list.children, entry => [
          query(entry, "[data-review-resume]").dataset.reviewResume, entry
        ]));
        const ids = new Set(saved.map(({ draft }) => draft.client_request_id));
        for (const [id, entry] of entries) {
          if (!ids.has(id)) entry.remove();
        }
        for (const [index, { draft }] of saved.entries()) {
          let entry = entries.get(draft.client_request_id);
          if (!entry) {
            entry = template.content.firstElementChild.cloneNode(true);
            const preview = draft.body.trim().replace(/\s+/g, " ");
            query(entry, "summary").textContent = draft.label + " · " + (preview.length > 48 ? preview.slice(0, 48) + "…" : preview);
            query(entry, "p").textContent = draft.body;
            query(entry, "[data-review-resume]").dataset.reviewResume = draft.client_request_id;
          }
          const button = query(entry, "[data-review-resume]");
          button.disabled = Boolean(view.state.draft);
          if (list.children[index] !== entry) list.insertBefore(entry, list.children[index] || null);
        }
        panel.hidden = !list.children.length;
      }

      function setAside(view) {
        const { state } = view;
        const draft = state.draft;
        if (!draft?.ambiguous || !draft.checked || state.posting) return;
        if (!window.confirm("Delivery is still unknown. Set this submission aside and keep its text for another check? Check GitHub before sending another comment.")) return;
        state.unconfirmed.push({ draft, file: state.draftFile, revision: state.draftRevision });
        state.draft = null;
        state.postStatus = "Delivery is still unknown. The submission is saved for another check.";
        persist(view.key, state);
        paintEditor(view);
        restore(view, draft, true);
      }

      function resumeSubmission(view, id) {
        if (view.state.draft) return;
        const index = view.state.unconfirmed.findIndex(entry => entry.draft.client_request_id === id);
        if (index < 0) return;
        const [entry] = view.state.unconfirmed.splice(index, 1);
        view.state.draft = entry.draft;
        view.state.draftFile = entry.file;
        view.state.draftRevision = entry.revision;
        view.state.postStatus = "";
        persist(view.key, view.state);
        paintEditor(view);
        editor(view).querySelector("textarea").focus();
      }

      function cancelDraft(view) {
        const draft = view.state.draft;
        if (!draft || draft.ambiguous || view.state.posting) return;
        view.state.draft = null;
        persist(view.key, view.state);
        paintEditor(view);
        restore(view, draft);
      }

      function openEditor(view, button) {
        if (view.state.draft) { editor(view).querySelector("textarea").focus(); return; }
        const kind = button.dataset.reviewCompose;
        const reply = button.dataset.comment;
        const reference = kind === "inline" ? lineReference(view) : kind === "reply" ? { reply_to: Number(reply) } : {};
        if (!reference) return;
        const selected = query(view.root, '[data-review-line][aria-pressed="true"]');
        const position = selected?.dataset.new || selected?.dataset.old;
        const label = kind === "inline" ? "GitHub inline · " + view.file + ":" + position :
          kind === "reply" ? "GitHub reply · thread " + reply : "GitHub PR discussion";
        view.state.draft = { label, body: "", kind, ...reference, client_request_id: uuid() };
        view.state.postStatus = "";
        view.state.draftFile = view.file;
        view.state.draftRevision = view.root.dataset.head;
        persist(view.key, view.state);
        paintEditor(view);
        editor(view).querySelector("textarea").focus();
      }

      function restore(view, draft, reveal = false) {
        if (current !== view) return;
        const anchor = draft.kind === "reply" ? '[data-review-compose="reply"][data-comment="' + draft.reply_to + '"]'
          : '[data-review-compose="' + draft.kind + '"]';
        const button = query(view.root, anchor);
        const target = button?.getClientRects().length && !button.disabled ? button :
          query(view.root, '[data-review-tab="' + view.state.tab + '"]');
        target.focus({ preventScroll: true });
        if (reveal || (target === button && draft.kind === "reply")) {
          target.scrollIntoView({ block: reveal ? "center" : "nearest", inline: "nearest" });
        }
      }

      async function post(view, restoring = false) {
        const draft = view.state.draft;
        if (!draft || !draft.body.trim() || view.state.posting) return;
        restoring = restoring || Boolean(draft.restoreFailed);
        const confirming = restoring || Boolean(draft.ambiguous);
        if (!confirming && (staleLineDraft(view, draft) || view.unavailable)) return;
        const action = restoring ? "comments-restore" : confirming ? "comments-confirmation" : "comments";
        view.state.posting = action;
        if (!restoring) {
          draft.error = "";
          // A reload can lose the response. Keep this request in confirmation mode until its result is known.
          draft.ambiguous = true;
          persist(view.key, { ...view.state, posting: false });
        }
        paintEditor(view);
        try {
          const result = await request(api(view, action), { method: "POST", body: JSON.stringify(draft) });
          if (restoring && result.draft === true && !draft.ambiguous) {
            draft.error = result.error || (draft.restoreFailed ? "" : draft.error);
            draft.restoreFailed = false;
            return;
          }
          if (!result.comment?.id) throw new Error("GitHub did not confirm the post.");
          view.state.draft = null;
          view.state.postStatus = "";
          announceAction(confirming ? "GitHub confirmed the previous comment." : "Comment posted to GitHub.");
          if (current?.key === view.key) void readThreads(current);
        } catch (error) {
          if (restoring && !error.details?.uncertain) {
            draft.restoreFailed = true;
            draft.error = "Could not check the saved draft. Retry restore before posting.";
          } else {
            draft.restoreFailed = false;
            draft.error = error.message;
            draft.ambiguous = confirming || !error.status || error.status >= 500;
            if (confirming && !restoring) draft.checked = true;
          }
        } finally {
          view.state.posting = false;
          persist(view.key, view.state);
          if (current?.key === view.key) {
            const focusInEditor = editor(current).contains(document.activeElement);
            paintEditor(current);
            if (!view.state.draft && focusInEditor) restore(current, draft, true);
          }
        }
      }

      mount.addEventListener("click", event => {
        const button = event.target.closest("button");
        const view = current;
        if (!button || button.disabled || !view?.root.contains(button)) return;
        const data = button.dataset;
        if (data.reviewFile !== undefined) chooseFile(data.reviewFile, "[data-review-picker]");
        if (data.reviewLine !== undefined) selectLine(view, button);
        if (data.reviewMark !== undefined && event.detail < 2) mark(view, true);
        if (data.reviewUnmark !== undefined && event.detail < 2) mark(view, false);
        if (data.reviewStep) {
          const paths = filePaths(view);
          const next = paths[paths.indexOf(view.file) + Number(data.reviewStep)];
          if (next) chooseFile(next, "[data-review-picker]");
        }
        if (data.reviewTab) { view.state.tab = data.reviewTab; persist(view.key, view.state); paint(view); }
        if (data.reviewReloadComments !== undefined && button.getAttribute("aria-disabled") !== "true") void readThreads(view);
        if (data.reviewMarker || data.reviewJump || data.reviewThreadStep) {
          moveThread(view, data.reviewMarker || data.reviewJump, Number(data.reviewThreadStep));
        }
        if (data.reviewLineJump) {
          const thread = button.closest("[data-review-thread]");
          const line = lineFor(view, thread);
          if (line) revealCommentLine(view, line);
        }
        if (data.reviewPrivate && event.detail < 2) void privateReference(view, button);
        if (data.reviewCompose) openEditor(view, button);
        if (data.reviewCancel !== undefined) cancelDraft(view);
        if (data.reviewSetAside !== undefined) setAside(view);
        if (data.reviewResume) resumeSubmission(view, data.reviewResume);
      });

      mount.addEventListener("change", event => {
        if (event.target.matches("[data-review-picker]")) chooseFile(event.target.value, "[data-review-picker]");
      });

      mount.addEventListener("keydown", event => {
        if (!current?.root.contains(event.target)) return;
        if (event.key === "Escape" && event.target.closest("[data-review-editor]")) {
          cancelDraft(current);
          event.preventDefault();
          return;
        }
        if (!event.target.matches("[data-review-line], [data-review-file]")) return;
        if (event.key === "ArrowRight" && event.target.dataset.thread) {
          query(current.root, '[data-review-jump="' + CSS.escape(event.target.dataset.thread) + '"]')?.focus();
        } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
          const selector = event.target.hasAttribute("data-review-line") ? "[data-review-line]" : "[data-review-file]";
          const elements = Array.from(current.root.querySelectorAll(selector));
          const delta = event.key === "ArrowDown" ? 1 : -1;
          elements[(elements.indexOf(event.target) + delta + elements.length) % elements.length]?.focus();
        } else return;
        event.preventDefault();
      });

      mount.addEventListener("input", event => {
        if (!current?.state.draft || !event.target.matches("[data-review-post] textarea")) return;
        const draft = current.state.draft;
        if (draft.ambiguous || draft.restoreFailed || current.state.posting) return;
        draft.body = event.target.value;
        if (draft.error) {
          draft.error = "";
          paintEditor(current);
        }
        persist(current.key, current.state);
      });

      mount.addEventListener("submit", event => {
        if (!current || !event.target.matches("[data-review-post]")) return;
        event.preventDefault();
        void post(current);
      });

      return { attach, clear, preferredFile, editorFocus, restoreEditorFocus };
    };
  JS
end
