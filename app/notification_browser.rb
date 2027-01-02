# frozen_string_literal: true

module TnextNotificationBrowser
  DEBUGGER = <<~HTML
    <details id="notification-debugger">
      <summary><strong>Agent notification debugger</strong></summary>
      <form id="notification-debugger-form">
        <p>Preview a real target, then send to this browser. Test outcomes do not change the agent.</p>
        <label for="notification-session-id">Agent session ID or Tycho key</label>
        <input id="notification-session-id" required maxlength="512" autocomplete="off">
        <label for="notification-event-type">Notification type</label>
        <select id="notification-event-type"></select>
        <label for="notification-agent-choice" hidden>Multiple agents match. Choose one.</label>
        <select id="notification-agent-choice" hidden></select>
        <div class="push-actions">
          <button type="submit" disabled>Preview notification</button>
          <button type="button" data-send-agent-notification disabled>Send to this browser</button>
        </div>
        <p data-notification-debug-status role="status">Nothing is sent until you select Send to this browser.</p>
        <dl class="settings-facts" data-notification-debug-preview hidden></dl>
        <p>Click diagnostics stay in this browser for 24 hours. The trace stores event names and status only.</p>
        <div class="push-actions">
          <button type="button" data-export-notification-trace>Export redacted trace</button>
          <button type="button" data-clear-notification-trace>Clear click diagnostics</button>
        </div>
        <details class="notification-debug-diagnostics">
          <summary>Redacted diagnostics</summary>
          <pre></pre>
        </details>
      </form>
    </details>
  HTML

  LOADER = <<~HTML
    <svg class="notification-loader" aria-hidden="true" viewBox="0 0 192 150" width="192" height="150">
      <ellipse cx="96" cy="127" rx="37" ry="2" opacity=".21"/>
      <g class="fred" stroke="#090e1d" stroke-width="2" stroke-linecap="round" fill="#14234b">
        <path class="arm" d="M54 96L42 89a5 5 0 1 1 2-6l11 6"/>
        <path class="arm" d="M138 96l12-7a5 5 0 1 0-2-6l-11 6"/>
        <path d="M52 89Q52 64 66 60Q96 55 126 60Q140 64 140 89Q140 115 126 118Q96 123 66 118Q52 115 52 89Z"/>
        <path d="M58 76Q60 66 73 64" fill="none" stroke="#627ab4" stroke-width="3"/>
        <g fill="#ffefd1" stroke="none">
          <ellipse cx="78" cy="80" rx="4" ry="5"/>
          <ellipse cx="114" cy="80" rx="4" ry="5"/>
        </g>
        <path d="M71 70q3-3 6-2M115 68q3-1 6 2M86 96q10 9 20 0" fill="none" stroke="#ffefd1" stroke-width="2.5"/>
        #{[44, 31, 18].map do |y|
          %(<g transform="translate(86 #{y})">
            <g class="letter">
              <rect width="20" height="14" rx="2" fill="#ffefd1" stroke-width="1.5"/>
              <path d="M1 2l9 6 9-6" fill="none" stroke="#a59682" stroke-width="1"/>
            </g>
          </g>)
        end.join}
      </g>
    </svg>
  HTML

  VIEW = <<~HTML
    <section id="notification-view" class="empty-panel" aria-labelledby="notification-title" hidden>
      #{LOADER}
      <h2 id="notification-title"></h2>
      <p data-notification-detail role="status"></p>
      <dl class="settings-facts" hidden></dl>
      <a href="#agents" data-notification-action>Open agents</a>
      <button type="button" hidden>Retry</button>
    </section>
  HTML

  STYLE = <<~CSS
    .notification-loader { display: none; max-width: 100%; height: auto; margin: auto; }
    [data-notification-loading] > .notification-loader { display: block; }
    [data-notification-loading] > :is(h2, a) { display: none; }
    [data-notification-loading] > p {
      position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%);
    }
    @media (prefers-reduced-motion: no-preference) {
      .notification-loader .fred, .notification-loader .arm, .notification-loader .letter {
        transform-box: fill-box; transform-origin: center;
        animation: balance 4.8s ease-in-out infinite;
      }
      .notification-loader .arm { animation-name: lift; }
      .notification-loader .arm:first-child { transform-origin: right; }
      .notification-loader .arm:nth-child(2) { transform-origin: left; animation-name: lift-right; }
      .notification-loader .letter { animation-name: first-letter; }
      .notification-loader g:nth-last-child(2) > .letter { animation-name: second-letter; }
      .notification-loader g:last-child > .letter { animation-name: third-letter; }
      @keyframes balance {
        0%, 12%, 40%, 72%, 100% { transform: none; }
        15%, 27%, 39% { transform: translateY(3px); }
        51% { transform: rotate(-4deg); }
        62% { transform: rotate(4deg); }
        76% { transform: translateY(6px); }
        81% { transform: translateY(-5px); }
      }
      @keyframes lift {
        0%, 20%, 72%, 100% { transform: none; }
        45%, 81% { transform: rotate(24deg); }
      }
      @keyframes lift-right {
        0%, 20%, 72%, 100% { transform: none; }
        45%, 81% { transform: rotate(-24deg); }
      }
      @keyframes first-letter {
        0%, 100% { transform: translateY(-65px); opacity: 0; }
        5%, 13%, 78% { opacity: 1; }
        13%, 78% { transform: none; }
        88% { transform: translate(-36px,-31px) rotate(-24deg); }
        96% { transform: translate(-51px,-24px) rotate(-50deg); opacity: 0; }
      }
      @keyframes second-letter {
        0%, 12%, 100% { transform: translateY(-55px); opacity: 0; }
        17%, 25%, 78% { opacity: 1; }
        25%, 78% { transform: none; }
        88% { transform: translateY(-26px) rotate(45deg); }
        96% { transform: translateY(-19px) rotate(90deg); opacity: 0; }
      }
      @keyframes third-letter {
        0%, 24%, 100% { transform: translateY(-40px); opacity: 0; }
        29%, 37%, 78% { opacity: 1; }
        37%, 78% { transform: none; }
        88% { transform: translate(36px,-12px) rotate(24deg); }
        96% { transform: translate(51px,-5px) rotate(50deg); opacity: 0; }
      }
    }
    #notification-debugger { margin-top: 12px; }
    #notification-debugger form { display: grid; gap: 8px; }
    #notification-debugger form p { margin: 4px 0; }
    #notification-debugger input, #notification-debugger select {
      width: 100%; min-height: 44px; padding: 0 8px; color: var(--ink); background: var(--panel);
      border: 1px solid var(--border); border-radius: 6px; font: inherit;
    }
    #notification-debugger [data-notification-debug-status]:empty,
    #notification-debugger [hidden], #notification-view [hidden] { display: none !important; }
    #notification-view dl, #notification-debugger dl { overflow-wrap: anywhere; }
    .notification-debug-diagnostics pre { white-space: pre-wrap; overflow-wrap: anywhere; }
    .header-mark:not(#agent-switcher-trigger)[data-unread] { position: relative; }
    .header-mark:not(#agent-switcher-trigger)[data-unread]::after {
      content: attr(data-unread); position: absolute; top: 0; right: 0; color: var(--canvas);
      background: var(--accent); border-radius: 99px; padding: 1px 4px; min-width: 16px;
      font: 700 11px/14px system-ui; text-align: center; box-sizing: border-box;
    }
  CSS

  SCRIPT = <<~'JS'
    function notificationFacts(list, pairs) {
      list.replaceChildren(...pairs.map(([name, value, instant]) => {
        const row = document.createElement("div");
        const label = document.createElement("dt");
        const content = document.createElement("dd");
        label.textContent = name;
        content.textContent = value;
        if (instant) {
          const time = document.createElement("time");
          time.dateTime = time.textContent = instant;
          content.append(time);
        }
        row.append(label, content);
        return row;
      }));
      list.hidden = pairs.length === 0;
    }

  JS

  DEBUGGER_SCRIPT = <<~'JS'
    function mountNotificationDebugger(panel, post, current, eligibility, refresh) {
      const form = panel.querySelector("#notification-debugger-form");
      const identity = form.querySelector("#notification-session-id");
      const type = form.querySelector("#notification-event-type");
      const choice = form.querySelector("#notification-agent-choice");
      const chooseLabel = form.querySelector('[for="notification-agent-choice"]');
      const previewButton = form.querySelector('button[type="submit"]');
      const send = form.querySelector("[data-send-agent-notification]");
      const status = form.querySelector("[data-notification-debug-status]");
      const preview = form.querySelector("[data-notification-debug-preview]");
      const diagnostic = form.querySelector(".notification-debug-diagnostics");
      const trace = globalThis.TychoNotificationTrace;
      let busy = false;
      let selection;
      let workerHash;
      let delivery;

      function update(config) {
        if (!type.options.length && config?.notification_types) {
          type.replaceChildren(...config.notification_types.map(item =>
            new Option(item.title + " (" + item.event + ")", item.key)));
        }
        previewButton.disabled = busy || type.options.length === 0;
        send.disabled = busy || !eligibility() || !selection?.agent;
      }

      async function diagnostics() {
        const registration = await navigator.serviceWorker?.getRegistration("/").catch(() => null);
        if (workerHash === undefined && crypto.subtle) {
          try {
            const response = await fetch("/service-worker.js", { cache: "no-store" });
            if (response.ok) {
              const bytes = await crypto.subtle.digest("SHA-256", await response.arrayBuffer());
              workerHash = Array.from(new Uint8Array(bytes), value => value.toString(16).padStart(2, "0")).join("");
            }
          } catch {}
        }
        return {
          permission: globalThis.Notification?.permission || "unsupported", subscribed: Boolean(eligibility()),
          subscription_present: Boolean(await current().catch(() => null)),
          active_worker: registration?.active?.state || "None",
          waiting_worker: registration?.waiting?.state || "None",
          controller: navigator.serviceWorker?.controller?.state || "None",
          served_worker_sha256: workerHash || "Unavailable",
          delivery
        };
      }

      function invalidate(resetChoice = false) {
        selection = null;
        delivery = undefined;
        notificationFacts(preview, []);
        if (resetChoice) {
          chooseLabel.hidden = choice.hidden = true;
          choice.replaceChildren();
        }
        status.textContent = "Nothing is sent until you select Send to this browser.";
        update();
      }

      async function run(shouldSend) {
        if (busy || (shouldSend && send.disabled) || !form.reportValidity()) return;
        const args = { session_id: identity.value, type: type.value, agent_key: choice.value };
        busy = identity.disabled = type.disabled = choice.disabled = true;
        status.textContent = "Checking notification…";
        update();
        try {
          if (shouldSend) {
            const subscription = await current();
            if (!subscription || !eligibility()) throw new Error("Enable notifications in this browser before sending.");
            args.agent_key = selection.agent.key;
            args.endpoint = subscription.endpoint;
          }
          selection = await post(shouldSend ? "/push/agent-test" : "/push/agent-preview", args);
          if (shouldSend) await refresh();
          if (selection.choices) {
            chooseLabel.hidden = choice.hidden = false;
            choice.replaceChildren(new Option("Choose an agent", ""), ...selection.choices.map(agent =>
              new Option(agent.name + " (" + agent.target_state + ")", agent.key)));
            notificationFacts(preview, []);
            status.textContent = "Multiple agents match. Choose one.";
          } else {
            delivery = typeof selection.delivery === "object" ? {
              sent: selection.delivery.sent, failed: selection.delivery.failed, attempted: selection.delivery.attempted,
              last_response_code: selection.subscription?.last_response_code
            } : undefined;
            const summary = delivery ? `Provider accepted ${delivery.sent}; failed ${delivery.failed}; attempted ${delivery.attempted}.`
              : selection.delivery;
            notificationFacts(preview, [
              ["Agent", selection.agent.name + " · " + selection.agent.key + " (" + selection.agent.target_state + ")"],
              ["Native session", selection.agent.session_id || "Not retained"],
              ["Server", selection.server.name + " · " + selection.server.id],
              ["Type / event", selection.type + " / " + selection.event],
              ["Title", selection.payload.title], ["Body", selection.payload.body],
              ["Target Conversation", selection.target_url], ["Notification route", selection.payload.url],
              ["Delivery", summary]
            ]);
            const enabled = eligibility();
            status.textContent = !enabled ? "Enable notifications in this browser before sending." : delivery ? summary : "";
            if (!delivery && enabled) announceAction("Preview ready.");
          }
        } catch (error) {
          invalidate();
          status.textContent = error.message;
        } finally {
          busy = identity.disabled = type.disabled = choice.disabled = false;
          update();
          if (diagnostic.open) diagnostic.querySelector("pre").textContent = JSON.stringify(await diagnostics(), null, 2);
        }
      }

      form.addEventListener("submit", event => { event.preventDefault(); void run(false); });
      send.addEventListener("click", () => void run(true));
      identity.addEventListener("input", () => invalidate(true));
      type.addEventListener("change", () => invalidate());
      choice.addEventListener("change", () => invalidate());
      diagnostic.addEventListener("toggle", async () => {
        if (diagnostic.open) diagnostic.querySelector("pre").textContent = JSON.stringify(await diagnostics(), null, 2);
      });
      form.querySelector("[data-export-notification-trace]").addEventListener("click", async () => {
        const data = { browser: await diagnostics(), click_trace: await trace.snapshot() };
        const href = URL.createObjectURL(new Blob([JSON.stringify(data, null, 2)], { type: "application/json" }));
        const link = document.createElement("a");
        link.href = href;
        link.download = "tycho-notification-trace.json";
        link.click();
        setTimeout(() => URL.revokeObjectURL(href), 1000);
      });
      form.querySelector("[data-clear-notification-trace]").addEventListener("click", async () => {
        await trace.clear();
        diagnostic.querySelector("pre").textContent = JSON.stringify(await diagnostics(), null, 2);
        announceAction("Click diagnostics cleared.");
      });
      return update;
    }

  JS

  ROUTE = <<~'JS'
    function mountNotificationRoute(request, setHeading) {
      const section = document.getElementById("notification-view");
      const heading = section.querySelector("h2");
      const detail = section.querySelector("p");
      const facts = section.querySelector("dl");
      const action = section.querySelector("a");
      const retry = section.querySelector("button");
      const trace = globalThis.TychoNotificationTrace;
      let current = null;
      let currentLabel = "";
      let generation = 0;

      function show(title, label, message, pairs = [], destination = "", retrying = false) {
        section.removeAttribute("data-notification-loading");
        currentLabel = label;
        setHeading(title, label);
        heading.textContent = title;
        detail.textContent = message;
        notificationFacts(facts, pairs);
        action.href = destination || "#agents";
        action.textContent = destination ? label === "Agent is archived" ? "Open archived agent" : "Open agent" : "Open agents";
        retry.hidden = !retrying;
      }

      async function open(segment) {
        const version = ++generation;
        const id = trace?.recordId(location.href);
        section.setAttribute("data-notification-loading", "");
        currentLabel = "";
        heading.textContent = "Notification";
        setHeading(heading.textContent, currentLabel);
        detail.textContent = "Loading notification…";
        notificationFacts(facts, []);
        retry.hidden = true;
        if (id) {
          await trace.pageOpened(id);
          void trace.record("route.parsed", { view: "notification" }, id);
        }
        if (version !== generation) return;
        try {
          const { notification } = await request("/notifications/" + segment + "/read", { method: "POST", body: "{}" });
          if (version !== generation) return;
          const state = notification.target_state;
          const url = new URL(notification.target_url || "/", location.origin);
          const destination = url.origin === location.origin && /^#agent\/[^/]+$/.test(url.hash) ? url.hash : "";
          if (id) {
            void trace.record("request.completed", { request: "notification", status: 200 }, id);
            void trace.record("notification.loaded", { target_state: state }, id);
          }
          if (notification.kind === "agent" && destination) {
            if (id) trace.destination = { id, hash: destination };
            location.replace(destination);
            return;
          }
          const label = state === "active" ? "Agent is active" : state === "archived" ? "Agent is archived" : "Original agent is not available";
          const rows = [["Agent", notification.agent_name || "Unknown"], ["Target", label]];
          if (notification.queue_work_batch_id) rows.push(["Queue work", notification.queue_work_batch_id]);
          rows.push(["Resolution", notification.resolved_at ? "Resolved " : "Needs attention", notification.resolved_at],
            ["Created", notification.created_at ? "" : "Unknown", notification.created_at]);
          show(notification.title || "Tycho notification", label, notification.detail || notification.body || "", rows, destination);
          if (id) void trace.record("view.rendered", { view: "notification" }, id);
        } catch (error) {
          if (version !== generation) return;
          const missing = error.status === 404;
          if (id) {
            void trace.record("request.failed", { request: "notification", status: error.status }, id);
            if (missing) void trace.record("notification.loaded", { target_state: "missing" }, id);
          }
          if (missing) show("Notification not found", "The retained record is not available.",
            "This notification is no longer in Tycho's retained history.");
          else show("Notification unavailable", "Could not load notification.", error.message, [], "", true);
        }
      }

      retry.addEventListener("click", () => void open(current));
      return (segment) => {
        section.hidden = !segment;
        if (segment === current) {
          if (segment) setHeading(heading.textContent, currentLabel);
          return;
        }
        current = segment;
        if (segment) void open(segment);
        else generation += 1;
      };
    }

  JS

  BADGE = <<~'JS'
    function mountUnreadBadge(logo) {
      let previous;
      return count => {
        const unread = Math.max(0, Math.trunc(Number(count) || 0));
        if (unread === previous) return;
        previous = unread;
        if (unread) logo.dataset.unread = unread;
        else delete logo.dataset.unread;
        const update = unread ? navigator.setAppBadge?.(unread) : navigator.clearAppBadge?.();
        void update?.catch(() => {});
      };
    }
  JS
end
