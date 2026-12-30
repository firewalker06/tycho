# frozen_string_literal: true

require_relative "notification_browser"

module TnextPushBrowser
  SETTINGS = <<~HTML
    <div id="settings-push-notifications">
      <div class="push-heading"><h3>Push notifications</h3><span>Browser alerts</span></div>
      <div class="push-row">
        <div class="push-notification-status">
          <span data-push-mark aria-hidden="true"></span>
          <p><strong data-push-state>Checking…</strong><span data-push-detail></span></p>
        </div>
        <div class="push-actions">
          <button type="button" data-variant="brand" data-enable-push disabled>Enable notifications</button>
          <button type="button" data-test-push hidden>Test</button>
          <button type="button" data-disable-push hidden>Disable</button>
        </div>
      </div>
      <p class="ui-alert" data-intent="warning" data-push-warning hidden></p>
      <div class="ui-alert settings-state-message" data-intent="warning" data-push-retired role="status" hidden>
        <span class="ui-alert__icon" aria-hidden="true">!</span>
        <div><strong class="ui-alert__title">Push notifications expired</strong>Select Enable notifications to reconnect this browser.</div>
      </div>
      <p data-push-feedback role="status"></p>
      #{TnextNotificationBrowser::DEBUGGER}
    </div>
  HTML

  STYLE = <<~CSS
    .push-heading, .push-row, .push-actions { display: flex; gap: 8px 12px; flex-wrap: wrap; align-items: center; }
    .push-heading, .push-row { justify-content: space-between; line-height: 1.4; }
    .push-row { margin-block-start: var(--ds-space-3); row-gap: var(--ds-space-3); }
    #settings-view .push-heading h3 { margin: 0; }
    .push-notification-status { display: flex; align-items: center; gap: 10px; flex: 1 1 12rem; }
    [data-push-mark] { display: grid; place-items: center; width: 34px; flex: 0 0 34px; }
    [data-push-mark][data-intent="danger"] { color: var(--ds-feedback-danger); }
    [data-push-mark][data-intent="success"] { color: var(--ds-feedback-success); }
    .push-actions { margin-inline-start: auto; }
    .push-heading span, [data-push-detail] { color: var(--muted); font-size: .8125rem; }
    .push-row p { display: grid; gap: 2px; min-width: 0; margin: 0; }
    [data-push-state], [data-push-detail] { display: block; }
    [data-push-feedback]:empty { display: none; }
    .push-actions button { min-height: 44px; }
  CSS

  SCRIPT = <<~'JS'
    function mountPushSettings(settings, request) {
      const post = (path, value, method = "POST") => request(path, { method, body: JSON.stringify(value) });
      let controller;
      new MutationObserver(() => {
        const panel = settings.querySelector("#settings-push-notifications");
        if (panel === controller?.panel) return;
        controller = panel ? pushSettings(panel, post, request) : null;
      }).observe(settings, { childList: true });
      const refresh = () => controller?.refresh();
      document.addEventListener("visibilitychange", () => {
        if (!document.hidden) refresh();
      });
      addEventListener("focus", refresh);
      return refresh;
    }

    function pushSettings(panel, post, request) {
      const field = name => panel.querySelector("[data-push-" + name + "]");
      const enable = panel.querySelector("[data-enable-push]");
      const test = panel.querySelector("[data-test-push]");
      const disable = panel.querySelector("[data-disable-push]");
      const unavailable = [];
      if (!("serviceWorker" in navigator)) unavailable.push("Service Worker");
      if (!("PushManager" in window)) unavailable.push("Push API");
      if (!("Notification" in window)) unavailable.push("Notifications");
      const supported = isSecureContext && unavailable.length === 0;
      const warning = field("warning");
      warning.hidden = isSecureContext;
      if (!isSecureContext) {
        warning.textContent = location.hostname.endsWith(".ts.net")
          ? "MagicDNS push requires Tailscale HTTPS. Open Tycho through the HTTPS .ts.net URL before enabling notifications."
          : "Browser push requires HTTPS except localhost.";
      }
      let config = {};
      let status = {};
      // Keep the opaque server ID across a failed renewal, even after the browser drops its subscription.
      const storageKey = "tycho.push.subscriptionId";
      let rememberedId;
      try {
        const saved = JSON.parse(localStorage.getItem(storageKey));
        rememberedId = saved?.id;
        if (saved?.retired) status = { subscription_id: rememberedId, ...saved.retired };
      } catch {}
      function remember(id, providerStatus = {}) {
        rememberedId = id;
        const retired = providerStatus.disabled_at && {
          disabled_at: providerStatus.disabled_at, last_response_code: providerStatus.last_response_code
        };
        try {
          if (id) localStorage.setItem(storageKey, JSON.stringify({ id, retired }));
          else localStorage.removeItem(storageKey);
        } catch {}
      }
      let busy = false;
      let reading = false;
      const debuggerState = mountNotificationDebugger(panel, post, current,
        () => supported && status.subscribed === true && Notification.permission === "granted", refresh);

      function render() {
        const denied = "Notification" in window && Notification.permission === "denied";
        const configured = config.configured && config.public_key;
        const subscribed = status.subscribed === true;
        const count = status.subscription_count ?? config.subscription_count ?? 0;
        const mark = field("mark");
        mark.textContent = denied || !supported ? "×" : subscribed ? "✓" : "·";
        mark.dataset.intent = denied || !supported ? "danger" : subscribed ? "success" : "neutral";
        field("state").textContent = !supported ? "Unsupported" : denied ? "Blocked" : subscribed
          ? "Enabled" : configured ? "Ready" : "Missing keys";
        field("detail").textContent = !supported ? (unavailable.length
          ? unavailable.join(", ") + " unavailable in this browser" : warning.textContent)
          : denied ? "Notification permission is blocked in this browser"
          : configured ? (subscribed ? "This browser is subscribed" : "This browser is not subscribed") +
            "; " + count + " total subscription" + (count === 1 ? "" : "s")
          : "VAPID keys are unavailable";
        enable.hidden = subscribed;
        const retired = Boolean(status.disabled_at) && [404, 410].includes(status.last_response_code);
        field("retired").hidden = !retired;
        test.hidden = !subscribed;
        disable.hidden = !subscribed && !retired;
        enable.disabled = test.disabled = busy || reading || !configured || !supported || denied;
        disable.disabled = busy || reading || !supported;
        debuggerState(config);
      }

      async function current() {
        if (!supported) return null;
        const registration = await navigator.serviceWorker.getRegistration("/");
        return registration?.pushManager.getSubscription();
      }

      const applicationKey = value => Uint8Array.from(atob(value.replaceAll("-", "+").replaceAll("_", "/")), char => char.charCodeAt(0));
      function usesCurrentKey(subscription) {
        const local = new Uint8Array(subscription.options.applicationServerKey);
        const expected = applicationKey(config.public_key);
        return local.length === expected.length && local.every((value, index) => value === expected[index]);
      }

      async function read() {
        config = await request("/push/config");
        const subscription = await current();
        let next = subscription ? await post("/push/status", { endpoint: subscription.endpoint }) : {};
        if (!next.subscription_id && rememberedId) {
          const previous = await post("/push/status", { subscription_id: rememberedId });
          if (previous.disabled_at) next = previous;
        }
        remember(next.subscription_id, next);
        status = next;
        if (status.subscribed && config.public_key && !usesCurrentKey(subscription)) status.subscribed = false;
      }

      async function refresh() {
        if (busy || reading) return;
        reading = true;
        try { await read(); }
        catch (error) { field("feedback").textContent = error.message; }
        finally { reading = false; render(); }
      }

      async function action(run) {
        if (busy || reading) return;
        busy = true;
        render();
        try {
          field("feedback").textContent = await run();
          await read();
        } catch (error) {
          field("feedback").textContent = error.message;
        } finally {
          busy = false;
          render();
        }
      }

      enable.addEventListener("click", () => action(async () => {
        const permission = await Notification.requestPermission();
        if (permission !== "granted") throw new Error("Notification permission " + permission);
        await navigator.serviceWorker.register("/service-worker.js", { updateViaCache: "none" });
        const registration = await navigator.serviceWorker.ready;
        let subscription = await registration.pushManager.getSubscription();
        if (subscription) {
          const known = await post("/push/status", { endpoint: subscription.endpoint });
          if (!known.subscribed || !usesCurrentKey(subscription)) {
            if (known.disabled_at) remember(known.subscription_id, known);
            else if (known.subscribed) await post("/push/subscriptions", { endpoint: subscription.endpoint }, "DELETE");
            await subscription.unsubscribe();
            subscription = null;
          }
        }
        subscription ||= await registration.pushManager.subscribe({
          userVisibleOnly: true, applicationServerKey: applicationKey(config.public_key)
        });
        try { remember((await post("/push/subscriptions", subscription.toJSON())).subscription_id); }
        catch (error) { await subscription.unsubscribe(); throw error; }
        return "Notifications enabled";
      }));

      disable.addEventListener("click", () => action(async () => {
        const subscription = await current();
        if (status.disabled_at && status.subscription_id) {
          await post("/push/subscriptions", { subscription_id: status.subscription_id }, "DELETE");
        } else if (subscription) {
          await post("/push/subscriptions", { endpoint: subscription.endpoint }, "DELETE");
        }
        if (subscription) await subscription.unsubscribe();
        remember(null);
        return "Notifications disabled";
      }));

      test.addEventListener("click", () => action(async () => {
        const subscription = await current();
        if (!subscription) throw new Error("Enable notifications in this browser before testing");
        const result = await post("/push/test", { endpoint: subscription.endpoint });
        if (result.disabled > 0) return "Subscription expired; enable notifications again";
        return result.sent > 0 ? "Test notification sent" : "No notification sent";
      }));

      refresh();
      return { panel, refresh };
    }
  JS

  WORKER = <<~'JS'
    importScripts("/notification-trace.js");
    self.addEventListener("install", event => event.waitUntil(self.skipWaiting()));
    self.addEventListener("activate", event => event.waitUntil(self.clients.claim()));

    function updateBadge(count) {
      if (Number(count) > 0) return navigator.setAppBadge?.(Math.trunc(count));
      return navigator.clearAppBadge?.();
    }

    self.addEventListener("push", event => {
      let message = {};
      if (event.data) {
        try { message = event.data.json() || {}; }
        catch { message = { body: event.data.text() }; }
      }
      event.waitUntil((async () => {
        if (Object.hasOwn(message, "badge_count")) {
          try { await updateBadge(message.badge_count); } catch {}
        }
        await self.registration.showNotification(message.title || "Tycho", {
          body: message.body || "Tycho has an update.",
          tag: message.tag || "hq-remote",
          silent: message.silent === true,
          renotify: Boolean(message.tag && message.renotify),
          icon: "/pwa-icon-192.png",
          badge: "/pwa-icon-192.png",
          data: { url: message.url || "/" }
        });
      })());
    });

    self.addEventListener("notificationclick", event => {
      event.notification.close();
      const target = new URL(event.notification.data?.url || "/", self.location.origin);
      if (target.origin !== self.location.origin) return;
      const trace = self.TychoNotificationTrace;
      const id = trace.recordId(target.href);
      const record = (name, fields) => id ? trace.record(name, fields, id) : Promise.resolve();
      event.waitUntil((async () => {
        if (id) {
          await trace.begin(id);
          await record("click.received");
        }
        const clients = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
        await record("clients.matched", { count: clients.length });
        const existing = clients.find(client => new URL(client.url).origin === target.origin);
        if (!existing) {
          try {
            const opened = await self.clients.openWindow(target.href);
            await record("window.opened", { visible: !!opened });
          } catch {
            await record("window.rejected");
          }
          return;
        }
        await record("client.selected", { same_origin: true });
        await record("navigate.started");
        let client;
        try {
          client = await existing.navigate(target.href);
          await record("navigate.resolved");
        } catch {
          await record("navigate.rejected");
          return;
        }
        try {
          await (client || existing).focus();
          await record("focus.resolved");
        } catch {
          await record("focus.rejected");
        }
      })());
    });
  JS
end
