"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const [target, input] = process.argv.slice(2);
if (!["--original", "--ruby", "--binary"].includes(target) || !input || process.argv.length !== 4) {
  throw Error("Usage: node daily_browser.cjs --original REPO | --ruby SERVER_RB | --binary EXECUTABLE");
}
const product = path.resolve(input);
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gemPath = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
const original = target === "--original";

async function freePort() {
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const port = listener.address().port;
  await new Promise(resolve => listener.close(resolve));
  return port;
}

async function checkWidth(browser, source, root, width, height) {
  const dir = path.join(root, String(width));
  const home = path.join(dir, "home");
  const state = path.join(dir, "state");
  const workspace = path.join(dir, "atlas");
  for (const name of [dir, home, state, workspace]) fs.mkdirSync(name, { mode: 0o700 });
  const token = randomUUID();
  const prompt = "Read the workspace note " + randomUUID();
  const proof = randomUUID();
  fs.writeFileSync(path.join(workspace, "expected-prompt"), prompt);
  fs.writeFileSync(path.join(workspace, "proof"), proof);
  const output = "Workspace result " + proof;
  const codex = path.join(dir, "codex");
  fs.copyFileSync(path.join(__dirname, "../fixtures/daily_codex.rb"), codex);
  fs.chmodSync(codex, 0o700);
  const projects = [{ key: "atlas", name: "Atlas", path: workspace, agent: "codex" }];
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({ projects }));
  const config = path.join(dir, "hq.yml");
  fs.writeFileSync(config, JSON.stringify({ projects }));
  const schedules = path.join(dir, "schedules.yml");
  fs.writeFileSync(schedules, "schedules: []\n");
  const port = await freePort();
  const origin = "http://127.0.0.1:" + port;
  const headers = { Authorization: "Bearer " + token };
  async function read(route) {
    const response = await fetch(origin + route, { headers, redirect: "error", signal: AbortSignal.timeout(3000) });
    assert.equal(response.status, 200, "GET " + route);
    return response.json();
  }
  const env = { HOME: home, TMPDIR: dir, PATH: toolPath };
  const command = original ? [ruby, path.join(source, "test/browser/project_creation_server.rb"),
    "serve", "--host", "127.0.0.1", "--port", String(port)] : target === "--ruby" ? [ruby, product] : [product];
  if (original) Object.assign(env, {
    TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_LOGS_ROOT: path.join(state, "logs"),
    TYCHO_CONFIG_PATH: config, TYCHO_SCHEDULES_PATH: schedules, TYCHO_REMOTE_TOKEN: token,
    TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false", GEM_PATH: gemPath,
  });
  else Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: codex });
  let child, closed;
  async function start() {
    child = spawn(command[0], command.slice(1), { cwd: source || dir, env, stdio: "ignore" });
    closed = new Promise(resolve => child.once("close", resolve));
    let spawnError;
    child.once("error", error => { spawnError = error; });
    for (let i = 0; i < 120; i++) {
      if (spawnError) throw spawnError;
      assert(child.exitCode === null && !child.signalCode, "Fixture host exited during startup");
      const catalog = await read("/projects").catch(() => null);
      if (catalog) {
        assert.deepEqual(catalog.projects.map(p => p.path), [workspace]);
        return;
      }
      await delay(100);
    }
    throw Error("Fixture host did not start");
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 5000);
    try { await closed; } finally { clearTimeout(timer); child = null; }
  }
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", isMobile: width === 390, hasTouch: width === 390,
    serviceWorkers: "block" });
  await context.route("**/*", route => new URL(route.request().url()).origin === origin ?
    route.continue() : route.abort());
  let posts = 0;
  context.on("request", req => {
    if (req.url() === origin + "/agents" && req.method() === "POST") posts++;
  });
  context.setDefaultTimeout(12000);
  let page;
  function visibleResult(region) {
    return page.getByRole("region", { name: region, exact: true })
      .getByText(output, { exact: true }).filter({ visible: true }).first();
  }
  try {
    await start();
    page = await context.newPage();
    await page.goto(origin + "/ui#project/atlas");
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    await page.getByLabel("Remote token", { exact: true }).fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    await page.goto(origin + "/ui#agents");
    await page.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "New agent" });
    await dialog.getByRole("button", { name: "Options" }).click();
    await dialog.getByRole("combobox", { name: "Project", exact: true }).selectOption("atlas");
    await dialog.getByRole("textbox", { name: "Name (optional)" }).fill("Daily check");
    await dialog.getByRole("textbox", { name: "Prompt" }).fill(prompt);
    const [reply] = await Promise.all([
      page.waitForResponse(r => r.url() === origin + "/agents" && r.request().method() === "POST"),
      dialog.getByRole("button", { name: "Create and run" }).click(),
    ]);
    assert(reply.ok(), "Create returned HTTP " + reply.status());
    const data = reply.request().postDataJSON();
    assert.equal(data.project_key, "atlas");
    assert.equal(data.start, true);
    assert.equal(data.prompt, prompt);
    const { agent } = await reply.json();
    const key = encodeURIComponent(agent.key);
    const conversation = origin + "/ui#agent/" + key;
    await page.waitForURL(conversation);
    async function oneRun() {
      const { agents } = await read("/agents");
      assert.deepEqual(agents.map(a => a.key), [agent.key]);
      const detail = (await read("/agents/" + key)).agent;
      assert.equal(detail.run_count, 1);
      assert.equal(detail.running, false);
      assert.equal(detail.last_exit_code, 0);
      assert.equal(detail.project_key, "atlas");
      const launches = fs.readFileSync(path.join(workspace, "launches.jsonl"), "utf8").trim().split("\n").map(JSON.parse);
      assert.equal(launches.length, 1);
      assert.equal(launches[0].prompt, prompt);
      assert(launches[0].pid > 0);
      assert.equal(posts, 1);
      return launches[0];
    }
    const deadline = Date.now() + 20000;
    while ((await read("/agents/" + key)).agent.last_exit_code == null) {
      assert(Date.now() < deadline, "Run did not publish an exit code");
      await delay(150);
    }
    const launch = await oneRun();
    const liveResult = await visibleResult("Conversation").waitFor({ timeout: 5000 }).then(() => true, error => {
      if (error.name === "TimeoutError") return false;
      throw error;
    });
    // Reopen Conversation after completion to compare both settled views.
    await page.reload();
    await page.getByText(prompt, { exact: true }).first().waitFor({ state: "attached" });
    await visibleResult("Conversation").waitFor();
    const transcript = page.getByRole("region", { name: "Conversation", exact: true });
    const card = transcript.getByRole("button", { name: "Open full summary", exact: true })
      .or(transcript.getByRole("link", { name: "Open full summary", exact: true }));
    const hasCard = await card.isVisible();
    if (hasCard) await card.click();
    else await page.getByRole("link", { name: "Summary", exact: true }).click();
    await page.waitForURL(url => url.hash.startsWith("#agent/" + key + "/summary/"));
    const stable = page.url();
    assert(new URL(stable).hash.split("/")[3], "Missing run ID in Summary URL");
    await visibleResult("Summary").waitFor();
    await page.close();
    const oldHost = child.pid;
    await stop();
    await start();
    assert.notEqual(child.pid, oldHost);
    page = await context.newPage();
    await page.goto(stable);
    await visibleResult("Summary").waitFor();
    assert.equal(page.url(), stable);
    assert.deepEqual(await oneRun(), launch);
    console.log(JSON.stringify({ target, width, height, prompt, output, workerPid: launch.pid, exactInput: launch.exact_input, posts, runs: 1, liveResult,
      summary: new URL(stable).hash, conversationCard: hasCard, restart: true }));
    return hasCard;
  } catch (error) {
    if (page && !page.isClosed()) {
      const ui = await page.locator("body").ariaSnapshot();
      console.error(new URL(page.url()).hash, ui.replaceAll(token, "[redacted]").slice(0, 2700));
    }
    throw error;
  } finally {
    try { await context.close(); } finally { await stop(); }
  }
}

async function main() {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "daily-browser-")));
  let browser;
  try {
    let source;
    if (original) {
      source = path.join(root, "reference");
      fs.mkdirSync(source);
      const archive = path.join(root, "reference.tar");
      execFileSync("git", ["-C", product, "archive", "-o", archive, pin, "bin", "lib", "config", "test/browser/project_creation_server.rb",
        "test/support/test_environment.rb", "Gemfile", "Gemfile.lock"]);
      execFileSync("tar", ["-xf", archive, "-C", source]);
    }
    browser = await chromium.launch({
      executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      env: { HOME: root, TMPDIR: root, PATH: toolPath },
    });
    console.log("Chrome " + browser.version());
    const failures = [];
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      try {
        if (!await checkWidth(browser, source, root, width, height)) failures.push(width + ": Conversation lacks Open full summary");
      } catch (err) { failures.push(width + ": " + err.message); }
    }
    if (failures.length) throw Error(failures.join("\n"));
  } finally {
    try { await browser?.close(); } finally { fs.rmSync(root, { recursive: true, force: true }); }
  }
}
main().catch(error => { console.error(error.message); process.exitCode = 1; });
