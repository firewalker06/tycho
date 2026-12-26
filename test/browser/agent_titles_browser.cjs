"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs/promises");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.TASK_PLAYWRIGHT || process.env.ENTRY_PLAYWRIGHT || "playwright");

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const [mode, input] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(mode) && input && process.argv.length === 4,
  "Use --original REPO, --ruby SERVER_RB, or --binary EXECUTABLE");
const original = mode === "--original";
const product = path.resolve(input);
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gemPath = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
const titleFromFirst = "First Task Title";
const titleFromLater = "名".repeat(39);
const cases = {
  "first-valid": { suggestion: "  " + titleFromFirst + "  " },
  "later-named": { suggestion: "Second Title" },
  "explicit": { suggestion: "Change Explicit" },
  "explicit-later": { suggestion: "Change Again" },
  "invalid-first": { suggestion: "one two three four" },
  "missing": {},
  "null": { suggestion: null },
  "blank": { suggestion: "   " },
  "number": { suggestion: 42 },
  "unicode-spaces": { suggestion: "one\u00a0two\u00a0three\u00a0four" },
  "forty": { suggestion: "x".repeat(40) },
  "control": { suggestion: "Line\nBreak" },
  "no-letter": { suggestion: "123 ---" },
  "later-valid": { suggestion: titleFromLater, event_only: true },
};

const plan = [];
const observations = {};
function check(label, metric, actual, expected) {
  const id = label + ":" + metric;
  plan.push({ check: id, samples: 1, op: "eq", expect: expected });
  observations[id] = [actual];
  assert.equal(actual, expected, id);
}

async function until(label, read) {
  const deadline = Date.now() + 12000;
  while (Date.now() < deadline) {
    const value = await read();
    if (value) return value;
    await delay(75);
  }
  throw Error("Timed out waiting for " + label);
}

async function freePort() {
  const socket = net.createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  return port;
}

async function trial(browser, reference, root, width, height, progressOnly) {
  const label = mode.slice(2) + "-" + width + (progressOnly ? "-progress" : "");
  const dir = path.join(root, label);
  const home = path.join(dir, "home");
  const state = path.join(dir, "state");
  const workspace = path.join(dir, "workspace");
  const codex = path.join(dir, "codex");
  await fs.mkdir(dir, { mode: 0o700 });
  await Promise.all([home, state, workspace].map(name => fs.mkdir(name, { mode: 0o700 })));
  await fs.copyFile(path.join(__dirname, "../fixtures/agent_titles_codex.rb"), codex);
  await fs.chmod(codex, 0o700);
  await fs.writeFile(path.join(workspace, "cases.json"), JSON.stringify(cases));
  const token = randomUUID();
  const catalog = JSON.stringify({ projects: [{ key: "atlas", name: "Atlas", path: workspace, agent: "codex" }] });
  const config = path.join(dir, "hq.yml");
  const prompts = path.join(dir, "system_prompts.yml");
  const schedules = path.join(dir, "schedules.yml");
  writeCatalog(path.join(state, "catalog.json"), catalog);
  await fs.writeFile(path.join(state, "remote-token"), token, { mode: 0o600 });
  await fs.writeFile(config, catalog);
  await fs.writeFile(prompts, 'custom: "Check the workspace."\n');
  await fs.writeFile(schedules, "schedules: []\n");

  const port = await freePort();
  const origin = "http://127.0.0.1:" + port;
  const env = { HOME: home, TMPDIR: dir, PATH: toolPath, LANG: "en_US.UTF-8" };
  const command = original ? [ruby, path.join(reference, "test/browser/project_creation_server.rb"),
    "serve", "--host", "127.0.0.1", "--port", String(port)] :
    mode === "--ruby" ? [ruby, product] : [product];
  if (original) Object.assign(env, {
    TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_LOGS_ROOT: path.join(state, "logs"),
    TYCHO_CONFIG_PATH: config, TYCHO_SYSTEM_PROMPTS_PATH: prompts, TYCHO_SCHEDULES_PATH: schedules, TYCHO_REMOTE_TOKEN: token,
    TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false", GEM_PATH: gemPath,
  });
  else Object.assign(env, { TNEXT_STATE_DIR: state, TNEXT_PORT: String(port), TNEXT_CODEX: codex });

  const context = await browser.newContext({
    viewport: { width, height }, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce",
    isMobile: width === 390, hasTouch: width === 390, serviceWorkers: "block",
  });
  context.setDefaultTimeout(12000);
  await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const headers = { Authorization: "Bearer " + token, Connection: "close" };
  async function api(route, method = "GET", data) {
    const response = await context.request.fetch(origin + route, { headers, method, data, timeout: 3000 });
    assert(response.ok(), route + " returned HTTP " + response.status());
    return response.json();
  }

  let host, closed, log;
  async function start() {
    log = "";
    host = spawn(command[0], command.slice(1), { cwd: reference || dir, env, stdio: ["ignore", "ignore", "pipe"] });
    closed = once(host, "close");
    host.stderr.on("data", chunk => { log += chunk; });
    await until("isolated projects endpoint", async () => {
      assert(host.exitCode === null, "Disposable host exited during startup");
      const data = await api("/projects").catch(() => null);
      return data?.projects.some(project => project.path === workspace);
    });
  }
  async function stop() {
    if (!host) return;
    host.kill("SIGTERM");
    const timer = setTimeout(() => host.kill("SIGKILL"), 3000);
    try { await closed; } finally { clearTimeout(timer); host = null; }
  }
  async function restart(phase) {
    const oldPid = host.pid;
    await stop();
    await start();
    check(label, phase + ":new-process", host.pid !== oldPid, true);
  }

  const routeFor = agent => "/agents/" + encodeURIComponent(agent.key);
  const conversation = agent => origin + "/ui#agent/" + encodeURIComponent(agent.key);
  const details = async agent => (await api(routeFor(agent))).agent;
  const heading = name => page.getByRole("heading", { name, exact: true });
  function overflow(phase) {
    return page.evaluate(() => Math.max(0, document.documentElement.scrollWidth - innerWidth))
      .then(pixels => check(label, phase + ":horizontal-overflow-css-px", pixels, 0));
  }
  async function quickForm() {
    await page.goto(origin + "/ui#agents");
    await page.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    const form = page.getByRole("dialog", { name: "New agent" });
    await form.getByRole("button", { name: "Options", exact: true }).click();
    await form.getByRole("combobox", { name: "Project", exact: true }).selectOption("atlas");
    return form;
  }
  async function create(caseName, { name, keyboard = false, start = true } = {}) {
    const form = await quickForm();
    const submit = form.getByRole("button", { name: start ? "Create and run" : "Create", exact: true });
    const prompt = form.getByRole("textbox", { name: "Prompt" });
    if (name) await form.getByRole("textbox", { name: "Name (optional)" }).fill(name);
    const marker = "[title-case " + caseName + "]";
    await prompt.fill(marker);
    if (keyboard) {
      await prompt.press("Shift+Enter");
      check(label, "shift-enter:prompt", await prompt.inputValue(), marker + "\n");
      await prompt.press("x");
    }
    await overflow(caseName + ":quick-agent");
    const [reply] = await Promise.all([
      page.waitForResponse(r => r.url() === origin + "/agents" && r.request().method() === "POST"),
      keyboard ? prompt.press("Enter") : submit.click(),
    ]);
    assert(reply.ok(), "Create returned HTTP " + reply.status());
    const sent = reply.request().postDataJSON();
    check(label, caseName + ":submitted-name", sent.name || "", name || "");
    check(label, caseName + ":start", sent.start, start);
    check(label, caseName + ":project", sent.project_key, "atlas");
    check(label, caseName + ":submitted-prompt", sent.prompt, keyboard ? marker + "\nx" : marker);
    const { agent } = await reply.json();
    await page.waitForURL(conversation(agent));
    return agent;
  }
  async function follow(agent, name) {
    const prompt = "Change this agent's title. [title-case " + name + "]";
    await api(routeFor(agent) + "/messages", "POST", { prompt, start: true, client_request_id: randomUUID() });
  }
  async function finish(agent, name, count, expected, previousSession) {
    const launch = await until(name + " provider launch", async () => {
      try { return JSON.parse(await fs.readFile(path.join(workspace, name + ".launch"), "utf8")); }
      catch (error) { if (error.code !== "ENOENT" && !(error instanceof SyntaxError)) throw error; }
    });
    check(label, name + ":first-guidance", launch.first_guidance, count === 1);
    check(label, name + ":later-guidance", launch.later_guidance, count > 1);
    check(label, name + ":nullable-title-field", JSON.stringify(launch.title_type), '["string","null"]');
    check(label, name + ":strict-schema", launch.strict_schema, true);
    check(label, name + ":resume", launch.resume, count > 1);
    if (previousSession) check(label, name + ":session-retained", launch.session, previousSession);
    check(label, name + ":name-before-terminal", (await details(agent)).name, agent.name);
    await fs.writeFile(path.join(workspace, name + ".release"), "");
    const detail = await until(name + " terminal result", async () => {
      const data = await details(agent);
      return data.run_count === count && !data.running && data.finished_at && data;
    });
    check(label, name + ":terminal-name", detail.name, expected);
    check(label, name + ":terminal-summary", detail.summary, "Finished title case " + name + ".");
    return launch.session;
  }

  const createEndpoint = origin + "/agents";
  const progress = page.getByRole("region", { name: "New agent", exact: true });
  const retry = progress.getByRole("button", { name: "Try again", exact: true });
  const agentCount = async () => (await api("/agents")).agents.length;

  async function lostReply(start, caseName) {
    const metric = start ? "lost-running" : "lost-idle";
    const form = await quickForm();
    await form.getByRole("textbox", { name: "Prompt" }).fill("[title-case " + caseName + "]");
    const submit = form.getByRole("button", { name: start ? "Create and run" : "Create", exact: true });
    const before = await agentCount();
    const posts = [];
    let accepted;
    let allow;
    const gate = new Promise(resolve => { allow = resolve; });
    const intercept = async route => {
      if (route.request().method() !== "POST") return route.continue();
      posts.push(route.request().postData());
      if (posts.length > 1) return route.continue();
      await gate;
      const reply = await route.fetch();
      accepted = (await reply.json()).agent;
      await route.abort("connectionfailed");
    };
    await page.route(createEndpoint, intercept);
    try {
      await submit.click();
      await page.waitForURL(url => url.hash.startsWith("#agent-create/"));
      const pending = page.url();
      await progress.getByText("Creating your agent", { exact: true }).waitFor();
      check(label, metric + ":busy", await progress.getAttribute("aria-busy"), "true");
      check(label, metric + ":pending-focus", await progress.evaluate(node => node === document.activeElement), true);
      check(label, metric + ":dialog-closed", await form.isVisible(), false);
      check(label, metric + ":catalog-before-acceptance", await agentCount(), before);
      await overflow(metric + ":progress");
      await until("held create POST", () => posts.length);
      const sent = JSON.parse(posts[0]);
      check(label, metric + ":deep-link-request-id", new URL(pending).hash.split("/")[1], sent.client_request_id);
      check(label, metric + ":requested-start", sent.start, start);
      allow();
      await retry.waitFor();
      assert(accepted, "Server must accept the first request before the browser loses its response");
      check(label, metric + ":catalog-after-lost-reply", await agentCount(), before + 1);
      await page.reload();
      await retry.waitFor();
      check(label, metric + ":same-url-after-reload", page.url() === pending, true);
      check(label, metric + ":retry-focus", await retry.evaluate(node => node === document.activeElement), true);
      check(label, metric + ":no-auto-post", posts.length, 1);
      await overflow(metric + ":retry");
      await retry.press("Enter");
      await page.waitForURL(conversation(accepted));
      check(label, metric + ":post-count", posts.length, 2);
      check(label, metric + ":same-post-bytes", posts[0] === posts[1], true);
      check(label, metric + ":catalog-after-retry", await agentCount(), before + 1);
      const agent = await until("accepted agent state", async () => {
        const found = await details(accepted);
        return found.running === start && found;
      });
      check(label, metric + ":run-count", agent.run_count, Number(start));
      check(label, metric + ":project", agent.project_key, "atlas");
      await page.goto(pending);
      await page.waitForURL(conversation(accepted));
      check(label, metric + ":completed-deep-link-no-post", posts.length, 2);
      if (start) {
        await finish(agent, caseName, 1, titleFromFirst);
        await heading(titleFromFirst).waitFor();
      }
      const launches = (await fs.readFile(path.join(workspace, "provider-launches"), "utf8")).trim().split("\n");
      check(label, metric + ":provider-launch-count", launches.filter(value => value === caseName).length, Number(start));
    } finally {
      allow();
      await page.unroute(createEndpoint, intercept);
    }
  }

  async function rejected() {
    const form = await quickForm();
    const submittedPrompt = "Keep the rejected prompt.";
    await form.getByRole("textbox", { name: "Prompt" }).fill(submittedPrompt);
    const model = form.getByRole("combobox", { name: "Model", exact: true });
    if (!original) {
      await model.selectOption({ label: "Custom ID…" });
      await form.getByRole("textbox", { name: "Custom model ID" }).fill("bad model");
    }
    const reason = original ? "The fixture rejected the request." : "Invalid Codex model";
    const before = await agentCount();
    if (original) await page.route(createEndpoint, route => {
      return route.fulfill({ status: 400, json: {
        error: reason, details: { creation_rejected: true },
      } });
    }, { times: 1 });
    const [rejection] = await Promise.all([
      page.waitForResponse(response => response.url() === createEndpoint && response.request().method() === "POST"),
      form.getByRole("button", { name: "Create", exact: true }).click(),
    ]);
    check(label, "rejected:http", rejection.status(), 400);
    const rejectedId = rejection.request().postDataJSON().client_request_id;
    await page.waitForURL(url => url.hash === "#agent-create/" + rejectedId);
    const edit = progress.getByRole("button", { name: "Edit request", exact: true });
    const discard = progress.getByRole("button", { name: "Discard", exact: true });
    await edit.waitFor();
    const rejectedUrl = page.url();
    await page.reload();
    await edit.waitFor();
    check(label, "rejected:reason-after-reload", await progress.getByRole("alert").getByText(reason).isVisible(), true);
    check(label, "rejected:same-url-after-reload", page.url() === rejectedUrl, true);
    check(label, "rejected:discard-offered", await discard.isVisible(), true);
    check(label, "rejected:retry-hidden", await retry.isVisible(), false);
    check(label, "rejected:catalog-count", await agentCount(), before);
    await overflow("rejected");
    await edit.click();
    const prompt = original ? page.locator("#agent-prompt") : form.getByRole("textbox", { name: "Prompt" });
    await prompt.waitFor();
    check(label, "rejected:draft-restored", await prompt.inputValue(), submittedPrompt);
    await prompt.fill("Corrected request.");
    if (!original) await model.selectOption({ label: "Default" });
    const submit = original ? page.locator("#agent-form button[value=create]") : form.getByRole("button", { name: "Create", exact: true });
    const [reply] = await Promise.all([
      page.waitForResponse(response => response.url() === createEndpoint && response.request().method() === "POST"),
      submit.click(),
    ]);
    assert(reply.ok());
    check(label, "rejected:corrected-request-gets-new-id", reply.request().postDataJSON().client_request_id !== rejectedId, true);
    const { agent } = await reply.json();
    await page.waitForURL(conversation(agent));
    check(label, "rejected:only-corrected-agent-saved", await agentCount(), before + 1);
    check(label, "rejected:corrected-agent-idle", (await details(agent)).run_count, 0);
  }

  try {
    await start();
    await page.goto(origin + "/ui#project/atlas");
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    await page.getByLabel("Remote token", { exact: true }).fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await heading("Atlas").waitFor();
    if (progressOnly) {
      await lostReply(true, "first-valid");
      await lostReply(false, "invalid-first");
      await rejected();
      await page.goto(origin + "/ui#agent-create/unknown-request");
      await progress.getByText("Request no longer open", { exact: true }).waitFor();
      check(label, "unknown:retry-hidden", await retry.isVisible(), false);
      check(label, "progress:page-errors", errors.length, 0);
      console.log(JSON.stringify({ label, width, height, checks: plan.filter(entry => entry.check.startsWith(label + ":")).length }));
      return;
    }
    const auto = await create("first-valid", { keyboard: width === 1440 });
    assert.match(auto.name, original ? /^Atlas custom \d+$/ : /^Atlas custom agent$/);
    await heading(auto.name).waitFor();
    const session = await finish(auto, "first-valid", 1, titleFromFirst);
    await heading(titleFromFirst).waitFor({ timeout: 12000 });
    await overflow("renamed");
    await page.reload();
    await heading(titleFromFirst).waitFor();
    check(label, "reload:title-visible", await heading(titleFromFirst).isVisible(), true);
    check(label, "reload:stable-agent-url", page.url() === conversation(auto), true);
    check(label, "reload:summary", (await details(auto)).summary, "Finished title case first-valid.");
    await follow(auto, "later-named");
    await finish({ ...auto, name: titleFromFirst }, "later-named", 2, titleFromFirst, session);

    const explicit = await create("explicit", { name: auto.name });
    const explicitSession = await finish(explicit, "explicit", 1, auto.name);
    await follow(explicit, "explicit-later");
    await finish(explicit, "explicit-later", 2, auto.name, explicitSession);

    const delayed = await create("invalid-first", { start: false });
    const idle = await details(delayed);
    check(label, "idle-create:run-count", idle.run_count, 0);
    check(label, "idle-create:running", idle.running, false);
    await api(routeFor(delayed) + "/start", "POST", { client_request_id: randomUUID() });
    const delayedSession = await finish(delayed, "invalid-first", 1, delayed.name);
    await restart("before-later-title");
    check(label, "restart:default-title-retained", (await details(delayed)).name, delayed.name);
    const invalid = ["missing", "null", "blank", "number", "unicode-spaces", "forty", "control", "no-letter"];
    for (const [index, name] of [...invalid, "later-valid"].entries()) {
      await follow(delayed, name);
      await finish(delayed, name, index + 2, name === "later-valid" ? titleFromLater : delayed.name, delayedSession);
    }
    await restart("after-later-title");
    const agents = [[auto, titleFromFirst, 2, "later-named"], [explicit, auto.name, 2, "explicit-later"],
      [delayed, titleFromLater, 10, "later-valid"]];
    for (const [index, [agent, name, runs, latest]] of agents.entries()) {
      await page.goto(conversation(agent));
      await heading(name).waitFor();
      check(label, "restart-" + index + ":browser-title", await heading(name).innerText(), name);
      const detail = await details(agent);
      check(label, "restart-" + index + ":run-count", detail.run_count, runs);
      check(label, "restart-" + index + ":summary", detail.summary, "Finished title case " + latest + ".");
    }
    await page.goto(origin + "/ui#agents");
    for (const name of [titleFromFirst, auto.name, titleFromLater]) {
      const row = original ? page.getByRole("button", { name: "Open " + name }).getByText(name, { exact: true }) :
        page.getByRole("link", { name, exact: true });
      await row.waitFor();
    }
    check(label, "ledger:agent-count", (await api("/agents")).agents.length, 3);
    check(label, "browser:page-errors", errors.length, 0);
    console.log(JSON.stringify({ label, width, height, checks: plan.filter(entry => entry.check.startsWith(label + ":")).length }));
  } catch (error) {
    console.error((await page.locator("body").ariaSnapshot().catch(() => "")).replaceAll(token, "[redacted]").slice(0, 2200));
    console.error(log.replaceAll(token, "[redacted]").slice(-2000));
    throw error;
  } finally {
    try { await context.close(); } finally { await stop(); }
  }
}

async function main() {
  const root = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), "tnext-title-")));
  let browser;
  try {
    let reference;
    if (original) {
      reference = path.join(root, "reference");
      await fs.mkdir(reference);
      const archive = path.join(root, "reference.tar");
      execFileSync("git", ["-C", product, "archive", "-o", archive, pin, "bin", "lib", "config",
        "test/browser/project_creation_server.rb", "test/support/test_environment.rb", "Gemfile", "Gemfile.lock"]);
      execFileSync("tar", ["-xf", archive, "-C", reference]);
    }
    browser = await chromium.launch({
      executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      env: { HOME: root, TMPDIR: root, PATH: toolPath },
    });
    console.log("Chrome " + browser.version());
    const groups = process.env.AGENT_CREATION_PROGRESS_ONLY === "1" ? [true] : [false, true];
    for (const progressOnly of groups) {
      for (const [width, height] of [[1440, 900], [390, 844]]) {
        await trial(browser, reference, root, width, height, progressOnly);
      }
    }
  } finally {
    try { await browser?.close(); } finally { await fs.rm(root, { recursive: true, force: true }); }
    if (process.env.TASK_SCREENSHOTS) {
      const capture = process.env.TASK_SCREENSHOTS;
      await fs.mkdir(capture, { recursive: true });
      await fs.writeFile(path.join(capture, "plan.json"), JSON.stringify(plan, null, 2) + "\n");
      await fs.writeFile(path.join(capture, "observations.json"), JSON.stringify(observations, null, 2) + "\n");
    }
  }
}
main().catch(error => { console.error(error); process.exitCode = 1; });
