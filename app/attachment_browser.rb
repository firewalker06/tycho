# frozen_string_literal: true

module TnextAttachmentBrowser
  STYLE = <<~CSS
    .attachment-collection, .attachment-summary-menu, .attachment-layout, .attachment-actions { position: relative; min-width: 0; }
    .attachment-collection summary, .attachment-summary-menu summary, .attachment-layout summary, .attachment-actions summary { width: max-content; max-width: 100%; min-height: 42px; padding: 9px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel); cursor: pointer; }
    .attachment-collection summary small, .attachment-row small { display: block; color: var(--muted); }
    .attachment-collection-panel, .attachment-layout > div, .attachment-actions > div { position: absolute; z-index: 4; top: calc(100% + 4px); display: grid; gap: 5px; padding: 8px; border: 1px solid var(--border); border-radius: 8px; background: var(--panel); box-shadow: var(--shadow); }
    .attachment-collection-panel { --flyout-max-height: min(440px, 52dvh); width: min(360px, calc(100vw - 38px)); max-height: var(--flyout-max-height); overflow: auto; }
    .attachment-filters { display: flex; flex-wrap: wrap; gap: 4px; }
    .attachment-filters button { display: inline-flex; align-items: center; justify-content: center;
      gap: 6px; min-width: 48px; min-height: 44px; padding: 6px; border: 0; background: transparent; }
    .attachment-filters button span { font-size: 12px; font-weight: 650; padding: 2px 5px; border-radius: 10px; background: var(--canvas); }
    .attachment-filters button[aria-pressed="true"], .attachment-layout button[aria-pressed="true"] { color: var(--accent); background: var(--selected); }
    .attachment-collection-panel p { margin: 3px 0; color: var(--muted); font-size: 13px; }
    .attachment-collection-panel [role=navigation] { min-width: 0; }
    .task-attachment.attachment-row, .task-attachment.focus-link {
      background: color-mix(in srgb, var(--accent) 10%, var(--panel)); border-radius: 8px;
    }
    .task-attachment.attachment-row { display: flex; align-items: center; min-width: 0; padding: 0 0 0 10px; gap: 0; }
    .attachment-row { position: relative; }
    .attachment-copy a::after {
      content: ""; position: absolute; inset: 0; border-radius: 8px;
    }
    .attachment-row[data-attachment-kind="links"] .attachment-copy a:focus-visible { outline: none; }
    .attachment-copy a:focus-visible::after {
      outline: 2px solid var(--accent); outline-offset: -2px;
    }
    .attachment-row .attachment-tool { position: relative; }
    .attachment-row > .icon, .focus-link .icon { flex: none; color: #8be9fd; }
    [data-appearance="light"] :is(.attachment-row, .focus-link) > .icon, [data-appearance="light"] .focus-link .icon { color: #256977; }
    .attachment-copy { flex: 1; min-width: 0; padding: 10px; overflow-wrap: anywhere; }
    #task-agent-view .attachment-copy a { color: var(--ink); font-weight: 650; font-size: 14px; text-decoration: none; }
    #task-agent-view .attachment-copy a:hover, #task-focus .focus-link a:hover strong { text-decoration: underline; }
    .attachment-copy small { font-size: 13px; line-height: 1.4; margin-top: 2px; }
    #task-agent-view .attachment-row .attachment-tool {
      display: grid; place-items: center; flex: 0 0 44px; min-width: 0; min-height: 44px; padding: 0;
      background: transparent; border: 0; color: var(--ink); border-radius: 6px;
    }
    #task-agent-view .attachment-row .attachment-danger { color: var(--danger, #ff777d); }
    [data-appearance="light"] #task-agent-view .attachment-row .attachment-danger { color: #a73747; }
    #task-agent-view .attachment-row .attachment-tool:hover { background: var(--selected); }
    .task-attachment.attachment-row:not([data-attachment-kind="links"], .attachment-collection-panel *) {
      background: transparent; gap: 10px; padding: 12px;
    }
    .attachment-row:not([data-attachment-kind="links"], .attachment-collection-panel *) .attachment-copy {
      padding: 0;
    }
    .attachment-row:not([data-attachment-kind="links"], .attachment-collection-panel *) > .icon,
    #task-agent-view .attachment-row:not(.attachment-collection-panel *) .attachment-tool {
      color: var(--accent);
    }
    #task-agent-view .attachment-row .attachment-tool:focus-visible {
      outline: 2px solid var(--accent); outline-offset: 2px;
    }
    .attachment-return { display: flex; gap: 10px; padding: 10px 0; align-items: center;
      position: sticky; bottom: 0; background: var(--panel); justify-content: center; }
    .attachment-return a { display: grid; place-items: center; min-height: 44px; font-weight: 650;
      padding: 6px; text-decoration: none; border-radius: 8px; }
    .attachment-return a:last-child { flex: 1; max-width: 480px; border: 1px solid currentColor; }
    .attachment-sidebar .attachment-collection summary { display: block; width: 100%; overflow-wrap: anywhere; }
    .attachment-sidebar .attachment-collection summary span { float: right; color: var(--muted); }
    .attachment-sidebar .attachment-collection summary small { margin-top: 3px; }
    .attachment-summary-menu > div { right: 0; }
    .attachment-layout-grid { display: grid; gap: 10px; min-width: 0; }
    .attachment-layout-grid > :empty { display: none; }
    .attachment-layout-grid .attachment-main { min-width: 0; }
    .attachment-heading-actions summary {
      display: grid; place-items: center; min-width: 44px; min-height: 44px; list-style: none; border: 0;
    }
    .attachment-heading-actions summary::-webkit-details-marker { display: none; }
    .attachment-heading-actions summary:hover { background: var(--selected); }
    .attachment-layout > div, .attachment-actions > div { right: 0; width: max-content; }
    .attachment-layout-grid .attachment-sidebar:has(:focus) { z-index: 5; }
    #task-attachment-preview { min-width: 0; }
    #task-attachment-preview > p:empty { display: none; }
    #task-agent-view[data-panel-workspace] .task-result-layout { display: contents; }
    #task-editor-preview {
      inset: var(--top) var(--right) var(--bottom) var(--left);
      width: min(700px, calc(100vw - max(12px, var(--left)) - max(12px, var(--right))));
      max-height: calc(100dvh - max(12px, var(--top)) - max(12px, var(--bottom)));
      padding: 0; border: 1px solid var(--border); border-radius: 12px; background: var(--panel); color: var(--ink);
    }
    #task-editor-preview::backdrop { background: rgb(0 0 0 / 55%); }
    .attachment-viewer { min-width: 0; padding: 12px; border: 1px solid var(--border); border-radius: 12px; background: var(--panel); }
    #task-agent-view .attachment-heading { position: static; display: flex; flex-wrap: wrap; justify-content: space-between; align-items: start; gap: 8px; color: var(--ink); }
    [data-direct-attachment] .attachment-heading h2 { font-size: 1rem; }
    [data-direct-attachment] .attachment-heading small { display: block; order: -1; font-weight: 700; text-transform: uppercase; }
    [data-direct-attachment] .attachment-heading > div:first-child { display: flex; flex-direction: column; }
    [data-direct-attachment] [data-attachment-target] { overflow-wrap: anywhere; margin-block: 10px 12px; }
    [data-direct-attachment] .attachment-heading small { color: var(--ink); font-size: 13px; letter-spacing: normal; }
    [data-direct-attachment] .attachment-heading-actions { gap: 4px; }
    [data-direct-attachment] .attachment-code-actions > summary { background: transparent; border-color: transparent; }
    [data-direct-attachment] .attachment-code-actions > summary:is(:hover, :focus-visible),
    [data-direct-attachment] .attachment-code-actions[open] > summary { background: var(--selected); }
    .attachment-heading h2 { margin: 0; }
    .attachment-heading small, [data-attachment-target] { color: var(--muted); }
    [data-attachment-target] { margin-block: 8px; font-size: 13px; }
    [data-attachment-message]:empty { display: none; }
    .attachment-heading-actions { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
    .attachment-document { min-width: 0; overflow: auto; max-height: min(66dvh, 820px); padding-right: 4px; }
    .attachment-document[data-markdown] { font-size: 14px; line-height: 1.65; overflow-wrap: anywhere; }
    .attachment-document[data-markdown] :is(p, ul, ol, blockquote, table, hr) { margin: 0 0 14px; }
    .attachment-document[data-markdown] h3 { margin: 0 0 12px; font-size: 22px; line-height: 1.2; }
    .attachment-document[data-markdown] h4 { margin: 22px 0 10px; font-size: 18px; line-height: 1.25; }
    .attachment-document[data-markdown] :is(h5, h6) { margin: 18px 0 8px; font-size: 15px; line-height: 1.3; }
    :is(#task-agent-view, #task-editor-preview) .attachment-document[data-markdown] a {
      color: var(--theme-pink, #ff79c6); font-weight: 650; text-underline-offset: 3px;
      text-decoration-color: color-mix(in srgb, currentColor 62%, transparent);
    }
    [data-appearance="light"] :is(#task-agent-view, #task-editor-preview) .attachment-document[data-markdown] a { color: var(--muted); }
    :is(#task-agent-view, #task-editor-preview) .attachment-document[data-markdown] a:is(:hover, :focus-visible) { color: var(--accent); text-decoration-color: currentColor; }
    .attachment-document img:not([hidden]) { display: block; max-width: 100%; height: auto; }
    .attachment-document iframe { width: 100%; min-height: min(48dvh, 640px); border: 1px solid var(--border); border-radius: 6px; background: white; }
    .attachment-code { margin-block: 12px; }
    .attachment-code > div:first-child { display: flex; gap: 8px; align-items: center; }
    .attachment-code:has(.attachment-code-actions) { position: relative; }
    .attachment-code-actions { position: absolute; top: 4px; right: 4px; }
    .attachment-code-actions > summary { display: grid; place-items: center; cursor: pointer; width: 44px; height: 44px;
      border: 1px solid var(--border); border-radius: 6px; background: var(--panel); }
    .attachment-code-actions > div { display: grid; padding: 6px; gap: 4px; border-radius: 8px;
      background: var(--panel); color: var(--ink); border: 1px solid var(--border); box-shadow: var(--shadow); }
    .attachment-code-actions + pre { min-height: 52px; padding-inline-end: 52px; border: 1px solid var(--border); }
    .attachment-code pre { margin: 4px 0; }
    .attachment-code pre code { white-space: pre; }
    [data-chart] { margin-block: 8px; }
    .attachment-document .attachment-chart-frame { display: block; min-height: 0; border: 0; background: transparent; }
    .attachment-frontmatter { display: grid; border: 1px solid var(--border); border-radius: 8px; overflow: hidden; }
    .attachment-frontmatter > div + div { border-top: 1px solid var(--border); }
    .attachment-frontmatter :is(dt, dd) { padding: 8px 10px; font-size: 14px; }
    .attachment-frontmatter dt { font-weight: 650; background: var(--selected); }
    .attachment-frontmatter > div { display: grid; grid-template-columns: 1fr 2fr; gap: 8px; }
    .attachment-frontmatter dt { color: var(--muted); }
    .attachment-frontmatter dd { margin: 0; }
    .attachment-confirm { width: min(400px, calc(100vw - 30px)); border: 1px solid var(--border); border-radius: 10px; color: var(--ink); background: var(--panel); }
    .attachment-confirm::backdrop { background: rgb(0 0 0 / 70%); }
    .attachment-danger { color: var(--danger, #ff777d); }
    @media (min-width: 900px) {
      [data-direct-attachment] .attachment-layout-grid { grid-template-columns: minmax(0, 1fr); margin-inline: auto; }
      [data-direct-attachment] .attachment-layout-grid[data-layout="balanced"] { width: 90%; }
      [data-direct-attachment] .attachment-layout-grid[data-layout="wide"] { width: 96%; }
      [data-attachment-page]:not([data-direct-attachment]) .attachment-layout-grid:has(.attachment-sidebar:not(:empty))[data-layout="balanced"] { grid-template-columns: minmax(140px, 1fr) minmax(0, 2fr); }
      [data-attachment-page]:not([data-direct-attachment]) .attachment-layout-grid:has(.attachment-sidebar:not(:empty))[data-layout="wide"] { grid-template-columns: minmax(130px, 1fr) minmax(0, 4fr); }
      .attachment-layout-grid[data-layout="full"] { grid-template-columns: minmax(0, 1fr); }
      .attachment-layout-grid[data-layout="full"] .attachment-sidebar { min-width: 0; }
      .task-result-layout:has(> #task-attachment-preview:not([hidden])) { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); gap: 12px; align-items: start; }
      .task-result-layout:has(> #task-attachment-preview:not([hidden])) #task-agent-fragment { max-height: min(75dvh, 966px); overflow: auto; }
    }
    @media (max-width: 899px) {
      .attachment-frontmatter > div { grid-template-columns: minmax(0, 1fr); gap: 0; }
      .task-agent-nav > .attachment-collection[open] { flex-basis: 100%; }
      .task-result-layout:has(> #task-attachment-preview:not([hidden])) > #task-agent-fragment { display: none; }
    }
  CSS

  SCRIPT = <<~'JS'
    window.TnextAttachmentBrowser = {
      mount({ view, panels, rawRequest, request, routeChanged, reload }) {
        const preview = document.getElementById("task-attachment-preview");
        const parking = preview.parentElement;
        const editorPreview = document.getElementById("task-editor-preview");
        const images = new Map();
        const filters = new Map();
        const openedLinks = new Set();
        const openPreviews = new Map();
        let restorePreviewSource;
        let lastPreview;
        let returnRoute;

        function attachmentPath(id, agentKey) {
          const hash = /^#agent\/([^/]+)/.exec(location.hash);
          const owner = (agentKey || (hash ? decodeURIComponent(hash[1]) : "")).split("/");
          const key = owner.length === 2 && !id.includes("/") ? owner[0] + "/" + id : id;
          return "/attachments/" + encodeURIComponent(key);
        }
        function route(hash) {
          const match = hash.match(/^#(?:agent\/([^/]+)\/)?attachment\/([^/]+)$/);
          if (!match) return null;
          try { return { key: match[1] ? decodeURIComponent(match[1]) : "", attachment: decodeURIComponent(match[2]) }; }
          catch { return null; }
        }
        function path(selection, embedded = false) {
          if (!selection.key) return "/ui/fragments/attachments/" + encodeURIComponent(selection.attachment);

          const params = new URLSearchParams({ attachment: selection.attachment });
          if (embedded) params.set("embedded", "1");
          return "/ui/fragments/agents/" + encodeURIComponent(selection.key) + "?" + params;
        }
        function showStatus(node, text) {
          if (node) node.textContent = text;
        }
        function layout(grid, value) {
          if (!["balanced", "wide", "full"].includes(value)) value = "balanced";
          grid.dataset.layout = value;
          for (const button of grid.querySelectorAll("[data-attachment-layout]")) {
            button.setAttribute("aria-pressed", String(button.dataset.attachmentLayout === value));
          }
        }
        function filter(collection, selected) {
          const rows = [...collection.querySelectorAll("[data-attachment-kind]")];
          let count = 0;
          for (const row of rows) {
            row.hidden = selected !== "all" && row.dataset.attachmentKind !== selected;
            if (!row.hidden) count++;
          }
          for (const button of collection.querySelectorAll("[data-attachment-filter]")) {
            button.setAttribute("aria-pressed", String(button.dataset.attachmentFilter === selected));
          }
          collection.querySelector("[data-filter-count]").textContent = count + " of " + rows.length + " shown";
          collection.querySelector("[data-filter-empty]").hidden = count !== 0;
          const current = collection.querySelector('a[aria-current="page"]');
          collection.querySelector("[data-filter-current]").hidden = !current?.closest("[hidden]");
        }
        function forgetImage(slot) {
          const url = images.get(slot)?.url;
          if (url) URL.revokeObjectURL(url);
          images.delete(slot);
        }
        async function loadImage(slot) {
          const image = slot.querySelector("img");
          const error = slot.querySelector("[data-image-error]");
          const state = { url: "" };
          images.set(slot, state);
          const current = () => slot.isConnected && images.get(slot) === state;
          image.hidden = error.hidden = true;
          image.removeAttribute("src");
          try {
            const response = await rawRequest(slot.dataset.attachmentImage, { accept: "image/*" });
            if (!response.ok || !response.headers.get("Content-Type")?.startsWith("image/")) throw Error();
            const blob = await response.blob();
            if (!current()) return;
            state.url = URL.createObjectURL(blob);
            image.src = state.url;
            await image.decode();
            if (current()) image.hidden = false;
          } catch {
            if (current()) error.hidden = false;
          }
        }
        function preservePreview(node, next) {
          if (images.has(node)) {
            if (node.querySelector("img").alt === next.querySelector("img")?.alt) return true;
            forgetImage(node);
          }
          if (highlightedCode.has(node)) {
            if (node.dataset.codeLanguage === next.dataset.codeLanguage && node.textContent === next.textContent) return true;
            highlightedCode.delete(node);
          }
          return node.matches?.(".attachment-code") && node.querySelector("[data-chart]") &&
            next.querySelector("[data-chart]") && node.querySelector("code").textContent === next.querySelector("code").textContent;
        }
        function decorate(scope, reloadImages = false) {
          for (const slot of images.keys()) {
            if (!slot.isConnected) forgetImage(slot);
          }
          for (const slot of scope.querySelectorAll("[data-attachment-image]")) {
            if (reloadImages) forgetImage(slot);
            if (!images.has(slot)) void loadImage(slot);
          }
          void highlightCode(scope);
          for (const collection of scope.querySelectorAll("[data-attachment-collection]")) {
            filter(collection, filters.get(collection.dataset.attachmentCollection) || "all");
          }
          const grid = scope.querySelector(".attachment-layout-grid");
          if (grid) {
            let saved;
            const key = grid.querySelector("[data-agent]")?.dataset.agent;
            try { saved = localStorage.getItem("tycho-next.attachment-layout:" + key); } catch {}
            layout(grid, saved);
          }
        }
        function openDirectLink(scope) {
          const viewer = scope.querySelector("[data-link-attachment]");
          const link = viewer?.querySelector(".attachment-document a[target='_blank']");
          if (!link) return;
          const key = viewer.dataset.agent + ":" + viewer.dataset.attachmentViewer;
          if (openedLinks.has(key)) return;
          openedLinks.add(key);
          setTimeout(() => window.open(link.href, "_blank", "noopener"), 0);
        }
        function closePreview(restore = false) {
          const destination = restore ? returnRoute : "";
          returnRoute = null;
          forgetPreview(preview);
          preview.replaceChildren();
          preview.hidden = true;
          parking.append(preview);
          panels.closePeer("attachment");
          decorate(preview);
          if (restore) restorePreviewSource?.();
          restorePreviewSource = null;
          if (destination) routeChanged(destination);
          return Boolean(destination);
        }
        function resetPreview(selection) {
          closePreview();
          if (!selection || selection.key !== lastPreview?.selection.key) lastPreview = null;
          if (selection?.attachment) lastPreview = { ...lastPreview, selection };
        }
        function showRoute(selection) {
          if (returnRoute && openPreviews.has(preview)) return;
          returnRoute = lastPreview?.sourceHash || "#agent/" + encodeURIComponent(selection.key);
          void openPreview(selection, lastPreview?.trigger);
        }
        const agentFiles = () => view.querySelectorAll("[data-agent-extra-controls] [data-saved-file]");
        function reopenPreview(trigger) {
          if (openPreviews.has(preview)) return panels.showPeer("attachment", preview, lastPreview?.source);
          const files = Array.from(agentFiles(), link => route(link.hash)).filter(Boolean);
          const last = lastPreview?.selection;
          const selection = files.find(item => item.key === last?.key && item.attachment === last.attachment) || files[0];
          if (!selection) return false;
          void openPreview(selection, trigger);
          return true;
        }
        function closeEditorPreview() {
          if (editorPreview.open) editorPreview.close();
        }
        editorPreview.addEventListener("close", () => {
          if (editorPreview.open) return;
          forgetPreview(editorPreview);
          editorPreview.replaceChildren();
          decorate(editorPreview);
        });
        function forgetPreview(target) {
          openPreviews.get(target)?.request?.abort();
          openPreviews.delete(target);
        }
        function openPreview(selection, trigger, target = preview) {
          forgetPreview(target);
          openPreviews.set(target, { selection, focusOnLoad: Boolean(trigger) });
          const editor = target === editorPreview;
          if (!editor) {
            if (trigger) {
              const row = trigger.closest(".attachment-row");
              const pane = row?.closest(".task-conversation-scroll, [data-panel-scroll]");
              const top = row?.getBoundingClientRect().top;
              restorePreviewSource = () => {
                trigger.focus({ preventScroll: true });
                if (pane && row.getClientRects().length) pane.scrollTop += row.getBoundingClientRect().top - top;
              };
              const source = trigger.closest("[data-agent-pane]")?.dataset.agentPane;
              lastPreview = { selection, source, trigger, sourceHash: returnRoute || location.hash };
            }
            panels.showPeer("attachment", preview, lastPreview?.source);
          }
          target.hidden = false;
          const status = document.createElement("p");
          status.setAttribute("role", "status");
          status.textContent = "Loading attachment…";
          target.replaceChildren(status);
          if (editor && !target.open) target.showModal();
          return readPreview(target);
        }
        async function readPreview(target, reloadImages = false) {
          const state = openPreviews.get(target);
          const editor = target === editorPreview;
          if (!state || (editor && !target.open)) return;
          state.request?.abort();
          const controller = new AbortController();
          state.request = controller;
          state.reloadImages ||= reloadImages;
          const current = () => openPreviews.get(target) === state && state.request === controller &&
            (!editor || target.open);
          try {
            const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(15000)]);
            const html = await request(path(state.selection, true), { accept: "text/html", signal });
            if (!current()) return;
            const template = document.createElement("template");
            template.innerHTML = html;
            const scopedRoute = !editor && returnRoute;
            if (scopedRoute) template.content.querySelector("[data-open-attachment]")?.remove();
            refreshChildren(target, template.content, preservePreview);
            if (scopedRoute) openDirectLink(target);
            decorate(target, state.reloadImages);
            state.reloadImages = false;
            if (!editor) panels.syncLayout();
            if (state.focusOnLoad) {
              target.querySelector(".attachment-document")?.focus({ preventScroll: true });
              state.focusOnLoad = false;
            }
          } catch (error) {
            if (!current()) return;
            const viewer = target.querySelector("[data-attachment-viewer]");
            if (viewer && error.status !== 404) {
              if (state.reloadImages) showStatus(viewer.querySelector("[data-attachment-message]"), error.message);
              return;
            }
            const status = document.createElement("p");
            status.setAttribute("role", "status");
            status.textContent = error.message;
            const close = document.createElement("button");
            close.type = "button";
            close.dataset.closePreview = "";
            close.textContent = "Close preview";
            target.replaceChildren(status, close);
            if (state.focusOnLoad) close.focus({ preventScroll: true });
            decorate(target);
          } finally {
            if (current()) state.request = null;
          }
        }
        function refreshPreviews() {
          return Promise.all([...openPreviews.keys()].map(target => readPreview(target)));
        }
        async function download(button) {
          const agentKey = button.closest("[data-agent-key]")?.dataset.agentKey ||
            button.closest("[data-attachment-viewer]")?.dataset.agent;
          const response = await rawRequest(attachmentPath(button.dataset.attachmentDownload, agentKey) + "/blob", { accept: "*/*" });
          if (!response.ok) throw Error("File download unavailable.");
          const url = URL.createObjectURL(await response.blob());
          const anchor = document.createElement("a");
          anchor.href = url;
          anchor.download = button.dataset.filename;
          anchor.click();
          setTimeout(() => URL.revokeObjectURL(url), 1000);
        }
        async function imageClipboardBlob(viewer) {
          const path = attachmentPath(viewer.dataset.attachmentViewer, viewer.dataset.agent);
          const response = await rawRequest(path + "/blob", { accept: "image/*" });
          if (!response.ok || !response.headers.get("Content-Type")?.startsWith("image/")) throw Error();
          const blob = await response.blob();
          if (blob.type === "image/png") return blob;

          const url = URL.createObjectURL(blob);
          try {
            const image = new Image();
            image.src = url;
            await image.decode();
            const canvas = document.createElement("canvas");
            canvas.width = image.naturalWidth;
            canvas.height = image.naturalHeight;
            canvas.getContext("2d").drawImage(image, 0, 0);
            const png = await new Promise(resolve => canvas.toBlob(resolve, "image/png"));
            if (!png) throw Error();
            return png;
          } finally {
            URL.revokeObjectURL(url);
          }
        }
        async function copyImage(viewer, status, control) {
          if (!navigator.clipboard?.write || typeof ClipboardItem !== "function") {
            showStatus(status, "Image copy is unavailable in this browser.");
            return;
          }
          showStatus(status, "");
          try {
            // Start the clipboard write during the click, before the protected fetch completes.
            const png = imageClipboardBlob(viewer);
            const write = navigator.clipboard.write([new ClipboardItem({ "image/png": png })]);
            await Promise.all([png, write]);
            confirmCopy(control, "Copied image to clipboard.");
          } catch {
            showStatus(status, "Could not copy image.");
          }
        }
        async function remove(control, viewer) {
          const dialog = view.querySelector(".attachment-confirm");
          if (dialog.open) return;
          const disclosure = control.closest("details");
          const trigger = disclosure.querySelector("summary");
          const collection = control.closest("[data-attachment-collection]");
          const id = control.dataset.removeFile || viewer.dataset.attachmentViewer;
          const key = collection?.dataset.attachmentCollection || viewer.dataset.agent;
          const title = collection ? control.closest(".attachment-row").querySelector(".attachment-copy a").textContent :
            viewer.getAttribute("aria-label");
          const source = location.hash;
          disclosure.open = false;
          trigger.focus({ preventScroll: true });
          dialog.querySelector("h3").textContent = "Delete " + title + "?";
          dialog.returnValue = "cancel";
          dialog.showModal();
          await new Promise(resolve => dialog.addEventListener("close", resolve, { once: true }));
          if (trigger.isConnected) trigger.focus({ preventScroll: true });
          if (dialog.returnValue !== "delete" || !control.isConnected || source !== location.hash) return;
          await request(attachmentPath(id, key), { method: "DELETE" });
          if (source !== location.hash) return;
          if (collection) {
            if (route(source)?.attachment === id) return routeChanged("#agent/" + encodeURIComponent(key));
            if (openPreviews.get(preview)?.selection.attachment === id) closePreview(true);
            await reload();
            return;
          }
          if (!viewer.isConnected) return;
          if (viewer.dataset.embedded === "true") {
            if (editorPreview.contains(viewer)) closeEditorPreview();
            else closePreview(true);
            reload();
          } else {
            routeChanged("#agent/" + encodeURIComponent(viewer.dataset.agent));
          }
        }
        function toggleChart(control) {
          const code = control.closest(".attachment-code");
          const chart = code.querySelector("[data-chart]");
          const pre = code.querySelector("pre");
          const show = chart.hidden;
          chart.hidden = !show;
          control.textContent = show ? "Show code" : "Preview chart";
          control.setAttribute("aria-expanded", String(show));
          pre.hidden = false;
          chart.replaceChildren();
          if (!show) return;

          const label = document.createElement("p");
          label.setAttribute("role", "status");
          label.textContent = "Rendering chart…";
          const frame = document.createElement("iframe");
          frame.className = "attachment-chart-frame";
          frame.title = "Mermaid chart";
          frame.setAttribute("sandbox", "allow-scripts");
          frame.referrerPolicy = "no-referrer";
          frame.style.height = "0";
          const version = document.querySelector('script[src^="/ui-helpers.js"]')?.src.split("?")[1] || "";
          frame.src = "/ui-mermaid-frame?" + version;
          const listener = new AbortController();
          const fallback = () => {
            listener.abort();
            if (!frame.isConnected) return;
            frame.remove();
            pre.hidden = false;
            label.textContent = "Chart preview is unavailable. The Mermaid source is shown below.";
          };
          const timer = setTimeout(fallback, 15000);
          window.addEventListener("message", event => {
            if (!frame.isConnected) {
              clearTimeout(timer);
              listener.abort();
              return;
            }
            if (event.source !== frame.contentWindow) return;
            if (event.data?.type === "mermaid-failed") {
              clearTimeout(timer);
              fallback();
            } else if (event.data?.type === "mermaid-rendered" && Number.isFinite(event.data.height)) {
              clearTimeout(timer);
              listener.abort();
              pre.hidden = true;
              label.textContent = "";
              frame.style.height = Math.min(Math.max(0, event.data.height), 6000) + "px";
            }
          }, { signal: listener.signal });
          frame.addEventListener("load", () => frame.contentWindow.postMessage({
            type: "mermaid-source", source: pre.querySelector("code").textContent,
            light: document.documentElement.dataset.appearance === "light",
          }, "*"), { once: true });
          chart.append(label, frame);
        }

        view.addEventListener("click", async event => {
          const control = event.target.closest("a, button");
          if (!control) return;
          const data = control.dataset;
          const viewer = control.closest("[data-attachment-viewer]");
          const status = viewer?.querySelector("[data-attachment-message]");
          try {
            if (control.closest(".attachment-code-actions")) {
              const menu = control.closest("details");
              menu.open = false;
              menu.querySelector("summary").focus({ preventScroll: true });
            }
            const inEditor = control.closest("#task-editor [data-attachment-collection]");
            const link = "focusAttachmentPreview" in data ? control.parentElement.querySelector("[data-preview-attachment]") : control;
            const editorLink = inEditor && link?.getAttribute("href")?.startsWith("#");
            if ((link?.dataset.previewAttachment || editorLink) && !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey && !event.defaultPrevented) {
              const selection = route(link.hash);
              if (!selection) return;
              event.preventDefault();
              const menu = control.closest(".attachment-summary-menu, .attachment-collection");
              const trigger = menu?.querySelector("summary") || control;
              if (menu) menu.open = false;
              if (inEditor) {
                trigger.focus({ preventScroll: true });
                await openPreview(selection, trigger, editorPreview);
              } else await openPreview(selection, trigger);
            } else if ("closePreview" in data) {
              if (editorPreview.contains(control)) closeEditorPreview();
              else closePreview(true);
            } else if (data.attachmentFilter) {
              const collection = control.closest("[data-attachment-collection]");
              filters.set(collection.dataset.attachmentCollection, data.attachmentFilter);
              filter(collection, data.attachmentFilter);
            } else if (data.attachmentLayout) {
              const grid = control.closest(".attachment-layout-grid");
              const key = grid.querySelector("[data-agent]").dataset.agent;
              layout(grid, data.attachmentLayout);
              try { localStorage.setItem("tycho-next.attachment-layout:" + key, data.attachmentLayout); } catch {}
              control.closest("details").open = false;
              grid.querySelector(".attachment-layout summary").focus();
            } else if (data.attachmentDownload) {
              await download(control);
            } else if ("refreshAttachment" in data) {
              if (viewer.dataset.embedded === "true") {
                await readPreview(editorPreview.contains(viewer) ? editorPreview : preview, true);
              } else {
                await reload();
              }
            } else if ("deleteAttachment" in data || data.removeFile) {
              await remove(control, viewer);
            } else if ("copyImage" in data) {
              await copyImage(viewer, status, control);
            } else if ("copyTarget" in data || "copyContent" in data || "copyCode" in data) {
              const value = "copyCode" in data ? control.closest(".attachment-code").querySelector("code").textContent :
                "copyContent" in data ? viewer.querySelector("[data-copy-source]").textContent :
                  viewer.querySelector("[data-attachment-target]").textContent;
              await navigator.clipboard.writeText(value);
              if ("copyTarget" in data && viewer.matches('[data-embedded="true"][data-link-attachment]')) {
                const menu = control.closest(".attachment-actions");
                menu.open = false;
                if (menu.contains(document.activeElement)) menu.querySelector("summary").focus({ preventScroll: true });
              }
              showStatus(status, "");
              confirmCopy(control.closest(".attachment-actions")?.querySelector("summary") || control);
            } else if ("chartToggle" in data) {
              toggleChart(control);
            } else if ("documentAnchor" in data) {
              event.preventDefault();
              document.getElementById(control.hash.slice(1))?.scrollIntoView({ block: "start" });
            }
          } catch (error) {
            if (status) showStatus(status, error.message);
            else {
              const notice = document.getElementById("task-attachment-status");
              showStatus(notice, error.message);
            }
          }
        });
        panels.register("attachment", {
          canOpen: () => Boolean(lastPreview?.selection) && agentFiles().length > 0,
          open: reopenPreview, close: () => closePreview(true)
        });
        return { route, path, decorate, openDirectLink, closeEditorPreview, resetPreview, showRoute, preservePreview, refreshPreviews };
      }
    };
  JS
end
