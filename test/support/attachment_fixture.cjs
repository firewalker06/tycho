"use strict";

const { writeCatalog } = require("./local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { codexFixture } = require("./codex_fixture.cjs");

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR42mMAAQAABQABoIJXOQAAAABJRU5ErkJggg==", "base64");
const packet = Buffer.from([0, 7, 128, 4, 255, 0]);
const prompt = "Collect the attachment examples.";
const notes = marker => [
  "---", "title: Field report", "tags: field, sample", "---", "",
  "# " + marker, "", "**Prepared** for the attachment check.", "",
  "![Local dot](../pixel.png)", "", "![Workspace dot](local.png)", "", "[Reference](https://example.invalid/reference)",
  "", "[Sample data](../data.json)", "", "[Workspace guide](../workspace-guide.txt)", "", "[Heading](#another-heading)",
  "", "## Another heading", "", "```ruby", 'puts "fixture"', "```",
  "", "```mermaid", "flowchart LR", "  A[Draft] --> B[Ready]", "```",
  "", "```mermaid", "sequenceDiagram", "  A->>B: Draft", "```",
  ...Array.from({ length: 65 }, (_, i) => "\nDetail line " + i),
].join("\n");

async function fixture(target, product, { requestTimeout = 15000, configure } = {}) {
  const original = target === "--reference";
  const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
  const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
  const gems = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "attachment-check-")));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const workspace = path.join(root, "atlas");
  for (const name of [home, state, workspace, path.join(workspace, "reports")]) fs.mkdirSync(name, { mode: 0o700 });
  const token = randomUUID();
  const projects = [{ key: "atlas", name: "Atlas", path: workspace, agent: "codex" }];
  const write = (name, value) => fs.writeFileSync(path.join(workspace, name), value, { mode: 0o600 });
  write("reports/notes.md", notes("First draft"));
  write("workspace-guide.txt", "Workspace guide revision one.\n");
  write("later.md", "# Later fixture draft\n");
  write("data.json", '{"active":true,"count":7}');
  write("card.html", '<!doctype html><h1>Sample HTML card</h1><p id="marker">Basic HTML</p>');
  write("pixel.png", png);
  write("reports/local.png", png);
  write("packet.bin", packet);
  write("transient.txt", "This source will be removed");
  const codex = path.join(root, "codex");
  fs.copyFileSync(path.join(__dirname, "../fixtures/attachment_worker.rb"), codex);
  fs.chmodSync(codex, 0o700);
  const config = path.join(root, "hq.yml");
  const schedules = path.join(root, "schedules.yml");
  fs.writeFileSync(config, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(schedules, "schedules: []\n", { mode: 0o600 });
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const { port } = listener.address();
  await new Promise(resolve => listener.close(resolve));
  const base = "http://127.0.0.1:" + port;
  const env = { HOME: home, TMPDIR: root, PATH: toolPath };
  if (original) Object.assign(env, {
    GEM_PATH: gems, TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_CONFIG_PATH: config,
    TYCHO_SCHEDULES_PATH: schedules, TYCHO_LOGS_ROOT: path.join(state, "logs"), TYCHO_REMOTE_TOKEN: token,
    TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false",
  });
  else Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: codex });
  const harness = original ? "codex" : codexFixture(state, ruby, codex, env);
  configure?.({ home, root, state, workspace, env });
  let child, stopped, diagnostics;
  async function request(route, { method = "GET", data, authenticated = true } = {}) {
    const headers = authenticated ? { Authorization: "Bearer " + token } : {};
    if (data !== undefined) headers["Content-Type"] = "application/json";
    return fetch(base + route, { headers, method, body: JSON.stringify(data), signal: AbortSignal.timeout(requestTimeout) })
      .catch(error => { throw Error(method + " " + route + " failed\n" + diagnostics, { cause: error }); });
  }
  async function json(route, expected = 200, options) {
    const response = await request(route, options);
    const body = await response.json();
    assert.equal(response.status, expected, route + " " + JSON.stringify(body));
    return body;
  }
  async function start() {
    const command = original
      ? [ruby, path.join(product, "test/browser/project_creation_server.rb"), "serve", "--host", "127.0.0.1", "--port", String(port)]
      : target === "--ruby" ? [ruby, product] : [product];
    diagnostics = "";
    child = spawn(command[0], command.slice(1), { cwd: original ? product : root, env });
    for (const stream of [child.stdout, child.stderr]) stream.on("data", chunk => {
      diagnostics = (diagnostics + chunk.toString()).replaceAll(token, "[redacted]").slice(-8000);
    });
    const deadline = Date.now() + 12000;
    stopped = once(child, "close");
    for (;;) {
      assert(child.exitCode === null && !child.signalCode && Date.now() <= deadline, "Host startup failed\n" + diagnostics);
      if ((await request("/projects").catch(() => null))?.ok) return;
      await delay(75);
    }
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 4000);
    try { await stopped; } finally { clearTimeout(timer); child = null; }
  }
  async function create(name = "Attachment check", fields = {}) {
    const data = { project_key: "atlas", agent: harness, name, prompt, start: true, client_request_id: randomUUID(), ...fields };
    const response = await request("/agents", { method: "POST", data });
    if (!response.ok) throw Error("Create: " + await response.text());
    return (await response.json()).agent.key;
  }
  async function completed(key, expectedRuns = 1, minimumAttachments = 7) {
    for (let i = 0; i < 100; i++) {
      const { agent } = await json("/agents/" + key);
      if (!agent.running && agent.finished_at && agent.run_count >= expectedRuns) {
        assert(fs.existsSync(path.join(workspace, "fixture-launch")), "harness was not started");
        assert(agent.attachments.length >= minimumAttachments, JSON.stringify(agent.attachments));
        return agent;
      }
      await delay(100);
    }
    throw Error("Worker did not finish\n" + diagnostics);
  }
  return { base, root, workspace, token, write, start, stop, request, json, create, completed };
}
module.exports = { fixture, pin, packet, notes, png };
