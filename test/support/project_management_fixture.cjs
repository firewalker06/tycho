const { writeCatalog } = require("./local_state.cjs");
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");

const [target, executable] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && executable,
  "Use --reference EXPORT, --ruby RUBY, or --binary BINARY");
const reference = target === "--reference";
const source = path.resolve(executable);

async function fixture({ codex = "/usr/bin/false", prompt = "Fixture only", toolPath = process.env.PATH } = {}) {
  const reservation = net.createServer().listen(0, "127.0.0.1");
  await once(reservation, "listening");
  const { port } = reservation.address();
  await new Promise(resolve => reservation.close(resolve));
  const base = "http://127.0.0.1:" + port;
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-project-admin-")));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const tmp = path.join(root, "tmp");
  const token = randomUUID();
  for (const directory of [home, state, tmp]) fs.mkdirSync(directory, { mode: 0o700 });
  const projects = [["alpha", "Alpha"], ["neighbor", "Neighbor"]].map(([key, name]) => {
    const workspace = path.join(home, key);
    fs.mkdirSync(workspace);
    fs.writeFileSync(path.join(workspace, "keep.txt"), `${key} workspace\n`);
    return { key, name, path: workspace, group: "Trial", agent: "codex" };
  });
  const catalog = path.join(state, "catalog.json");
  const config = path.join(root, "hq.yml");
  const logs = path.join(state, "logs");
  if (codex !== "/usr/bin/false") {
    const installed = path.join(root, "fixture-codex");
    fs.copyFileSync(codex, installed);
    fs.chmodSync(installed, 0o700);
    codex = installed;
  }
  writeCatalog(catalog, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(config, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  const env = { PATH: toolPath, HOME: home, TMPDIR: tmp };
  if (reference) Object.assign(env, { GEM_PATH: process.env.GEM_PATH, TYCHO_PROJECT_TEST_HOME: home,
    TYCHO_HOME: state, TYCHO_CONFIG_PATH: config, TYCHO_LOGS_ROOT: logs, TYCHO_REMOTE_TOKEN: token,
    TYCHO_SCHEDULES_PATH: path.join(root, "schedules.yml"), TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false" });
  else Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: codex });

  let child, stopped, diagnostic = "";
  function request(route, method = "GET", data) {
    const headers = { Authorization: "Bearer " + token, Connection: "close" };
    if (data !== undefined) headers["Content-Type"] = "application/json";
    return fetch(base + route, { method, headers, body: JSON.stringify(data), signal: AbortSignal.timeout(8000) });
  }
  async function json(route, method = "GET", data, status = 200) {
    const response = await request(route, method, data).catch(error => {
      throw new Error(method + " " + route + " failed: " + (error.cause || error) + "\n" + diagnostic);
    });
    const payload = await response.json();
    assert.equal(response.status, status, `${method} ${route} ${JSON.stringify(payload).replaceAll(token, "[redacted]")}`);
    return payload;
  }
  async function start({ restartable = false } = {}) {
    const command = reference ? [process.env.TYCHO_REFERENCE_RUBY || "ruby", path.join(source, "test/browser/project_creation_server.rb"),
      "serve", "--host", "127.0.0.1", "--port", String(port)]
      : target === "--ruby" ? [source, process.env.TYCHO_REBUILD_SOURCE || path.resolve(__dirname, "../../app/server.rb")] : [source];
    if (!reference) env.TYCHO_ALLOW_RESTART = restartable ? "1" : "0";
    child = spawn(command[0], command.slice(1), { cwd: reference ? source : root, env });
    stopped = once(child, "close");
    for (const stream of [child.stdout, child.stderr]) stream.on("data", chunk => {
      diagnostic = (diagnostic + chunk).slice(-5000).replaceAll(token, "[redacted]");
    });
    const deadline = Date.now() + 15000;
    while (Date.now() < deadline && child.exitCode === null) {
      if ((await request("/projects").catch(() => null))?.ok) return;
      await delay(80);
    }
    throw Error("Fixture did not start\n" + diagnostic);
  }
  async function stop() {
    if (!child) return;
    child.kill();
    await stopped;
    child = null;
  }
  async function pageFor(browser, width, height) {
    const narrow = width < 500;
    const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
      isMobile: narrow, hasTouch: narrow, reducedMotion: "reduce", colorScheme: "dark", serviceWorkers: "block" });
    await context.route("**/*", route => route.request().url().startsWith(base + "/") ? route.continue() : route.abort());
    await context.addInitScript(({ origin, value }) => {
      if (location.origin === origin) localStorage.setItem("hq.remote.token", value);
    }, { origin: base, value: token });
    return { context, page: await context.newPage() };
  }
  async function agents() {
    const make = async (project, name) => (await json("/agents", "POST", {
      project_key: project, name, template_key: "custom", agent: "codex", prompt, start: false,
    }, 201)).agent;
    return [await make("alpha", "Alpha Agent"), await make("neighbor", "Neighbor Agent")];
  }
  function workspacesIntact() {
    for (const project of projects) assert.equal(fs.readFileSync(path.join(project.path, "keep.txt"), "utf8"), `${project.key} workspace\n`);
  }
  const diagnostics = () => diagnostic;
  return { base, root, state, logs, json, request, start, stop, pageFor, agents, workspacesIntact, config, catalog, diagnostics };
}

module.exports = { fixture, reference, target };
