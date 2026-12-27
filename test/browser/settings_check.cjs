#!/usr/bin/env node
"use strict";

const { deleteDocument, readDocument, writeCatalog, writeDocument, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { isDeepStrictEqual } = require("node:util");

const root = path.resolve(__dirname, "../..");

const viewports = [[1440, 1000], [390, 844]];
const photos = ["Senggigi Beach (light)", "Depok City (dark)", "Waking Up (light)", "Cyberspace (dark)"];
const roles = ["accent", "border", "canvas", "danger", "info", "inverse", "muted", "success", "sunken", "surface", "text", "warning"];
const checks = new Set();

function record(data) {
  console.log(JSON.stringify(data));
}

function wrongValues(value) {
  if (Array.isArray(value) && value.length) {
    return value.flatMap((item, index) =>
      wrongValues(item).map(wrong => value.map((entry, position) => position === index ? wrong : entry)));
  }
  if (typeof value === "boolean") return [!value];
  if (typeof value === "number") return [value + 1];
  return [value === null ? "unexpected value" : null];
}

function see(check, observed, expected, matches = isDeepStrictEqual, controls = wrongValues(observed)) {
  assert(!checks.has(check), "Duplicate probe " + check);
  assert(matches(observed, expected), check + " observed " + JSON.stringify(observed) + " expected " + JSON.stringify(expected));
  for (const wrong of controls) assert(!matches(wrong, expected), check + " accepted wrong value " + JSON.stringify(wrong));
  checks.add(check);
  record({ check, observed, expected, negative: "rejected", controls: controls.length, status: "pass" });
}

function notificationFixture(ruby, env, ...args) {
  const output = execFileSync(process.execPath, [path.join(__dirname, "notifications_browser.cjs"), "--ruby", ruby, ...args],
    { cwd: root, env, encoding: "utf8", timeout: 120000 });
  return output.trim().split("\n").map(line => JSON.parse(line));
}

function notificationRoutes(ruby, env) {
  const rows = notificationFixture(ruby, env, "--route-check", "--click");
  const find = name => {
    const row = rows.find(row => row.case === name);
    assert(row, "Missing route receipt " + name);
    return row;
  };
  const active = find("active");
  const archived = find("archived");
  for (const [row, state, title] of [[active, "active", "Active"], [archived, "archived", "Archived"]]) {
    see("routing." + state, [row.httpStatus, row.targetState, row.routeHash,
      /^#agent\/[^/]+$/.test(row.outcomeHash), row.visible],
    [200, state, "#notification/route%3A" + state, true, [title + " route fixture", "Conversation"]]);
  }
  assert.notEqual(active.outcomeHash, archived.outcomeHash);
  for (const [id, code, state, labels] of [
    ["missing", 200, "missing", ["Missing target receipt", "Original agent is not available", "Open agents"]],
    ["queue", 200, "archived", ["Queue processing failed", "Queue processing failed details", "synthetic-batch", "Open archived agent"]],
    ["expired", 404, null, ["Notification not found", "This notification is no longer in Tycho's retained history."]],
  ]) {
    const row = find(id);
    see("routing." + id, [row.httpStatus, row.targetState, row.routeHash, row.outcomeHash, row.visible],
      [code, state, "#notification/route%3A" + id, "#notification/route%3A" + id, labels]);
  }
  see("routing.queue_action", find("queue action").outcomeHash, archived.outcomeHash,
    isDeepStrictEqual, [active.outcomeHash, find("queue").routeHash]);
  const final = rows.find(row => Object.hasOwn(row, "originalReceiptPreserved"));
  assert(final, "Missing final route receipt");
  see("routing.retry", [final.originalReceiptPreserved, ...["cold", "warm"].map(mode => {
    const row = find("offline " + mode);
    return [row.offline.kind, row.offline.error, row.offlineHttpStatus, row.visible[0], row.recoveredBy,
      row.recoveryHttpStatus, row.outcomeHash];
  })], [true, ...["controller", "retained read"].map(kind =>
    [kind, "net::ERR_INTERNET_DISCONNECTED", null, "Notification unavailable", "Retry button", 200, active.outcomeHash])]);
  const click = rows.find(row => row.traceCoverage);
  assert(click, "Missing served worker click receipt");
  see("routing.trace", [click.warmNavigation, click.traceCoverage, click.tracePrivateFields, click.traceCleared, click.nativeActivation],
    [true, "joined-click-and-page", 0, true, false]);
  see("routing.retained_recovery", [click.targetChecks, find("offline warm").recoveryHttpStatus, final.fixturePushSends],
    [["archived conversation", "retained queue failure", "unavailable target"], 200, 0]);
  const [smoke] = notificationFixture(ruby, env, "--local-smoke");
  see("settings.refresh", [smoke.settingsRefreshRetained, smoke.appearance, smoke.unsupportedDisabled], [true, "light", true]);
  see("notification.relay", [smoke.signedEncryptedTestDeliveries, smoke.unsubscribed], [1, true]);
  return click.warmNavigation;
}

async function host(ruby, rootDir, body) {
  const state = path.join(rootDir, "state");
  const home = path.join(rootDir, "home");
  const codex = path.join(rootDir, "fixture-codex");
  const missing = path.join(rootDir, "unavailable");
  const pi = path.join(rootDir, "fixture-pi");
  for (const name of ["state", "home", "atlas", "later", "first"]) fs.mkdirSync(path.join(rootDir, name), { mode: 0o700 });
  fs.copyFileSync(path.join(__dirname, "../fixtures/welcome_codex.rb"), codex);
  fs.chmodSync(codex, 0o700);
  fs.writeFileSync(pi, '#!/bin/sh\ncase "$*" in\n"--list-models") printf "provider model\\nfixture pi-model\\n";;\n"--version") echo "Pi fixture 1.2";;\n*) exit 2;;\nesac\n',
    { mode: 0o700 });
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({ projects: [
    { key: "atlas", name: "Zulu", path: path.join(rootDir, "atlas"), agent: "codex" },
    { key: "later", name: "ALPHA", path: path.join(rootDir, "later") },
    { key: "first", name: "alpha", path: path.join(rootDir, "first") },
  ] }));
  writeSetting(path.join(state, "harnesses.json"), JSON.stringify({ custom_harnesses: [
    { key: "wrapper", adapter: "codex", execution_command: [codex] },
  ] }));
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const { port } = listener.address();
  await new Promise(resolve => listener.close(resolve));

  const env = {
    HOME: home, TMPDIR: rootDir, PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter),
    TYCHO_STATE_DIR: state, TYCHO_HOST: "127.0.0.1", TYCHO_PORT: String(port),
    TYCHO_CODEX: codex, TYCHO_PI: pi, TYCHO_CLAUDE: missing, TYCHO_OPENCODE: missing,
    TYCHO_AGY: missing, TYCHO_DSH: missing, TYCHO_TAILSCALE: missing,
  };
  const child = spawn(ruby, [path.join(root, "app/server.rb")], { env, cwd: rootDir, stdio: ["ignore", "ignore", "pipe"] });
  const closed = once(child, "close");
  let logs = "";
  child.stderr.on("data", data => { logs = (logs + data).slice(-4000); });
  const base = "http://127.0.0.1:" + port;
  async function api(route, method = "GET", data, expect = 200) {
    const response = await fetch(base + route, { method, body: JSON.stringify(data),
      redirect: "error", headers: { "content-type": "application/json" }, signal: AbortSignal.timeout(12000) });
    assert.equal(response.status, expect, method + " " + route);
    return response.json();
  }
  try {
    for (let attempt = 0; attempt < 100 && child.exitCode === null; attempt++) {
      if (await fetch(base + "/ui", { signal: AbortSignal.timeout(1000) }).then(response => response.ok, () => false)) {
        return await body({ base, api, state });
      }
      await delay(100);
    }
    throw Error("Disposable settings host did not start");
  } catch (error) {
    if (logs) console.error(logs);
    throw error;
  } finally {
    if (child.exitCode === null && child.signalCode === null) child.kill();
    const timer = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await closed; } finally { clearTimeout(timer); }
  }
}

async function browserStates(browser, vm, browserContext) {
  async function inspect(kind, base = vm.base) {
    const context = await browserContext(browser, vm.base, 390, 844);
    try {
      const page = await context.newPage();
      if (kind === "denied") {
        const cdp = await context.newCDPSession(page);
        const { targetInfo } = await cdp.send("Target.getTargetInfo");
        await cdp.send("Browser.setPermission", { browserContextId: targetInfo.browserContextId,
          origin: base, permission: { name: "notifications" }, setting: "denied" });
      }
      if (kind === "insecure") {
        await context.route(base + "/**", async route => {
          const url = new URL(route.request().url());
          await route.fulfill({ response: await route.fetch({ url: vm.base + url.pathname + url.search, maxRedirects: 0 }) });
        });
      }
      if (kind === "missing") {
        // Isolate missing server keys from the browser's default permission policy.
        await context.addInitScript(() => Object.defineProperty(Notification, "permission", { value: "default" }));
        await page.route(vm.base + "/push/config", route => route.fulfill({ json: { configured: false } }));
      }
      if (kind === "unsupported") await context.addInitScript(() => Reflect.deleteProperty(window, "PushManager"));
      await page.goto(base + "/ui#settings");
      const jump = page.getByRole("button", { name: "Notifications", exact: true });
      await jump.click();
      const panel = page.locator("#settings-push-notifications");
      const state = panel.locator("[data-push-state]");
      await page.waitForFunction(() => {
        const node = document.querySelector("[data-push-state]");
        return node && node.textContent !== "Checking…";
      });
      return [await jump.getAttribute("aria-controls"), await panel.isVisible(), await state.innerText(),
        await panel.locator("[data-push-detail]").innerText(),
        await panel.getByRole("button", { name: "Enable notifications" }).isDisabled(),
        await panel.locator("[data-push-warning]").isVisible() ? await panel.locator("[data-push-warning]").innerText() : null];
    } finally { await context.close(); }
  }
  const states = [];
  for (const kind of ["denied", "insecure", "missing", "unsupported"]) {
    states.push(await inspect(kind, kind === "insecure" ? "http://push-fixture.test" : vm.base));
  }
  see("notification.open", states[0].slice(0, 2), ["settings-notifications", true]);
  see("notification.states", states.map(state => state.slice(2)), [
    ["Blocked", "Notification permission is blocked in this browser", true, null],
    ["Unsupported", "Service Worker unavailable in this browser", true, "Browser push requires HTTPS except localhost."],
    ["Missing keys", "VAPID keys are unavailable", true, null],
    ["Unsupported", "Push API unavailable in this browser", true, null],
  ]);
}

async function debuggerPreview(context, vm) {
  const page = await context.newPage();
  try {
    const { agent } = await vm.api("/agents", "POST", {
      project_key: "atlas", agent: "codex", name: "Preview fixture", prompt: "Synthetic preview", start: false,
    }, 201);
    const sends = [];
    page.on("request", request => {
      const route = new URL(request.url()).pathname;
      if (request.method() === "POST" && ["/push/agent-test", "/push/test"].includes(route)) sends.push(route);
    });
    await page.goto(vm.base + "/ui#settings");
    await page.getByRole("button", { name: "Notifications", exact: true }).click();
    await page.getByText("Agent notification debugger", { exact: true }).click();
    await page.getByLabel("Agent session ID or Tycho key").fill(agent.key);
    await page.getByLabel("Notification type").selectOption("failed");
    const [reply] = await Promise.all([
      page.waitForResponse(response => response.url() === vm.base + "/push/agent-preview" && response.request().method() === "POST"),
      page.getByRole("button", { name: "Preview notification", exact: true }).click(),
    ]);
    const preview = await reply.json();
    await page.getByText("Preview only; nothing sent", { exact: false }).waitFor();
    const send = page.getByRole("button", { name: "Send to this browser", exact: true });
    const diagnostics = page.locator(".notification-debug-diagnostics");
    await diagnostics.getByText("Redacted diagnostics", { exact: true }).click();
    const rendered = diagnostics.locator("pre");
    await rendered.filter({ hasText: "subscription_present" }).waitFor();
    const diagnostic = JSON.parse(await rendered.innerText());
    see("notification.eligibility", [await send.isDisabled(), diagnostic.subscribed, diagnostic.subscription_present,
      /^[0-9a-f]{64}$/.test(diagnostic.served_worker_sha256), (await rendered.innerText()).includes(agent.key)],
    [true, false, false, true, false]);
    see("notification.preview", [reply.status(), preview.agent.key === agent.key, preview.type, preview.delivery,
      await send.isDisabled(), sends.length],
    [200, true, "failed", "Preview only; nothing sent", true, 0]);
  } finally { await page.close(); }
}

async function notificationAssets(context, vm, browserContext, browser) {
  const versions = [];
  for (const [route, heading] of [["settings", "Settings"], ["notification/absent-fixture", "Notification not found"]]) {
    const routeContext = route === "settings" ? context : await browserContext(browser, vm.base, 1440, 1000);
    const page = await routeContext.newPage();
    try {
      const response = page.waitForResponse(reply => /\/ui-feature\/trace-[^/]+\.js$/.test(new URL(reply.url()).pathname));
      await page.goto(vm.base + "/ui#" + route);
      await page.getByRole("heading", { name: heading, exact: true }).first().waitFor();
      const trace = await response;
      versions.push([new URL(trace.url()).pathname, trace.status()]);
    } finally {
      await page.close();
      if (routeContext !== context) await routeContext.close();
    }
  }
  const [settings, notification] = versions;
  see("delivery.shared_trace", [settings[0] === notification[0], /^\/ui-feature\/trace-[0-9a-f]+\.js$/.test(settings[0]),
    settings[1], notification[1]], [true, true, 200, 200]);
  const worker = await context.request.get(vm.base + "/service-worker.js");
  const trace = await context.request.get(vm.base + "/notification-trace.js");
  const source = await worker.text();
  see("delivery.worker_trace", [worker.status(), source.match(/importScripts\("([^"]+)"\)/)?.[1], trace.status()],
    [200, "/notification-trace.js", 200]);
  return source;
}

async function workerContract(page, source, base) {
  const calls = await page.evaluate(async ({ source, base }) => {
    const calls = [];
    const handlers = {};
    const worker = {
      addEventListener: (name, handler) => { handlers[name] = handler; },
      registration: { showNotification: async (title, options) => calls.push(["show", title, options.tag, options.silent, options.renotify]) },
      location: { origin: base }, TychoNotificationTrace: { recordId: () => null },
      clients: { matchAll: async () => [], openWindow: async url => calls.push(["open", new URL(url).hash]) },
    };
    const badging = { setAppBadge: async count => calls.push(["set", count]), clearAppBadge: async () => calls.push(["clear"]) };
    new Function("self", "navigator", "importScripts", source)(worker, badging, () => {});
    const dispatch = async (name, data) => {
      let work;
      handlers[name]({ ...data, waitUntil: promise => { work = promise; } });
      await work;
    };
    await dispatch("push", { data: { json: () => ({ title: "Synthetic completion", tag: "hq:agents", silent: true, badge_count: 2 }) } });
    await dispatch("push", { data: { json: () => ({ title: "Synthetic inquiry", tag: "hq:agents", renotify: true, badge_count: 0 }) } });
    await dispatch("notificationclick", { notification: {
      close: () => calls.push(["close"]), data: { url: "/#notification/cold-synthetic" },
    } });
    return calls;
  }, { source, base });
  see("notification.worker_badge", calls.slice(0, 4), [
    ["set", 2], ["show", "Synthetic completion", "hq:agents", true, false],
    ["clear"], ["show", "Synthetic inquiry", "hq:agents", false, true],
  ]);
  return calls.slice(4);
}

async function appearance(page, expectRoot, vm) {
  const mode = page.getByLabel("Color mode", { exact: true });
  const dark = page.getByLabel("Dark theme", { exact: true });
  const choice = name => page.getByRole("button", { name: "Use " + name, exact: true });
  const root = () => page.locator("html").evaluate(node => [node.dataset.appearance, node.dataset.theme, getComputedStyle(node).backgroundColor]);
  const modes = [];
  const defaultDark = await root();
  await mode.selectOption("system");
  modes.push(await mode.inputValue());
  await expectRoot(page, "light", "nord", "rgb(229, 233, 240)");
  await page.reload();
  await mode.waitFor();
  const restored = await mode.inputValue();
  const light = await root();
  await page.emulateMedia({ colorScheme: "dark" });
  await expectRoot(page, "dark", "dracula", "rgb(40, 42, 54)");
  const darkSystem = await root();
  await mode.selectOption("light");
  modes.push(await mode.inputValue());
  await expectRoot(page, "light", "nord", "rgb(229, 233, 240)");
  see("appearance.system_reload", [restored, light, darkSystem, await root()], ["system",
    ["light", "nord", "rgb(229, 233, 240)"], ["dark", "dracula", "rgb(40, 42, 54)"], ["light", "nord", "rgb(229, 233, 240)"]]);
  await mode.selectOption("dark");
  modes.push(await mode.inputValue());
  see("appearance.mode", modes, ["system", "light", "dark"]);
  see("appearance.default_palettes", [defaultDark, light],
    [["dark", "dracula", "rgb(40, 42, 54)"], ["light", "nord", "rgb(229, 233, 240)"]]);

  await page.getByText("Read guide", { exact: true }).click();
  const guide = page.locator("[data-theme-guide]");
  await guide.waitFor();
  await page.getByRole("button", { name: "Copy agent guide", exact: true }).click();
  await page.getByText("Agent guide copied.", { exact: true }).waitFor();
  const clipboard = await page.evaluate(() => navigator.clipboard.readText());
  const guideReceipt = [await guide.isVisible(), clipboard === (await guide.textContent()).trim(), clipboard.includes("/appearance/images")];
  see("appearance.guide", guideReceipt, [true, true, true]);

  await page.getByText("Edit or import theme JSON", { exact: true }).click();
  const editor = page.getByLabel("Theme JSON", { exact: true });
  const save = page.getByRole("button", { name: "Save theme", exact: true });
  const guideSample = JSON.parse(await editor.inputValue());
  const sample = { ...guideSample, id: "probe-plum", name: "Probe Plum",
    colors: { ...guideSample.colors, canvas: "#30123a" },
    backdrop: { style: "aurora", colors: ["#175c6e", "#4dba9b", "#8ef3cb"], intensity: 0.8, motion: "slow" } };
  const incomplete = { ...sample.colors };
  delete incomplete.danger;
  const rejected = [];
  for (const [draft, error] of [
    ["{broken", "Enter valid JSON"],
    [JSON.stringify({ ...sample, colors: incomplete }), "Each color role must contain a six-digit hex color."],
    [JSON.stringify({ ...sample, backdrop: { ...sample.backdrop, motion: "fast" } }), "Backdrop needs a supported style"],
  ]) {
    await editor.fill(draft);
    await save.click();
    const result = page.locator("#custom-theme-result");
    await result.filter({ hasText: error }).waitFor();
    rejected.push((await result.innerText()).startsWith(error));
  }
  assert.equal(await choice("Probe Plum (dark)").count(), 0);
  await editor.fill(JSON.stringify(sample));
  await save.click();
  await page.getByText("Saved Probe Plum for dark mode.", { exact: true }).waitFor();
  await page.getByRole("button", { name: "Load dark JSON", exact: true }).click();
  const roundTrip = JSON.parse(await editor.inputValue());
  await choice("Probe Plum (dark)").click();
  await expectRoot(page, "dark", sample.id, "rgb(48, 18, 58)");
  const vector = await page.locator("#appearance-backdrop").evaluate(node =>
    getComputedStyle(node, "::before").backgroundImage.startsWith('url("data:image/svg+xml,'));
  see("appearance.theme_roles", [Object.keys(roundTrip.colors).sort(), isDeepStrictEqual(roundTrip.backdrop, sample.backdrop),
    vector, rejected[1], rejected[2]], [roles, true, true, true, true]);

  const labels = [];
  for (const name of photos) {
    const tile = choice(name);
    await tile.waitFor();
    labels.push(await tile.getAttribute("aria-label"));
  }
  see("appearance.gallery", [await choice("Probe Plum (dark)").isVisible(), labels],
    [true, photos.map(name => "Use " + name)]);

  const startup = page.getByLabel("Startup text", { exact: true });
  const lines = ["First synthetic line", "<em>Second synthetic line</em>"];
  await startup.fill(lines.join("\n"));
  const stored = await page.evaluate(() => [
    localStorage.getItem("hq.remote.appearance"),
    JSON.parse(localStorage.getItem("hq.remote.themes.v1")).selected.dark,
    localStorage.getItem("hq.remote.startup-message"),
  ]);
  see("appearance.storage", stored, ["dark", sample.id, lines.join("\n")]);
  await page.addInitScript(() => { Math.random = () => 0.75; });
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  await page.route("**/ui.js?*", async route => { await gate; await route.continue(); }, { times: 1 });
  const motion = () => page.evaluate(() => [
    document.querySelector("#boot").getAnimations({ subtree: true }).length > 0,
    getComputedStyle(document.querySelector("#appearance-backdrop"), "::before").animationName,
  ]);
  try {
    await page.emulateMedia({ reducedMotion: "no-preference" });
    await page.reload({ waitUntil: "commit" });
    const message = page.locator("#boot-message");
    await message.waitFor();
    await page.waitForFunction(() => document.querySelector("#boot-message").textContent === "<em>Second synthetic line</em>");
    see("appearance.startup_lines", [(await startup.count()) === 0, await message.innerText(), await message.locator("em").count()],
      [true, lines[1], 0]);
    const moving = await motion();
    await page.emulateMedia({ reducedMotion: "reduce" });
    await page.waitForFunction(() => document.querySelector("#boot").getAnimations({ subtree: true }).length === 0);
    const reduced = await motion();
    see("appearance.reduced_startup", [moving[0], reduced[0]], [true, false]);
    record({ check: "appearance.backdrop_motion", observed: [moving[1], reduced[1]],
      expected: ["appearance-drift", "none"], status: reduced[1] === "none" ? "observed" : "gap" });
  } finally { release(); }
  await mode.waitFor();
  await expectRoot(page, "dark", sample.id, "rgb(48, 18, 58)");
  await page.getByRole("button", { name: "Delete Probe Plum (dark, probe-plum)", exact: true }).click();
  await expectRoot(page, "dark", "dracula", "rgb(40, 42, 54)");
  const fallback = await root();
  see("appearance.theme_edit", [guideReceipt, rejected[0], isDeepStrictEqual(roundTrip, sample), await choice("Probe Plum (dark)").count()],
    [[true, true, true], true, true, 0]);
  see("appearance.fallback", fallback, ["dark", "dracula", "rgb(40, 42, 54)"]);
  await choice("Cyberspace (dark)").click();
  await expectRoot(page, "dark", "builtin:cyberpunk", "rgb(11, 19, 35)");
  await dark.selectOption("dracula");
  await expectRoot(page, "dark", "dracula", "rgb(40, 42, 54)");
  const selected = await root();
  await choice("Cyberspace (dark)").click();
  await expectRoot(page, "dark", "builtin:cyberpunk", "rgb(11, 19, 35)");
  const notice = page.getByText("Cyberspace photo is active", { exact: false }).first();
  await notice.waitFor();
  const photo = await page.request.get(vm.base + "/theme-photos/cyberspace.webp");
  see("appearance.photo_choice", [await notice.isVisible(), await page.locator("#appearance-backdrop").evaluate(node =>
    new URL(getComputedStyle(node, "::before").backgroundImage.slice(5, -2)).pathname)],
  [true, "/theme-photos/cyberspace.webp"]);
  see("appearance.select_palettes", [selected[1], stored[1], (await root())[1], photo.status(), (await photo.body()).toString("ascii", 8, 12)],
    ["dracula", sample.id, "builtin:cyberpunk", 200, "WEBP"]);
}

async function settingsMenu(page, vm) {
  const more = page.getByRole("button", { name: "More actions", exact: true });
  const menu = page.locator("#shell-more-items");
  const restart = menu.getByRole("button", { name: /^Restart server/ });
  const current = menu.getByRole("link", { name: "Settings", exact: true });
  const action = name => menu.getByRole("button", { name, exact: true });
  const requests = [];
  page.on("request", request => requests.push(new URL(request.url()).pathname));
  const use = async (name, path) => {
    await more.click();
    const response = page.waitForResponse(reply => new URL(reply.url()).pathname === path && reply.ok());
    await action(name).click();
    await (await response).finished();
  };
  await page.goto(vm.base + "/ui#settings");
  await page.locator(".settings-section-nav").waitFor();
  await more.press("ArrowDown");
  await current.waitFor();
  assert.equal(await current.getAttribute("aria-current"), "page");
  assert.equal(await current.evaluate(node => document.activeElement === node), true);
  assert.equal(await menu.locator("svg:visible").count(), 7);
  assert.equal(await menu.locator("small:visible").count(), 7);
  assert.equal(await menu.getByRole("link", { name: "Hidden projects" }).innerText(), "Hidden projects\n0 hidden");
  assert(await restart.isDisabled());
  assert.match(await restart.innerText(), /This host does not support restart/);
  await page.keyboard.press("Escape");
  assert(await more.evaluate(node => document.activeElement === node));
  await page.getByRole("button", { name: "Servers", exact: true }).click();
  const host = page.locator('[data-server-row="local"]');
  await host.getByLabel("Host actions", { exact: true }).click();
  assert(await host.getByRole("button", { name: "Restart server", exact: true }).isDisabled());
  await host.getByText("This host does not support restart.").waitFor();
  await page.keyboard.press("Escape");
  await more.press("ArrowDown");
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("ArrowDown");
  assert(await action("Push notifications").evaluate(node => document.activeElement === node));
  await page.keyboard.press("Enter");
  assert.equal(await page.locator('[aria-current="location"]').innerText(), "Notifications");
  assert(await page.locator("#settings-notifications-heading").evaluate(node => document.activeElement === node));

  await use("Recheck status", "/ui/fragments/settings");
  await use("Refresh", "/projects");
  assert(!requests.includes("/setup/harnesses/refresh"));
  await use("Refresh harness catalogs", "/setup/harnesses/refresh");
  await page.getByText("Harnesses refreshed.", { exact: true }).waitFor();
  assert.equal(requests.filter(path => path === "/setup/harnesses/refresh").length, 1);
  assert.equal(await page.locator('[aria-current="location"]').innerText(), "Automation");

  await page.route("**/setup/summary", async route => {
    const response = await route.fetch();
    const json = await response.json();
    json.setup.server.restartable = true;
    await route.fulfill({ response, json });
  });
  await page.route("**/server/restart", route => route.fulfill({ status: 409, json: { error: "Fixture restart" } }));
  await use("Recheck status", "/ui/fragments/settings");
  await more.click();
  await restart.getByText("Reload Remote UI").waitFor();
  assert(await restart.isEnabled());
  await page.keyboard.press("Escape");
  await page.route("**/setup/summary", route => route.fulfill({ status: 503 }), { times: 1 });
  await use("Recheck status", "/ui/fragments/settings");
  await more.click();
  await restart.getByText("Cannot check restart permission. Recheck status.").waitFor({ timeout: 5000 });
  assert(await restart.isDisabled());
  await page.keyboard.press("Escape");
  await use("Recheck status", "/ui/fragments/settings");
  await more.click();
  await restart.getByText("Reload Remote UI").waitFor();
  assert(await restart.isEnabled());
  assert(await restart.evaluate(button => {
    const color = getComputedStyle(button).color;
    return color === getComputedStyle(button.querySelector(".icon")).color
      && color !== getComputedStyle(button.querySelector("small")).color;
  }));
  await restart.click();
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("button", { name: "Cancel" }).click();
  assert(!requests.includes("/server/restart"));
  await more.click();
  await restart.click();
  await dialog.getByRole("button", { name: "Restart server" }).click();
  await dialog.getByText("Fixture restart").waitFor();
  assert.equal(requests.filter(path => path === "/server/restart").length, 1);
  assert(await dialog.getByRole("button", { name: "Reconnect" }).isVisible());
  assert.equal(await dialog.getByRole("button", { name: "Restart server" }).count(), 0);
  await dialog.getByRole("button", { name: "Cancel" }).click();
  await page.route("**/server/restart", route => route.fulfill({ status: 202, json: { restarting: true } }));
  await more.click();
  await restart.click();
  await dialog.getByRole("button", { name: "Restart server" }).click();
  await dialog.getByText("Waiting for Host to reconnect…").waitFor();
  // Advance the deadline while the fixture keeps returning the original host.
  await page.evaluate(() => {
    const now = performance.now.bind(performance);
    performance.now = () => now() + 21000;
  });
  await dialog.getByText(/did not reconnect within 20 seconds/).waitFor();
  await page.unroute("**/setup/summary");
  await page.unroute("**/server/restart");
  await dialog.getByRole("button", { name: "Reconnect" }).click();
  await page.waitForURL(/\/ui\?restart=\d+#settings$/);
  await page.locator(".settings-section-nav").waitFor();
  assert.equal(requests.filter(path => path === "/server/restart").length, 2);
  await more.click();
  await restart.getByText("This host does not support restart").waitFor();
  assert(await restart.isDisabled());
  await page.keyboard.press("Escape");
}

async function automation(page, vm, results) {
  const goSettings = async () => {
    await page.goto(vm.base + "/ui#settings");
    await page.getByRole("button", { name: "Automation", exact: true }).click();
  };
  await goSettings();
  const panel = page.locator("#settings-automation");
  const row = name => panel.locator('[data-harness="' + name + '"]');
  const schema = panel.locator("[data-result-schema] span");
  const valid = readDocument(vm.state, "settings", "result-schema");
  const request = (route, method, click) => Promise.all([
    page.waitForResponse(reply => reply.url() === vm.base + route && reply.request().method() === method), click(),
  ]).then(([reply]) => reply);
  const refresh = () => request("/setup/harnesses/refresh", "POST",
    () => panel.getByRole("button", { name: "Refresh catalogs", exact: true }).click());

  const saved = [];
  for (const [contents, label] of [[valid, "Valid"], ["{", "Invalid"], [null, "Invalid"], [valid, "Valid"]]) {
    if (contents === null) deleteDocument(vm.state, "settings", "result-schema");
    else writeDocument(vm.state, "settings", "result-schema", contents);
    const before = (await vm.api("/setup")).setup.schema;
    const reply = await refresh();
    assert.equal(reply.status(), 200);
    const refreshed = (await reply.json()).setup.schema;
    await schema.filter({ hasText: new RegExp("^" + label + "$") }).waitFor();
    saved.push([before.valid, refreshed.valid, isDeepStrictEqual(before, refreshed), await schema.innerText(),
      readDocument(vm.state, "settings", "result-schema") !== undefined]);
  }
  const healthy = row("codex");
  const open = row => row.getAttribute("open").then(value => value !== null);
  const wasOpen = await open(healthy);
  if (!wasOpen) await healthy.locator(":scope > summary").click();
  const expanded = [wasOpen, await open(healthy)];
  const pi = row("pi");
  const readiness = [];
  for (const name of ["codex", "wrapper", "pi", "agy", "claude", "opencode", "dsh"]) {
    readiness.push((await row(name).locator(":scope > summary").innerText()).match(/\b(Ready|Missing)\b/)?.[0]);
  }
  const safety = pi.getByRole("heading", { name: "Safety gaps", exact: true });
  const version = pi.getByText("Pi fixture 1.2", { exact: true });
  await version.waitFor();
  const view = [readiness[2], await version.innerText(), await schema.innerText(), await safety.isVisible(),
    await pi.locator("h3 + ul li").count() > 0];
  const tools = [(await panel.getByText("Remote restart", { exact: true }).locator("..").innerText()).split("\n")[0],
    (await panel.getByText("tailscale", { exact: true }).locator("..").innerText()).split("\n")[0]];

  const actions = panel.locator('[data-harness-actions="codex"]');
  await actions.locator(":scope > summary").click();
  const auth = await request("/setup/harnesses/codex/auth-check", "POST",
    () => actions.getByRole("button", { name: "Check authentication", exact: true }).click());
  assert.equal(auth.status(), 200);
  const codex = (await auth.json()).setup.harnesses.find(item => item.name === "codex");
  await page.getByText("Authentication: Authenticated", { exact: true }).first().waitFor();
  const profile = row("wrapper");
  if (!await open(profile)) await profile.locator(":scope > summary").click();
  await profile.getByText("Custom models and efforts", { exact: false }).click();
  await profile.getByLabel("Custom models", { exact: true }).fill("fixture-custom");
  await profile.getByLabel("Custom efforts", { exact: true }).fill("fixture-effort");
  const catalogReply = await request("/setup/harnesses/wrapper/catalog", "PATCH",
    () => profile.getByRole("button", { name: "Save catalog", exact: true }).click());
  assert.equal(catalogReply.status(), 200);
  const catalog = await vm.api("/harnesses/wrapper/catalog");
  const options = await vm.api("/quick-agent/options");
  const wrapper = options.harnesses.find(item => item.name === "wrapper");
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  const formValues = [];
  const modelOptions = [];
  for (const [hash, selector, modelName] of [
    ["project/atlas/agent/new", "#task-form", "model"], ["schedule/new", "#schedule-form", "model"],
  ]) {
    await page.goto(vm.base + "/ui#" + hash);
    const form = page.locator(selector);
    if (selector === "#task-form") {
      await form.getByRole("button", { name: "Options", exact: true }).click();
      await form.locator("#task-advanced > summary").click();
    }
    await form.locator('select[name="agent"]').selectOption("wrapper");
    const model = form.locator('select[name="' + modelName + '"]');
    for (const choice of ["fixture-model", "fixture-custom"]) {
      await model.locator('option[value="' + choice + '"]').waitFor({ state: "attached" });
    }
    modelOptions.push(await model.locator("option").evaluateAll(nodes =>
      nodes.map(option => option.value).filter(value => value.startsWith("fixture-"))));
    await model.selectOption("fixture-custom");
    const effort = form.locator('select[name="reasoning_effort"]');
    await effort.selectOption("fixture-effort");
    formValues.push([await model.inputValue(), await effort.inputValue()]);
  }

  results.push({ saved, readiness, view, expanded, order: options.project_order,
    auth: [codex.auth_snapshot.state, /^\d{4}-\d\d-\d\dT/.test(codex.auth_snapshot.checked_at)], tools, overflow, modelOptions, formValues,
    catalogs: [catalog.model_suggestions.map(item => item.value), catalog.reasoning_effort_suggestions.includes("fixture-effort"),
      wrapper.configured_model_suggestions, wrapper.configured_reasoning_effort_suggestions] });
}

async function main() {
  const [, , flag, rubyInput] = process.argv;
  assert(flag === "--ruby" && rubyInput && process.argv.length === 4,
    "Use ENTRY_PLAYWRIGHT=/absolute/path/to/playwright test/browser/settings_check.cjs --ruby /absolute/path/to/ruby");
  const ruby = fs.realpathSync(rubyInput);
  assert(process.env.ENTRY_PLAYWRIGHT && path.isAbsolute(process.env.ENTRY_PLAYWRIGHT),
    "Set ENTRY_PLAYWRIGHT to the absolute path to installed Playwright");
  const driver = fs.realpathSync(process.env.ENTRY_PLAYWRIGHT);
  const rubyVersion = execFileSync(ruby, ["-v"], { encoding: "utf8" }).trim();
  assert.match(rubyVersion, /^ruby 4\.0\.10\b/);
  assert.match(process.version, /^v26\./);
  const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
  record({ product_commit: git("rev-parse", "HEAD"), app_tree: git("rev-parse", "HEAD:app"),
    ruby: rubyVersion, node: process.version });
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-settings-"));
  const env = { HOME: scratch, TMPDIR: scratch, ENTRY_PLAYWRIGHT: driver,
    PATH: [path.dirname(ruby), path.dirname(process.execPath), "/usr/bin", "/bin"].join(path.delimiter) };
  if (process.env.CHROME_PATH) env.TYCHO_TEST_CHROMIUM = process.env.CHROME_PATH;
  process.env.PATH = env.PATH; // The reused helper resolves Ruby from PATH when it loads.
  try {
    let coldWindow;
    const { chromium } = require(driver);
    const { browserContext } = require(path.join(__dirname, "original_access.cjs"));
    const { expectRoot, openSettings } = require(path.join(__dirname, "appearance_browser.cjs"));
    const browser = await chromium.launch({
      ...(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : { channel: "chrome" }),
      args: ["--disable-background-networking"], env,
    });
    try {
      record({ browser: browser.version(), viewports });
      await host(ruby, scratch, async vm => {
        await browserStates(browser, vm, browserContext);
        const results = [];
        for (const [width, height] of viewports) {
          const context = await browserContext(browser, vm.base, width, height, { colorScheme: "light" });
          try {
            const page = await openSettings(context, vm.base);
            if (width === 1440) {
              await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: vm.base });
              const source = await notificationAssets(context, vm, browserContext, browser);
              coldWindow = await workerContract(page, source, vm.base);
              await debuggerPreview(context, vm);
              await appearance(page, expectRoot, vm);
            }
            await automation(page, vm, results);
            await settingsMenu(page, vm);
          } finally { await context.close(); }
        }
        const each = (name, observed, expected) =>
          see("automation." + name, results.map(observed), viewports.map(() => expected));
        const schemas = [[true, true, true, "Valid", true], [false, false, true, "Invalid", true],
          [false, false, true, "Invalid", false], [true, true, true, "Valid", true]];
        each("schema", result => result.saved, schemas);
        each("readiness", result => result.readiness, ["Ready", "Ready", "Ready", "Missing", "Missing", "Missing", "Missing"]);
        each("details", result => result.view, ["Ready", "Pi fixture 1.2", "Valid", true, true]);
        each("expand", result => result.expanded, [false, true]);
        each("tools", result => result.tools, ["Remote restart · Off", "tailscale · Missing"]);
        each("authentication", result => result.auth, ["authenticated", true]);
        each("model_choices", result => result.modelOptions, [["fixture-model", "fixture-custom"], ["fixture-model", "fixture-custom"]]);
        each("selected_values", result => result.formValues, [["fixture-custom", "fixture-effort"], ["fixture-custom", "fixture-effort"]]);
        each("project_order", result => result.order, ["first", "later", "atlas"]);
        each("catalogs", result => result.catalogs, [["fixture-model", "fixture-custom"], true, ["fixture-custom"], ["fixture-effort"]]);
        see("automation.overflow", results.map(result => result.overflow), 1,
          (measured, max) => measured.length === viewports.length && measured.every(value => Number.isFinite(value) && value <= max), [[2, 0], [0, 2]]);
      });
    } finally { await browser.close(); }
    const warmNavigation = notificationRoutes(ruby, env);
    see("notification.window_paths", [warmNavigation, coldWindow], [true, [["close"], ["open", "#notification/cold-synthetic"]]]);
  } finally { fs.rmSync(scratch, { recursive: true, force: true }); }
  assert(checks.size > 0);
  record({ status: "pass", checks: checks.size });
}

main().catch(error => { console.error(error); process.exitCode = 1; });
