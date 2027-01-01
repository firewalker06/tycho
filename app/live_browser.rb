# frozen_string_literal: true

module TnextLiveBrowser
  PULL_INDICATOR = '<div id="pull-refresh" role="status" hidden>Refreshing…</div>'

  STYLE = <<~CSS
    #pull-refresh { position: fixed; z-index: 5; top: calc(var(--top) + 12px); left: 50%;
      transform: translateX(-50%); padding: 6px 12px; border: 1px solid var(--subtle-border);
      border-radius: 20px; background: var(--panel); color: var(--ink); pointer-events: none; }
  CSS

  SCRIPT = <<~'JS'
    // Keep interactive nodes in place when their surrounding state changes.
    function refreshMarkup(root, html) {
      const template = document.createElement("template");
      template.innerHTML = html;
      refreshChildren(root, template.content);
    }

    function refreshChildren(root, source, preserve) {
      const focus = document.activeElement;
      const key = node => node.nodeType === 1 && (
        node.id || node.dataset.refreshKey || node.dataset.liveRow || node.dataset.scheduleCommand ||
        node.getAttribute("href") || node.getAttribute("aria-label"));
      const same = (left, right) => left?.nodeName === right.nodeName && key(left) === key(right);
      const previous = Array.from(root.childNodes);
      const kept = new Set();
      let at = root.firstChild;
      for (const next of Array.from(source.childNodes)) {
        const id = key(next);
        const node = same(at, next) && (!id || !kept.has(at)) ? at
          : id && previous.find(item => !kept.has(item) && same(item, next));
        if (!node) {
          root.insertBefore(next.cloneNode(true), at);
          continue;
        }
        if (node !== at) root.insertBefore(node, at);
        kept.add(node);
        at = node.nextSibling;
        if (preserve?.(node, next)) continue;
        if (node.isEqualNode(next)) continue;
        if (node.nodeType !== 1) {
          node.nodeValue = next.nodeValue;
          continue;
        }
        for (const attr of Array.from(node.attributes)) {
          if (!next.hasAttribute(attr.name) && !(node.tagName === "DETAILS" && attr.name === "open")) {
            node.removeAttribute(attr.name);
          }
        }
        for (const attr of next.attributes) {
          if (node.getAttribute(attr.name) !== attr.value) node.setAttribute(attr.name, attr.value);
        }
        refreshChildren(node, next, preserve);
      }
      for (const node of previous) if (!kept.has(node)) node.remove();
      if (focus?.isConnected && document.activeElement !== focus) focus.focus({ preventScroll: true });
    }

    function mountLiveUpdates({ request, refresh, delay }) {
      const protocol = "tycho-streams";
      const active = () => !document.hidden && document.hasFocus();
      let enabled = false;
      let visible = false;
      let socket = null;
      let pageActive = true;
      let attempt = 0;
      let opening = false;
      let ready = false;
      let retryDelay = 500;
      let retryTimer, pollTimer, handshakeTimer, updateTimer;
      let fallbackAt = 0;
      let revision = {};
      let pending = {};
      let inPoll = false;

      function schedule() {
        clearTimeout(pollTimer);
        if (!enabled || !pageActive || !active() || inPoll) return;
        const interval = delay(ready);
        if (!interval) return;
        pollTimer = setTimeout(async () => {
          if (!active() || !enabled) return;
          inPoll = true;
          try { await refresh({ poll: true, live: ready }); }
          finally { inPoll = false; schedule(); }
        }, Math.max(interval, fallbackAt - Date.now()));
      }

      function queue(changes) {
        Object.assign(pending, changes);
        clearTimeout(updateTimer);
        updateTimer = setTimeout(() => {
          const update = pending;
          pending = {};
          if (enabled && pageActive) void refresh(update);
        }, 25);
      }

      function catchUp() {
        const now = pageActive && active();
        if (enabled && now && !visible) queue({ catchUp: true });
        visible = now;
        schedule();
      }

      function retry() {
        clearTimeout(retryTimer);
        if (!enabled || !pageActive || !navigator.onLine) return;
        retryTimer = setTimeout(connect, retryDelay);
        retryDelay = Math.min(retryDelay * 2, 15000);
      }

      function receive(event, ws) {
        if (socket !== ws || typeof event.data !== "string") return;
        const message = event.data.match(/^<turbo-stream action="tycho_state" target="tycho-live-state"><template>(.+)<\/template><\/turbo-stream>$/);
        if (!message) return;
        let update;
        try { update = JSON.parse(message[1]); } catch { return; }
        if (typeof update?.catalog !== "string" || typeof update.schedules !== "string") return;
        clearTimeout(handshakeTimer);
        const first = !ready;
        const catalog = revision.catalog !== update.catalog;
        const schedules = revision.schedules !== update.schedules;
        const archive = revision.archive !== update.archive ? update.archive : undefined;
        revision = update;
        ready = true;
        fallbackAt = 0;
        retryDelay = 500;
        schedule();
        if (first || catalog || schedules || archive !== undefined) {
          queue({ catalog: pending.catalog || catalog, schedules: pending.schedules || schedules,
            archive: archive ?? pending.archive, catchUp: pending.catchUp || first });
        }
      }

      async function connect() {
        if (!enabled || !pageActive || socket || opening || !navigator.onLine) return;
        opening = true;
        const generation = ++attempt;
        try {
          const { ticket } = await request("/live/ticket", { method: "POST" });
          if (attempt !== generation || !enabled || !pageActive) return;
          if (!/^\d{1,12}\.[0-9a-f]{64}$/.test(ticket)) throw new Error("Invalid live ticket");
          const url = new URL("/live", location.href);
          url.protocol = url.protocol === "https:" ? "wss:" : "ws:";
          const ws = new WebSocket(url, [protocol, "ticket." + ticket]);
          socket = ws;
          handshakeTimer = setTimeout(() => ws.close(), 8000);
          ws.addEventListener("message", event => receive(event, ws));
          ws.addEventListener("close", () => {
            if (socket !== ws) return;
            socket = null;
            clearTimeout(handshakeTimer);
            // A failed reconnect must leave the pending HTTP poll in place.
            if (ready) {
              fallbackAt = Date.now() + 8000;
              ready = false;
              schedule();
            }
            retry();
          });
        } catch (error) {
          if (attempt === generation && error.status !== 401) retry();
        } finally {
          if (attempt === generation) opening = false;
        }
      }

      function disconnect() {
        attempt++;
        opening = ready = false;
        for (const timer of [retryTimer, pollTimer, handshakeTimer, updateTimer]) clearTimeout(timer);
        pending = {};
        const ws = socket;
        socket = null;
        ws?.close();
      }

      addEventListener("focus", catchUp);
      addEventListener("blur", catchUp);
      document.addEventListener("visibilitychange", catchUp);
      addEventListener("online", () => { void connect(); catchUp(); });
      addEventListener("pagehide", () => { pageActive = visible = false; disconnect(); });
      addEventListener("pageshow", () => { pageActive = true; void connect(); catchUp(); });
      addEventListener("hashchange", () => setTimeout(schedule, 0));
      return {
        start() {
          enabled = true;
          visible = pageActive && active();
          fallbackAt = 0;
          void connect();
          schedule();
        },
        stop() {
          enabled = false;
          revision = {};
          disconnect();
        },
        reschedule: schedule,
        manual: () => refresh({ force: true, catalog: true, schedules: true })
      };
    }

    function mountPullRefresh(refresh) {
      const indicator = document.getElementById("pull-refresh");
      const scroller = document.scrollingElement;
      const atTop = () => scroller.scrollTop <= 0 && !["hidden", "clip"].includes(getComputedStyle(scroller).overflowY);
      let start, pulled, running = false;
      function reset() { start = null; pulled = 0; if (!running) indicator.hidden = true; }
      addEventListener("touchstart", event => {
        if (running) return;
        reset();
        const nested = event.composedPath().some(node => node instanceof Element &&
          node !== scroller && node !== document.body &&
          (node.id === "task-conversation" || ["auto", "scroll"].includes(getComputedStyle(node).overflowY)));
        if (!nested && event.touches.length === 1 && atTop()) start = event.touches[0];
      }, { passive: true });
      addEventListener("touchmove", event => {
        if (!start) return;
        const touch = event.touches[0];
        const delta = touch.clientY - start.clientY;
        if (!atTop() || event.touches.length !== 1 || delta < 0 || Math.abs(touch.clientX - start.clientX) > delta) return reset();
        pulled = delta;
        indicator.hidden = pulled < 16;
      }, { passive: true });
      addEventListener("touchend", async () => {
        if (!start || pulled < 70 || !atTop()) return reset();
        running = true;
        reset();
        try { await refresh(); }
        finally { running = false; reset(); }
      }, { passive: true });
      addEventListener("touchcancel", reset, { passive: true });
    }
  JS
end
