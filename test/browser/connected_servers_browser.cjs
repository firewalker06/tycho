const { readAgent, readCatalog, writeAgent, writeCatalog } = require("../support/local_state.cjs");
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { browserContext } = require("./original_access.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT ||
  require.resolve("playwright", { paths: [process.cwd()] }));

async function retry(check, message, ms = 15000) {
  const deadline = Date.now() + ms;
  while (Date.now() < deadline) {
    const result = await check().catch(() => false);
    if (result) return result;
    await delay(100);
  }
  throw Error(message);
}

async function availablePort() {
  const socket = net.createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  return port;
}

async function fixture(mode, executable, root, name, version, lifecycle = true,
  server = path.resolve(__dirname, "../../app/server.rb")) {
  const port = await availablePort();
  const base = "http://127.0.0.1:" + port;
  const workspace = path.join(root, "workspace");
  fs.mkdirSync(workspace, { recursive: true, mode: 0o700 });
  writeCatalog(path.join(root, "catalog.json"), JSON.stringify({ projects: [{ key: "atlas", name, path: workspace }] }),
    { mode: 0o600 });
  fs.writeFileSync(path.join(workspace, "marker.txt"), name, { mode: 0o600 });
  const updater = path.join(root, "stub-updater");
  fs.writeFileSync(updater, [
    "#!/bin/sh", 'printf x >> "$TYCHO_STATE_DIR/update-attempts"',
    'sleep 0.4', 'test -f "$TYCHO_STATE_DIR/allow-update"', "",
  ].join("\n"), { mode: 0o700 });
  let group;
  let credential;

  async function api(route, method = "GET", body) {
    const headers = { Accept: "application/json" };
    if (credential) headers.Authorization = "Bearer " + credential;
    const payload = body && JSON.stringify(body);
    if (payload) {
      headers["Content-Type"] = "application/json";
      headers["Content-Length"] = Buffer.byteLength(payload);
    }
    return new Promise((resolve, reject) => {
      const request = http.request(base + route, { method, headers, signal: AbortSignal.timeout(5000) }, response => {
        const parts = [];
        response.on("data", part => parts.push(part));
        response.on("error", reject);
        response.on("end", () => resolve({
          status: response.statusCode,
          ok: response.statusCode >= 200 && response.statusCode < 300,
          json: async () => JSON.parse(Buffer.concat(parts).toString("utf8")),
        }));
      });
      request.on("error", reject);
      request.end(payload);
    });
  }

  async function stop() {
    if (!group) return;
    try { process.kill(-group, "SIGTERM"); } catch (error) { if (error.code !== "ESRCH") throw error; }
    group = null;
    await retry(async () => {
      try { await api("/projects"); return false; } catch { return true; }
    }, "Host did not stop");
  }

  async function start(token = "") {
    credential = token;
    if (token) fs.writeFileSync(path.join(root, "remote-token"), token, { mode: 0o600 });
    const args = mode === "--ruby" ? [server] : [];
    const env = {
      HOME: root, TMPDIR: root, PATH: "/usr/bin:/bin", TYCHO_STATE_DIR: root, TYCHO_PORT: String(port),
      TYCHO_VERSION: version, TYCHO_ALLOW_RESTART: lifecycle ? "1" : "", TYCHO_UPDATER: updater,
    };
    const file = path.join(root, "server.log");
    const output = fs.openSync(file, "a", 0o600);
    const child = spawn(executable, args, { env, cwd: root, detached: true, stdio: ["ignore", output, output] });
    fs.closeSync(output);
    group = child.pid;
    try { await retry(async () => (await api("/projects")).ok, "Host did not start"); }
    catch (error) { throw Error(error.message + "\n" + fs.readFileSync(file, "utf8")); }
  }
  return { api, base, port, root, workspace, start, stop };
}

async function check(browser, mode, executable, width, height) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-peers-")));
  const host = await fixture(mode, executable, path.join(root, "host"), "Host Atlas", "host-fixture");
  const peer = await fixture(mode, executable, path.join(root, "peer"), "Peer Atlas", "peer-fixture");
  const context = await browserContext(browser, host.base, width, height);
  await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: host.base });
  const first = randomUUID();
  const second = randomUUID();
  const key = "loopback-" + peer.port;
  const route = "/servers/" + key;
  const scoped = id => encodeURIComponent(key + "/" + id);
  const catalog = async () => (await host.api("/servers/resources")).json();
  const metadata = async () => (await (await host.api("/servers")).json()).servers;
  const updater = service => path.join(service.root, "allow-update");
  const count = service => fs.readFileSync(path.join(service.root, "update-attempts"), "utf8").length;
  try {
    await host.start();
    const creation = await host.api("/agents", "POST", { project_key: "atlas", name: "Host Agent", prompt: "Host prompt" });
    assert.equal(creation.status, 201);
    const { agent } = await creation.json();
    const recordName = path.join("agent-runs", agent.key + ".json");
    const saved = JSON.parse(readAgent(path.join(host.root, recordName)));
    const peerRecord = path.join(peer.root, recordName);
    fs.mkdirSync(path.dirname(peerRecord), { mode: 0o700 });
    const waitingRun = randomUUID();
    writeAgent(peerRecord, JSON.stringify({
      ...saved, workspace: peer.workspace, name: "Peer Agent", prompt: "Peer prompt",
      phase: "finished", result: "input_required", current_run_id: waitingRun, finished_at: new Date().toISOString(),
      inquiry: { id: waitingRun, message: "Choose an option.", dismissed: false,
        fields: [{ key: "answer", label: "Answer", input_type: "text", required: true, options: [], description: "" }] },
    }), { mode: 0o600 });
    const peerCatalogFile = path.join(peer.root, "catalog.json");
    const peerCatalog = JSON.parse(readCatalog(peerCatalogFile, "utf8"));
    peerCatalog.projects.push({ key: "other", name: "Empty peer workspace", path: peer.workspace });
    writeCatalog(peerCatalogFile, JSON.stringify(peerCatalog));
    await peer.start(first);
    const protectedHost = await (await peer.api("/setup/summary")).json();
    const unauthorized = await fetch(peer.base + "/server/restart", {
      method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ instance: protectedHost.setup.server.instance }),
    });
    assert.equal(unauthorized.status, 401);
    assert.equal((await (await peer.api("/setup/summary")).json()).setup.server.instance, protectedHost.setup.server.instance);

    const page = await context.newPage();
    page.on("pageerror", error => console.error("Fixture page error:", error.message));
    const outbound = [];
    page.on("request", request => { if (request.url().startsWith(peer.base)) outbound.push(request.url()); });
    page.setDefaultTimeout(18000);
    const settings = page.locator("#settings-servers");
    const message = settings.locator("[data-server-feedback]");
    const add = settings.locator('[data-server-form="add"]');
    const row = settings.locator(`[data-server-row="${key}"]`);
    const hostRow = settings.locator('[data-server-row="local"]');
    const confirm = settings.locator("dialog");
    const label = (value, scope = settings) => scope.getByRole("button", { name: value, exact: true });

    async function openMenu(scope, name) { await scope.getByLabel(name + " actions", { exact: true }).click(); }
    async function action(scope, name, value) { await openMenu(scope, name); await label(value, scope).click(); }
    async function openAdd() {
      await settings.getByLabel("Server actions", { exact: true }).click();
      await label("Add server").click();
    }
    const responseFor = (route, method) => page.waitForResponse(response =>
      response.url() === host.base + route && response.request().method() === method);
    async function refreshAll() {
      await settings.getByLabel("Server actions", { exact: true }).click();
      const refreshed = responseFor("/servers/resources/refresh", "POST");
      await label("Refresh all").click();
      assert.equal((await refreshed).status(), 202);
    }
    async function status(scope, value) { await scope.getByText(value, { exact: true }).waitFor(); }
    async function failure(text) {
      await retry(async () => (await message.textContent()).includes(text), "Missing feedback: " + text);
    }
    async function fit() { assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true); }

    await page.goto(host.base + "/ui#settings");
    await hostRow.getByText("host-fixture", { exact: true }).waitFor();
    await fit();
    await openAdd();
    await add.getByLabel("URL", { exact: true }).fill(peer.base);
    await label("Cancel", add).click();
    assert.equal((await metadata()).length, 1);
    await openAdd();
    await add.getByLabel("Name", { exact: true }).fill("Peer");
    await add.getByLabel("URL", { exact: true }).fill("ftp://127.0.0.1/");
    await label("Add server", add).click();
    await failure("HTTP or HTTPS");
    assert.equal((await metadata()).length, 1);
    await add.getByLabel("URL", { exact: true }).fill(peer.base);
    const tokenField = add.getByLabel("Remote token", { exact: true });
    assert.equal(await tokenField.getAttribute("type"), "password");
    await tokenField.fill("invalid-fixture-token");
    await label("Add server", add).click();
    await failure("valid remote token");
    assert.equal((await metadata()).length, 1);
    await tokenField.fill(first);
    await label("Add server", add).click();
    await status(row, "Online");
    await row.getByText("peer-fixture", { exact: true }).waitFor();
    await status(row, "Server token configured");
    assert.equal(JSON.stringify(await catalog()).includes(first), false);
    const privateFile = path.join(host.root, "state.sqlite3");
    assert.equal(fs.statSync(privateFile).mode & 0o777, 0o600);

    await action(row, "Peer", "Edit identity");
    const identity = row.locator('[data-server-form="identity"]');
    await identity.getByLabel("Name", { exact: true }).fill("Lab Peer");
    await identity.getByRole("radio", { name: "Computer" }).check();
    await label("Save identity", identity).click();
    await status(row, "Lab Peer");
    assert.equal((await metadata())[1].icon, "computer");
    await row.getByRole("button", { name: "Copy Lab Peer URL", exact: true }).click();
    await page.locator("#action-announcement").filter({ hasText: "URL copied." }).waitFor();
    assert.equal(await message.boundingBox(), null);
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), peer.base);
    await refreshAll();
    const refreshedPeer = responseFor(route + "/resources/refresh", "POST");
    await action(row, "Lab Peer", "Refresh");
    assert.equal((await refreshedPeer).status(), 202);

    await page.goto(host.base + "/ui#now");
    const next = page.getByRole("button", { name: "Answer Peer Agent", exact: true });
    await next.waitFor();
    assert.equal(await next.getAttribute("data-open-agent"), key + "/" + agent.key);
    await page.goto(host.base + "/ui#agents");
    const filter = page.getByLabel("Filter by server");
    await filter.waitFor();
    await page.getByRole("link", { name: "Host Agent", exact: true }).waitFor();
    const agentLink = page.getByRole("link", { name: "Peer Agent", exact: true });
    await agentLink.waitFor();
    assert.equal(await agentLink.getAttribute("href"), "#agent/" + scoped(agent.key));
    await filter.selectOption(key);
    await page.getByRole("link", { name: "Host Agent", exact: true }).waitFor({ state: "hidden" });
    await page.locator('[data-catalog-tab="projects"]').click();
    const search = page.locator("#filter");
    await search.fill("Empty peer workspace");
    await search.press("Enter");
    await page.getByRole("heading", { name: "Empty peer workspace", exact: true }).waitFor();
    assert.equal(new URL(page.url()).hash, "#project/" + scoped("other"));
    await page.goto(host.base + "/ui#agents");
    await page.locator('[data-catalog-tab="agents"]').click();
    await search.fill("");
    const detail = responseFor(route + "/ui/fragments/agents/" + agent.key, "GET");
    await agentLink.click();
    assert.equal((await detail).status(), 200);
    try {
      await page.getByRole("heading", { name: "Peer Agent", exact: true }).waitFor();
    } catch (error) {
      const status = await page.locator("#task-agent-status").textContent();
      throw Error(error.message + "\nPeer detail status: " + status);
    }
    await page.locator('#task-conversation-actions > summary').click();
    await page.getByRole("menuitem", { name: "Open project", exact: true }).click();
    await page.getByRole("heading", { name: "Peer Atlas", exact: true }).waitFor();
    assert.equal(await page.locator("#project-back").getAttribute("href"), "#agent/" + scoped(agent.key));
    await page.getByLabel("Project actions", { exact: true }).click();
    await page.getByRole("link", { name: "Edit project", exact: true }).click();
    const form = page.getByRole("form", { name: "Edit project" });
    await form.getByLabel("Name", { exact: true }).fill("Peer Atlas Saved");
    const patch = page.waitForResponse(response => response.request().method() === "PATCH" &&
      response.url() === host.base + route + "/projects/atlas");
    await form.getByRole("button", { name: "Save project" }).click();
    assert.equal((await patch).status(), 200);
    await page.getByRole("heading", { name: "Peer Atlas Saved", exact: true }).waitFor();
    assert.equal((await (await host.api("/projects/atlas")).json()).project.name, "Host Atlas");
    assert.equal((await (await peer.api("/projects/atlas")).json()).project.name, "Peer Atlas Saved");
    assert.equal((await host.api(route + "/agents/archived")).status, 200);
    assert.equal((await host.api(route + "/proxy/server/restart", "POST", {})).status, 404);
    assert.equal((await host.api(route + "/agents/%252e%252e/servers")).status, 404);
    assert.equal((await host.api("/servers/unknown/projects/atlas")).status, 404);
    await fit();

    await page.goto(host.base + "/ui#settings");
    await status(row, "Online");
    await peer.stop();
    await action(row, "Lab Peer", "Refresh");
    await status(row, "Stale");
    assert.equal((await catalog()).servers[1].projects[0].key, "atlas");
    await page.goto(host.base + "/ui#now");
    await page.locator("#all-clear").waitFor();
    assert.equal(await next.isVisible(), false);
    await page.goto(host.base + "/ui#settings");
    await host.stop();
    await host.start();
    await page.reload();
    await status(row, "Stale");
    await status(row, "Lab Peer");
    assert.equal((await catalog()).servers[1].agents[0].key, agent.key);
    await peer.start(second);
    await action(row, "Lab Peer", "Refresh");
    await status(row, "Token required");
    assert.equal((await host.api(route + "/projects/atlas")).status, 502);
    await page.evaluate(({ owner, token }) => localStorage.setItem("hq.remote.serverTokens", JSON.stringify({ [owner]: token })),
      { owner: key, token: first });
    await action(row, "Lab Peer", "Edit token");
    const tokenEdit = row.locator('[data-server-form="token"]');
    const replacement = tokenEdit.getByLabel("Remote token", { exact: true });
    assert.equal(await replacement.inputValue(), "");
    await replacement.fill(first);
    await label("Save token", tokenEdit).click();
    await failure("valid remote token");
    const rejected = responseFor(route + "/credentials", "POST");
    await label("Move saved browser token", tokenEdit).click();
    assert.equal((await rejected).status(), 502);
    await failure("valid remote token");
    assert.equal(await page.evaluate(owner => Boolean(JSON.parse(localStorage.getItem("hq.remote.serverTokens"))[owner]), key), true);
    await page.evaluate(({ owner, token }) => localStorage.setItem("hq.remote.serverTokens", JSON.stringify({ [owner]: token })),
      { owner: key, token: second });
    const promoted = responseFor(route + "/credentials", "POST");
    await label("Move saved browser token", tokenEdit).click();
    assert.equal((await promoted).status(), 200);
    await status(row, "Online");
    assert.equal(await page.evaluate(() => localStorage.getItem("hq.remote.serverTokens")), null);
    assert.equal(JSON.stringify(await metadata()).includes(second), false);
    await page.reload();
    await status(row, "Online");

    const originalHost = (await metadata())[0].instance;
    const originalPeer = (await metadata())[1].instance;
    const startUpdate = async (service, labelName) => action(service, labelName, "Update Tycho");
    await startUpdate(row, "Lab Peer");
    await label("Cancel", confirm).click();
    assert.equal(fs.existsSync(path.join(peer.root, "update-attempts")), false);
    await startUpdate(row, "Lab Peer");
    await label("Update Tycho", confirm).click();
    await failure("Update failed");
    assert.equal(count(peer), 1);
    fs.writeFileSync(updater(peer), "");
    await startUpdate(row, "Lab Peer");
    await label("Update Tycho", confirm).click();
    await failure("Updating Lab Peer");
    await page.locator("#action-announcement").filter({ hasText: "Lab Peer updated and reconnected." }).waitFor();
    assert.equal(await message.boundingBox(), null);
    assert.notEqual((await metadata())[1].instance, originalPeer);
    assert.equal((await metadata())[0].instance, originalHost);
    assert.equal(count(peer), 2);

    await startUpdate(hostRow, "Host");
    await label("Update Tycho", confirm).click();
    await failure("Update failed");
    assert.equal(count(host), 1);
    fs.writeFileSync(updater(host), "");
    await page.evaluate(() => caches.open("connected-servers-test"));
    await startUpdate(hostRow, "Host");
    await label("Update Tycho", confirm).click();
    await failure("Updating this host");
    await page.waitForURL(/\/ui\?restart=\d+#settings$/);
    await status(row, "Online");
    assert.equal(await page.evaluate(() => caches.has("connected-servers-test")), false);
    const updatedHost = (await metadata())[0].instance;
    assert.notEqual(updatedHost, originalHost);
    assert.equal(count(host), 2);
    const restartDialog = page.locator("#shell-host-dialog");
    const restart = label("Restart server", restartDialog);
    const restarts = [];
    page.on("request", request => {
      if (request.url() === host.base + "/server/restart") restarts.push(request.postDataJSON());
    });
    const stale = await host.api("/server/restart", "POST", { instance: originalHost });
    assert.equal(stale.status, 409);
    assert.equal((await metadata())[0].instance, updatedHost);
    await action(hostRow, "Host", "Restart server");
    await restartDialog.getByText("Restart Host?").waitFor();
    await restartDialog.getByText(/connection will close briefly/).waitFor();
    await label("Cancel", restartDialog).click();
    assert.deepEqual(restarts, []);
    await action(hostRow, "Host", "Restart server");
    const previousLocation = page.url();
    const reloaded = page.waitForURL(url => url.hash === "#settings" && url.href !== previousLocation);
    await restart.evaluate(button => { button.click(); button.click(); });
    await restartDialog.getByText("Waiting for Host to reconnect…").waitFor();
    assert(await restart.isDisabled());
    await page.keyboard.press("Escape");
    assert(await restartDialog.isVisible());
    await retry(async () => (await metadata())[0].instance !== updatedHost, "Host was not replaced");
    await reloaded;
    await page.waitForLoadState();
    await status(row, "Online");
    assert.equal(count(host), 2);
    assert.equal(new URL(page.url()).hash, "#settings");
    assert.deepEqual(restarts, [{ instance: updatedHost }]);
    await page.goto(host.base + "/ui#agents");
    const restored = page.getByRole("link", { name: "Host Agent", exact: true });
    await restored.waitFor();
    assert.equal(await restored.getAttribute("href"), "#agent/" + agent.key);
    await page.goto(host.base + "/ui#settings");
    await status(row, "Online");

    await peer.stop();
    await action(row, "Lab Peer", "Forget cached data");
    await label("Forget cached data", confirm).click();
    await status(row, "Offline");
    assert.equal((await catalog()).servers[1].projects.length, 0);
    await action(row, "Lab Peer", "Remove server");
    await label("Cancel", confirm).click();
    await status(row, "Offline");
    await action(row, "Lab Peer", "Remove server");
    await label("Remove server", confirm).click();
    await row.waitFor({ state: "detached" });
    assert.equal((await metadata()).length, 1);
    assert.equal(outbound.length, 0);
    await fit();
    console.log(width + "x" + height + " passed: Settings and health, scoped duplicate keys, peer-only saved edit, persisted stale data and token rotation, lifecycle confirmation/failure/reconnect, forget/remove; no direct peer requests");
  } finally {
    await context.close();
    await Promise.all([host.stop(), peer.stop()]);
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function run() {
  const [mode, pathArg] = process.argv.slice(2);
  assert.ok(["--ruby", "--binary"].includes(mode) && pathArg, "Use --ruby RUBY_PATH or --binary BINARY_PATH");
  const executable = path.resolve(pathArg);
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH ||
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  try {
    console.log(`${mode} Chrome ${browser.version()} on ${os.type()} ${os.release()} ${os.arch()}`);
    for (const [width, height] of [[1440, 1000], [390, 844]]) await check(browser, mode, executable, width, height);
  } finally { await browser.close(); }
}
module.exports = { fixture };
if (require.main === module) run().catch(error => { console.error(error); process.exitCode = 1; });
