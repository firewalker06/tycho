"use strict";

const { deleteDocument, readAgent, readSetting, writeAgent, writeCatalog, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { createECDH, randomBytes, randomUUID } = require("node:crypto");
const { once } = require("node:events");
const vm = require("node:vm");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const driver = process.env.ENTRY_PLAYWRIGHT || "playwright";
const { firefox, chromium } = require(driver);
const driverEntry = require.resolve(driver);
const { ws: WebSocket, wsServer } = require(path.join(path.dirname(driverEntry), "../playwright-core/lib/utilsBundle.js"));
const { localProvider } = require("../support/notification_relay.cjs");

const [target, input] = process.argv.slice(2);
const compareRestart = target === "--compare-unsupported-restart";
assert(compareRestart ? process.argv.length === 6 : ["--reference", "--ruby", "--binary"].includes(target) && input);
const original = target === "--reference";
const source = process.env.TYCHO_TEST_SOURCE || path.resolve(__dirname, "../..");
const ruby = process.env.TYCHO_TEST_RUBY || (target === "--ruby" ? input : "ruby");
const certutil = process.env.CERTUTIL || "certutil";

const headedFanout = process.argv.includes("--fanout-headed");
const fanout = process.argv.includes("--fanout");
if (fanout) assert(process.env.TYCHO_TEST_FIREFOX,
  "Use firefox_observed_tabs.rb so Firefox exposes its native tab visibility and focus");
if (headedFanout) {
  assert(fanout && process.platform === "linux" && process.env.DISPLAY && fs.existsSync("/.dockerenv"),
    "Use --fanout-headed only in the disposable Linux/Xvfb container");
}

function chromeLaunchOptions(root) {
  const executablePath = process.env.TYCHO_TEST_CHROMIUM;
  return {
    ...(executablePath ? { executablePath } : { channel: "chrome" }),
    args: ["--disable-background-networking"],
    env: { HOME: root, TMPDIR: root, PATH: process.env.PATH }
  };
}

async function until(check, message) {
  const limit = Date.now() + 12000;
  let value;
  do {
    value = await check();
    if (value) return value;
    await delay(100);
  } while (Date.now() < limit);
  throw new Error(message);
}

async function start(root, token, provider, options = {}) {
  const { runtime = target, command = input, missingKeys = false } = options;
  const reference = runtime === "--reference";
  let { port } = options;
  if (!port) {
    const socket = net.createServer().listen(0, "127.0.0.1");
    await once(socket, "listening");
    port = socket.address().port;
    await new Promise(resolve => socket.close(resolve));
  }
  const workspace = path.join(root, "workspace");
  fs.mkdirSync(workspace, { recursive: true });
  const codex = path.join(root, "codex");
  fs.copyFileSync(path.join(__dirname, "../fixtures/daily_codex.rb"), codex);
  fs.chmodSync(codex, 0o700);
  const prompt = "Check synthetic notifications";
  fs.writeFileSync(path.join(workspace, "expected-prompt"), prompt);
  fs.writeFileSync(path.join(workspace, "proof"), "PRIVATE-SYNTHETIC-CONTENT café");
  const projects = [{ key: "atlas", name: "Atlas", path: workspace, agent: "codex" }];
  const env = { HOME: root, TMPDIR: root, PATH: process.env.PATH,
    LC_ALL: process.platform === "linux" ? "C.UTF-8" : "en_US.UTF-8", SSL_CERT_FILE: provider.cert,
    TYCHO_STATE_DIR: root, TYCHO_CODEX: codex, TYCHO_HOST: "127.0.0.1", TYCHO_PORT: String(port),
    TYCHO_PUSH_RELAY_ORIGIN: provider.origin };
  // Settings probes installed harnesses, including tools found outside PATH.
  for (const tool of ["claude", "opencode", "pi", "agy", "dsh", "tailscale"]) {
    const name = tool.toUpperCase();
    env[`TYCHO_${name}${reference ? "_BIN" : ""}`] = path.join(root, "unavailable-tools", tool);
  }
  writeCatalog(path.join(root, "catalog.json"), JSON.stringify({ projects }));
  fs.writeFileSync(path.join(root, "remote-token"), token, { mode: 0o600 });
  if (missingKeys) writeSetting(path.join(root, "web-push-vapid.json"), "{}");
  const config = path.join(root, "hq.yml");
  fs.writeFileSync(config, JSON.stringify({ projects }));
  const originalEnv = reference ? {
    GEM_PATH: execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" }),
    TYCHO_PROJECT_TEST_HOME: root, TYCHO_HOME: path.join(root, ".tycho"),
    TYCHO_CONFIG_PATH: config, TYCHO_SCHEDULES_PATH: path.join(root, "schedules.yml"),
    TYCHO_LOGS_ROOT: path.join(root, "logs"), TYCHO_REMOTE_TOKEN: token, TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false"
  } : {};
  const args = reference ? ["test/browser/project_creation_server.rb", "serve", "--host", "127.0.0.1", "--port", String(port)]
    : runtime === "--ruby" ? [path.join(source, "app/server.rb")] : [];
  const child = spawn(reference ? ruby : command, args, {
    cwd: reference ? command : root, env: { ...env, ...originalEnv }, stdio: ["ignore", "ignore", "pipe"]
  });
  const base = "http://127.0.0.1:" + port;
  let error = "";
  child.stderr.on("data", bytes => { error += bytes.toString(); });
  const close = once(child, "close");
  async function stop() {
    if (child.exitCode === null) child.kill();
    await close;
  }
  try {
    await until(async () => {
      if (child.exitCode !== null) throw new Error("Fixture process exited: " + error.split("\n").slice(0, 5).join("\n"));
      return (await fetch(base + "/push/config", { headers: { Authorization: "Bearer " + token } }).catch(() => null))?.ok;
    }, "Fixture did not start");
  } catch (e) {
    await stop();
    throw e;
  }
  async function api(route, method = "GET", data, expected) {
    const response = await fetch(base + route, { headers: {
      Authorization: "Bearer " + token, "Content-Type": "application/json"
    }, method, body: JSON.stringify(data), signal: AbortSignal.timeout(12000) });
    assert(expected ? response.status === expected : response.ok, method + " " + route + " returned " + response.status);
    return response.json();
  }
  async function restart() {
    await stop();
    return start(root, token, provider, { ...options, port });
  }
  return { base, stop, restart, api, prompt, root, provider };
}

function signInField(page) {
  return page.getByLabel("Remote token", { exact: true }).and(page.locator('input:not([autocomplete="new-password"])'));
}

async function settings(page, base, token, reference = original) {
  await page.goto(base + "/ui#settings");
  const secret = signInField(page);
  const tab = page.locator(reference ? '[aria-controls="settings-panel-notifications"]' : '[data-settings-jump="notifications"]');
  if (token) {
    await secret.and(page.locator(":visible")).or(tab).first().waitFor();
    if (await secret.isVisible()) {
      await secret.fill(token);
      await page.getByRole("button", { name: "Save", exact: true }).click();
    }
  }
  await tab.click();
  const panel = page.locator("#settings-push-notifications");
  await panel.waitFor();
  return panel;
}

async function shown(page, tag, match = () => true) {
  return until(async () => {
    const item = await page.evaluate(async name => {
      const registration = await navigator.serviceWorker.getRegistration("/");
      return (await registration?.getNotifications({ tag: name }))?.map(n => ({
        tag: n.tag, title: n.title, body: n.body, url: n.data?.url, silent: n.silent, renotify: n.renotify
      }))[0];
    }, tag);
    return item && match(item) ? item : null;
  }, "No matching browser notification with tag " + tag);
}

async function pushSettings(page, panel) {
  const btn = name => panel.getByRole("button", { name, exact: true });
  const subscription = async () => page.evaluate(async () =>
    (await (await navigator.serviceWorker.ready).pushManager.getSubscription())?.toJSON());
  return { btn, subscription };
}

async function debuggerVariants(page, panel, app, provider) {
  const { btn, subscription } = await pushSettings(page, panel);
  const agent = (await app.api("/agents", "POST", {
    project_key: "atlas", agent: "codex", name: "Notification fixture", prompt: app.prompt,
    start: false, client_request_id: randomUUID()
  })).agent;
  const other = { endpoint: provider.origin + "/push/never-send", keys: (await subscription()).keys };
  await app.api("/push/subscriptions", "POST", other);
  const count = provider.accepted.length;
  const debuggerPanel = panel.locator("#notification-debugger");
  if (!(await debuggerPanel.evaluate(section => section.open))) await debuggerPanel.locator("summary").first().click();
  const identity = debuggerPanel.getByLabel("Agent session ID or Tycho key");
  const type = debuggerPanel.getByLabel("Notification type");
  const preview = btn("Preview notification");
  const send = btn("Send to this browser");
  const previews = panel.locator("[data-notification-debug-preview]");
  const narrow = page.viewportSize().width < 400;
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  assert((await preview.boundingBox()).height >= 40);

  await identity.fill("unknown-retained-agent");
  await preview.click();
  await debuggerPanel.getByText("No retained agent matches this ID on this server", { exact: false }).waitFor();
  assert(await send.isDisabled());
  await identity.fill(agent.key);
  await type.selectOption("failed");
  await preview.press("Enter");
  await previews.getByText("Preview only; nothing sent", { exact: false }).waitFor();
  assert.equal(provider.accepted.length, count);
  assert.equal(await send.isDisabled(), false);
  await send.click();
  await until(() => { provider.check(); return provider.accepted.length === count + 1; }, "Debug send did not reach relay");
  await previews.getByText(/Provider accepted 1; failed 0; attempted 1/).waitFor();
  const finished = await shown(page, "hq:agents");
  assert.equal(finished.title, "Failed");
  if (finished.silent !== undefined) assert.equal(finished.silent, true);
  if (finished.renotify !== undefined) assert.equal(finished.renotify, false);
  assert.match(finished.url, /^\/#notification\/debug%3A/);
  const legalChannel = (await subscription()).endpoint.split("/").at(-1);
  assert.equal(provider.accepted.at(-1).channelID, legalChannel);
  assert.deepEqual([provider.accepted.at(-1).urgency, provider.accepted.at(-1).ttl], ["normal", 900]);
  await type.selectOption("awaiting-input");
  assert(await send.isDisabled());
  await preview.click();
  await previews.getByText("Preview only; nothing sent", { exact: false }).waitFor();
  await send.click();
  await until(() => { provider.check(); return provider.accepted.length === count + 2; }, "Inquiry debug send did not reach relay");
  await until(async () => (await shown(page, "hq:agents")).title === "Input needed", "Latest grouped push did not replace the prior push");
  const inputNeeded = await shown(page, "hq:agents");
  if (inputNeeded.silent !== undefined) assert.equal(inputNeeded.silent, false);
  if (inputNeeded.renotify !== undefined) assert.equal(inputNeeded.renotify, true);
  assert.deepEqual([provider.accepted.at(-1).urgency, provider.accepted.at(-1).ttl], ["high", 3600]);
  await app.api("/push/subscriptions", "DELETE", other);
  assert.equal((await app.api("/agents/" + agent.key)).agent.status, agent.status,
    "Preview and explicit debugger sends must preserve the agent state");
  const [download] = await Promise.all([
    page.waitForEvent("download"), btn("Export redacted trace").click()
  ]);
  assert.equal(download.suggestedFilename(), "tycho-notification-trace.json");
  const exported = fs.readFileSync(await download.path(), "utf8");
  assert(!exported.includes("never-send") && !exported.includes("PRIVATE-SYNTHETIC-CONTENT"));
  assert(!JSON.stringify(JSON.parse(exported).click_trace).includes(agent.key));
  await btn("Clear click diagnostics").click();
  await page.goto(app.base + finished.url);
  await page.waitForURL("**/#agent/" + agent.key);
  await page.getByRole("heading", { name: "Notification fixture", exact: true }).first().waitFor();
  const { notification } = await app.api(finished.url.replace("/#notification/", "/notifications/"));
  assert.equal(notification.target_state, "active");
  assert(notification.read_at);

  await page.goto(app.base + "/ui#notification/nonexistent-record");
  await page.getByRole("heading", { name: "Notification not found", exact: true }).first().waitFor();
  assert.equal(await page.getByRole("link", { name: "Open agents" }).count(), 1);
  return { route: finished.url, agentKey: agent.key, width: narrow ? 390 : 1440, previewSends: 0, scopedSends: 2, groupedTag: "hq:agents",
    silentObserved: finished.silent ?? null, inputRenotifyObserved: inputNeeded.renotify ?? null, readActive: true, missingRecord: true, exportRedacted: true };
}

async function checkWorker(app) {
  const source = await (await fetch(app.base + "/service-worker.js")).text();
  const calls = [];
  const handlers = {};
  const navigator = { setAppBadge: async count => calls.push(["set", count]),
    clearAppBadge: async () => calls.push(["clear"]) };
  const self = { navigator, location: { origin: app.base },
    clients: {
      matchAll: async () => [],
      openWindow: async url => calls.push(["open", url])
    },
    registration: { showNotification: async (title, options) => calls.push(["show", title, options]) },
    TychoNotificationTrace: { recordId: () => null },
    addEventListener: (name, handler) => { handlers[name] = handler; } };
  vm.runInNewContext(source, { URL, self, navigator, importScripts() {} });
  function dispatch(name, event) {
    let pending;
    handlers[name]({ ...event, waitUntil: promise => { pending = promise; } });
    return pending;
  }
  for (const badge_count of [2, 0]) {
    await dispatch("push", { data: { json: () => ({ title: "Fixture", tag: "hq:agents",
      badge_count, silent: badge_count === 2, renotify: badge_count === 0 }) } });
  }
  assert.deepEqual(calls.slice(0, 4).map(call => call.slice(0, 2)),
    [["set", 2], ["show", "Fixture"], ["clear"], ["show", "Fixture"]]);
  assert.deepEqual(calls.filter(call => call[0] === "show").map(([, , n]) => [n.tag, n.silent, n.renotify]),
    [["hq:agents", true, false], ["hq:agents", false, true]]);
  await dispatch("notificationclick", { notification: {
    data: { url: "/#setup" }, close: () => calls.push(["close"])
  } });
  assert.deepEqual(calls.slice(4), [["close"], ["open", app.base + "/#setup"]]);
  console.log(JSON.stringify({ target, workerApiContract: true, coldClickRequestedOpenWindow: true,
    mockedColdWindowApi: true, workerBadgeSetClear: true }));
}

async function retainedTargets(page, app, route, agentKey) {
  const recordUrl = route.replace("/#notification/", "/notifications/");
  const agentFile = path.join(app.root, "agent-runs", agentKey + ".json");
  const agent = JSON.parse(readAgent(agentFile));
  writeAgent(agentFile, JSON.stringify({ ...agent, archived: true, archived_at: new Date().toISOString() }));
  assert.equal((await app.api(recordUrl)).notification.target_state, "archived");
  await page.goto(app.base + route);
  await page.waitForURL("**/#agent/" + agentKey);
  await page.getByRole("region", { name: "Conversation", exact: true }).waitFor();

  const retained = path.join(app.root, "push-notifications.json");
  const records = JSON.parse(readSetting(retained));
  const time = new Date().toISOString();
  records["queue-fixture"] = { id: "queue-fixture", kind: "queue_process_failed", agent_key: agentKey,
    agent_name: agent.name, target_state: "archived", title: "Queue processing failed",
    detail: "Synthetic queue failure", queue_work_batch_id: "synthetic-batch", created_at: time,
    resolved_at: time };
  writeSetting(retained, JSON.stringify(records));
  await page.goto(app.base + "/#notification/queue-fixture");
  await page.getByText("Synthetic queue failure", { exact: true }).waitFor();
  await page.getByText("synthetic-batch", { exact: true }).waitFor();
  await page.getByRole("link", { name: "Open archived agent", exact: true }).waitFor();
  assert.equal(new URL(page.url()).hash, "#notification/queue-fixture");

  deleteDocument(app.root, "agent", agentKey);
  assert.equal((await app.api(recordUrl)).notification.target_state, "missing");
  await page.goto(app.base + route);
  await page.getByText("Original agent is not available", { exact: true }).first().waitFor();
  await page.getByRole("link", { name: "Open agents" }).waitFor();
  assert.equal(new URL(page.url()).hash, new URL(route, app.base).hash);
  return ["archived conversation", "retained queue failure", "unavailable target"];
}

function notificationRead(route, page) {
  const pathname = route.replace("/#notification/", "/notifications/") + "/read";
  return page.waitForResponse(response => new URL(response.url()).pathname === pathname &&
    response.request().method() === "POST");
}

async function expectConversation(page, agent) {
  const hash = "#agent/" + encodeURIComponent(agent.key);
  await page.waitForURL(url => url.hash === hash);
  await page.getByRole("region", { name: "Conversation", exact: true }).first().waitFor();
  const title = page.getByRole("heading", { name: agent.name, exact: true }).first();
  await title.waitFor();
  return title.innerText();
}

async function offlineTarget(page, app, route, agent, mode = "current") {
  const context = page.context();
  const hash = new URL(route, app.base).hash;
  const fileFailure = /\/ui-feature\/notification-.*\.js$/;
  const readFailure = /\/notifications\/[^/]+\/read$/;
  const failed = [];
  const captureFailure = request => {
    const pathname = new URL(request.url()).pathname;
    if (fileFailure.test(pathname) || readFailure.test(pathname)) {
      failed.push({ kind: fileFailure.test(pathname) ? "controller" : "retained read", error: request.failure()?.errorText });
    }
  };
  page.on("requestfailed", captureFailure);
  let visible, retry, response;
  try {
    await context.setOffline(true);
    await page.evaluate(hash => { location.hash = hash; }, hash);
    await until(() => failed.length > 0, "The browser did not report an offline notification request");
    assert.equal(new URL(page.url()).hash, hash);
    const panel = page.locator(failed[0].kind === "controller" ? "#feature-status" : "#notification-view");
    if (mode === "original") {
      const error = page.locator("#screen-subtitle");
      await page.waitForFunction(() => /failed to fetch/i.test(document.getElementById("screen-subtitle")?.textContent));
      visible = ["Loading notification", await error.innerText()];
    } else if (mode === "baseline" && failed[0].kind === "controller") {
      const error = panel.getByText("Could not load the browser files for this view.", { exact: true });
      await error.waitFor();
      visible = [await error.innerText()];
      await panel.getByRole("button", { name: "Retry", exact: true }).waitFor();
    } else {
      const error = panel.getByRole("heading", { name: "Notification unavailable", exact: true });
      await error.waitFor();
      visible = [await error.innerText(), await panel.locator("p").innerText()];
      retry = panel.getByRole("button", { name: "Retry", exact: true });
      await retry.waitFor();
    }
    response = notificationRead(route, page);
  } finally {
    page.off("requestfailed", captureFailure);
    await context.setOffline(false);
  }
  let recoveredBy = "automatic on reconnect";
  if (retry) {
    await retry.click();
    recoveredBy = "Retry button";
  } else if (mode === "original") {
    await page.reload();
    recoveredBy = "reload";
  }
  const receipt = await response;
  assert.equal(receipt.status(), 200);
  assert.equal((await receipt.json()).notification.target_state, "active");
  await expectConversation(page, agent);
  return { routeHash: hash, visible, offline: failed[0], offlineHttpStatus: null,
    recoveredBy, recoveryHttpStatus: receipt.status(), outcomeHash: new URL(page.url()).hash };
}

async function chromeClick(app, url, agentKey, token, { offline = false, checkSettings = true } = {}) {
  const browser = await chromium.launch(chromeLaunchOptions(app.root));
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "dark" });
  try {
    await context.route("**/*", route => new URL(route.request().url()).origin === app.base ? route.continue() : route.abort());
    const page = await context.newPage();
    let panel = await settings(page, app.base, token);
    await page.evaluate(async () => {
      await navigator.serviceWorker.register("/service-worker.js");
      await navigator.serviceWorker.ready;
    });
    const worker = context.serviceWorkers().find(item => item.url().endsWith("/service-worker.js"));
    assert(worker);
    const source = await (await page.request.get(app.base + "/service-worker.js")).text();
    await worker.evaluate(script => {
      const add = self.addEventListener, load = self.importScripts;
      self.addEventListener = (name, handler) => { if (name === "notificationclick") self.fixtureClick = handler; };
      // The isolated worker already loaded the production trace asset.
      self.importScripts = () => {};
      try { (0, eval)(script); }
      finally { self.addEventListener = add; self.importScripts = load; }
    }, source);
    await worker.evaluate(async destination => {
      let pending;
      self.fixtureClick({ notification: { data: { url: destination }, close() {} },
        waitUntil(promise) { pending = promise; } });
      await pending;
    }, url);
    await page.waitForURL("**/#agent/" + agentKey);
    await page.getByRole("region", { name: "Conversation", exact: true }).waitFor();
    await page.waitForFunction(async () => {
      const snapshot = await TychoNotificationTrace.snapshot();
      return snapshot.events.some(event => event.name === "conversation.loaded");
    });
    panel = await settings(page, app.base);
    await panel.locator("#notification-debugger > summary").click();
    const [download] = await Promise.all([page.waitForEvent("download"),
      panel.getByRole("button", { name: "Export redacted trace" }).click()]);
    const raw = fs.readFileSync(await download.path(), "utf8");
    const trace = JSON.parse(raw).click_trace;
    assert.equal(trace.coverage, "joined-click-and-page");
    for (const name of ["click.received", "client.selected", "navigate.resolved", "notification.loaded", "conversation.loaded"]) {
      assert(trace.events.some(event => event.name === name), name);
    }
    assert(!raw.includes(agentKey) && !raw.includes(token) && !raw.includes("PRIVATE-SYNTHETIC-CONTENT"));
    assert(!/endpoint|authorization|session_id|native_session/i.test(raw));
    await panel.getByRole("button", { name: "Clear click diagnostics" }).click();
    await page.waitForFunction(async () => (await TychoNotificationTrace.snapshot()).events.length === 0);
    if (offline) {
      await settings(page, app.base);
      const { agent } = await app.api("/agents/" + encodeURIComponent(agentKey));
      console.log(JSON.stringify({ target, notificationRetry: await offlineTarget(page, app, url, agent) }));
    }
    const targetChecks = await retainedTargets(page, app, url, agentKey);
    const stateChecks = checkSettings ? await browserStates(browser, app, token) : [];
    if (offline) targetChecks.push("offline retained route and successful Retry");
    console.log(JSON.stringify({ target, chrome: browser.version(), warmNavigation: true,
      traceCoverage: trace.coverage, focus: trace.events.find(event => event.name.startsWith("focus."))?.name,
      tracePrivateFields: 0, traceCleared: true, nativeActivation: false, targetChecks, stateChecks }));
  } finally {
    await context.close();
    await browser.close();
  }
}

async function checkNotificationLoading(page, reduced) {
  await page.emulateMedia({ reducedMotion: reduced ? "reduce" : "no-preference" });
  for (const [pattern, panel] of [
    [/\/ui-feature\/notification-.*\.js$/, "#feature-status"],
    [/\/notifications\/[^/]+\/read$/, "#notification-view"]
  ]) {
    await page.route(pattern, async request => {
      const loading = page.locator(panel);
      const fred = loading.locator("svg");
      await fred.waitFor({ timeout: 4000 });
      const box = await fred.boundingBox();
      assert.equal(box.width, 192);
      assert.equal(box.height, 150);
      const animations = await fred.evaluate(svg => svg.getAnimations({ subtree: true })
        .map(animation => animation.effect.getTiming().duration));
      assert.equal(animations.length === 0, reduced);
      assert(animations.every(duration => duration === 4800));
      const positions = await fred.evaluate(svg => {
        const running = svg.getAnimations({ subtree: true });
        for (const animation of running) {
          animation.pause();
          animation.currentTime = 1920;
        }
        const positions = [...svg.querySelectorAll(".letter")].map(letter => letter.getBoundingClientRect().top);
        for (const animation of running) animation.play();
        return positions;
      });
      assert(positions[0] > positions[1] && positions[1] > positions[2]);
      assert.equal(await loading.getByRole("status").textContent(), "Loading notification…");
      assert.equal(await loading.getByRole("link").count(), 0);
      await request.continue();
    }, { times: 1 });
  }
}

async function routeCheck() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-notification-route-"));
  let provider, app, browser;
  const route = id => "/#notification/" + encodeURIComponent(id);
  const activeRoute = route("route:active");
  const debugId = "debug:" + randomUUID();
  try {
    provider = await localProvider(root, wsServer, original);
    const token = randomUUID();
    app = await start(root, token, provider);
    const create = async name => (await app.api("/agents", "POST", { project_key: "atlas", agent: "codex",
      name, prompt: app.prompt, start: false, client_request_id: randomUUID() })).agent;
    const active = await create("Active route fixture");
    const archived = await create("Archived route fixture");
    await app.api("/agents/" + encodeURIComponent(archived.key) + "/archive", "POST", {});
    const time = new Date().toISOString();
    const record = (id, agent, title, fields = {}) => ({
      id, agent_key: agent.key, agent_name: agent.name, project_key: "atlas", kind: "agent", target_type: "agent",
      target_state: "active", title, detail: title + " details", created_at: time, url: route(id), ...fields
    });
    const records = [
      record("route:active", active, "Active receipt"),
      record("route:archived", archived, "Archived receipt", { target_state: "archived" }),
      record("route:missing", { key: "deleted-fixture", name: "Deleted route fixture" }, "Missing target receipt"),
      record("route:queue", archived, "Queue processing failed", { target_state: "archived",
        kind: "queue_process_failed", target_type: "queue_work", queue_work_batch_id: "synthetic-batch", resolved_at: time }),
      record(debugId, active, "Debugger receipt", { debug: true })
    ];
    const retained = path.join(root, original ? "logs/push_notifications.json" : "push-notifications.json");
    if (original) {
      fs.writeFileSync(retained + ".fixture", JSON.stringify(records));
      fs.renameSync(retained + ".fixture", retained);
    } else {
      writeSetting(retained, JSON.stringify(Object.fromEntries(records.map(row => [row.id, row]))));
    }

    browser = await chromium.launch(chromeLaunchOptions(root));
    const viewport = process.argv.includes("--route-phone") ? { width: 390, height: 844 } : { width: 1440, height: 900 };
    const context = await browser.newContext({ viewport });
    await context.route("**/*", route => new URL(route.request().url()).origin === app.base ? route.continue() : route.abort());
    const signIn = await context.newPage();
    await settings(signIn, app.base, token);
    await signIn.close();
    for (const [id, expected, agent, title, details] of [
      ["active", "active", active],
      ["archived", "archived", archived],
      ["missing", "missing", null, "Missing target receipt", ["Original agent is not available", "Open agents"]],
      ["queue", "archived", null, "Queue processing failed", ["Queue processing failed details", "synthetic-batch", "Open archived agent"]],
      ["expired", null, null, "Notification not found", ["This notification is no longer in Tycho's retained history."]]
    ]) {
      const page = await context.newPage();
      page.setDefaultTimeout(12000);
      const direct = route("route:" + id);
      if (id === "missing" && !original && !process.argv.includes("--route-baseline")) {
        await checkNotificationLoading(page, viewport.width === 390);
      }
      const receipt = notificationRead(direct, page);
      await page.goto(app.base + direct);
      const response = await receipt;
      assert.equal(response.status(), expected ? 200 : 404);
      const result = await response.json();
      if (expected) {
        assert.equal(result.notification.target_state, expected);
        assert(result.notification.read_at, "Direct link did not mark the original receipt read");
      }
      let visible;
      if (agent) visible = [await expectConversation(page, agent), "Conversation"];
      else {
        await page.getByRole("heading", { name: title, exact: true }).first().waitFor();
        for (const text of details) await page.getByText(text, { exact: true }).first().waitFor();
        assert.equal(new URL(page.url()).hash, new URL(direct, app.base).hash);
        visible = [title, ...details];
      }
      console.log(JSON.stringify({ target, case: id, httpStatus: response.status(), targetState: expected,
        routeHash: new URL(direct, app.base).hash, outcomeHash: new URL(page.url()).hash, visible }));
      if (id === "queue") {
        await page.getByRole("link", { name: "Open archived agent", exact: true }).click();
        await expectConversation(page, archived);
        console.log(JSON.stringify({ target, case: "queue action", outcomeHash: new URL(page.url()).hash }));
      }
      await page.close();
    }
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    await settings(page, app.base);
    const mode = original ? "original" : process.argv.includes("--route-baseline") ? "baseline" : "current";
    const receiptPath = activeRoute.replace("/#notification/", "/notifications/");
    const beforeRetry = (await app.api(receiptPath)).notification.read_at;
    assert(beforeRetry);
    const cold = await offlineTarget(page, app, activeRoute, active, mode);
    assert.equal(cold.offline.kind, original ? "retained read" : "controller");
    console.log(JSON.stringify({ target, case: "offline cold", ...cold }));
    if (!original && mode === "current") {
      await page.evaluate(() => { location.hash = "#settings"; });
      await page.locator("#settings-push-notifications").waitFor();
      const warm = await offlineTarget(page, app, activeRoute, active);
      assert.equal(warm.offline.kind, "retained read");
      console.log(JSON.stringify({ target, case: "offline warm", ...warm }));
    }
    assert.equal((await app.api(receiptPath)).notification.read_at, beforeRetry);
    if (!original && process.argv.includes("--click")) {
      await chromeClick(app, route(debugId), active.key, token, { checkSettings: false });
    }
    assert.equal(provider.accepted.length, 0);
    console.log(JSON.stringify({ target, chrome: browser.version(), viewport, originalReceiptPreserved: true, fixturePushSends: 0 }));
  } finally {
    if (browser) await browser.close();
    if (app) await app.stop();
    if (provider) await provider.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function macosPwaCheck() {
  assert.equal(process.platform, "darwin");
  assert(!original, "Use the rebuild's CRuby source or macOS binary");
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-dock-pwa-"));
  let provider, app, context, cdp, manifestId;
  let installed = false;
  try {
    const home = path.join(fs.realpathSync(root), "home");
    const applications = path.join(home, "Applications");
    fs.mkdirSync(applications, { recursive: true });
    const env = { HOME: home, CFFIXED_USER_HOME: home, TMPDIR: root, PATH: process.env.PATH };
    const appleProbe = path.join(__dirname, "../platform/macos_dock_access.rb");
    const probe = (...args) => execFileSync("/usr/bin/ruby", [appleProbe, ...args], { env, encoding: "utf8" });
    assert.equal(fs.realpathSync(probe("--applications-folder").trim()), applications);
    const access = JSON.parse(probe());
    assert(access.console_user_matches && access.dock_running, "A logged-in macOS session with the Dock is required");
    console.log(JSON.stringify({ check: "macOS Dock access", ...access }));

    provider = await localProvider(root, wsServer);
    const token = randomUUID();
    app = await start(root, token, provider);
    const chrome = chromeLaunchOptions(root);
    context = await chromium.launchPersistentContext(path.join(home, "profile"), {
      ...chrome, env, headless: false,
      // Chrome's own proxy rules leave loopback direct. Playwright's proxy
      // option overrides the implicit loopback bypass.
      args: [...chrome.args, "--proxy-server=http://127.0.0.1:9"]
    });
    const tab = context.pages()[0] || await context.newPage();
    await settings(tab, app.base, token);
    await tab.goto(app.base + "/");
    await tab.locator("#app:not([hidden])").waitFor();
    cdp = await context.newCDPSession(tab);
    manifestId = app.base + "/";
    await cdp.send("PWA.install", { manifestId });
    installed = true;
    await cdp.send("PWA.changeAppUserSettings", { manifestId, displayMode: "standalone" });
    const shimPath = await until(() => {
      const bundle = fs.readdirSync(applications, { recursive: true, withFileTypes: true })
        .find(file => file.isDirectory() && file.name.endsWith(".app"));
      if (!bundle) return null;
      const directory = path.join(bundle.parentPath, bundle.name);
      return fs.existsSync(path.join(directory, "Contents", "Info.plist")) ? directory : null;
    }, "the installed app shim in the disposable Applications folder");
    const shim = JSON.parse(execFileSync("/usr/bin/plutil",
      ["-convert", "json", "-o", "-", path.join(shimPath, "Contents", "Info.plist")], { encoding: "utf8" }));
    const appId = shim.CrAppModeShortcutID;
    assert.match(appId, /^[a-p]{32}$/);
    assert(shim.CFBundleIdentifier.includes(appId));
    console.log(JSON.stringify({ check: "installed app identity", target, manifestPath: "/",
      appId, bundleIdentifier: shim.CFBundleIdentifier, launcherInDisposableHome: true }));

    const [page] = await Promise.all([
      context.waitForEvent("page", { timeout: 15000 }),
      cdp.send("PWA.launch", { manifestId })
    ]);
    await page.locator("#app:not([hidden])").waitFor();
    const browserState = await page.evaluate(() => ({
      standalone: matchMedia("(display-mode: standalone)").matches,
      notificationPermission: Notification.permission,
      badgeApi: typeof navigator.setAppBadge === "function" && typeof navigator.clearAppBadge === "function"
    }));
    assert(browserState.standalone);
    console.log(JSON.stringify({ check: "standalone app", ...browserState }));

    const agents = [];
    for (const name of ["Dock read fixture A", "Dock read fixture B"]) {
      const { agent } = await app.api("/agents", "POST", { name, project_key: "atlas", agent: "codex",
        prompt: app.prompt, start: true, client_request_id: randomUUID() });
      agents.push(agent);
    }
    const expectBadge = count => page.waitForFunction(expected =>
      document.querySelector("#agent-switcher-trigger")?.getAttribute("data-unread") === expected,
    count ? String(count) : null);
    const observeDock = count => {
      if (!access.accessibility_trusted) return null;
      return until(() => {
        const item = JSON.parse(probe("--dock-item", shimPath));
        return item && (item.status_label || "") === (count ? String(count) : "") ? item : null;
      }, "the installed Dock item's status " + (count || "clear"));
    };
    await expectBadge(2);
    const dockSamples = [await observeDock(2)];
    for (const [index, agent] of agents.entries()) {
      await page.evaluate(key => { location.hash = "#agent/" + encodeURIComponent(key); }, agent.key);
      await expectConversation(page, agent);
      await expectBadge(1 - index);
      dockSamples.push(await observeDock(1 - index));
    }
    assert.equal(provider.accepted.length, 0);
    console.log(JSON.stringify({ check: "installed app unread and read", foregroundBadge: [2, 1, 0],
      dockBadgeObserved: dockSamples.every(Boolean), dockSamples, fixturePushSends: provider.accepted.length }));
  } finally {
    try {
      if (installed) {
        await cdp.send("PWA.uninstall", { manifestId });
        console.log(JSON.stringify({ check: "fixture cleanup", appUninstalled: true }));
      }
    } finally {
      if (context) await context.close();
      if (app) await app.stop();
      if (provider) await provider.close();
      fs.rmSync(root, { recursive: true, force: true });
    }
  }
}

async function browserStates(browser, app, token) {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const page = await context.newPage();
  const protocol = await context.newCDPSession(page);
  const alias = "http://push-fixture.test";
  let missing;
  await context.route("**/*", async route => {
    const url = new URL(route.request().url());
    if ([app.base, missing?.base].includes(url.origin)) return route.continue();
    if (url.origin !== alias) return route.abort();
    const response = await route.fetch({ url: app.base + url.pathname + url.search, maxRedirects: 0 });
    return route.fulfill({ response });
  });
  const state = async (base, label, detail) => {
    const panel = await settings(page, base, token);
    await panel.getByText(label, { exact: true }).waitFor();
    if (detail) await panel.getByText(detail, { exact: false }).first().waitFor();
    assert(await panel.getByRole("button", { name: "Enable notifications" }).isDisabled());
  };
  try {
    const { targetInfo } = await protocol.send("Target.getTargetInfo");
    await protocol.send("Browser.setPermission", {
      browserContextId: targetInfo.browserContextId, origin: app.base, permission: { name: "notifications" }, setting: "denied"
    });
    await state(app.base, "Blocked", "Notification permission is blocked in this browser");
    await state(alias, "Unsupported", "Browser push requires HTTPS except localhost.");

    const missingRoot = path.join(app.root, "missing-keys");
    fs.mkdirSync(missingRoot);
    missing = await start(missingRoot, token, app.provider, { missingKeys: true });
    await state(missing.base, "Missing keys", "VAPID keys are unavailable");

    await context.addInitScript(() => { delete globalThis.PushManager; });
    await page.goto("about:blank");
    await state(app.base, "Unsupported", "Push API unavailable in this browser");
    return ["denied", "insecure origin", "missing keys", "unavailable Push API"];
  } finally {
    if (missing) await missing.stop();
    await context.close();
  }
}

async function lifecycle(page, panel, app, provider) {
  const { btn, subscription } = await pushSettings(page, panel);
  const originalSub = await subscription();
  provider.failNext(429);
  await btn("Test").click();
  const statusFor = endpoint => app.api("/push/status", "POST", { endpoint });
  await until(async () => (await statusFor(originalSub.endpoint)).last_response_code === 429,
    "Transient provider failure was not recorded");
  assert.equal((await statusFor(originalSub.endpoint)).subscribed, true);
  provider.failNext(410);
  await btn("Test").click();
  await panel.getByText("Subscription expired; enable notifications again", { exact: true }).waitFor();
  assert.equal((await statusFor(originalSub.endpoint)).subscribed, false);
  assert(await subscription(), "The browser still holds the retired subscription until renew");
  await btn("Enable notifications").click();
  await panel.getByText("This browser is subscribed", { exact: false }).waitFor();
  const renewed = await subscription();
  assert(renewed.endpoint !== originalSub.endpoint);
  return { transientKept: true, permanentRetired: true, browserRenewed: true };
}

async function automaticAgent(page, app, provider) {
  const before = provider.accepted.length;
  const agent = (await app.api("/agents", "POST", {
    project_key: "atlas", agent: "codex", name: "Unread fixture", prompt: app.prompt,
    start: true, client_request_id: randomUUID()
  })).agent;
  await until(() => { provider.check(); return provider.accepted.length === before + 1; }, "Automatic completion did not reach relay");
  const notification = await shown(page, "hq:agents");
  assert.equal(notification.title, "Done", notification.body);
  assert(notification.body.includes("café"));
  const mark = original ? page.getByLabel(/1 unread agent/i).first() : page.locator(".header-mark[data-unread='1']");
  await mark.waitFor();
  const retained = await app.api(notification.url.replace("/#notification/", "/notifications/"));
  assert.equal(retained.notification.agent_key, agent.key);
  await page.goto(app.base + notification.url);
  await page.waitForURL("**/#agent/" + agent.key);
  await page.getByRole("heading", { name: "Unread fixture", exact: true }).first().waitFor();
  await mark.waitFor({ state: "hidden" });
  return { automaticCompletion: true, foregroundUnreadIndicatorSetAndCleared: true, tag: "hq:agents" };
}

async function nativeAgentChoice(page, app, provider) {
  const previous = provider.accepted.length;
  fs.writeFileSync(path.join(app.root, "workspace", "outcome"), "no_action_needed");
  const agent = (await app.api("/agents", "POST", {
    project_key: "atlas", agent: "codex", name: "No notification fixture", prompt: app.prompt,
    start: true, client_request_id: randomUUID()
  })).agent;
  await until(async () => (await app.api("/agents/" + agent.key)).agent.finished_at,
    "The second synthetic agent did not finish");
  const panel = await settings(page, app.base);
  const debuggerPanel = panel.locator("#notification-debugger");
  if (!(await debuggerPanel.evaluate(section => section.open))) await debuggerPanel.locator("summary").first().click();
  await debuggerPanel.getByLabel("Agent session ID or Tycho key").fill("daily-proof-thread");
  const preview = debuggerPanel.getByRole("button", { name: "Preview notification" });
  const send = debuggerPanel.getByRole("button", { name: "Send to this browser" });
  await preview.click();
  const choices = debuggerPanel.getByLabel("Multiple agents match. Choose one.");
  await choices.waitFor();
  assert(await send.isDisabled());
  assert.equal(await choices.locator("option").count(), 3);
  await choices.selectOption(agent.key);
  await preview.click();
  await debuggerPanel.locator("[data-notification-debug-preview]").getByText(/No notification fixture ·/).waitFor();
  assert.equal(await send.isDisabled(), false);
  assert.equal(await debuggerPanel.locator("[data-notification-debug-status]").boundingBox(), null);
  await delay(2100);
  assert.equal(provider.accepted.length, previous);
  return { nativeSessionMatches: 2, selectedOneTarget: true, noActionNeededSends: 0 };
}

async function unsupportedRestart(browser, provider, root, runtime, command) {
  const token = randomUUID();
  const context = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  let app;
  try {
    app = await start(root, token, provider, { runtime, command });
    const base = app.base;
    await context.route("**/*", route => new URL(route.request().url()).origin === base ? route.continue() : route.abort());
    await context.addInitScript(() => { Reflect.deleteProperty(globalThis, "PushManager"); });
    const observe = async (signIn) => {
      const panel = await settings(page, base, signIn ? token : undefined, runtime === "--reference");
      await panel.getByText("Unsupported", { exact: true }).waitFor();
      await panel.getByText("Push API unavailable in this browser", { exact: true }).waitFor();
      assert(await panel.getByRole("button", { name: "Enable notifications" }).isDisabled());
      assert.deepEqual(await page.evaluate(() => ({
        secure: isSecureContext, worker: "serviceWorker" in navigator,
        notification: "Notification" in window, push: "PushManager" in window
      })), { secure: true, worker: true, notification: true, push: false });
      assert.equal(await signInField(page).isVisible(), false);
      assert.equal(new URL(page.url()).hash, "#settings");
    };
    await observe(true);
    const config = await app.api("/push/config");
    assert(config.configured && config.public_key);
    const p256 = createECDH("prime256v1");
    const endpoint = provider.origin + "/push/restart-fixture";
    await app.api("/push/subscriptions", "POST", { endpoint, keys: {
      p256dh: p256.generateKeys().toString("base64url"), auth: randomBytes(16).toString("base64url")
    }});
    const subscription = () => app.api("/push/status", "POST", { endpoint });
    assert.equal((await subscription()).subscribed, true);
    app = await app.restart();
    const after = await app.api("/push/config");
    assert.equal(after.public_key, config.public_key);
    assert.equal(after.subscription_count, 1);
    assert.equal((await subscription()).subscribed, true);
    await observe(false);
    await app.api("/push/subscriptions", "DELETE", { endpoint });
    assert.equal((await subscription()).subscribed, false);
    provider.check();
    assert.equal(provider.accepted.length, 0);
    console.log(JSON.stringify({ target: runtime, chrome: browser.version(), viewport: [390, 844],
      unsupportedBeforeRestart: true, unsupportedAfterRestart: true, enableDisabled: true,
      authenticatedRouteRestored: true, vapidKeyPreserved: true, subscriptionPreserved: true, pushSends: 0 }));
  } finally {
    await context.close();
    if (app) await app.stop();
  }
}

async function compareUnsupportedRestart() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-notification-restart-"));
  let provider, browser;
  try {
    provider = await localProvider(root, wsServer);
    browser = await chromium.launch(chromeLaunchOptions(root));
    const cases = ["--reference", "--ruby", "--binary"];
    for (const [index, command] of process.argv.slice(3).entries()) {
      const sample = path.join(root, "case-" + index);
      fs.mkdirSync(sample);
      await unsupportedRestart(browser, provider, sample, cases[index], command);
    }
  } finally {
    if (browser) await browser.close();
    if (provider) await provider.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function firefoxProfile(root, name, provider) {
  const profile = path.join(root, name);
  fs.mkdirSync(profile);
  execFileSync(certutil, ["-N", "-d", "sql:" + profile, "--empty-password"]);
  execFileSync(certutil, ["-A", "-d", "sql:" + profile, "-n", "Notification fixture CA",
    "-t", "C,,", "-i", provider.cert]);
  return firefox.launchPersistentContext(profile, {
    ...(fanout ? { executablePath: process.env.TYCHO_TEST_FIREFOX } : {}),
    headless: !headedFanout, colorScheme: "dark", viewport: { width: 1440, height: 900 },
    env: { HOME: root, TMPDIR: root, PATH: process.env.PATH, ...(headedFanout ? {
      DISPLAY: process.env.DISPLAY, XAUTHORITY: process.env.XAUTHORITY,
      DBUS_SESSION_BUS_ADDRESS: process.env.DBUS_SESSION_BUS_ADDRESS,
      MOZ_ENABLE_WAYLAND: "0"
    } : {}) },
    proxy: { server: "http://127.0.0.1:9", bypass: "localhost,127.0.0.1" },
    firefoxUserPrefs: {
      "alerts.useSystemBackend": false,
      "browser.link.open_newwindow": 3, "browser.tabs.loadInBackground": false,
      "browser.newtabpage.enabled": false,
      "dom.push.enabled": true, "dom.push.connection.enabled": true,
      "dom.push.serverURL": provider.origin.replace("https:", "wss:") + "/socket",
      "dom.push.requestTimeout": 6000, "dom.webnotifications.enabled": true,
      "permissions.default.desktop-notification": 1, "network.proxy.allow_hijacking_localhost": false
    }
  });
}

async function enabledFirefox(context, base, token) {
  const page = context.pages()[0] || await context.newPage();
  page.setDefaultTimeout(15000);
  const panel = await settings(page, base, token);
  await panel.getByText("This browser is not subscribed", { exact: false }).waitFor();
  await panel.getByRole("button", { name: "Enable notifications", exact: true }).click();
  await panel.getByText("This browser is subscribed", { exact: false }).waitFor();
  const subscription = await (await pushSettings(page, panel)).subscription();
  assert(subscription?.endpoint);
  return { page, channel: subscription.endpoint.split("/").at(-1) };
}

function x11(...args) {
  return execFileSync("xdotool", args, { encoding: "utf8", timeout: 5000 }).trim();
}

async function expectTabVisibility(tycho, control, selected) {
  const sample = async page => page.evaluate(() => ({ visibility: document.visibilityState, focused: document.hasFocus() }));
  let observed;
  try {
    return await until(async () => {
      const [tychoState, controlState] = await Promise.all([sample(tycho), sample(control)]);
      observed = { selected, tycho: tychoState, control: controlState };
      const selectedState = observed[selected];
      const backgroundState = observed[selected === "tycho" ? "control" : "tycho"];
      if (selectedState.visibility !== "visible" || backgroundState.visibility !== "hidden" || backgroundState.focused) return null;
      return !headedFanout || selectedState.focused ? observed : null;
    }, selected + " tab selected with the other tab hidden");
  } catch (error) {
    throw new Error(error.message + ". Last Firefox state " + JSON.stringify(observed), { cause: error });
  }
}

async function selectFanoutTabs(context, tycho) {
  await tycho.bringToFront();
  const windowId = headedFanout ? x11("getactivewindow") : null;
  const openTab = () => {
    if (headedFanout) {
      assert.match(x11("getwindowname", windowId), /Tycho/);
      x11("key", "--clearmodifiers", "ctrl+t");
      return;
    }
    // Firefox Playwright newPage() opens a separate window. A browser link
    // creates a tab without requiring a GUI on the host.
    return tycho.evaluate(() => {
      const link = document.createElement("a");
      link.id = "fixture-tab-link";
      link.textContent = "Open the fixture control tab";
      link.href = "about:blank";
      link.target = "_blank";
      Object.assign(link.style, { position: "fixed", bottom: "12px", left: "12px", zIndex: "3000" });
      document.body.append(link);
    }).then(() => tycho.locator("#fixture-tab-link").click());
  };
  const [control] = await Promise.all([context.waitForEvent("page", { timeout: 12000 }), openTab()]);
  if (headedFanout) {
    await control.waitForURL(url => ["about:blank", "about:newtab"].includes(url.href));
    assert.equal(x11("getactivewindow"), windowId);
    // Ctrl+T focuses the address field. Put native focus in the blank page.
    x11("mousemove", "--window", windowId, "400", "300", "click", "1");
  } else {
    await control.waitForURL("about:blank");
    await control.bringToFront();
  }
  const transitions = [await expectTabVisibility(tycho, control, "control")];
  if (headedFanout) x11("key", "--clearmodifiers", "ctrl+Page_Up");
  else await tycho.bringToFront();
  transitions.push(await expectTabVisibility(tycho, control, "tycho"));
  if (!headedFanout) await tycho.evaluate(() => document.getElementById("fixture-tab-link").remove());
  if (headedFanout) x11("key", "--clearmodifiers", "ctrl+Page_Down");
  else await control.bringToFront();
  transitions.push(await expectTabVisibility(tycho, control, "control"));
  if (headedFanout) assert.equal(x11("getactivewindow"), windowId);
  return { control, windowId, transitions };
}

async function runFanout() {
  assert(!original, "Use the rebuilt host for the two-profile check");
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-notification-fanout-"));
  const contexts = [];
  let provider, app, windowManager;
  try {
    if (headedFanout) {
      windowManager = spawn("openbox", [], { stdio: "ignore" });
      await until(() => {
        try { return execFileSync("wmctrl", ["-m"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).includes("Openbox"); }
        catch { return false; }
      }, "the Openbox window manager");
    }
    provider = await localProvider(root, wsServer);
    const token = randomUUID();
    app = await start(root, token, provider);
    contexts.push(await firefoxProfile(root, "profile-a", provider));
    const a = await enabledFirefox(contexts[0], app.base, token);
    const tabs = await selectFanoutTabs(contexts[0], a.page);
    contexts.push(await firefoxProfile(root, "profile-b", provider));
    const b = await enabledFirefox(contexts[1], app.base, token);
    assert.notEqual(a.channel, b.channel);
    const newB = await contexts[1].newPage();
    await newB.goto("about:blank");
    await b.page.close();
    assert.deepEqual(contexts[1].pages().map(page => page.url()), ["about:blank"]);
    assert.equal((await app.api("/push/config")).subscription_count, 2);
    if (headedFanout) {
      x11("windowactivate", "--sync", tabs.windowId);
      assert.equal(x11("getactivewindow"), tabs.windowId);
    } else await tabs.control.bringToFront();
    tabs.transitions.push(await expectTabVisibility(a.page, tabs.control, "control"));
    if (headedFanout && process.env.TYCHO_FANOUT_EVIDENCE) {
      execFileSync("scrot", ["-o", path.join(process.env.TYCHO_FANOUT_EVIDENCE, "fanout-selected-tab.png")]);
    }
    console.log(JSON.stringify({ check: "fanout-visibility", target, mode: headedFanout ? "X11 headed" : "headless",
      sameX11Window: headedFanout ? true : null, transitions: tabs.transitions, noTychoPageInSecondProfile: true }));

    const seen = [];
    for (const name of ["First automatic fixture", "Second automatic fixture"]) {
      const prior = provider.accepted.length;
      const created = await app.api("/agents", "POST", { project_key: "atlas", agent: "codex", name,
        prompt: app.prompt, start: true, client_request_id: randomUUID() });
      await until(() => { provider.check(); return provider.accepted.length >= prior + 2; },
        "The provider did not receive one delivery for each browser");
      const delivered = provider.accepted.slice(prior);
      assert.equal(delivered.length, 2);
      assert.deepEqual(delivered.map(push => push.channelID).sort(), [a.channel, b.channel].sort());
      await until(() => delivered.every(push => provider.acknowledgements.some(ack =>
        ack.channelID === push.channelID && ack.version === push.version && ack.code === 100)),
      "Each Firefox profile must acknowledge its encrypted message");
      assert.equal(await a.page.evaluate(() => document.visibilityState), "hidden");
      assert.deepEqual(contexts[1].pages().map(page => page.url()), ["about:blank"]);
      const message = await shown(a.page, "hq:agents", item => item.body.includes(name));
      assert.equal(message.title, "Done", message.body);
      assert(message.body.includes(name));
      const record = await app.api(message.url.replace("/#notification/", "/notifications/"));
      assert.equal(record.notification.agent_key, created.agent.key);
      seen.push({ key: created.agent.key, route: message.url });
    }

    await newB.bringToFront();
    const readBadge = value => newB.waitForFunction(count => {
      const badge = document.querySelector(".header-mark");
      return badge && badge.getAttribute("data-unread") === (count > 0 ? String(count) : null);
    }, value);
    let panel = await settings(newB, app.base);
    await panel.getByText("This browser is subscribed", { exact: false }).waitFor();
    await readBadge(2);
    const latest = await shown(newB, "hq:agents");
    assert.equal(latest.url, seen[1].route);
    assert.equal(await newB.evaluate(async () => {
      const registration = await navigator.serviceWorker.ready;
      return (await registration.getNotifications({ tag: "hq:agents" })).length;
    }), 1);
    assert.equal(await a.page.evaluate(async () => {
      const registration = await navigator.serviceWorker.ready;
      return (await registration.getNotifications({ tag: "hq:agents" })).length;
    }), 1);
    app = await app.restart();
    // Keep both notifications unread across two host poll intervals after restart.
    await delay(4500);
    assert.equal(provider.accepted.length, 4, "Restart and unread polls must not redeliver either event");
    for (const [index, item] of seen.entries()) {
      await newB.goto(app.base + item.route);
      await newB.waitForURL("**/#agent/" + item.key);
      await readBadge(1 - index);
    }
    assert.equal(provider.accepted.length, 4);

    panel = await settings(newB, app.base);
    await panel.locator("#notification-debugger > summary").click();
    await panel.getByLabel("Agent session ID or Tycho key").fill(seen[1].key);
    await panel.getByLabel("Notification type").selectOption("failed");
    await panel.getByRole("button", { name: "Preview notification", exact: true }).click();
    await panel.locator("[data-notification-debug-preview]").getByText("Preview only; nothing sent", { exact: true }).waitFor();
    assert.equal(provider.accepted.length, 4);
    await panel.getByRole("button", { name: "Send to this browser", exact: true }).click();
    await until(() => { provider.check(); return provider.accepted.length >= 5; }, "Missing scoped debugger push");
    const debug = provider.accepted[4];
    assert.equal(debug.channelID, b.channel);
    await until(() => provider.acknowledgements.some(ack => ack.channelID === b.channel &&
      ack.version === debug.version && ack.code === 100), "Missing Firefox debugger acknowledgement");
    const debugMessage = await shown(newB, "hq:agents", item => item.title === "Failed");
    assert.match(debugMessage.url, /^\/#notification\/debug%3A/);
    assert.equal(debugMessage.title, "Failed");
    assert.equal(provider.accepted.length, 5);
    console.log(JSON.stringify({ target, firefox: "142.0.1", subscriptions: 2, automaticEvents: 2,
      perSubscriptionAutomaticDeliveries: [2, 2], acknowledgedAutomaticDeliveries: 4,
      hiddenPage: true, noPage: true, unreadHostRestart: true, duplicatePushes: 0,
      recordsPerTag: [1, 1], observedForegroundBadges: [2, 1, 0], scopedDebuggerDeliveries: [0, 1] }));

    for (const context of contexts.splice(0)) await context.close();
    await checkWorker(app);
    await chromeClick(app, debugMessage.url, seen[1].key, token, { offline: true, checkSettings: false });
  } finally {
    for (const context of contexts) await context.close();
    windowManager?.kill();
    if (app) await app.stop();
    if (provider) await provider.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function run() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-notifications-"));
  let provider, app, context;
  try {
    provider = await localProvider(root, wsServer, original);
    const token = randomUUID();
    app = await start(root, token, provider);
    context = await firefoxProfile(root, "browser", provider);
    let page = context.pages()[0] || await context.newPage();
    page.setDefaultTimeout(12000);
    let panel = await settings(page, app.base, token);
    const enable = panel.getByRole("button", { name: "Enable notifications", exact: true });
    await panel.getByText("This browser is not subscribed", { exact: false }).waitFor();
    const visits = [];
    page.on("response", response => {
      const url = new URL(response.url());
      if (url.pathname.startsWith("/push/") || url.pathname === "/service-worker.js") {
        visits.push([url.pathname, response.status()]);
      }
    });
    await enable.click();
    try {
      await panel.getByText("This browser is subscribed", { exact: false }).waitFor();
    } catch (error) {
      provider.check();
      const browserState = await page.evaluate(async () => ({
        permission: Notification.permission, secure: isSecureContext,
        registration: (await navigator.serviceWorker.getRegistration("/"))?.active?.state
      }));
      throw new Error("Could not subscribe: " + [await panel.innerText(),
        JSON.stringify({ browserState, visits, relay: provider.activity })].join("\n"), { cause: error });
    }
    const guarded = await fetch(app.base + "/push/config");
    assert.equal(guarded.status, 401);
    assert.equal(await page.evaluate(async () => (await navigator.serviceWorker.ready).scope), app.base + "/");

    const resultPromise = page.waitForResponse(response => new URL(response.url()).pathname === "/push/test");
    await panel.getByRole("button", { name: "Test", exact: true }).click();
    const result = await (await resultPromise).json();
    if (result.sent !== 1) {
      provider.check();
      throw new Error("The provider did not accept the foreground test: " +
        JSON.stringify({ delivery: result, relay: provider.activity }));
    }
    assert.equal(provider.accepted.length, 1);
    const first = await shown(page, "hq:test");
    assert.deepEqual([first.title, first.body, first.url],
      ["Test notification", "Push notifications are working.", "/#setup"]);
    await until(() => provider.acknowledgements.some(ack => ack.version === "1" && ack.code === 100),
      "Firefox did not acknowledge native push delivery");
    assert.deepEqual(provider.accepted.map(({ urgency, ttl }) => ({ urgency, ttl })), [{ urgency: "normal", ttl: 120 }]);

    // There is no Tycho window when the second push arrives.
    const client = await context.newPage();
    await client.goto("about:blank");
    await page.close();
    const endpoint = provider.accepted[0].channelID;
    const second = await fetch(app.base + "/push/test", {
      method: "POST", headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: JSON.stringify({ endpoint: provider.origin + "/push/" + endpoint })
    });
    assert.equal((await second.json()).sent, 1);
    await until(() => provider.acknowledgements.some(ack => ack.version === "2" && ack.code === 100),
      "Firefox did not acknowledge push with no app window");
    page = client;
    panel = await settings(page, app.base);
    assert.equal((await shown(page, "hq:test")).title, "Test notification");
    await panel.getByText("This browser is subscribed", { exact: false }).waitFor();
    const variantResults = [];
    if (process.argv.includes("--variants")) {
      variantResults.push(await automaticAgent(page, app, provider));
      if (!original) variantResults.push(await nativeAgentChoice(page, app, provider));
      panel = await settings(page, app.base);
      variantResults.push(await debuggerVariants(page, panel, app, provider));
      await page.setViewportSize({ width: 390, height: 844 });
      panel = await settings(page, app.base);
      variantResults.push(await debuggerVariants(page, panel, app, provider));
      panel = await settings(page, app.base);
      if (!original) variantResults.push(await lifecycle(page, panel, app, provider));
    }
    await panel.getByRole("button", { name: "Disable", exact: true }).click();
    await panel.getByText("This browser is not subscribed", { exact: false }).waitFor();
    await until(() => provider.unregisters === (process.argv.includes("--variants") && !original ? 2 : 1), "Firefox did not unregister the subscription");
    assert.equal(await page.evaluate(async () => (await navigator.serviceWorker.ready).pushManager.getSubscription()), null);
    provider.check();
    if (process.argv.includes("--click")) {
      const last = variantResults.findLast(result => result.route);
      await context.close();
      context = null;
      await checkWorker(app);
      await chromeClick(app, last.route, last.agentKey, token);
    }
    const results = variantResults.map(({ route, agentKey, ...result }) => result);
    const acknowledged = provider.acknowledgements.filter(ack => ack.code === 100).length;
    assert.equal(acknowledged, provider.accepted.length, "Firefox must acknowledge every accepted fixture delivery");
    console.log(JSON.stringify({ target, browser: "Firefox 142.0.1",
      permission: "granted", registration: "root", generalPushAccepted: 2,
      totalAccepted: provider.accepted.length, browserAcks: acknowledged, backgroundNoWindow: true,
      nativeWorkerNotifications: true, browserUnregistered: true, variantResults: results, providerCredentialsInEvidence: false }));
  } finally {
    if (context) await context.close();
    if (app) await app.stop();
    if (provider) await provider.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function localSmoke() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-settings-push-"));
  let provider, app, browser, socket;
  try {
    provider = await localProvider(root, wsServer);
    const token = randomUUID();
    app = await start(root, token, provider);
    browser = await chromium.launch(chromeLaunchOptions(root));
    const context = await browser.newContext({ viewport: { width: 1440, height: 1000 } });
    await context.route("**/*", route => new URL(route.request().url()).origin === app.base ? route.continue() : route.abort());
    await context.addInitScript(() => { Reflect.deleteProperty(window, "PushManager"); });
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    const panel = await settings(page, app.base, token);
    const state = panel.getByText("Unsupported", { exact: true });
    await state.waitFor();
    assert(await panel.getByRole("button", { name: "Enable notifications" }).isDisabled());
    await page.getByRole("button", { name: "Configuration", exact: true }).click();
    await page.getByLabel("Color mode", { exact: true }).selectOption("light");
    await page.getByText("Edit or import theme JSON", { exact: true }).click();
    const themeJSON = page.getByLabel("Theme JSON", { exact: true });
    await themeJSON.fill("Unsaved integration fixture");
    await page.route("**/ui/fragments/settings", async route => {
      const response = await route.fetch();
      const body = (await response.text()).replace('id="settings-connection"', 'id="settings-connection" data-fixture-refreshed');
      await route.fulfill({ response, body });
    }, { times: 1 });
    const settingsRead = page.waitForResponse(response => new URL(response.url()).pathname === "/ui/fragments/settings");
    await page.getByLabel("More actions", { exact: true }).click();
    await page.getByRole("button", { name: "Recheck status", exact: true }).click();
    const settingsReply = await settingsRead;
    assert.equal(settingsReply.status(), 200);
    await settingsReply.finished();
    await page.locator("#settings-connection[data-fixture-refreshed]").waitFor({ state: "attached" });
    assert.equal(await themeJSON.inputValue(), "Unsaved integration fixture");
    await page.getByRole("button", { name: "Notifications", exact: true }).click();
    await state.waitFor();
    assert.equal(await page.locator("html").getAttribute("data-appearance"), "light");
    assert.equal(await page.evaluate(() => localStorage.getItem("hq.remote.appearance")), "light");
    const worker = await context.request.get(app.base + "/service-worker.js");
    assert.equal(worker.status(), 200);
    assert.match(await worker.text(), /notificationclick/);
    assert.equal((await context.request.get(app.base + "/push/config")).status(), 401);
    assert.equal((await context.request.get(app.base + "/notifications/missing")).status(), 401);

    const config = await app.api("/push/config");
    assert(config.configured);
    assert.equal(config.subscription_count, 0);
    socket = new WebSocket(provider.origin.replace("https:", "wss:") + "/socket", { ca: fs.readFileSync(provider.cert) });
    await once(socket, "open");
    const registration = once(socket, "message");
    socket.send(JSON.stringify({ messageType: "register", channelID: "integration-fixture", key: config.public_key }));
    const { pushEndpoint: endpoint } = JSON.parse((await registration)[0].toString());
    assert(endpoint.startsWith(provider.origin));
    const subscriber = createECDH("prime256v1");
    subscriber.generateKeys();
    const subscription = await app.api("/push/subscriptions", "POST", {
      endpoint, keys: { p256dh: subscriber.getPublicKey().toString("base64url"), auth: randomBytes(16).toString("base64url") }
    });
    assert.equal(subscription.subscribed, true);
    const received = once(socket, "message");
    assert.deepEqual(await app.api("/push/test", "POST", { endpoint }), { sent: 1, failed: 0, attempted: 1, disabled: 0 });
    const message = JSON.parse((await received)[0].toString());
    assert.equal(message.headers.encoding, "aes128gcm");
    assert.equal(provider.accepted.length, 1);
    assert.equal((await app.api("/push/subscriptions", "DELETE", { endpoint })).subscribed, false);
    provider.check();

    await page.goto(app.base + "/ui#notification/missing");
    await page.getByRole("heading", { name: "Notification not found", exact: true, level: 2 }).waitFor();
    await page.goto(app.base + "/ui#settings/hidden");
    await page.getByRole("heading", { name: "Hidden", exact: true, level: 1 }).waitFor();
    console.log(JSON.stringify({ target, chrome: browser.version(), settingsRefreshRetained: true, appearance: "light",
      unsupportedDisabled: true, signedEncryptedTestDeliveries: 1, unsubscribed: true,
      serviceWorkerAsset: true, notificationRoute: true, hiddenProjectsRoute: true }));
  } finally {
    if (socket) socket.terminate();
    if (browser) await browser.close();
    if (app) await app.stop();
    if (provider) await provider.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function retirement() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tycho-push-retirement-"));
  const contexts = [];
  let provider, app;
  try {
    provider = await localProvider(root, wsServer, original);
    const token = randomUUID();
    app = await start(root, token, provider);
    for (const name of ["affected", "healthy"]) contexts.push(await firefoxProfile(root, name, provider));
    const first = contexts[0].pages()[0] || await contexts[0].newPage();
    const fresh = await settings(first, app.base, token);
    await fresh.getByText("This browser is not subscribed", { exact: false }).waitFor();
    assert(!(await fresh.locator("[data-push-retired]").isVisible()));
    const a = await enabledFirefox(contexts[0], app.base, token);
    const b = await enabledFirefox(contexts[1], app.base, token);
    assert.notEqual(a.channel, b.channel);
    const panel = a.page.locator("#settings-push-notifications");
    const warning = panel.locator("[data-push-retired]");
    assert(!(await warning.isVisible()));
    const endpoint = provider.origin + "/push/" + a.channel;
    for (const code of [429, 503]) {
      provider.failNext(code);
      await panel.locator("[data-test-push]").click();
      await until(async () => (await app.api("/push/status", "POST", { endpoint })).last_response_code === code, "Missing transient failure");
      assert(!(await warning.isVisible()));
    }
    provider.failNext(410);
    await panel.locator("[data-test-push]").click();
    await until(async () => !(await app.api("/push/status", "POST", { endpoint })).subscribed, "Retirement not recorded");
    await a.page.reload();
    await settings(a.page, app.base);
    await panel.getByText("This browser is not subscribed", { exact: false }).waitFor();
    await b.page.reload();
    const healthy = await settings(b.page, app.base);
    await healthy.getByText("This browser is subscribed", { exact: false }).waitFor();
    assert(!(await healthy.locator("[data-push-retired]").isVisible()));
    await warning.waitFor();
    assert.equal(await warning.getAttribute("role"), "status");
    assert.equal(await warning.locator(".ui-alert__title").innerText(), "Push notifications expired");
    assert.equal(await warning.locator(".ui-alert__icon[aria-hidden=true]").innerText(), "!");
    assert((await warning.innerText()).includes("Select Enable notifications to reconnect this browser."));
    assert.equal(await warning.evaluate(node => getComputedStyle(node).display), "grid");
    const status = await app.api("/push/status", "POST", { endpoint });
    assert(status.disabled_at && status.last_failed_at && status.last_attempted_at);
    assert.equal(status.subscription_count, 1);
    await app.api("/push/test", "POST", { endpoint }, 409);
    await a.page.route("**/push/subscriptions", route => route.request().method() === "POST"
      ? route.fulfill({ status: 503, contentType: "application/json", body: '{"error":"Fixture registration failure"}' }) : route.continue());
    await panel.locator("[data-enable-push]").click();
    await panel.getByText("Fixture registration failure").waitFor();
    await a.page.reload();
    await settings(a.page, app.base);
    await warning.waitFor();
    await a.page.unroute("**/push/subscriptions");
    await panel.locator("[data-enable-push]").click();
    await panel.getByText("This browser is subscribed", { exact: false }).waitFor();
    assert(!(await warning.isVisible()));
    provider.failNext(404);
    await panel.locator("[data-test-push]").click();
    await warning.waitFor();
    await panel.locator("[data-disable-push]").click();
    await panel.getByText("Notifications disabled", { exact: true }).waitFor();
    await a.page.reload();
    await settings(a.page, app.base);
    await panel.getByText("This browser is not subscribed", { exact: false }).waitFor();
    assert(!(await warning.isVisible()));
    provider.check();
    console.log("PASS browser-specific push retirement, registration retry, explicit removal and reload");
  } finally {
    for (const context of contexts) await context.close();
    if (app) await app.stop();
    if (provider) await provider.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

let check = run;
if (process.argv.includes("--retirement")) check = retirement;
else if (compareRestart) check = compareUnsupportedRestart;
else if (process.argv.includes("--local-smoke")) check = localSmoke;
else if (process.argv.includes("--route-check")) check = routeCheck;
else if (process.argv.includes("--macos-pwa")) check = macosPwaCheck;
else if (process.argv.includes("--fanout")) check = runFanout;
check().catch(error => { console.error(error); process.exitCode = 1; });
