"use strict";

const { writeCatalog, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");

const [mode, input, browserFlag] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(mode) && input, "Use --ruby RUBY or --binary BINARY, optionally --browser");
const chrome = browserFlag === "--browser";
const ruby = mode === "--ruby" ? path.resolve(input) : "/usr/bin/ruby";
const server = path.resolve(__dirname, "../../app/server.rb");
const command = mode === "--ruby" ? [ruby, server] : [path.resolve(input)];
const providers = ["claude", "opencode", "pi", "agy", "dsh"];
const configured = ["codex", ...providers].flatMap(adapter =>
  (adapter === "dsh" ? ["stdin"] : ["argv", "stdin", "file"]).map(transport => ({
    key: adapter + "-" + transport, adapter, transport,
  })));
const profiles = [...providers.map(adapter => ({ key: adapter, adapter })), ...configured];
const model = adapter => adapter === "agy" ? "gemini-3.8-flash-medium" : "fixture/" + adapter;
const prompt = (action, mark) => action + " | café\n" + mark + "\n--literal 'test'";
const expected = (key, action, marker) => "Saved " + key + " " + action + " " + marker + " café";

async function until(check, label, timeout = 30000) {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    const value = await check();
    if (value) return value;
    await delay(75);
  }
  throw Error("Timed out waiting for " + label);
}

async function main() {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-providers-")));
  const state = path.join(root, "state");
  const workspace = path.join(root, "workspace");
  const home = path.join(root, "home");
  const token = randomUUID();
  const fixture = path.join(root, "fixture.rb");
  const executable = adapter => path.join(root, "fixture-" + adapter);
  let child, stopped, logs, base, browser;
  for (const directory of [state, workspace, home]) fs.mkdirSync(directory, { mode: 0o700 });
  fs.copyFileSync(path.join(__dirname, "../fixtures/provider_protocol_fixture.rb"), fixture);
  for (const adapter of ["codex", ...providers]) {
    const quote = value => "'" + value.replaceAll("'", "'\\''") + "'";
    fs.writeFileSync(executable(adapter),
      "#!/bin/sh\nexec " + quote(ruby) + " --disable-gems " + quote(fixture) + " " + adapter + ' "$@"\n', { mode: 0o700 });
  }
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({
    projects: [{ key: "fixture", name: "Provider fixture", path: workspace }],
  }));
  const custom = configured.map(({ key, adapter, transport }) => ({
    key, adapter, execution_command: ["env", "FIXTURE_PROFILE=" + key, executable(adapter)],
    prompt_transport: { version: 1, mode: transport },
  }));
  const unsupported = { key: "dsh-file", adapter: "dsh", execution_command: [executable("dsh")],
    prompt_transport: { version: 1, mode: "file" } };
  writeSetting(path.join(state, "harnesses.json"), JSON.stringify({ custom_harnesses: [...custom, unsupported] }));

  async function start(missing = false) {
    const env = { HOME: home, PATH: "/usr/bin:/bin", TMPDIR: root, LANG: "en_US.UTF-8",
      TYCHO_STATE_DIR: state, TYCHO_PORT: "0", TYCHO_GITHUB_TOKEN: "fixture-server-only", TYCHO_REMOTE_TOKEN: "fixture-server-only" };
    for (const adapter of ["codex", ...providers]) env["TYCHO_" + adapter.toUpperCase()] =
      executable(adapter) + (missing ? ".absent" : "");
    logs = "";
    child = spawn(command[0], command.slice(1), { cwd: root, env, stdio: ["ignore", "pipe", "pipe"] });
    stopped = once(child, "close");
    child.stdout.on("data", data => { logs += data; });
    child.stderr.on("data", data => { logs += data; });
    base = await until(() => logs.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0], "the disposable host");
  }

  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timeout = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await stopped; } finally { clearTimeout(timeout); child = null; }
  }

  async function api(route, method = "GET", body, status = 200) {
    const response = await fetch(base + route, { method, body: JSON.stringify(body), signal: AbortSignal.timeout(10000),
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json", Connection: "close" } });
    const data = await response.json();
    assert.equal(response.status, status, method + " " + route + " " + JSON.stringify(data));
    return data;
  }

  function spec({ key, adapter }, action, marker, start = true) {
    return { project_key: "fixture", agent: key, model: model(adapter), reasoning_effort: "high", name: key + " " + action,
      sandbox_mode: "read-only", prompt: prompt(action, marker), start, client_request_id: randomUUID() };
  }

  async function create(body) {
    return (await api("/agents", "POST", body, 201)).agent;
  }

  async function terminal(key, count) {
    return until(async () => {
      const { agent } = await api("/agents/" + key);
      return agent.run_count === count && !agent.running && agent.finished_at && agent;
    }, "result #" + count + " for " + key);
  }

  function saved(agent, summary, status = "succeeded") {
    assert.equal(agent.summary, summary, JSON.stringify({ status: agent.status, agent: agent.agent, run: agent.current_run_id }));
    assert.equal(agent.status, status);
  }

  async function checkConversation(agent, first, second) {
    const conversation = await api("/agents/" + agent.key + "/conversation");
    for (const summary of [first, second]) {
      assert(conversation.conversation.some(block => block.role === "assistant" && block.content === summary),
        "Saved conversation must show exact text: " + summary);
    }
  }

  function launches(key) {
    const file = path.join(workspace, key + ".launches");
    return fs.existsSync(file) ? fs.readFileSync(file, "utf8").trim().split("\n").map(JSON.parse) : [];
  }

  let browserMarker;
  let browserAgent;
  try {
    await start(true);
    for (const profile of profiles.filter(profile => !profile.transport)) {
      const error = await api("/agents", "POST", spec(profile, "Start", "missing"), 400);
      assert.match(error.error, /Configure an executable/);
      assert.equal(launches(profile.key).length, 0);
    }
    assert.equal((await api("/agents")).agents.length, 0);
    await stop();
    await start();
    const options = (await api("/quick-agent/options")).harnesses;
    for (const { key } of profiles) assert(options.find(option => option.name === key)?.can_run, key);
    assert.equal(options.find(option => option.name === unsupported.key)?.can_run, false);
    await api("/agents", "POST", spec(unsupported, "Start", "invalid"), 400);

    const actions = [];
    for (const [index, profile] of profiles.entries()) {
      const marker = randomUUID();
      const form = spec(profile, "Start", marker, index !== 0);
      const agent = await create(form);
      assert.equal((await create(form)).key, agent.key);
      if (!form.start) {
        assert.equal(agent.status, "idle");
        const startBody = { client_request_id: randomUUID() };
        const start = () => api("/agents/" + agent.key + "/start", "POST", startBody);
        const initial = await start();
        assert.equal((await start()).run_id, initial.run_id);
      }
      const result = await terminal(agent.key, 1);
      saved(result, expected(profile.key, "Start", marker));
      assert(result.session_id);
      actions.push({ profile, marker, key: agent.key, session: result.session_id, initial: result.current_run_id });
    }
    console.log("Cold start and retry passed for " + actions.length + " profiles");

    await stop();
    await start();
    for (const { profile, marker, key, session, initial } of actions) {
      const original = await terminal(key, 1);
      assert.equal(original.current_run_id, initial);
      saved(original, expected(profile.key, "Start", marker));
      const body = { prompt: prompt("Resume", marker), start: true, client_request_id: randomUUID() };
      const send = () => api("/agents/" + key + "/messages", "POST", body);
      const response = await send();
      const retry = await send();
      assert.equal(retry.run_id, response.run_id);
      const result = await terminal(key, 2);
      saved(result, expected(profile.key, "Resume", marker));
      assert.equal(result.session_id, session);
      assert.deepEqual(launches(profile.key).map(launch => launch.session), [null, session]);
      assert.equal(new Set(launches(profile.key).map(launch => launch.pid)).size, 2);
      assert.equal((await send()).run_id, response.run_id);
    }
    console.log("Resume and idempotent retry passed for " + actions.length + " profiles");

    for (const profile of profiles.filter(profile => !profile.transport)) {
      const form = spec(profile, "Authenticate", randomUUID());
      const agent = await create(form);
      const result = await terminal(agent.key, 1);
      assert.equal(result.status, "failed");
      assert.match(result.summary, /authentication failed\. Check the configured credentials\.$/);
      assert(!JSON.stringify(await api("/agents/" + agent.key + "/conversation")).includes("fixture-private-detail"));
      assert.equal((await create(form)).key, agent.key);
      assert.equal(launches(profile.key).length, 3);
    }
    const stale = await create(spec({ key: "agy", adapter: "agy" }, "Stale", randomUUID()));
    saved(await terminal(stale.key, 1), "Antigravity returned no finished result", "failed");
    for (const key of ["claude", "opencode", "agy", "dsh", "pi-file"]) {
      const row = actions.find(item => item.profile.key === key);
      await api("/agents/" + row.key + "/messages", "POST",
        { prompt: prompt("Drift", row.marker), start: true, client_request_id: randomUUID() });
      const result = await terminal(row.key, 3);
      assert.equal(result.status, "failed");
      assert.match(result.summary, /different native session|no completed result for this session/);
      assert.equal(result.session_id, row.session);
    }
    assert.deepEqual(fs.readdirSync(state, { recursive: true })
      .filter(name => /(?:provider-prompt|dsh-model\.json)$/.test(name)), []);
    console.log("Missing executables, authentication, stale result and mismatched identity passed");

    await stop();
    await start();
    for (const { profile, marker, key } of actions) {
      const { agent } = await api("/agents/" + key);
      await checkConversation(agent, expected(profile.key, "Start", marker), expected(profile.key, "Resume", marker));
    }
    console.log("Saved conversation passed after a second host restart");

    for (const adapter of ["codex", ...providers]) {
      const marker = "full-" + randomUUID();
      const form = spec({ key: adapter, adapter }, "Start", marker);
      const agent = await create({ ...form, sandbox_mode: "danger-full-access" });
      const first = await terminal(agent.key, 1);
      saved(first, expected(adapter, "Start", marker));
      await api("/agents/" + agent.key + "/messages", "POST",
        { prompt: prompt("Resume", marker), start: true, client_request_id: randomUUID() });
      const resumed = await terminal(agent.key, 2);
      saved(resumed, expected(adapter, "Resume", marker));
      assert.equal(resumed.session_id, first.session_id);
    }
    console.log("Full access start and resume passed for all six adapters");

    if (chrome) {
      const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
      browser = await chromium.launch(process.env.CHROME_PATH
        ? { executablePath: process.env.CHROME_PATH, headless: true }
        : { channel: "chrome", headless: true });
      for (const width of [1440, 390]) {
        const session = await browser.newContext({ viewport: { width, height: 900 },
          extraHTTPHeaders: { Authorization: "Bearer " + token } });
        const page = await session.newPage();
        if (width === 1440) {
          browserMarker = randomUUID();
          await page.goto(base + "/ui#project/fixture/agent/new");
          const form = page.locator("#task-form");
          await form.getByRole("button", { name: "Options" }).click();
          await form.locator("#task-advanced > summary").click();
          await form.locator('select[name="agent"]').selectOption("pi");
          assert.equal(await form.locator('[name="sandbox_mode"]').inputValue(), "danger-full-access");
          await form.locator('[name="sandbox_mode"]').selectOption("read-only");
          await form.locator('select[name="model"]').selectOption({ label: "Custom ID…" });
          const modelInput = form.locator("#task-custom-model input");
          await modelInput.fill(model("pi"));
          await modelInput.press("Tab");
          await form.locator('select[name="reasoning_effort"]').selectOption("high");
          // Loading the options sets the template prompt. Replace it after the form is ready.
          const input = form.getByLabel("Prompt", { exact: true });
          await input.fill(prompt("Start", browserMarker));
          assert.equal(await input.inputValue(), prompt("Start", browserMarker));
          const created = page.waitForResponse(response => response.url() === base + "/agents" && response.request().method() === "POST");
          await form.getByRole("button", { name: /Create and run/i }).click();
          const response = await created;
          assert(response.ok(), response.ok() ? "" : await response.text());
          browserAgent = (await response.json()).agent;
          assert.equal(browserAgent.sandbox_mode, "read-only");
          assert.equal(browserAgent.reasoning_effort, "high");
          saved(await terminal(browserAgent.key, 1), expected("pi", "Start", browserMarker));
          await page.goto(base + "/ui#agent/" + browserAgent.key);
          await page.locator("#task-composer textarea").fill(prompt("Resume", browserMarker));
          await page.getByRole("button", { name: "Send prompt", exact: true }).click();
          saved(await terminal(browserAgent.key, 2), expected("pi", "Resume", browserMarker));
          await stop();
          await start();
        }
        await page.goto(base + "/ui#agent/" + browserAgent.key);
        await page.getByText(expected("pi", "Resume", browserMarker), { exact: true }).filter({ visible: true }).first().waitFor();
        const overflow = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
        assert(overflow <= 1, "Unexpected horizontal overflow at " + width);
        await session.close();
        console.log("Chrome saved run at " + width + " px");
      }
    }
  } catch (error) {
    throw Error(error.message + "\nDisposable evidence: " + root + "\n" + logs, { cause: error });
  } finally {
    if (browser) await browser.close();
    await stop();
  }
  fs.rmSync(root, { recursive: true, force: true });
}

main().catch(error => { console.error(error); process.exitCode = 1; });
