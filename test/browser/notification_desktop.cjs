"use strict";

const { writeCatalog, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { createHash, randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const readline = require("node:readline");
const { pathToFileURL } = require("node:url");
const { setTimeout: delay } = require("node:timers/promises");
const WebSocket = require("ws");

const appSource = path.resolve(process.argv[2] || "/src");
const output = path.resolve(process.argv[3] || "/evidence");
const options = process.argv.slice(4);
const badgeOnly = options.includes("--badge-only");
const bridgePort = Number(process.env.TNEXT_BRIDGE_BROWSER_PORT || 0);
const fixtureToken = process.env.TNEXT_BRIDGE_TOKEN;
const apiHeaders = fixtureToken ? { Authorization: "Bearer " + fixtureToken } : {};
const browserExecutable = process.env.TNEXT_TEST_CHROMIUM || "chromium";
const referencePath = options.find(option => !option.startsWith("--"));
const referenceWorker = referencePath ? fs.readFileSync(referencePath, "utf8") : null;
const root = fs.mkdtempSync(path.join(os.tmpdir(), "notification-desktop-"));
const env = {
  HOME: root, PATH: process.env.PATH, LANG: "C.UTF-8", DISPLAY: ":99",
  DBUS_SESSION_BUS_ADDRESS: process.env.DBUS_SESSION_BUS_ADDRESS,
  XDG_CONFIG_HOME: path.join(root, "config"), XDG_DATA_HOME: path.join(root, "data"),
  XDG_CACHE_HOME: path.join(root, "cache"), XDG_RUNTIME_DIR: path.join(root, "runtime")
};
assert(env.DBUS_SESSION_BUS_ADDRESS, "Start the fixture with dbus-run-session");
assert.equal(process.platform, "linux", "Run only inside the disposable Linux desktop");
assert(!process.env.DISPLAY, "The caller must have no existing display");
fs.mkdirSync(output, { recursive: true });
fs.mkdirSync(env.XDG_RUNTIME_DIR, { mode: 0o700 });
fs.mkdirSync(path.join(env.XDG_DATA_HOME, "applications"), { recursive: true });
fs.mkdirSync(path.join(root, "Desktop"));
const children = new Map();

function launch(name, args, extra = {}, devtoolsPipe = false) {
  const log = { stdout: "", stderr: "" };
  const stdio = ["ignore", "pipe", "pipe"];
  if (devtoolsPipe) stdio.push("pipe", "pipe");
  const child = spawn(name, args, { env: { ...env, ...extra }, stdio });
  for (const name of ["stdout", "stderr"]) {
    child[name].on("data", part => { log[name] = (log[name] + part.toString()).slice(-12000); });
  }
  child.on("error", error => { log.stderr += error.message; });
  children.set(child, { name, log });
  return devtoolsPipe ? child : log;
}

function cmd(name, args = []) {
  return execFileSync(name, args, { env, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
}

async function until(check, description, limit = 14000) {
  const deadline = Date.now() + limit;
  let error;
  do {
    try {
      const value = await check();
      if (value) return value;
    } catch (e) { error = e; }
    await delay(80);
  } while (Date.now() < deadline);
  throw new Error("Timed out waiting for " + description, { cause: error });
}

// The record captures the genuine event's trust bit. The product listener
// receives the very same event and controls navigation independently.
const observer = `
self.addEventListener("notificationclick", event => {
  const fields = { tag: event.notification.tag, isTrusted: event.isTrusted, action: event.action };
  event.waitUntil(fetch("/_fixture/activation", { method: "POST", body: JSON.stringify(fields) }));
});
`;

async function proxy(origin, activations) {
  const asset = await fetch(origin + "/service-worker.js");
  assert.equal(asset.status, 200);
  const worker = referenceWorker || await asset.text();
  const workerSha256 = createHash("sha256").update(worker).digest("hex");
  const listener = http.createServer(async (req, res) => {
    try {
      if (req.method === "POST" && req.url === "/_fixture/activation") {
        const chunks = [];
        for await (const chunk of req) chunks.push(chunk);
        activations.push(JSON.parse(Buffer.concat(chunks).toString("utf8")));
        return res.writeHead(204).end();
      }
      if (req.url.split("?")[0] === "/service-worker.js") {
        return res.writeHead(200, {
          "Content-Type": "application/javascript", "Service-Worker-Allowed": "/", "Cache-Control": "no-store"
        }).end(observer + worker);
      }
      const request = http.request(origin + req.url, { method: req.method, headers: req.headers }, upstream => {
        res.writeHead(upstream.statusCode, upstream.headers);
        upstream.pipe(res);
      });
      request.on("error", error => res.destroy(error));
      req.pipe(request);
    } catch (error) {
      res.destroy(error);
    }
  });
  await once(listener.listen(0, "127.0.0.1"), "listening");
  return { listener, workerSha256, base: "http://127.0.0.1:" + listener.address().port };
}

async function bridgeOrigin() {
  assert(badgeOnly && fixtureToken, "The native pipe is for the authenticated badge fixture");
  const input = readline.createInterface({ input: process.stdin });
  let next = 0;
  const responses = new Map();
  input.on("line", line => {
    const message = JSON.parse(line);
    const response = responses.get(message.id);
    if (!response) return;
    responses.delete(message.id);
    response.writeHead(message.status, message.headers);
    response.end(Buffer.from(message.body, "base64"));
  });
  const listener = http.createServer(async (request, response) => {
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    const id = ++next;
    responses.set(id, response);
    response.once("close", () => responses.delete(id));
    process.stdout.write("TNEXT_BRIDGE " + JSON.stringify({ id, method: request.method,
      path: request.url, headers: request.headers, body: Buffer.concat(chunks).toString("base64") }) + "\n");
  });
  listener.on("close", () => { input.close(); process.stdin.destroy(); });
  await once(listener.listen(bridgePort, "127.0.0.1"), "listening");
  const base = "http://127.0.0.1:" + listener.address().port;
  const worker = await fetch(base + "/service-worker.js");
  assert.equal(worker.status, 200);
  return { listener, base, workerSha256: createHash("sha256").update(await worker.text()).digest("hex") };
}

class DevTools {
  constructor(write, read) {
    this.write = write;
    this.next = 0;
    this.pending = new Map();
    read(wire => {
      const message = JSON.parse(wire);
      const handlers = this.pending.get(message.id);
      if (!handlers) return;
      this.pending.delete(message.id);
      clearTimeout(handlers.timer);
      if (message.error) handlers.reject(new Error(handlers.method + " returned " + message.error.message));
      else handlers.resolve(message.result);
    });
  }

  send(method, params = {}, sessionId = undefined) {
    return new Promise((resolve, reject) => {
      const id = ++this.next;
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(method + " timed out"));
      }, 12000);
      this.pending.set(id, { method, resolve, reject, timer });
      this.write(JSON.stringify({ method, id, params, sessionId }));
    });
  }

  async pages() {
    return (await this.send("Target.getTargets")).targetInfos.filter(info => info.type === "page");
  }

  async attach(targetId) {
    return (await this.send("Target.attachToTarget", { targetId, flatten: true })).sessionId;
  }

  async evaluate(session, expression) {
    const reply = await this.send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true }, session);
    if (reply.exceptionDetails) throw new Error(reply.exceptionDetails.exception?.description || reply.exceptionDetails.text);
    return reply.result.value;
  }
}

function pipeDevTools(child) {
  return new DevTools(
    wire => child.stdio[3].write(wire + "\0"),
    receive => {
      let partial = "";
      child.stdio[4].setEncoding("utf8").on("data", data => {
        const frames = (partial + data).split("\0");
        partial = frames.pop();
        for (const frame of frames) receive(frame);
      });
    }
  );
}

function windows() {
  return cmd("wmctrl", ["-lp"]).split("\n").filter(Boolean).map(line => {
    const [hex, screen, pid, host, ...title] = line.trim().split(/\s+/);
    return { id: parseInt(hex, 16), pid: Number(pid), title: title.join(" ") };
  });
}

function desktopClick() {
  const list = cmd("xdotool", ["search", "--onlyvisible", "--class", "dunst"]);
  const ids = list.split("\n").filter(Boolean);
  assert.equal(ids.length, 1, "Expected one visible native Dunst popup");
  const geometry = cmd("xdotool", ["getwindowgeometry", "--shell", ids[0]]);
  const rect = Object.fromEntries(geometry.split("\n").map(line => line.split("=")).map(([k, v]) => [k, Number(v)]));
  assert(rect.WIDTH > 50 && rect.HEIGHT > 20);
  cmd("xdotool", ["mousemove", String(rect.X + Math.floor(rect.WIDTH / 2)),
    String(rect.Y + Math.floor(rect.HEIGHT / 2)), "click", "1"]);
}

const actionCount = log => (log.stdout.match(/member=ActionInvoked/g) || []).length;
const actionIsDefault = log => (log.stdout.match(/string "default"/g) || []).length;

async function capture(name) {
  cmd("scrot", ["-o", path.join(output, name + ".png")]);
}

async function seed(origin, state) {
  const records = {};
  const targets = {};
  for (const phase of ["warm", "cold"]) {
    const name = phase === "warm" ? "Existing browser window" : "New browser window";
    const response = await fetch(origin + "/agents", {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ project_key: "fixture", agent: "codex", name, start: false,
        prompt: "Disposable desktop fixture", client_request_id: randomUUID() })
    });
    assert.equal(response.status, 201, "Create idle fixture agent");
    const { agent } = await response.json();
    const id = "debug:" + randomUUID();
    const tag = "tnext-" + phase;
    const route = "/#notification/" + encodeURIComponent(id);
    records[id] = { id, kind: "agent", title: name, body: "Local desktop notification",
      agent_key: agent.key, agent_name: name, target_state: "active",
      created_at: new Date().toISOString(), target_type: "agent" };
    targets[phase] = { id, tag, name, route, key: agent.key };
  }
  writeSetting(path.join(state, "push-notifications.json"), JSON.stringify(records), { mode: 0o600 });
  return targets;
}

async function show(cdp, session, target) {
  await cdp.evaluate(session, `(async () => {
    const registration = await navigator.serviceWorker.ready;
    await registration.showNotification(${JSON.stringify("Tycho desktop fixture")}, {
      body: ${JSON.stringify(target.name)}, tag: ${JSON.stringify(target.tag)}, requireInteraction: true,
      icon: "/pwa-icon-192.png", data: { url: ${JSON.stringify(target.route)} }
    });
  })()`);
  await until(() => cmd("dunstctl", ["count", "displayed"]) === "1", "one native notification popup");
}

async function opened(cdp, base, item, cold) {
  const page = await until(async () => (await cdp.pages()).find(info =>
    info.url === base + "/#agent/" + item.key), "notification target Conversation URL");
  const session = await cdp.attach(page.targetId);
  await until(() => cdp.evaluate(session, "Boolean(document.querySelector('#task-conversation'))"),
    "rendered Conversation");
  const trace = await until(async () => {
    const trace = await cdp.evaluate(session, "TychoNotificationTrace.snapshot()");
    const names = trace.events.map(event => event.name);
    return trace.record_id === item.id && names.includes("view.rendered") &&
      names.includes(cold ? "window.opened" : "focus.resolved") ? trace : null;
  }, "joined production click trace");
  assert.equal(trace.coverage, "joined-click-and-page");
  const clientMatch = trace.events.find(event => event.name === "clients.matched");
  assert(clientMatch);
  if (cold) assert.equal(clientMatch.count, 0);
  else assert.equal(clientMatch.count, 1);
  const encoded = JSON.stringify(trace);
  assert(!encoded.includes(item.key) && !encoded.includes(item.name) && !encoded.includes(base));
  return { page, session, trace: trace.events.map(event => event.name), clients: clientMatch.count };
}

function launcherBadges(log) {
  return log.stdout.split(/^signal /m).filter(message =>
    message.includes("member=Update") && /application:\/\/.+\.desktop/.test(message)).map(message => ({
    desktopId: /application:\/\/([^"]+\.desktop)/.exec(message)[1],
    count: Number(/int64 ([0-9]+)/.exec(message)?.[1] || 0),
    visible: /"count-visible"\s+variant\s+boolean true/.test(message)
  }));
}

function installedLauncher() {
  const applications = path.join(env.XDG_DATA_HOME, "applications");
  if (!fs.existsSync(applications)) return null;
  return fs.readdirSync(applications).map(name => path.join(applications, name))
    .find(name => name.endsWith(".desktop") && fs.readFileSync(name, "utf8").includes("Name=Tycho"));
}

function launcherIdentity(desktop) {
  if (!desktop) return null;
  const entry = fs.readFileSync(desktop, "utf8");
  return {
    file: path.basename(desktop),
    appId: /--app-id=([a-p]{32})/.exec(entry)?.[1] || null,
    startupClass: /^StartupWMClass=(.*)$/m.exec(entry)?.[1] || null
  };
}

const shellState = `({
  url: location.href,
  ready: document.readyState,
  title: document.title,
  displayMode: ["standalone", "minimal-ui", "fullscreen", "browser"].find(mode =>
    matchMedia("(display-mode: " + mode + ")").matches),
  shell: document.querySelector("#app")?.hidden === false ? "visible" : document.querySelector("#app") ? "hidden" : "absent",
  signIn: Boolean(document.querySelector("#auth:not([hidden])")),
  visibleText: (document.body?.innerText || "").trim().replace(/\\s+/g, " ").slice(0, 240)
})`;

async function reportLaunch(cdp, phase, targetId, base) {
  const { targetInfo } = await cdp.send("Target.getTargetInfo", { targetId }).catch(() => ({}));
  const targets = await cdp.pages();
  const matches = targets.filter(item => item.targetId === targetId || item.url.startsWith(base + "/") || item.url === "about:blank");
  const pages = [];
  for (const item of matches) {
    const session = await cdp.attach(item.targetId);
    try {
      const document = await cdp.evaluate(session, shellState);
      const { windowId } = await cdp.send("Browser.getWindowForTarget", { targetId: item.targetId });
      pages.push({ targetId: item.targetId, targetUrl: item.url, windowId, document });
    } catch (error) {
      pages.push({ targetId: item.targetId, targetUrl: item.url, observationError: error.message });
    } finally {
      await cdp.send("Target.detachFromTarget", { sessionId: session });
    }
  }
  console.log(JSON.stringify({ phase, returnedTargetId: targetId, returnedType: targetInfo?.type,
    returnedUrl: targetInfo?.url, targetCount: targets.length,
    pages, launcher: launcherIdentity(installedLauncher()), x11Windows: cmd("wmctrl", ["-lx"]).split("\n").filter(Boolean) }));
}

async function dock(desktop) {
  if (!fs.existsSync("/usr/bin/plank")) return { visible: false, reason: "Plank is absent from this image" };
  if (!desktop) return { visible: false, reason: "The installed app has no desktop launcher entry" };
  try {
    const launchers = path.join(env.XDG_CONFIG_HOME, "plank", "dock1", "launchers");
    fs.mkdirSync(launchers, { recursive: true });
    fs.writeFileSync(path.join(launchers, "tycho.dockitem"),
      "[PlankDockItemPreferences]\nLauncher=" + pathToFileURL(desktop).href + "\n");
    cmd("gsettings", ["set", "net.launchpad.plank.dock.settings:/net/launchpad/plank/docks/dock1/",
      "hide-mode", "none"]);
    launch("picom", ["--backend", "xrender", "--config", "/dev/null"]);
    launch("plank", []);
    await until(() => cmd("xdotool", ["search", "--onlyvisible", "--class", "plank"]), "the Plank launcher", 4000);
    return { visible: true, installedLauncher: true };
  } catch (error) {
    return { visible: false, reason: error.message };
  }
}

async function installPwa(cdp, base, targetId, nativeWindow, profile, install) {
  const { windowId } = await cdp.send("Browser.getWindowForTarget", { targetId });
  await cdp.send("Browser.setWindowBounds", { windowId, bounds: { left: 10, top: 10, width: 890, height: 680 } });
  cmd("xdotool", ["windowactivate", "--sync", String(nativeWindow)]);
  await capture("linux-pwa-install-control");
  // Chromium 156, default locale and geometry above. Click the browser's
  // install icon in the omnibox, then accept its native install dialog.
  cmd("xdotool", ["mousemove", "--window", String(nativeWindow), "572", "62", "click", "1"]);
  await delay(400);
  await capture("linux-pwa-install-dialog");
  // Move focus from Cancel to Install and confirm through native keyboard input.
  cmd("xdotool", ["key", "--clearmodifiers", "Tab"]);
  await capture("linux-pwa-install-focused");
  cmd("xdotool", ["key", "--clearmodifiers", "space"]);
  const sessions = new Map();
  const standalone = async () => {
    for (const page of await cdp.pages()) {
      if (!page.url.startsWith(base + "/")) continue;
      if (!sessions.has(page.targetId)) sessions.set(page.targetId, await cdp.attach(page.targetId));
      const session = sessions.get(page.targetId);
      if (await cdp.evaluate(session, 'matchMedia("(display-mode: standalone)").matches')) return session;
    }
    return null;
  };
  let session = await until(standalone, "a standalone Tycho window after the native install dialog", 4000).catch(() => null);
  const desktop = installedLauncher();
  install.desktopEntry = desktop ? path.basename(desktop) : null;
  install.openedOnInstall = Boolean(session);
  if (!session && desktop) {
    const appId = /--app-id=([a-p]{32})/.exec(fs.readFileSync(desktop, "utf8"))?.[1];
    assert(appId, "The Tycho desktop launcher must identify an installed Chromium app");
    launch(browserExecutable, ["--no-sandbox", "--user-data-dir=" + profile, "--app-id=" + appId]);
    session = await until(standalone, "the app window for the installed launcher entry");
    install.openedFromDesktopEntry = true;
  }
  await capture("linux-pwa-install-after");
  assert(session, "The native install action produced no standalone window or desktop launcher entry");
  await until(() => cdp.evaluate(session, 'Boolean(document.querySelector("#app:not([hidden])"))'),
    "the ready Tycho app in the standalone window");
  return { session, desktop };
}

async function installPwaWithProtocol(cdp, manifestId, targetId, install) {
  install.method = "Chromium DevTools PWA.install over local pipe";
  const base = new URL(manifestId).origin;
  const tab = await cdp.attach(targetId);
  await cdp.send("PWA.install", { manifestId }, tab);
  install.installCompleted = true;
  await cdp.send("PWA.changeAppUserSettings", { manifestId, displayMode: "standalone" }, tab);
  const desktop = await until(installedLauncher, "Chromium's installed desktop launcher entry", 4000).catch(() => null);
  const identity = launcherIdentity(desktop);
  assert(identity?.appId && identity.startupClass, "The desktop launcher must identify the installed app");
  install.desktopEntry = identity.file;
  install.appId = identity.appId;
  await reportLaunch(cdp, "pwa-before-launch", targetId, base);
  const app = await cdp.send("PWA.launch", { manifestId }, tab);
  install.launchTargetId = app.targetId;
  const launchWindow = await cdp.send("Browser.getWindowForTarget", { targetId: app.targetId }).catch(() => null);
  await reportLaunch(cdp, "pwa-after-launch", app.targetId, base);
  await capture("linux-pwa-launch");
  const sessions = new Map();
  let page;
  try {
    page = await until(async () => {
      // PWA.launch can return a tab target. The document is a page target in
      // the same browser window.
      for (const candidate of await cdp.pages()) {
        if (!candidate.url.startsWith(base + "/")) continue;
        const { windowId } = await cdp.send("Browser.getWindowForTarget", { targetId: candidate.targetId });
        if (launchWindow && launchWindow.windowId !== windowId) continue;
        if (!sessions.has(candidate.targetId)) sessions.set(candidate.targetId, await cdp.attach(candidate.targetId));
        const document = await cdp.evaluate(sessions.get(candidate.targetId), shellState);
        if (document.ready === "complete" && document.displayMode === "standalone" && document.shell === "visible") return candidate;
      }
      return null;
    }, "the installed app in its standalone window", 7000);
  } finally {
    await reportLaunch(cdp, "pwa-launch-settled", app.targetId, base);
  }
  install.pageTargetId = page.targetId;
  install.x11WindowClass = await until(() => {
    const classes = cmd("wmctrl", ["-lx"]).split("\n").map(line => line.trim().split(/\s+/)[2]);
    return classes.find(value => value?.split(".").includes(identity.startupClass));
  }, "the installed app's X11 window class");
  await capture("linux-pwa-installed");
  if (page.targetId !== targetId) await cdp.send("Target.closeTarget", { targetId });
  return { session: sessions.get(page.targetId), desktop };
}

async function clickAgentLink(cdp, session, hash) {
  const point = await until(() => cdp.evaluate(session, `(() => {
    const link = [...document.querySelectorAll("a[href]")].find(item =>
      item.getAttribute("href") === ${JSON.stringify(hash)} && item.getClientRects().length > 0);
    if (!link) return null;
    link.scrollIntoView({ block: "center" });
    const bounds = link.getBoundingClientRect();
    return { x: bounds.left + bounds.width / 2, y: bounds.top + bounds.height / 2 };
  })()`), "the visible link to " + hash);
  for (const type of ["mousePressed", "mouseReleased"]) {
    await cdp.send("Input.dispatchMouseEvent", { type, ...point, button: "left", clickCount: 1 }, session);
  }
}

async function productBadge(cdp, session, origin, manifestId, monitor, desktopId, launcher) {
  const agents = [];
  for (const name of ["Launcher badge fixture A", "Launcher badge fixture B"]) {
    const response = await fetch(origin + "/agents", {
      method: "POST", headers: { "Content-Type": "application/json", ...apiHeaders },
      body: JSON.stringify({ project_key: "fixture", agent: "codex", name, start: true,
        prompt: "Disposable launcher badge fixture", client_request_id: randomUUID() })
    });
    assert.equal(response.status, 201);
    agents.push((await response.json()).agent.key);
  }
  const agent = async key => (await (await fetch(origin + "/agents/" + encodeURIComponent(key), { headers: apiHeaders })).json()).agent;
  for (const key of agents) await until(async () => (await agent(key)).unread === true, "the completed unread fixture agent");
  await cdp.send("Page.reload", {}, session);
  const results = [];
  let signalIndex = -1;
  async function observe(count) {
    await until(() => cdp.evaluate(session, `document.querySelector("#agent-switcher-trigger")?.getAttribute("data-unread") === ${JSON.stringify(count ? String(count) : null)}`),
      "Tycho's foreground unread count " + count);
    const state = await cdp.send("PWA.getOsAppState", { manifestId }, session).catch(() => null);
    const index = await until(() => {
      const next = launcherBadges(monitor).findIndex((signal, index) =>
        index > signalIndex && signal.desktopId === desktopId && signal.count === count && signal.visible === (count > 0));
      return next >= 0 ? { next } : null;
    }, "D-Bus badge " + count + " for the installed launcher", 3000).catch(() => null);
    if (index) signalIndex = index.next;
    const os = index ? launcherBadges(monitor)[index.next] : null;
    results.push({ count, browserBadge: state?.badgeCount ?? null, os });
    console.log(JSON.stringify({ phase: "product-badge", ...results.at(-1) }));
    if (launcher.visible && os) await capture("linux-product-launcher-" + count);
  }
  await observe(2);
  await clickAgentLink(cdp, session, "#now");
  for (const [index, key] of agents.entries()) {
    const hash = "#agent/" + encodeURIComponent(key);
    if (index > 0) {
      await cdp.evaluate(session, "history.back()");
      await until(() => cdp.evaluate(session, 'location.hash === "#now"'), "browser Back to the unread list");
    }
    await clickAgentLink(cdp, session, hash);
    await until(() => cdp.evaluate(session, `location.hash === ${JSON.stringify(hash)} &&
      Boolean(document.querySelector("#task-conversation:not([hidden])")?.getClientRects().length)`),
    "the agent's visible Conversation");
    await until(async () => (await agent(key)).unread === false, "the actual Conversation read receipt");
    await observe(1 - index);
  }
  return results;
}

async function pwa(cdp, base, monitor, targetId, nativeWindow, profile, origin) {
  const manifestId = base + "/";
  const install = {};
  try {
    const { session, desktop } = badgeOnly && !options.includes("--badge-native-ui")
      ? await installPwaWithProtocol(cdp, manifestId, targetId, install)
      : await installPwa(cdp, base, targetId, nativeWindow, profile, install);
    const launcher = await dock(desktop);
    if (launcher.visible) await capture("linux-installed-pwa-before-badge");
    if (badgeOnly) {
      const product = await productBadge(cdp, session, origin, manifestId, monitor, install.desktopEntry, launcher);
      const osBadgeObserved = product.every(item => item.os);
      if (options.includes("--require-badge")) assert(osBadgeObserved, "Expected real launcher badge updates of 2, 1 and clear");
      return { installed: true, ...install, standaloneDisplayMode: true, launcher, osBadgeObserved,
        product, linuxLauncherSignals: launcherBadges(monitor) };
    }
    const state = () => cdp.send("PWA.getOsAppState", { manifestId }, session).catch(() => null);
    const before = await state();
    const api = await cdp.evaluate(session, `(async () => {
      if (!navigator.setAppBadge || !navigator.clearAppBadge) return "unavailable";
      try { await navigator.setAppBadge(2); return "set resolved"; }
      catch (error) { return error.name; }
    })()`);
    let afterSet = await state();
    let afterClear = afterSet;
    if (api === "set resolved") {
      if (before) afterSet = await until(async () => {
        const current = await state();
        return current?.badgeCount === 2 ? current : null;
      }, "Chromium installed badge count 2", 3000).catch(() => afterSet);
      const signal = await until(() => launcherBadges(monitor).find(value =>
        value.desktopId === install.desktopEntry && value.count === 2 && value.visible),
        "native launcher count 2", 2000).catch(() => false);
      if (launcher.visible && signal) {
        await delay(350);
        await capture("linux-installed-pwa-set-badge");
      }
      await cdp.evaluate(session, "navigator.clearAppBadge()");
      if (before) afterClear = await until(async () => {
        const current = await state();
        return current?.badgeCount === 0 ? current : null;
      }, "Chromium cleared badge count", 3000).catch(() => state());
      if (signal) await until(() => launcherBadges(monitor).some(value =>
        value.desktopId === signal.desktopId && !value.visible && value.count === 0),
        "native launcher clear", 2000).catch(() => {});
      if (launcher.visible && signal) {
        await delay(350);
        await capture("linux-installed-pwa-cleared-badge");
      }
    }
    const linuxLauncherSignals = launcherBadges(monitor);
    const updates = linuxLauncherSignals.filter(value => value.desktopId === install.desktopEntry);
    const setAt = updates.findIndex(value => value.count === 2 && value.visible);
    const osBadgeObserved = setAt >= 0 && updates.slice(setAt + 1).some(value => value.count === 0 && !value.visible);
    if (options.includes("--require-badge")) assert(osBadgeObserved, "The installed launcher's D-Bus channel must show count 2 and then clear it");
    return { installed: true, ...install, standaloneDisplayMode: true, api, launcher, osBadgeObserved,
      chromiumBadgeCounts: [before?.badgeCount ?? null, afterSet?.badgeCount ?? null, afterClear?.badgeCount ?? null],
      linuxLauncherSignals };
  } catch (error) {
    return { ...install, linuxLauncherSignals: launcherBadges(monitor), installedBadgeCheckError: error.message };
  }
}

async function run() {
  const state = path.join(root, "state");
  const workspace = path.join(root, "workspace");
  fs.mkdirSync(state, { mode: 0o700 });
  fs.mkdirSync(workspace);
  const codex = path.join(root, "codex");
  fs.copyFileSync(path.join(__dirname, "../fixtures/daily_codex.rb"), codex);
  fs.chmodSync(codex, 0o700);
  fs.writeFileSync(path.join(workspace, "expected-prompt"), "Disposable launcher badge fixture");
  fs.writeFileSync(path.join(workspace, "proof"), "launcher fixture");
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({
    projects: [{ key: "fixture", name: "Desktop fixture", path: workspace, agent: "codex" }]
  }));
  let server;
  let socket;
  const activations = [];
  try {
    let origin, front, items;
    if (bridgePort) {
      front = await bridgeOrigin();
      origin = front.base;
    } else {
      const ruby = launch("ruby", [path.join(appSource, "app/server.rb")],
        { TNEXT_STATE_DIR: state, TNEXT_PORT: "0", TNEXT_CODEX: codex });
      origin = await until(() => ruby.stdout.match(/listening on (http:\/\/127\.0\.0\.1:[0-9]+)/)?.[1], "Ruby fixture");
      items = await seed(origin, state);
      front = await proxy(origin, activations);
    }
    const { listener, base, workerSha256 } = front;
    server = listener;
    const worker = referenceWorker ? "pinned original worker" : "rebuilt host worker";
    console.log(JSON.stringify({ phase: "setup", worker, workerSha256,
      host: bridgePort ? "macOS Spinel over private stdio" : cmd("ruby", ["--version"]) }));
    launch("Xvfb", [env.DISPLAY, "-screen", "0", "1024x768x24", "-nolisten", "tcp"]);
    await until(() => cmd("xdotool", ["getdisplaygeometry"]), "isolated X11 display");
    cmd("dbus-update-activation-environment", ["DISPLAY", "HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_RUNTIME_DIR"]);
    launch("openbox", []);
    await until(() => cmd("wmctrl", ["-m"]).includes("Openbox"), "the Openbox window manager");
    const dunst = path.join(root, "dunstrc");
    fs.writeFileSync(dunst, "[global]\nwidth = 350\norigin = top-right\noffset = (20, 16)\nmouse_left_click = do_action\ntimeout = 0\n");
    launch("dunst", ["-conf", dunst]);
    const monitor = launch("dbus-monitor", ["--session",
      "type='signal',interface='org.freedesktop.Notifications',member='ActionInvoked'"]);
    const badgeMonitor = launch("dbus-monitor", ["--session",
      "type='signal',interface='com.canonical.Unity.LauncherEntry',member='Update'"]);
    await until(() => cmd("dunstctl", ["count", "displayed"]) === "0", "Dunst session bus service");

    const profile = path.join(root, "chromium");
    const chromium = launch(browserExecutable, ["--no-sandbox", "--no-first-run", "--disable-background-networking",
      "--disable-default-apps", "--disable-search-engine-choice-screen", "--ozone-platform=x11",
      "--keep-alive-for-test", badgeOnly ? "--remote-debugging-pipe" : "--remote-debugging-port=0", "--user-data-dir=" + profile,
      "--window-size=890,680", base + "/"], {}, badgeOnly);
    let cdp;
    if (badgeOnly) cdp = pipeDevTools(chromium);
    else {
      const debuggerPort = path.join(profile, "DevToolsActivePort");
      const port = await until(() => fs.readFileSync(debuggerPort, "utf8").split("\n")[0], "Chromium debugging socket");
      const details = await (await fetch("http://127.0.0.1:" + port + "/json/version")).json();
      socket = new WebSocket(details.webSocketDebuggerUrl);
      await once(socket, "open");
      cdp = new DevTools(wire => socket.send(wire), receive => socket.on("message", receive));
    }
    const details = { Browser: (await cdp.send("Browser.getVersion")).product };
    const enroll = await until(async () => (await cdp.pages()).find(page => page.url === base + "/"), "initial Tycho window");
    const session = await cdp.attach(enroll.targetId);
    await cdp.send("Browser.grantPermissions", { origin: base, permissions: ["notifications"] });
    await until(() => cdp.evaluate(session, `location.origin === ${JSON.stringify(base)} &&
      isSecureContext && Boolean(navigator.serviceWorker) && document.readyState === "complete"`),
    "the secure Tycho document and Service Worker API");
    await cdp.evaluate(session, "navigator.serviceWorker.register('/service-worker.js').then(() => true)");
    assert.equal(await cdp.evaluate(session, "Notification.permission"), "granted");
    if (fixtureToken) {
      await until(() => cdp.evaluate(session, 'Boolean(document.querySelector("#auth:not([hidden])"))'), "the private host sign-in form");
      await cdp.evaluate(session, `(() => {
        document.querySelector("#token").value = ${JSON.stringify(fixtureToken)};
        document.querySelector("#auth").requestSubmit();
        return true;
      })()`);
      await until(() => cdp.evaluate(session, 'Boolean(document.querySelector("#app:not([hidden]) #auth[hidden]"))'), "the signed-in shell");
      console.log(JSON.stringify({ phase: "fixture-auth", signedIn: true, browserOrigin: base }));
    }
    const browserWindow = (await cdp.send("Browser.getWindowForTarget", { targetId: enroll.targetId })).windowId;
    const warmNative = await until(() => windows().find(window => /Tycho/.test(window.title)), "Tycho X11 window");
    if (badgeOnly) {
      const badge = await pwa(cdp, base, badgeMonitor, enroll.targetId, warmNative.id, profile, origin);
      console.log(JSON.stringify({ phase: "installed-badge", chromium: details.Browser, ...badge }));
      if (badge.installedBadgeCheckError) process.exitCode = 1;
      return;
    }

    const other = await cdp.send("Target.createTarget", { url: "about:blank", newWindow: true });
    await cdp.send("Target.activateTarget", { targetId: other.targetId });
    await until(() => Number(cmd("xdotool", ["getactivewindow"])) !== warmNative.id && windows().length === 2,
      "a different foreground browser window");
    await show(cdp, session, items.warm);
    await capture("linux-native-notification");
    desktopClick();
    await until(() => activations.some(event => event.tag === items.warm.tag && event.isTrusted), "trusted existing-window activation");
    await until(() => actionCount(monitor) === 1 && actionIsDefault(monitor) === 1, "native default action");
    const warm = await opened(cdp, base, items.warm, false);
    assert.equal(warm.page.targetId, enroll.targetId);
    assert.equal((await cdp.send("Browser.getWindowForTarget", { targetId: warm.page.targetId })).windowId, browserWindow);
    await until(() => Number(cmd("xdotool", ["getactivewindow"])) === warmNative.id, "existing X11 window focused");
    console.log(JSON.stringify({ phase: "existing", chromium: details.Browser, trusted: true, dbusDefaultAction: true,
      samePageTarget: true, sameBrowserWindow: true, sameX11WindowFocused: true, clients: warm.clients, trace: warm.trace }));

    await show(cdp, warm.session, items.cold);
    for (const page of await cdp.pages()) await cdp.send("Target.closeTarget", { targetId: page.targetId });
    await until(async () => (await cdp.pages()).length === 0 && windows().length === 0, "zero browser pages and X11 windows");
    await capture("linux-native-notification-no-window");
    desktopClick();
    await until(() => activations.some(event => event.tag === items.cold.tag && event.isTrusted), "trusted new-window activation");
    await until(() => actionCount(monitor) === 2 && actionIsDefault(monitor) === 2, "second native default action");
    const cold = await opened(cdp, base, items.cold, true);
    const coldNative = await until(() => windows().find(window => /Tycho/.test(window.title)), "new Tycho X11 window");
    assert.notEqual(coldNative.id, warmNative.id);
    const coldWindow = (await cdp.send("Browser.getWindowForTarget", { targetId: cold.page.targetId })).windowId;
    assert.notEqual(coldWindow, browserWindow);
    assert.equal(windows().length, 1);
    assert.equal(activations.length, 2);
    await capture("linux-native-notification-opened");
    console.log(JSON.stringify({ phase: "new", chromium: details.Browser, trusted: true, dbusDefaultAction: true,
      newPageTarget: true, newBrowserWindow: true, newX11Window: true, clients: cold.clients, trace: cold.trace }));
    if (!referenceWorker) {
      const badge = await pwa(cdp, base, badgeMonitor, cold.page.targetId, coldNative.id, profile);
      console.log(JSON.stringify({ phase: "installed-badge", chromium: details.Browser, ...badge }));
    }
  } catch (error) {
    for (const { name, log } of children.values()) {
      if (log.stderr) console.error(name + ": " + log.stderr.slice(-2000));
    }
    throw error;
  } finally {
    socket?.terminate();
    server?.closeAllConnections();
    server?.close();
    for (const child of [...children.keys()].reverse()) child.kill();
  }
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
