# frozen_string_literal: true

module TnextNotificationTrace
  SCRIPT = <<~'JS'
    (() => {
      const page = typeof document !== "undefined";
      const events = new Set([
        "click.received", "clients.matched", "client.selected", "navigate.started", "navigate.resolved",
        "navigate.rejected", "focus.resolved", "focus.rejected", "window.opened", "window.rejected",
        "page.boot", "page.error", "app.started", "route.parsed", "request.completed", "request.failed",
        "notification.loaded", "conversation.loaded", "view.rendered"
      ]);
      const labels = {
        target_state: ["active", "archived", "archived_missing", "missing"],
        request: ["notification", "conversation"],
        view: ["notification", "conversation", "loading", "empty", "unavailable"]
      };
      const idFormat = /^debug:[a-f0-9-]{36}$/;
      const ttl = 86400000;
      let pending = Promise.resolve();
      let storage = "available";

      function recordId(url) {
        try {
          const decoded = new URL(url, location.origin);
          if (decoded.origin !== location.origin || !decoded.hash.startsWith("#notification/")) return null;
          const id = decodeURIComponent(decoded.hash.slice(14));
          return idFormat.test(id) ? id : null;
        } catch { return null; }
      }

      function sanitize(name, fields, source, at) {
        const result = { name, source, at };
        for (const key of ["same_origin", "visible"]) {
          if (typeof fields[key] === "boolean") result[key] = fields[key];
        }
        for (const key of ["count", "status"]) {
          if (Number.isInteger(fields[key]) && fields[key] >= 0) result[key] = Math.min(fields[key], 1000000);
        }
        for (const [key, values] of Object.entries(labels)) {
          if (values.includes(fields[key])) result[key] = fields[key];
        }
        return result;
      }

      function transact(change) {
        return new Promise(resolve => {
          let db, tx, result;
          const finish = (failed = false) => {
            clearTimeout(limit);
            db?.close();
            if (failed) storage = "unavailable";
            resolve(failed ? null : result);
          };
          const limit = setTimeout(() => {
            try { tx?.abort(); } catch {}
            finish(true);
          }, 500);
          try {
            const opening = indexedDB.open("tycho-notification-trace", 1);
            opening.onupgradeneeded = () => opening.result.createObjectStore("trace");
            opening.onerror = opening.onblocked = () => finish(true);
            opening.onsuccess = () => {
              db = opening.result;
              if (storage === "unavailable") { db.close(); return; }
              tx = db.transaction("trace", "readwrite");
              const store = tx.objectStore("trace");
              const get = store.get("current");
              get.onsuccess = () => {
                const state = get.result;
                const current = idFormat.test(state?.record_id) && Array.isArray(state.events) &&
                  state.started_at > Date.now() - ttl ? state : null;
                result = change(current);
                if (result) store.put(result, "current");
                else store.delete("current");
              };
              tx.oncomplete = () => finish();
              tx.onerror = tx.onabort = () => finish(true);
            };
          } catch { finish(true); }
        });
      }

      function update(change) {
        pending = pending.then(() => storage === "available" ? transact(change) : null).catch(() => null);
        return pending;
      }

      const init = id => ({ schema: 1, record_id: id, started_at: Date.now(), events: [] });
      const trace = {
        recordId,
        begin(id) { return idFormat.test(id) ? update(() => init(id)) : Promise.resolve(); },
        pageOpened(id) {
          return update(state => {
            if (!id) return state;
            const current = state?.record_id === id ? state : init(id);
            if (!current.events.some(event => event.name === "page.boot")) {
              current.events.push(sanitize("page.boot", {}, "page", Date.now()));
            }
            return current;
          });
        },
        record(name, fields = {}, id = null) {
          if (!events.has(name)) return Promise.resolve();
          return update(state => {
            if (!state || (id && id !== state.record_id)) return state;
            state.events.push(sanitize(name, fields, page ? "page" : "worker", Date.now()));
            if (state.events.length > 64) state.events.splice(16, state.events.length - 64);
            return state;
          });
        },
        clear() { return update(() => null); },
        async snapshot() {
          const current = await update(state => state);
          const safe = (current?.events || []).filter(event => events.has(event.name)).map(event =>
            sanitize(event.name, event, event.source === "worker" ? "worker" : "page",
              Number.isFinite(event.at) ? event.at : 0));
          const clicked = safe.some(event => event.name === "click.received");
          const opened = safe.some(event => event.name === "page.boot");
          return { schema: 1, storage, record_id: current?.record_id || null,
            coverage: clicked ? opened ? "joined-click-and-page" : "worker-only"
              : opened ? "page-only" : "no-click-observed", events: safe };
        }
      };
      globalThis.TychoNotificationTrace = trace;
      const initialId = page && recordId(location.href);
      if (initialId) {
        void trace.pageOpened(initialId);
        addEventListener("error", () => void trace.record("page.error", {}, initialId));
      }
    })();
  JS
end
