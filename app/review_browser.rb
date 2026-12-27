# frozen_string_literal: true

require_relative "review_queue_browser"

module TnextReviewBrowser
  def self.shell(layout = "")
    <<~HTML
      <div id="agent-review-parking">
        <section id="agent-review" aria-label="Pull request review" hidden>
          <div class="review-panel-header" data-review-panel-header hidden>
            <h2 data-review-panel-title>Review</h2>
            #{layout}
            <button type="button" data-review-close>Close Review</button>
          </div>
          <div data-review-body></div>
        </section>
      </div>
    HTML
  end

  MANAGEMENT_STYLE = <<~CSS
    html:not([data-github-review]) [data-review-menu],
    html:not([data-github-review]) [data-review-only-menu] { display: none !important; }
    #agent-review { min-width: 0; }
    #agent-review-parking:has(> #agent-review[hidden]), #agent-review-parking:empty { display: none; }
    .review-panel-header { display: flex; align-items: center; flex-wrap: wrap; gap: 6px; margin-bottom: 8px; }
    .review-panel-header h2 { margin: 0 auto 0 0; }
    .review-content { display: grid; grid-template-columns: minmax(0, 1fr); gap: 4px; min-width: 0; margin-inline: auto; max-width: 1100px; }
    .review-add, section.review-card { background: var(--panel); border: 1px solid var(--border); border-radius: 12px; padding: 12px; }
    .review-manage summary, .review-card summary { cursor: pointer; padding: 10px; min-height: 44px; overflow-wrap: anywhere; }
    .review-card summary h2 { display: inline; font: inherit; font-weight: 650; }
    .review-card summary span { margin-inline-start: 8px; font-size: 13px; color: var(--muted); }
    .review-card[open], .review-manage[open] { padding-bottom: 12px; }
    .review-manage > :not(summary) { margin-top: 12px; }
    .review-manage nav { display: grid; gap: 6px; }
    .review-manage nav a { display: grid; gap: 3px; border-radius: 8px; padding: 8px; overflow-wrap: anywhere; }
    #agent-review .review-manage nav a[aria-current] { color: var(--ink); background: var(--selected); }
    .review-toolbar, .review-add { display: flex; align-items: center; flex-wrap: wrap; gap: 8px; }
    .review-toolbar a { padding: 6px; }
    .review-snapshot, .review-card { overflow-wrap: anywhere; min-width: 0; }
    .review-snapshot { font-size: 13px; color: var(--muted); margin: 4px 10px 12px; }
    .review-empty { margin-block: 12px; }
    [data-review-workspace-error] { overflow-wrap: anywhere; }
    .review-add label { flex: 1 1 260px; display: grid; min-width: 0; gap: 4px; }
    .review-add input[type=url] { width: 100%; padding: 8px; color: var(--ink); background: var(--panel); border: 1px solid var(--border); border-radius: 6px; }
    [data-review-feedback]:empty, .review-detail:empty { display: none; }
  CSS
  STYLE = MANAGEMENT_STYLE + TnextReviewQueueBrowser::STYLE

  ROUTES = <<~'JS'
    function matchReviewRoute(value) {
      const parts = value.match(/^#agent\/([a-zA-Z0-9_-]+)\/pr-diffs(?:\/([^/?#]+))?(?:\?(.*))?$/);
      return parts && { key: parts[1], id: parts[2], query: new URLSearchParams(parts[3]) };
    }

    function workspaceReviewRoute(value) {
      const selected = matchReviewRoute(value);
      return selected && !selected.query.has("file") ? selected : null;
    }

  JS

  SCRIPT = TnextReviewQueueBrowser::SCRIPT + <<~'JS'
    window.TnextReviewBrowser = function ({ request, heading, subtitle, mount, stageContext, focusDraft, panels }) {
      const content = mount.querySelector("[data-review-body]");
      const peerHeader = mount.querySelector("[data-review-panel-header]");
      const parking = mount.parentElement;
      let peer;
      let route, generation = 0;
      let fragmentLoad = 0;
      let busy = false, focusTarget = "";
      const diffRefreshes = new Map();
      const queue = window.TnextReviewQueue({ request, mount, chooseFile, stageContext });
      const segment = encodeURIComponent;
      const endpoint = selected => "/agents/" + segment(selected.key) + "/pull-requests";
      const hash = (key, id) => "#agent/" + segment(key) + "/pr-diffs" + (id ? "/" + segment(id) : "");

      function message(el, title, detail, retry) {
        el.replaceChildren();
        const panel = document.createElement("div");
        panel.className = "empty-panel";
        panel.setAttribute("role", retry ? "alert" : "status");
        const label = document.createElement("strong");
        label.textContent = title;
        panel.append(label);
        if (detail) {
          const copy = document.createElement("p");
          copy.textContent = detail;
          panel.append(copy);
        }
        if (retry) {
          const button = document.createElement("button");
          button.type = "button";
          button.textContent = "Retry";
          button.addEventListener("click", retry, { once: true });
          panel.append(button);
        }
        el.append(panel);
      }

      function showRefreshError(selected, failedKey) {
        if (!selected) return;
        const id = content.querySelector("[data-review-remove]")?.dataset.reviewRemove;
        if (!id) return;
        const key = hash(selected.key, id);
        if (failedKey && key !== failedKey) return;
        const failure = diffRefreshes.get(key);
        if (!failure?.error) return;
        message(content.querySelector("[data-review-feedback]"), "Review request failed", failure.error,
          () => change(failure.path, "POST", null, "Loading PR diff"));
      }

      async function load(selected, version, keepOpen = false) {
        const loading = ++fragmentLoad;
        const query = new URLSearchParams(selected.query);
        if (selected.id) query.set("pr", selected.id);
        if (!query.has("file")) {
          const file = selected.file || queue.preferredFile(selected.key, selected.id);
          if (file) query.set("review_file", file);
        }
        try {
          const html = await request("/ui/fragments/agents/" + segment(selected.key) + "/review?" + query, { accept: "text/html" });
          if (generation !== version || fragmentLoad !== loading) return;
          const managementOpen = content.querySelector(".review-manage")?.open ?? keepOpen;
          const expandedPR = content.querySelector("[data-review-details][open]")?.dataset.reviewDetails;
          const editorPosition = queue.editorFocus();
          content.innerHTML = html;
          queue.attach(selected.key);
          const management = content.querySelector(".review-manage");
          if (management) management.open = managementOpen;
          const details = content.querySelector("[data-review-details]");
          if (details && expandedPR === details.dataset.reviewDetails) details.open = true;
          if (focusTarget) {
            const requested = mount.querySelector(focusTarget);
            const target = requested?.getClientRects().length ? requested :
              mount.querySelector("[data-review-file][aria-current]");
            target?.focus({ preventScroll: !target.matches("textarea, [data-review-unconfirmed]") });
            focusTarget = "";
          } else queue.restoreEditorFocus(editorPosition);
          showRefreshError(selected);
          title(selected);
          if (peer) panels.syncLayout();
          if (query.has("side") || query.has("line")) {
            const unavailable = content.querySelector(".review-empty");
            if (unavailable) {
              unavailable.tabIndex = -1;
              unavailable.focus();
            }
          }
        } catch (error) {
          if (generation !== version || fragmentLoad !== loading) return;
          message(content, "Pull requests unavailable", error.message, () => load(selected, version, keepOpen));
        }
      }

      function title(selected) {
        const full = selected.query.has("file");
        if (peer || mount.parentElement !== parking) {
          peerHeader.querySelector("[data-review-panel-title]").textContent = full ? "Full diff" : "Review";
          return;
        }
        const detail = content.querySelector("[data-review-content]");
        if (!detail) return;
        heading.textContent = full ? "Full diff" : detail.dataset.title;
        subtitle.textContent = selected.query.get("file") || detail.dataset.subtitle + " / Review";
      }

      function reset() {
        generation++;
        route = null;
        busy = false;
        queue.clear();
        focusTarget = "";
        content.replaceChildren();
      }

      function showRoute(value) {
        if (route?.value === value) {
          title(route);
          return;
        }
        const selected = matchReviewRoute(value);
        const keepOpen = route?.key === selected.key && content.querySelector(".review-manage")?.open;
        route = { ...selected, value };
        busy = false;
        queue.clear();
        message(content, selected.query.has("file") ? "Loading diff" : "Loading pull requests");
        title(route);
        void load(route, ++generation, keepOpen);
      }

      function show(ready) {
        if (peer) {
          if (ready && location.hash === peer.origin) return true;
          closePeer(false);
        }
        const value = ready && matchReviewRoute(location.hash) ? location.hash : "";
        if (!workspaceReviewRoute(value)) {
          if (mount.parentElement !== parking) {
            panels.closePeer("review");
            parking.append(mount);
          }
          peerHeader.hidden = true;
        }
        mount.hidden = !value || Boolean(workspaceReviewRoute(value) && mount.parentElement === parking);
        if (value) showRoute(value);
        else if (route) reset();
        return Boolean(value);
      }

      function sourceKind(trigger) {
        const source = trigger?.closest("[data-agent-pane]")?.dataset.agentPane;
        if (source && source !== "review") return source;
        let active;
        for (const pane of document.querySelectorAll("#task-agent-view [data-agent-pane]:not([hidden])")) {
          if (pane.dataset.agentPane === "review") continue;
          if (!active || Number(pane.style.gridColumn) > Number(active.style.gridColumn)) active = pane;
        }
        return active?.dataset.agentPane;
      }

      function openPeer(value, trigger) {
        const selected = matchReviewRoute(value);
        const origin = location.hash;
        if (!selected || !origin.match(/^#agent\/[^/]+(?:\/summary(?:\/[^/]+)?)?$/) ||
            origin.split("/")[1] !== selected.key || !document.documentElement.hasAttribute("data-github-review")) return false;
        const source = peer?.source || sourceKind(trigger);
        if (!panels.showPeer("review", mount, source)) return false;
        peer = { origin, source };
        peerHeader.hidden = false;
        showRoute(value);
        return true;
      }

      function closePeer(restore = true) {
        if (!peer) return;
        peer = null;
        panels.closePeer("review");
        mount.hidden = peerHeader.hidden = true;
        parking.append(mount);
        reset();
        if (restore) {
          document.querySelector('[data-agent-panel-controls] [data-panel-toggle="review"]')?.focus({ preventScroll: true });
        }
      }

      function navigate(value) {
        if (peer) showRoute(value);
        else location.hash = value;
      }

      if (panels) {
        panels.register("review", {
          mountDirect(port) {
            if (!port || !workspaceReviewRoute(location.hash)) return;
            if (mount.parentElement !== port) port.append(mount);
            mount.hidden = false;
            peerHeader.hidden = false;
            if (route) title(route);
          },
          open: () => Boolean(workspaceReviewRoute(location.hash)) || openPeer(route?.value || hash(location.hash.split("/")[1]), document.activeElement),
          close: closePeer
        });
        document.addEventListener("click", event => {
          const trigger = event.target.closest("[data-review-menu]");
          if (!trigger || event.defaultPrevented || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
          if (openPeer(trigger.hash, trigger)) {
            event.preventDefault();
            trigger.closest("details")?.removeAttribute("open");
          }
        });
      }

      function chooseFile(file, focus) {
        if (!route || busy) return;
        focusTarget = focus;
        if (route.query.has("file")) {
          const next = new URLSearchParams(route.query);
          next.set("file", file);
          next.delete("side");
          next.delete("line");
          navigate(hash(route.key, route.id) + "?" + next);
          return;
        }
        route.file = file;
        queue.clear();
        void load(route, ++generation, mount.querySelector(".review-manage")?.open);
      }

      async function change(path, method, body, label, destination) {
        if (busy || !route) return;
        const selected = route, version = generation;
        const feedback = mount.querySelector("[data-review-feedback]");
        if (!feedback) return;
        const diffId = path !== "/metadata/refresh" && path.match(/^\/([^/]+)\/refresh$/)?.[1];
        const diffKey = diffId && hash(selected.key, diffId);
        const attempt = { path };
        if (diffKey) diffRefreshes.set(diffKey, attempt);
        const reopen = mount.querySelector(".review-manage")?.open;
        busy = true;
        const controls = Array.from(mount.querySelectorAll("button:not(:disabled)"));
        controls.forEach(button => { button.disabled = true; });
        message(feedback, label);
        try {
          const options = { method, signal: AbortSignal.timeout(90000) };
          if (body !== null) options.body = JSON.stringify(body);
          const result = await request(endpoint(selected) + path, options);
          if (diffKey) {
            if (diffRefreshes.get(diffKey) !== attempt) return;
            diffRefreshes.delete(diffKey);
            if (version !== generation) {
              const id = route?.id || content.querySelector("[data-review-remove]")?.dataset.reviewRemove;
              if (route && id && hash(route.key, id) === diffKey && !busy) {
                await load(route, generation, reopen);
              }
              return;
            }
          }
          if (method === "DELETE" && result.removed) diffRefreshes.delete(hash(selected.key, result.pull_request_id));
          if (version !== generation) return;
          const next = destination?.(result);
          if (next && next !== selected.value) {
            navigate(next);
            return;
          }
          await load(selected, version, reopen);
          if (version !== generation) return;
          const failed = result.failed || [];
          if (failed.length) {
            const field = mount.querySelector("[data-review-feedback]");
            message(field, "Refresh failed", failed.map(item => item.repository + "#" + item.number + " · " + item.error).join(" / "),
              () => change(path, method, body, label, destination));
          }
        } catch (error) {
          if (diffKey) {
            if (diffRefreshes.get(diffKey) === attempt) {
              attempt.error = error.message;
              if (!busy || version === generation) showRefreshError(route, diffKey);
            }
            return;
          }
          if (version !== generation) return;
          const retry = async () => {
            if (error.status === 409 && body?.catalog_revision !== undefined) {
              try {
                const data = await request(endpoint(selected));
                if (version !== generation) return;
                body.catalog_revision = data.catalog_revision;
              } catch {
                if (version === generation) await load(selected, version, reopen);
                return;
              }
            }
            if (version === generation) void change(path, method, body, label, destination);
          };
          message(feedback, "Review request failed", error.message, retry);
        } finally {
          if (version === generation) {
            busy = false;
            controls.forEach(button => { button.disabled = false; });
          }
        }
      }

      mount.addEventListener("submit", event => {
        const form = event.target.closest("[data-review-add]");
        if (!form) return;
        event.preventDefault();
        const values = new FormData(form);
        const body = { url: values.get("url"), catalog_revision: Number(values.get("catalog_revision")) };
        void change("", "POST", body, "Attaching PR…", result => hash(route.key, result.pull_request_id));
      });

      mount.addEventListener("click", event => {
        if (event.target.closest("[data-review-close]")) {
          if (peer) closePeer();
          else if (route) location.hash = "#agent/" + segment(route.key);
          return;
        }
        if (event.target.closest("[data-review-open-draft]") && route) {
          focusDraft?.(route.key);
          closePeer(false);
          return;
        }
        if (event.target.closest("[data-review-back]")) focusTarget = "[data-review-full-link]";
        const link = event.target.closest("a[href]");
        if (link && matchReviewRoute(link.hash) && !event.defaultPrevented &&
            !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey) {
          if (link.hasAttribute("data-review-recover-draft")) {
            focusTarget = link.hasAttribute("data-review-recover-submission") ?
              "[data-review-unconfirmed]:not([hidden])" : "[data-review-editor]:not([hidden]) textarea";
          }
          if (peer) {
            event.preventDefault();
            navigate(link.hash);
            return;
          }
        }
        const button = event.target.closest("button");
        if (!button || !route || busy) return;
        if (button.hasAttribute("data-review-retry")) void load(route, generation);
        if (button.dataset.reviewAction) {
          const action = button.dataset.reviewAction;
          const label = action.endsWith("/refresh") && action !== "metadata/refresh" ? "Loading PR diff" : "Refreshing…";
          void change("/" + action, "POST", null, label);
        }
        if (button.dataset.reviewRemove && window.confirm("Remove this pull request diff from this session?")) {
          const body = { catalog_revision: Number(button.dataset.reviewRevision) };
          void change("/" + segment(button.dataset.reviewRemove), "DELETE", body, "Removing PR…", () => hash(route.key));
        }
      });
      return { show, openPeer };
    };
  JS
end
