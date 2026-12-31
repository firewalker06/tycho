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

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const [mode, input, onlyCase] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(mode) && input,
  "Usage: queue_recovery_browser.cjs --original REPO | --ruby SERVER_RB | --binary EXECUTABLE");
const product = path.resolve(input);
const original = mode === "--original";
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const projects = ["failed", "interrupted", "discarded", "child"];
const cases = projects.slice(0, -1);
assert(!onlyCase || cases.includes(onlyCase), "Choose failed, interrupted, or discarded");
const instruction = "Queue recovery instruction";

async function until(label, read, timeout = 18000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const value = await read();
    if (value) return value;
    await delay(75);
  }
  throw new Error("Timed out: " + label);
}

function signal(pid, name) {
  try { process.kill(pid, name); }
  catch (error) { if (error.code !== "ESRCH") throw error; }
}

async function makeHost(root) {
  const file = (...parts) => path.join(root, ...parts);
  const home = file("home");
  const state = file("state");
  const source = file("reference");
  const codex = file("codex");
  const token = randomUUID();
  for (const folder of [home, state, ...projects.map(key => file(key))]) fs.mkdirSync(folder, { mode: 0o700 });
  fs.copyFileSync(path.join(__dirname, "../fixtures/queue_recovery_codex.rb"), codex);
  fs.chmodSync(codex, 0o700);
  const config = JSON.stringify({ projects: projects.map(key => ({ key, name: key, path: file(key), agent: "codex" })) });
  fs.writeFileSync(file("hq.yml"), config);
  fs.writeFileSync(file("schedules.yml"), "schedules: []\n");
  writeCatalog(file("state", "catalog.json"), config);
  fs.writeFileSync(file("state", "remote-token"), token, { mode: 0o600 });

  const socket = net.createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const port = String(socket.address().port);
  await new Promise(resolve => socket.close(resolve));
  const origin = "http://127.0.0.1:" + port;
  const env = { HOME: home, TMPDIR: home, PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter) };
  let command = mode === "--ruby" ? [ruby, product] : [product];
  if (original) {
    fs.mkdirSync(source);
    const data = execFileSync("git", ["-C", product, "archive", pin, "bin", "lib", "config", "test/browser", "test/support",
      "Gemfile", "Gemfile.lock"], { maxBuffer: 48 * 1024 * 1024 });
    execFileSync("tar", ["-xf", "-", "-C", source], { input: data });
    command = [ruby, file("reference", "test/browser/project_creation_server.rb"), "serve", "--host", "127.0.0.1", "--port", port];
    Object.assign(env, { GEM_PATH: execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" }),
      TYCHO_HOME: state, TYCHO_LOGS_ROOT: file("state", "logs"), TYCHO_PROJECT_TEST_HOME: home,
      TYCHO_CONFIG_PATH: file("hq.yml"), TYCHO_SCHEDULES_PATH: file("schedules.yml"), TYCHO_REMOTE_TOKEN: token,
      TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false", TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION: "1" });
  } else {
    Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: port, TYCHO_CODEX: codex });
  }

  async function api(route, status, body, method = body === undefined ? "GET" : "POST") {
    const response = await fetch(origin + route, { method, signal: AbortSignal.timeout(10000),
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body) });
    const data = await response.json();
    assert([status].flat().includes(response.status), method + " " + route + " returned " + response.status + " " + (data.error || ""));
    return data;
  }

  let child, closed;
  async function start() {
    const log = fs.openSync(file("host.log"), "a");
    try { child = spawn(command[0], command.slice(1), { cwd: original ? source : root, env, stdio: ["ignore", log, log] }); }
    finally { fs.closeSync(log); }
    closed = once(child, "close");
    await until("fixture host", async () => {
      assert.equal(child.exitCode, null, fs.readFileSync(file("host.log"), "utf8").slice(-2000));
      return api("/projects", 200).catch(() => null);
    });
  }
  async function stop() {
    if (!child) return;
    const running = child;
    running.kill("SIGTERM");
    const watchdog = setTimeout(() => running.kill("SIGKILL"), 4000);
    try { await closed; } finally { clearTimeout(watchdog); child = null; }
  }
  function traces(project) {
    const trace = file(project, "launches.jsonl");
    return fs.existsSync(trace) ? fs.readFileSync(trace, "utf8").trim().split("\n").filter(Boolean).map(line => JSON.parse(line)) : [];
  }
  function gate(project, name) { fs.writeFileSync(file(project, name), ""); }
  async function cleanup() {
    await stop();
    for (const project of projects) {
      for (const name of ["release-seed", "release-receipt", "release-retry"]) gate(project, name);
    }
    await until("fixture worker exit", () => projects.every(project => traces(project).every(({ pid }) => {
      try { process.kill(pid, 0); return false; }
      catch (error) { if (error.code === "ESRCH") return true; throw error; }
    })));
  }
  return { api, origin, token, start, cleanup, gate, traces,
    clear: (project, name) => fs.unlinkSync(file(project, name)),
    configureExecutable: available => fs.renameSync(codex + (available ? ".absent" : ""), codex + (available ? "" : ".absent")),
    restart: async () => { await stop(); await start(); } };
}

function output(name, result) {
  console.log(JSON.stringify({ runtime: mode.slice(2), case: name, ...result }));
}

function lines(text) {
  return text.split("\n").map(line => line.trim()).filter(Boolean);
}

async function controls(surface, pattern) {
  const buttons = await surface.getByRole("button", { name: pattern }).all();
  return Promise.all(buttons.map(async button => ({ label: await button.innerText(), enabled: await button.isEnabled() })));
}

async function interruptionViews(page, origin, pane) {
  const main = page.getByRole("main");
  const actions = /retry|discard|process|remove|resume/i;
  const relevant = /queue|interrupted|exit|failed|stopped|unread|all clear|inbox/i;
  const conversation = {
    notices: lines(await main.innerText()).filter(line => line.length < 300 && relevant.test(line)),
    controls: await controls(main, actions)
  };
  const panel = { text: lines(await pane.innerText()), controls: await controls(pane, actions) };
  const now = await page.context().newPage();
  try {
    await now.goto(origin + "/ui#now");
    await until("Now shows cards or its empty view", async () => {
      const text = await now.getByRole("main").innerText({ timeout: 3000 });
      return text.trim() && !/^Loading/i.test(text.trim()) && text;
    });
    const view = now.getByRole("main");
    return { conversation, panel, now: { text: lines(await view.innerText()).filter(line => line.length < 300),
      controls: await controls(view, actions) } };
  } finally {
    await now.close();
  }
}

async function trial(host, page, project, mixed) {
  console.log("Checking " + project);
  const { api, gate, traces } = host;
  const create = async fields => (await api("/agents", [200, 201], {
    name: "Queue recovery " + fields.project_key, agent: "codex", template_key: "custom",
    response_style_mode: "disabled", start: true, ...fields
  })).agent;
  const parent = await create({ project_key: project, prompt: "Hold queue fixture" });
  const agent = "/agents/" + parent.key;
  const queueRoute = agent + "/prompt-queue";
  const queue = async () => (await api(queueRoute, 200)).prompt_queue;
  const detail = async () => (await api(agent, 200)).agent;
  const transcript = async () => (await api(agent + "/conversation", 200)).conversation;
  const readBlocks = async () => (await transcript()).filter(item => item.kind === "queue_read" || item.metadata?.queue_read);
  const action = (name, status, body = {}) => api(queueRoute + "/" + name, status, body);
  const delivery = () => traces(project).filter(turn => turn.tag === "delivery");
  const entries = result => result.entries.map(entry => entry.id);
  const readNotice = async () => {
    await page.reload();
    const block = page.locator(original ? "[data-queue-read-block]" : "[data-queue-read]");
    await block.first().waitFor();
    assert.equal(await block.count(), 1);
    const visible = await block.locator(original ? "summary" : "p").first().innerText();
    assert.match(visible, /Read queue/i);
    return visible.replace(/\s+/g, " ").trim();
  };
  const open = async () => {
    const url = host.origin + "/ui#agent/" + parent.key;
    if (page.url() === url) await page.reload();
    else await page.goto(url);
    const tokenInput = page.getByLabel("Remote token", { exact: true });
    if (await tokenInput.isVisible()) {
      await tokenInput.fill(host.token);
      await page.getByRole("button", { name: "Save", exact: true }).click();
    }
    const pane = page.locator(original ? "[data-prompt-queue]" : "[data-task-queue]");
    await pane.waitFor();
    const body = pane.locator(original ? ".prompt-queue-body" : ".task-queue-body");
    await until("open queue controls", async () => {
      if (await body.isVisible()) return true;
      if (!await pane.evaluate(node => node.open)) await pane.locator("summary").first().click();
      return false;
    });
    return pane;
  };

  const seed = await until("seed fixture", () => traces(project)[0]);
  assert.equal(seed.tag, "seed");
  const accepted = (await api(agent + "/messages", 202, { prompt: instruction, start: false,
    client_request_id: randomUUID() })).queue_entry;
  assert(accepted.id);
  if (mixed) {
    await create({ project_key: "child", prompt: "Delegated fixture task", parent_agent_key: parent.key });
  }
  const pending = await until("accepted queue entries", async () => {
    const state = await queue();
    return state.entries.length === (mixed ? 2 : 1) && state;
  });
  const acceptedIds = entries(pending);
  assert.equal(acceptedIds[0], accepted.id);
  if (mixed) assert.equal(pending.entries[1].source, "delegation_callback");
  const before = await open();
  const queuedNotice = (await before.locator("summary").first().innerText()).replace(/\s+/g, " ").trim();

  if (project === "interrupted") {
    gate(project, "interrupt");
    gate(project, "release-seed");
    const turn = await until("native worker at receipt gate", () => delivery()[0]);
    assert(turn.receipt_held && turn.report && turn.instruction);
    await host.restart();
    const still = await until("interrupted worker remains live", async () => {
      const value = await detail();
      return value.running && value;
    });
    process.kill(turn.pid, 0);
    assert.equal(delivery().length, 1);
    signal(turn.pid, "SIGKILL");
    host.clear(project, "interrupt");
    await until("interrupted worker is terminal", async () => !(await detail()).running);
    await host.restart();
    const recovered = await queue();
    assert.deepEqual(entries(recovered), acceptedIds);
    assert.equal(delivery().length, 1);
    const pane = await open();
    const views = await interruptionViews(page, host.origin, pane);
    const projection = {
      status: (await detail()).status, processing: recovered.processing, processingStopped: recovered.processing_stopped,
      unprocessedReason: recovered.unprocessed_reason, dispatchError: Boolean(recovered.dispatch_error),
      entryStates: recovered.entries.map(({ source, state }) => ({ source, state })),
      batchState: recovered.queue_work.state, acceptedIdsStable: true
    };
    output("interruption-views", { ...views, publicResponse: projection });
    assert.equal(projection.processing.state, "stopped");
    assert.equal(projection.dispatchError, false);
    assert.equal(projection.batchState, "in_progress");
    assert(views.panel.text.some(line => line.includes("Queue paused.")));
    assert(views.conversation.notices.some(line => line.includes("Queue paused.")));
    assert(views.now.text.some(line => /^unread$/i.test(line)));
    assert(views.now.text.includes("Queue recovery interrupted"));
    assert(!views.panel.controls.some(button => button.label === "Discard"), "A protected paused batch has no direct Discard");
    const payload = { expected_entry_ids: acceptedIds, expected_batch_id: recovered.queue_work.batch_id };
    const discard = await action("discard", 409, { ...payload, reason: "Discard protected fixture" });
    assert.deepEqual(entries(await queue()), acceptedIds);
    const button = pane.getByRole("button", { name: "Process all", exact: true });
    assert(await button.isEnabled(), "Queue recovery control is enabled");
    const response = page.waitForResponse(response => response.url() === host.origin + queueRoute + "/process" &&
      response.request().method() === "POST");
    await button.click();
    const reply = await response;
    assert.equal(reply.status(), 200, await reply.text());
    const submitted = reply.request().postDataJSON();
    assert.deepEqual(submitted.expected_entry_ids, acceptedIds);
    const recovery = await reply.json();
    assert.deepEqual(recovery.processed_entry_ids, acceptedIds);
    await until("interrupted batch settles", async () => (await queue()).pending_count === 0 && !(await detail()).running);
    const after = delivery();
    assert.equal(after.length, 2);
    assert(after.every(item => item.resumed && item.session === seed.session));
    assert(after[1].report && after[1].instruction);
    const blocks = await readBlocks();
    assert.equal(blocks.length, 1);
    if (!original) {
      await host.restart();
      assert.equal((await action("process", 200, submitted)).replayed, true);
      assert.equal(delivery().length, 2);
    }
    output(project, { queuedNotice, recoveryLabel: "Process all", recoveryStatus: recovery.status, discardStatus: 409,
      acceptedIdsStable: true, liveRunCount: still.run_count, launches: after.length, reportInputs: after.filter(item => item.report).length,
      readBlocks: blocks.length, durableProcessReplay: !original });
    return;
  }

  host.configureExecutable(false);
  gate(project, "release-seed");
  const failed = await until("queue launch fails", async () => {
    const state = await queue();
    return state.processing.state === "failed" && state;
  });
  assert.deepEqual(entries(failed), acceptedIds);
  assert.equal(delivery().length, 0);
  await host.restart();
  const restored = await queue();
  assert.deepEqual(entries(restored), acceptedIds);
  const batchId = restored.queue_work.batch_id;
  assert.equal(batchId, failed.queue_work.batch_id);
  const pane = await open();
  const failureNotice = (await pane.getByRole("alert").innerText()).split("\n")[0].trim();
  assert.equal(failureNotice, "Could not process the queue.");
  const discard = pane.getByRole("button", { name: "Discard", exact: true });
  assert.equal(await discard.isEnabled(), !mixed);
  const read = await action("read", 200);
  assert.deepEqual(entries(read), acceptedIds);
  assert.equal((await action("read", 200)).read_id, read.read_id);

  const recovery = { expected_entry_ids: acceptedIds, expected_batch_id: batchId };
  host.configureExecutable(true);
  if (mixed) {
    await action("discard", 409, { ...recovery, reason: "Discard protected fixture" });
    gate(project, "hold-retry");
    const refreshed = await open();
    const retry = refreshed.getByRole("button", { name: "Retry", exact: true });
    const response = page.waitForResponse(response => response.url() === host.origin + queueRoute + "/retry" &&
      response.request().method() === "POST");
    await retry.click();
    const reply = await response;
    assert.equal(reply.status(), 200, await reply.text());
    const submitted = reply.request().postDataJSON();
    const turn = await until("native retry fixture", () => delivery()[0]);
    assert(turn.resumed && turn.session === seed.session && turn.report && turn.instruction);
    const complete = agent + "/queue-work/" + batchId + "/complete";
    const declined = { entry_id: accepted.id, outcome: "declined_with_reason", reason: "Fixture chose not to act" };
    const partial = await api(complete, 200, { dispositions: [declined] });
    assert.deepEqual(partial.unresolved_entry_ids, [acceptedIds[1]]);
    gate(project, "release-retry");
    await until("partial result settles queue", async () => (await queue()).pending_count === 0 && !(await detail()).running);
    await host.restart();
    const replay = await action("retry", [200, 409], submitted);
    if (original) assert(replay.error);
    else assert.equal(replay.replayed, true);
    const completion = await api(complete, 200, { dispositions: [declined, { entry_id: acceptedIds[1], outcome: "incorporated" }] });
    assert.equal(completion.accepted, true);
    assert.deepEqual(completion.unresolved_entry_ids, []);
    const blocks = await readBlocks();
    assert.equal(blocks.length, 1);
    assert.equal(delivery().length, 1);
    output(project, { queuedNotice, failureNotice, acceptedIdsStable: true, noProcessBeforeRetry: true, launches: delivery().length,
      durableRetryReplay: Boolean(replay.replayed), outcomes: acceptedIds.map(id => completion.batch.dispositions[id].outcome),
      readBlocks: blocks.length, readNotice: await readNotice(), settled: true });
  } else {
    const newer = await api(agent + "/messages", 202, { prompt: "Later fixture instruction", delay: 3600, start: false,
      client_request_id: randomUUID() });
    const newerIds = [...acceptedIds, newer.queue_entry.id];
    const refreshed = await open();
    await until("newer queued item is rendered", () => refreshed.getByText("Later fixture instruction", { exact: true })
      .filter({ visible: true }).isVisible());
    const response = page.waitForResponse(response => response.url() === host.origin + queueRoute + "/discard" &&
      response.request().method() === "POST").catch(async error => {
        console.error("Discard UI after confirmation:", lines(await page.locator("body").innerText())
          .filter(line => /discard|queue changed|confirm/i.test(line)));
        throw error;
      });
    await discard.click();
    if (!original) await page.getByRole("button", { name: "Discard batch" }).click();
    if (original) await page.locator("[data-confirmation-accept]").click();
    const reply = await response;
    assert.equal(reply.status(), 200, await reply.text());
    assert.deepEqual(reply.request().postDataJSON().expected_entry_ids, newerIds);
    const discarded = await reply.json();
    const disposition = discarded.batch.dispositions[accepted.id];
    assert.equal(disposition.outcome, "declined_with_reason");
    await until("ordinary discard preserves newer item", async () => {
      const state = await queue();
      return state.entries.length === 1 && state.entries[0].id === newerIds[1];
    });
    await host.restart();
    assert.deepEqual(entries(await queue()), [newerIds[1]]);
    const completion = await api(agent + "/queue-work/" + batchId + "/complete", 200, {
      dispositions: [{ entry_id: accepted.id, outcome: disposition.outcome, reason: disposition.reason }]
    });
    assert.equal(delivery().length, 0);
    output(project, { queuedNotice, failureNotice, acceptedIdsStable: true, launches: delivery().length,
      outcome: completion.batch.dispositions[accepted.id].outcome, newerIdRetained: true });
  }
}

async function check(browser, width, height) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-queue-recovery-")));
  let host, context;
  try {
    host = await makeHost(root);
    await host.start();
    context = await browser.newContext({ viewport: { width, height }, reducedMotion: "reduce",
      isMobile: width === 390, hasTouch: width === 390 });
    await context.route("**/*", route => new URL(route.request().url()).origin === host.origin ? route.continue() : route.abort());
    const page = await context.newPage();
    page.on("dialog", dialog => void dialog.accept());
    page.setDefaultTimeout(10000);
    await page.goto(host.origin + "/ui#agents");
    const token = page.getByLabel("Remote token", { exact: true });
    await token.fill(host.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    for (const project of onlyCase ? [onlyCase] : cases) await trial(host, page, project, project !== "discarded");
    console.log(`${width} × ${height}: queue recovery passed`);
  } finally {
    await context?.close();
    await host?.cleanup();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

async function main() {
  const { chromium } = require(process.env.TASK_PLAYWRIGHT || "playwright");
  const browser = await chromium.launch({ headless: true,
    executablePath: process.env.TASK_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  try {
    for (const [width, height] of [[1440, 900], [390, 844]]) await check(browser, width, height);
  } finally {
    await browser.close();
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
