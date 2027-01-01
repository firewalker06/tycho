const { writeAgent, writeCatalog, writeLog } = require("../support/local_state.cjs");
// Public Connection entry points on the pinned reference, CRuby and Spinel.
const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { createHash, randomUUID, X509Certificate } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const tls = require("node:tls");
const { setTimeout: delay } = require("node:timers/promises");
const { run, browserContext } = require("./original_access.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const widths = [[1440, 1000], [390, 844]];
const sections = ["Connection", "Servers", "Notifications", "Automation", "Skills", "Configuration"];
const host = "127.0.0.1";
const remote = "remote-connection.test";
const frontend = "/ui#settings";

function session(browser, base, width, height, clipboard = true) {
  return browserContext(browser, base, width, height, {
    permissions: clipboard ? ["clipboard-read", "clipboard-write"] : [],
    serviceWorkers: "allow",
  });
}

async function signIn(page, token, checkFailure) {
  const form = page.locator("form#auth, form#auth-panel");
  const input = form.getByLabel("Remote token", { exact: true });
  await input.waitFor();
  if (checkFailure) {
    const denied = page.waitForResponse(response => response.status() === 401 &&
      response.request().headers().authorization === "Bearer wrong-fixture-token");
    await input.fill("wrong-fixture-token");
    await input.press("Enter");
    await denied;
    await input.waitFor();
    assert.equal(await page.getByRole("heading", { name: "Settings", exact: true }).isVisible(), false);
  }
  await input.fill(token);
  await form.getByRole("button", { name: "Save", exact: true }).click();
  await input.waitFor({ state: "hidden" });
}

async function capabilities(page) {
  return page.evaluate(() => [isSecureContext, Boolean(navigator.clipboard),
    "serviceWorker" in navigator, "PushManager" in window, "Notification" in window]);
}

async function checkSettings(page, base, mode, expectedRoot) {
  const original = mode === "--original";
  const heading = page.getByRole("heading", { name: "Settings", exact: true });
  const strip = page.getByRole("navigation", { name: "Jump to Settings section" });
  const copy = page.getByRole("button", { name: "Copy URL", exact: true });
  await heading.waitFor();
  await copy.waitFor();
  const initial = await page.evaluate(() => ({
    width: innerWidth,
    page: document.documentElement.scrollWidth,
    heights: [...document.querySelectorAll(".settings-section-nav button")].map(button => button.getBoundingClientRect().height),
  }));
  assert(initial.page <= initial.width + 1);
  assert(initial.heights.every(height => height >= (original ? 32 : 44)));
  assert.deepEqual(await strip.getByRole("button").allTextContents().then(items => items.map(x => x.trim())), sections);
  assert.equal(await copy.getAttribute(original ? "data-copy" : "data-settings-copy"), base + "/");
  assert.match(await heading.evaluate(el => el.parentElement.parentElement.textContent), /Connected|Host/);
  const connection = page.getByText("Connection details", { exact: true });
  assert.equal(await connection.evaluate(el => el.parentElement.open), false);
  await connection.click();
  for (const item of ["API", "Transport", "Naming", "Ready"]) {
    await connection.locator("..").getByText(item, { exact: true }).waitFor();
  }

  const jumpTo = async section => {
    const button = strip.getByRole("button", { name: section, exact: true });
    await button.click();
    if (!original) {
      assert.equal(await button.getAttribute("aria-current"), "location");
      const target = page.locator("#" + await button.getAttribute("aria-controls"));
      const display = await target.getByRole("heading", { level: 2 }).boundingBox();
      const nav = await strip.boundingBox();
      assert(display.y + 1 >= nav.y + nav.height);
      assert(display.y + display.height <= page.viewportSize().height);
    }
  };
  for (const name of sections.slice(1)) {
    await jumpTo(name);
    if (name === "Notifications" && !original) {
      const panel = page.locator("#settings-push-notifications");
      const heading = await panel.locator(".push-heading").boundingBox();
      const status = await panel.locator(".push-notification-status").boundingBox();
      const button = await panel.locator("[data-enable-push]").boundingBox();
      assert(Math.abs(status.y - heading.y - heading.height - 12) <= 1);
      assert.equal(button.height, 44);
      if (page.viewportSize().width === 390) {
        assert(Math.abs(button.y - status.y - status.height - 12) <= 1);
      } else {
        assert(Math.abs(button.y + button.height / 2 - status.y - status.height / 2) <= 1);
      }
    }
  }
  const logs = page.getByText("Logs and storage", { exact: true });
  await logs.click();
  const disclosure = logs.locator("..");
  for (const name of ["Root", "Agent runs", "Agent logs"]) {
    await disclosure.getByText(name, { exact: true }).waitFor();
  }
  await page.getByText("Safety defaults", { exact: true }).waitFor();
  if (!original) {
    const root = disclosure.getByRole("button", { name: "Copy Root", exact: true });
    assert.equal(await disclosure.getByRole("button", { name: "Copy Agent runs", exact: true }).textContent(), "2");
    assert.equal(await disclosure.getByRole("button", { name: "Copy Agent logs", exact: true }).textContent(), "1");
    await root.click();
    await page.locator("#action-announcement").filter({ hasText: "Copied to clipboard" }).waitFor();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), expectedRoot);
    const preferences = page.getByText("Refresh and preferences", { exact: true });
    await preferences.click();
    await preferences.locator("..").getByText("Paused", { exact: true }).waitFor();
    const refresh = page.getByRole("button", { name: "Recheck status", exact: true });
    await page.locator("#shell-more summary").click();
    const active = strip.locator('[aria-current="location"]');
    const selected = await active.textContent();
    const checked = page.waitForResponse(response => response.url().endsWith("/ui/fragments/settings") && response.ok());
    await refresh.click();
    await checked;
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    assert.equal(await logs.evaluate(el => el.parentElement.open), true);
    assert.equal(await active.textContent(), selected);
  }
  await jumpTo("Connection");
  assert.equal(await connection.evaluate(el => el.parentElement.open), true);
  if (!original) {
    await page.evaluate(() => Object.defineProperty(navigator, "clipboard", { configurable: true,
      value: { writeText: () => Promise.reject(new DOMException("fixture", "NotAllowedError")) } }));
    await copy.click();
    await page.getByText("Copy failed", { exact: true }).waitFor();
    await page.evaluate(() => delete navigator.clipboard);
  }
  await copy.click();
  if (!original) await page.locator("#action-announcement").filter({ hasText: "Copied to clipboard" }).waitFor();
  const copied = await page.evaluate(() => navigator.clipboard.readText());
  assert.equal(copied, base + "/");

  if (!original) {
    const scrollable = await page.evaluate(() => {
      const root = innerWidth < 1100 ? document.querySelector("#app main") : document.scrollingElement;
      root.scrollTop = root.scrollHeight;
      return root.scrollHeight > root.clientHeight;
    });
    if (scrollable) {
      await page.waitForFunction(() => document.querySelector('[data-settings-jump="configuration"]').getAttribute("aria-current") === "location");
    }
    if (page.viewportSize().width < 1100) {
      const footer = await page.locator("#primary-nav").boundingBox();
      assert(Math.abs(footer.y + footer.height - page.viewportSize().height) <= 1);
    }
    await page.route("**/ui/fragments/settings", route => route.fulfill({ status: 503, body: "Fixture unavailable" }), { times: 1 });
    await page.locator("#shell-more summary").click();
    await page.getByRole("button", { name: "Recheck status", exact: true }).click();
    const retry = page.locator("#retry-settings");
    await retry.waitFor();
    assert.equal(await page.locator("#connection-text").textContent(), "Host / Offline");
    await retry.click();
    await retry.waitFor({ state: "hidden" });
    await copy.waitFor();
    await page.waitForFunction(() => document.getElementById("connection-text").textContent.includes("Host / Connected"));
  }
  return copied;
}

async function unusedPort(ip = host) {
  const socket = net.createServer().listen(0, ip);
  await once(socket, "listening");
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  return port;
}

function fixtureState(root) {
  const workspace = path.join(root, "atlas");
  fs.mkdirSync(workspace);
  writeCatalog(path.join(root, "catalog.json"),
    JSON.stringify({ projects: [{ key: "atlas", name: "Atlas", path: workspace, agent: "claude" }] }));
  const harness = path.join(root, "fixture-claude");
  fs.writeFileSync(harness, `#!/bin/sh
case "$1" in
  --version) printf '%s\n' 'fixture-claude 1.0';;
  --help) printf '%s\n' '  --effort <level> (low, medium, high)';;
  *) exit 1;;
esac
`, { mode: 0o700 });
  const key = "atlas-agent-" + "1".repeat(24);
  writeAgent(path.join(root, "agent-runs", key + ".json"), JSON.stringify({
    key, project_key: "atlas", phase: "finished", archived: true, run_count: 2,
  }));
  writeLog(root, "agent-runs/" + key + "/fixture-worker.log", "disposable fixture\n");
}

async function start(mode, target, root, port, token, options) {
  if (token) fs.writeFileSync(path.join(root, "remote-token"), token, { mode: 0o600 });
  const harnesses = Object.fromEntries(["CODEX", "CLAUDE", "OPENCODE", "PI", "AGY", "DSH"]
    .map(name => ["TYCHO_" + name, path.join(root, "fixture-" + name.toLowerCase())]));
  const child = spawn(target, mode === "--ruby" ? [path.resolve(__dirname, "../../app/server.rb")] : [], {
    cwd: root, env: { HOME: root, TMPDIR: root, PATH: "/usr/bin:/bin", TYCHO_STATE_DIR: root,
      TYCHO_PORT: String(port), ...harnesses, ...options }, stdio: ["ignore", "pipe", "pipe"],
  });
  let output = "";
  child.stdout.on("data", value => { output += value; });
  child.stderr.on("data", value => { output += value; });
  const stopped = once(child, "close");
  async function stop() {
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await stopped; } finally { clearTimeout(timer); }
  }
  try {
    const deadline = Date.now() + 12000;
    while (!/^Remote UI available at .+\n/m.test(output) || !output.includes("Access:")) {
      if (child.exitCode !== null || Date.now() > deadline) throw Error("Fixture startup failed. " + output);
      await delay(30);
    }
    return { output, stop };
  } catch (error) {
    await stop();
    throw error;
  }
}

function wire(port, { method = "POST", route = "/live/ticket", origin, authority, token, protocols, forwarded, ip = host } = {}) {
  return new Promise((resolve, reject) => {
    const headers = {};
    if (origin) headers.Origin = origin;
    if (authority) headers.Host = authority;
    if (token) headers.Authorization = token;
    if (forwarded) Object.assign(headers, forwarded);
    if (protocols) Object.assign(headers, {
      Connection: "Upgrade", Upgrade: "websocket", "Sec-WebSocket-Key": "dGhlIHNhbXBsZSBub25jZQ==",
      "Sec-WebSocket-Protocol": "tycho-streams, ticket." + protocols, "Sec-WebSocket-Version": "13",
    });
    const request = http.request({ host: ip, port, path: route, method, headers, timeout: 3000 }, response => {
      let raw = "";
      response.setEncoding("utf8");
      response.on("data", chunk => { raw += chunk; });
      response.on("end", () => resolve({ status: response.statusCode, raw }));
    });
    request.on("upgrade", (response, socket) => {
      socket.destroy();
      resolve({ status: response.statusCode });
    });
    request.on("timeout", () => request.destroy(Error("Fixture response timed out for " + method + " " + route)));
    request.on("error", reject);
    request.end();
  });
}

async function verifyOrigins(port, base, token) {
  const direct = "http://" + host + ":" + port;
  const publicHost = new URL(base).host;
  const directHost = new URL(direct).host;
  for (const value of [undefined, "Bearer wrong-fixture-token", token, "Bearer " + token]) {
    assert.equal((await wire(port, { method: "GET", route: "/projects", token: value })).status,
      value === token || value === "Bearer " + token ? 200 : 401);
  }
  const access = { token: "Bearer " + token };
  const request = (origin, authority, extra) => wire(port, { ...access, origin, authority, ...extra });
  const directTicket = await request(direct, directHost);
  const proxyTicket = await request(base, publicHost);
  assert.equal(directTicket.status, 200);
  assert.equal(proxyTicket.status, 200);
  assert.equal((await request(base, directHost)).status, 200);
  assert.equal((await request(base, "other.test")).status, 403);
  assert.equal((await request("https://other.test", "other.test", {
    forwarded: { "X-Forwarded-Host": publicHost, "X-Forwarded-Proto": "https", Forwarded: "proto=https;host=" + publicHost },
  })).status, 403);
  assert.equal((await request(undefined, directHost)).status, 403);
  const upgrade = { method: "GET", route: "/live" };
  assert.equal((await request(base, publicHost, { ...upgrade, protocols: JSON.parse(directTicket.raw).ticket })).status, 401);
  assert.equal((await request(direct, directHost, { ...upgrade, protocols: JSON.parse(proxyTicket.raw).ticket })).status, 401);
  assert.equal((await request(base, publicHost, { ...upgrade, protocols: JSON.parse(proxyTicket.raw).ticket })).status, 101);
}

async function checkServingCases(mode, target, root) {
  const fake = path.join(root, "fake-tailscale");
  fs.writeFileSync(fake, `#!/bin/sh
case "$*" in
  'status --self --json') cat "${root}/self.json";;
  'serve status --json') cat "${root}/serve.json";;
  *) exit 1;;
esac
`, { mode: 0o700 });
  const self = path.join(root, "self.json");
  const serve = path.join(root, "serve.json");
  fs.writeFileSync(self, JSON.stringify({ BackendState: "Running", TailscaleIPs: [host],
    Self: { DNSName: "fixture.tailnet.ts.net." }, CertDomains: ["fixture.tailnet.ts.net"] }));
  const port = await unusedPort();
  const magicDNS = "fixture.tailnet.ts.net";
  const token = randomUUID();
  const configure = (targetPath, publicPort, https = true) => {
    fs.writeFileSync(serve, JSON.stringify({ TCP: { [publicPort]: { HTTPS: https } },
      Web: { [magicDNS + ":" + publicPort]: { Handlers: { [targetPath]: { Proxy: "http://" + host + ":" + port } } } } }));
  };
  const check = async (expected, extras = {}, secret = token) => {
    if (!secret) fs.rmSync(path.join(root, "remote-token"), { force: true });
    const service = await start(mode, target, root, port, secret, { TYCHO_TAILSCALE: fake, ...extras });
    try {
      assert(service.output.includes("Remote UI available at " + expected + "/"));
      const settings = await wire(port, { method: "GET", route: "/ui/fragments/settings", token: secret });
      assert.equal(settings.status, 200);
      assert(settings.raw.includes(expected + "/"));
      assert(settings.raw.includes(expected.includes(magicDNS) ? "MagicDNS" : "Direct URL"));
      if (secret && expected.startsWith("https://")) await verifyOrigins(port, expected, secret);
      if (!secret) {
        assert(settings.raw.includes("Token recommended"));
        assert.equal((await wire(port, { origin: expected, authority: new URL(expected).host })).status, 403);
        const local = "http://" + host + ":" + port;
        assert.equal((await wire(port, { origin: local, authority: new URL(local).host })).status, 200);
      }
    } finally { await service.stop(); }
  };
  configure("/unrelated", 443);
  await check("http://" + magicDNS + ":" + port, {}, "");
  configure("/", 443);
  await check("https://" + magicDNS, {}, "");
  await check("https://" + magicDNS);
  configure("/", 8443);
  await check("https://" + magicDNS + ":8443");
  await check("http://" + host + ":" + port, { TYCHO_HOST: host });
  fs.writeFileSync(self, '{"BackendState":"Stopped"}');
  await check("http://" + host + ":" + port);
  const ipv6 = "::1";
  const ipv6Port = await unusedPort(ipv6);
  const ipv6Service = await start(mode, target, root, ipv6Port, token, { TYCHO_HOST: ipv6 });
  try {
    const location = "http://[" + ipv6 + "]:" + ipv6Port;
    assert(ipv6Service.output.includes("Remote UI available at " + location + "/"));
    assert.equal((await wire(ipv6Port, { ip: ipv6, origin: location, authority: new URL(location).host, token })).status, 200);
  } finally { await ipv6Service.stop(); }
  console.log("Serving cases passed: synthetic MagicDNS HTTP and token warning, HTTPS default and custom ports, explicit IPv4 and IPv6 binds, inactive fallback");
}

async function secondBrowser(browser, direct, advertised, token, width, height, secure, combined = false) {
  const first = await session(browser, direct, width, height);
  let other;
  try {
    const page = await first.newPage();
    await page.goto(direct + frontend);
    await signIn(page, token, false);
    const copy = page.getByRole("button", { name: "Copy URL", exact: true });
    await copy.waitFor();
    const servers = page.getByRole("region", { name: "Servers", exact: true });
    await servers.getByLabel("Server actions", { exact: true }).waitFor();
    await page.getByText("Remote UI token protected", { exact: true }).waitFor();
    if (combined) {
      const jumps = page.getByRole("navigation", { name: "Jump to Settings section" }).getByRole("button");
      assert.deepEqual(await jumps.allTextContents().then(items => items.map(text => text.trim())), sections);
      assert.equal(await page.locator("#settings-automation [data-harness-list]").count(), 1);
      const readiness = page.locator('#settings-automation [data-harness="claude"] > summary');
      assert.equal(await readiness.getByText("Claude Code", { exact: true }).count(), 1);
      assert.equal(await readiness.locator(".settings-status-badge").textContent(), "Ready");
      assert.equal(await page.locator("#settings-configuration #setup-quick-default").count(), 1);
    }
    const details = page.getByText("Connection details", { exact: true });
    await details.click();
    await details.locator("..").getByText(secure ? "HTTPS proxy" : "Local", { exact: true }).waitFor();
    await copy.click();
    await page.locator("#action-announcement").filter({ hasText: "Copied to clipboard" }).waitFor();
    const copied = await page.evaluate(() => navigator.clipboard.readText());
    assert.equal(copied, advertised + "/");

    other = await session(browser, advertised, width, height, secure);
    const fresh = await other.newPage();
    const stream = fresh.waitForEvent("websocket", { predicate: message => message.url().endsWith("/live") })
      .then(async live => {
        await live.waitForEvent("framereceived", { predicate: message => String(message.payload).includes("tycho_state") });
        return live;
      });
    await fresh.goto(copied);
    assert.equal(fresh.url(), copied);
    if (combined) assert.equal(await fresh.evaluate(async () => (await fetch("/live/ticket", { method: "POST" })).status), 401);
    const ticketResponse = fresh.waitForResponse(response => response.url() === advertised + "/live/ticket" &&
      response.request().method() === "POST" && response.status() === 200);
    const setupResponse = fresh.waitForResponse(response => response.url() === advertised + "/setup/summary" && response.ok());
    await signIn(fresh, token, true);
    const ticket = await ticketResponse;
    const ticketHeaders = await ticket.request().allHeaders();
    assert.equal(ticketHeaders.authorization === "Bearer " + token, true);
    assert.equal(ticketHeaders.origin, advertised);
    assert.equal(ticket.headers()["cache-control"], "no-store");
    assert.match((await ticket.json()).ticket, /^\d{1,12}\.[a-f0-9]{64}$/);
    const { setup } = await (await setupResponse).json();
    assert.equal(setup.server_url, direct);
    assert.equal(setup.ui_url, direct + "/");
    assert.equal(setup.public_ui_url, advertised + "/");
    if (combined) {
      const options = await fresh.evaluate(async fixtureToken => {
        const response = await fetch("/quick-agent/options", { headers: { Authorization: "Bearer " + fixtureToken } });
        return response.ok ? response.json() : null;
      }, token);
      assert.equal(options?.projects.find(project => project.key === "atlas")?.agent, "claude");
      assert.equal(options?.harnesses.find(harness => harness.name === "claude")?.ready, true);
    }
    const live = await stream;
    assert.equal(live.url(), advertised.replace(/^http/, "ws") + "/live");
    const features = await capabilities(fresh);
    assert.deepEqual(features.slice(0, 3), [secure, secure, secure]);
    if (secure) assert.deepEqual(features.slice(3), [true, true]);
    else {
      await fresh.evaluate(() => { location.hash = "settings"; });
      await fresh.getByRole("button", { name: "Copy URL", exact: true }).click();
      await fresh.getByText("Copy unavailable in this browser", { exact: true }).waitFor();
      await fresh.getByText(copied, { exact: true }).first().waitFor();
    }
    await fresh.evaluate(() => { location.hash = "project/atlas"; });
    await fresh.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    await fresh.reload();
    await fresh.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    console.log(JSON.stringify({ width, height, address: secure ? "HTTPS" : "HTTP", copiedFromLoopback: true,
      secureContext: features[0], clipboard: features[1], serviceWorker: features[2], pushManager: features[3],
      notifications: features[4], live: secure ? "wss with state frame" : "ws with state frame", freshSignIn: true,
      authorizedPublicOriginTicket: true }));
  } finally {
    await other?.close();
    await first.close();
  }
}

function certificate(root) {
  const config = path.join(root, "tls.cnf");
  const key = path.join(root, "tls-key.pem");
  const cert = path.join(root, "tls-cert.pem");
  fs.writeFileSync(config, "[req]\ndistinguished_name=dn\n[dn]\n[fixture]\nsubjectAltName=DNS:" + remote + "\n");
  execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
    "-subj", "/CN=" + remote, "-config", config, "-extensions", "fixture", "-keyout", key, "-out", cert], { stdio: "ignore" });
  const pem = fs.readFileSync(cert);
  const publicKey = new X509Certificate(pem).publicKey.export({ type: "spki", format: "der" });
  return { key: fs.readFileSync(key), cert: pem, spki: createHash("sha256").update(publicKey).digest("base64") };
}

async function proxyFor(material, backend, backendHost = host) {
  const sockets = new Set();
  const proxy = tls.createServer(material, frontendSocket => {
    const upstream = net.connect(backend, backendHost);
    for (const [left, right] of [[frontendSocket, upstream], [upstream, frontendSocket]]) {
      sockets.add(left);
      left.on("error", () => right.destroy());
      left.on("close", () => sockets.delete(left));
      left.pipe(right);
    }
    frontendSocket.once("close", () => upstream.destroy());
  });
  proxy.listen(0, host);
  await once(proxy, "listening");
  return { port: proxy.address().port, close: async () => {
    for (const socket of sockets) socket.destroy();
    await new Promise(resolve => proxy.close(resolve));
  } };
}

async function checkCombined(browser, material, mode, target, root) {
  const bindHost = "::1";
  const port = await unusedPort(bindHost);
  const direct = "http://[" + bindHost + "]:" + port;
  const proxy = await proxyFor(material, port, bindHost);
  const advertised = "https://" + remote + ":" + proxy.port;
  const token = randomUUID();
  let service;
  try {
    service = await start(mode, target, root, port, token, { TYCHO_HOST: bindHost, TYCHO_PUBLIC_URL: advertised });
    assert(service.output.includes("Tycho Next listening on " + direct));
    assert(service.output.includes("Remote UI available at " + advertised + "/"));
    await secondBrowser(browser, direct, advertised, token, ...widths[0], true, true);
    console.log("Combined explicit IPv6 listener and published HTTPS origin passed");
  } finally { await service?.stop(); await proxy.close(); }
}

async function checkBuild(mode, target, { serveOnly, combined }) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "e01-connection-")));
  let browser;
  try {
    fixtureState(root);
    if (!combined) {
      await checkServingCases(mode, target, root);
      fs.rmSync(path.join(root, "remote-token"), { force: true });
      if (serveOnly) return;
    }

    const material = certificate(root);
    browser = await chromium.launch({ executablePath: process.env.CHROME_PATH ||
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      env: { HOME: root, TMPDIR: root, PATH: "/usr/bin:/bin" },
      args: ["--no-proxy-server", "--host-resolver-rules=MAP " + remote + " " + host,
        "--ignore-certificate-errors-spki-list=" + material.spki] });
    console.log(mode + " Chrome " + browser.version() + " " + os.type() + " " + os.release() + " " + os.arch());
    if (combined) return await checkCombined(browser, material, mode, target, root);

    const localPort = await unusedPort();
    const local = "http://" + host + ":" + localPort;
    const anonymous = await start(mode, target, root, localPort, "", {});
    try {
      assert.match(anonymous.output, /Access: anonymous loopback/);
      for (const [width, height] of widths) {
        const context = await session(browser, local, width, height);
        try {
          const page = await context.newPage();
          await page.goto(local + frontend);
          await checkSettings(page, local, mode, root);
          assert.deepEqual(await capabilities(page), [true, true, true, true, true]);
          console.log(JSON.stringify({ width, height, settings: "passed", address: "anonymous loopback" }));
        } finally { await context.close(); }
      }
    } finally { await anonymous.stop(); }

    for (const secure of [false, true]) {
      const port = await unusedPort();
      const proxy = secure ? await proxyFor(material, port) : null;
      const advertised = (secure ? "https://" : "http://") + remote + ":" + (proxy?.port || port);
      const token = randomUUID();
      let service;
      try {
        service = await start(mode, target, root, port, token, { TYCHO_HOST: host, TYCHO_PUBLIC_URL: advertised });
        assert(service.output.includes("Remote UI available at " + advertised + "/"));
        await verifyOrigins(port, advertised, token);
        for (const [width, height] of widths) {
          await secondBrowser(browser, "http://" + host + ":" + port, advertised, token, width, height, secure);
        }
      } finally { await service?.stop(); await proxy?.close(); }
    }
  } finally {
    await browser?.close();
    fs.rmSync(root, { force: true, recursive: true });
  }
}

async function main() {
  const [, , mode, executable] = process.argv;
  if (mode === "--original") {
    await run([mode, executable], async (browser, fixture) => {
      await fixture(false, async ({ base }) => {
        for (const [width, height] of widths) {
          const context = await session(browser, base, width, height);
          try {
            const page = await context.newPage();
            await page.goto(base + frontend);
            await checkSettings(page, base, mode);
            console.log(JSON.stringify({ width, height, settings: "passed", address: "reference loopback" }));
          } finally { await context.close(); }
        }
      });
    });
  } else if (mode === "--ruby" || mode === "--native") {
    const target = mode === "--ruby" ? execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" })
      : path.resolve(executable);
    await checkBuild(mode, target, {
      serveOnly: process.argv.includes("--serve-only"), combined: process.argv.includes("--combined"),
    });
  } else throw Error("Use --original CHECKOUT, --ruby, or --native BINARY");
}

main().catch(error => { console.error(error); process.exitCode = 1; });
