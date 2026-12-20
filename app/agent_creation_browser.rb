# frozen_string_literal: true

module TnextAgentCreationBrowser
  VIEW = <<~HTML
    <section id="task-creation" aria-label="New agent" tabindex="-1" hidden>
      <div id="task-creation-status" role="status">
        <h2 id="task-creation-label"></h2>
        <p id="task-creation-message"></p>
      </div>
      <section id="task-creation-error" role="alert" hidden>
        <div>
          <h2>Could not create your agent</h2>
          <p id="task-creation-reason"></p>
        </div>
        <div class="task-creation-actions" role="group" aria-label="Agent creation recovery">
          <button type="button" id="task-creation-retry">Try again</button>
          <button type="button" id="task-creation-edit">Edit request</button>
          <button type="button" id="task-creation-discard">Discard</button>
        </div>
      </section>
    </section>
  HTML

  STYLE = <<~CSS
    #task-creation { width: min(100%, 36rem); margin: 16px auto; text-align: center; overflow-wrap: anywhere; }
    #task-creation h2 { font-size: 1.1rem; }
    #task-creation-status, #task-creation-error { border: 1px solid var(--border); border-radius: 12px; background: var(--panel); }
    #task-creation-status, #task-creation-error > div { padding: 16px; }
    #task-creation-error .task-creation-actions { display: flex; justify-content: flex-end; flex-wrap: wrap; gap: 8px; border-top: 1px solid var(--border); }
  CSS

  SCRIPT = <<~'JS'
    window.TnextAgentCreationBrowser = {
      mount({ request, heading, subtitle, openDraft }) {
        const byId = id => document.getElementById("task-creation" + id);
        const view = byId("");
        const status = byId("-status");
        const error = byId("-error");
        const retry = byId("-retry");
        const edit = byId("-edit");
        const discard = byId("-discard");
        const storageKey = "tycho-next.pending-agent-create";
        const hashFor = id => "#agent-create/" + encodeURIComponent(id);
        const agentHash = key => "#agent/" + encodeURIComponent(key);
        const idFor = hash => hash.match(/^#agent-create\/([^/?]+)$/)?.[1] || "";
        const active = () => entries.get(idFor(location.hash));
        const entries = new Map();
        const pending = new Set();
        const interrupted = "The connection was interrupted. Try again to find or create your agent.";
        let catalog = null;
        let rendered = "";
        let correction = null;

        try {
          const saved = JSON.parse(sessionStorage.getItem(storageKey));
          const restored = Array.isArray(saved) ? saved : saved?.client_request_id
            ? [{ id: saved.client_request_id, body: saved, from: "#agents", legacy: true }] : [];
          for (const entry of restored) {
            if (!entry?.id || (!entry.agent && entry.body?.client_request_id !== entry.id)) continue;
            if (entry.body && !entry.rejected) entry.error = interrupted;
            entries.set(entry.id, entry);
          }
        } catch {}

        function save() {
          const saved = [...entries.values()];
          const receipts = saved.filter(entry => entry.agent);
          for (const entry of receipts.slice(0, Math.max(0, receipts.length - 20))) entries.delete(entry.id);
          try { sessionStorage.setItem(storageKey, JSON.stringify([...entries.values()])); } catch {}
        }

        function show(projects) {
          catalog = projects;
          const id = idFor(location.hash);
          view.hidden = !catalog || !id;
          if (view.hidden) {
            rendered = "";
            return false;
          }
          const entry = entries.get(id);
          if (entry?.agent) {
            location.replace(agentHash(entry.agent));
            return true;
          }
          const busy = pending.has(id);
          const failed = Boolean(entry?.error) && !busy;
          const phase = busy ? "pending" : failed ? "error" : "closed";
          heading.textContent = "New agent";
          subtitle.textContent = catalog.find(item => item.key === entry?.body?.project_key)?.name || "";
          view.setAttribute("aria-busy", String(busy));
          status.hidden = failed;
          error.hidden = !failed;
          byId("-label").textContent = entry ? "Creating your agent" : "Request no longer open";
          byId("-message").textContent = entry ? "Your conversation will be ready soon." : "Check Agents for your new conversation.";
          byId("-reason").textContent = failed ? entry.error : "";
          retry.hidden = Boolean(entry?.rejected);
          edit.hidden = discard.hidden = !entry?.rejected;
          if (rendered !== id + ":" + phase) {
            rendered = id + ":" + phase;
            (failed ? (entry.rejected ? edit : retry) : view).focus({ preventScroll: true });
          }
          return true;
        }

        async function send(entry) {
          if (!entry?.body || entry.rejected || pending.has(entry.id)) return;
          pending.add(entry.id);
          show(catalog);
          try {
            const data = await request("/agents", { method: "POST", body: JSON.stringify(entry.body) });
            const agent = data?.agent;
            if (!agent?.key || agent.project_key !== entry.body.project_key) throw new Error("The create response could not be confirmed.");
            entries.set(entry.id, { id: entry.id, agent: agent.key });
          } catch (failure) {
            entry.rejected = failure.details?.creation_rejected === true;
            entry.error = failure.message || interrupted;
          } finally {
            pending.delete(entry.id);
            save();
            if (idFor(location.hash) === entry.id) show(catalog);
          }
        }

        function signature(body) {
          return JSON.stringify(Object.keys(body).filter(key => key !== "client_request_id").sort().map(key => [key, body[key]]));
        }

        function begin(body, from) {
          const existing = [...entries.values()].find(entry => entry.body && !entry.rejected && signature(entry.body) === signature(body));
          if (existing) {
            location.hash = hashFor(existing.id);
            return;
          }
          const entry = { id: body.client_request_id, body, from };
          entries.set(entry.id, entry);
          save();
          location.hash = hashFor(entry.id);
          void send(entry);
        }

        function recover(discarded) {
          const entry = active();
          if (!entry?.rejected) return;
          entries.delete(entry.id);
          save();
          correction = { from: entry.from, draft: discarded ? null : entry.body, project: entry.body.project_key };
          location.replace(entry.from);
        }

        function restoreForm(hash, scopedProject) {
          if (correction?.from === hash) {
            const { project, draft } = correction;
            correction = null;
            openDraft(project, draft);
            return true;
          }
          if (!scopedProject) return false;
          const existing = [...entries.values()].reverse().find(entry => entry.body && !entry.rejected && entry.from === hash);
          if (!existing) return false;
          location.replace(hashFor(existing.id));
          return true;
        }

        retry.addEventListener("click", () => void send(active()));
        edit.addEventListener("click", () => recover(false));
        discard.addEventListener("click", () => recover(true));
        return {
          begin, show, restoreForm,
          resumeLegacy() {
            const entry = [...entries.values()].find(item => item.legacy && !item.rejected);
            if (entry) location.hash = hashFor(entry.id);
            return Boolean(entry);
          },
          back() {
            const from = active()?.from;
            return from?.startsWith("#") ? from.replace(/\/agent\/new\/?$/, "") || "#agents" : "#agents";
          }
        };
      }
    };
  JS
end
