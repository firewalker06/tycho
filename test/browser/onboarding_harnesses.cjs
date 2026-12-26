"use strict";

const { readSetting, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { spawn, execFileSync } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, input] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && input,
  "Use --reference PINNED_EXPORT, --ruby RUBY, or --binary BINARY");
const original = target === "--reference";
const source = original ? path.resolve(input) : null;
const ruby = target === "--ruby" ? path.resolve(input) :
  execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const server = path.resolve(__dirname, "../../app/server.rb");
const builtins = ["codex", "claude", "opencode", "pi", "agy", "dsh"];
const effortDefaults = [
  ["minimal", "low", "medium", "high", "xhigh"], ["low", "medium", "high", "xhigh", "max"],
  ["minimal", "low", "medium", "high", "xhigh", "max"], ["off", "minimal", "low", "medium", "high", "xhigh"], [], [],
];

async function fixture() {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-onboarding-")));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const workspace = path.join(home, "tycho-projects", "welcome");
  const config = path.join(state, "config", "hq.yml");
  const registry = path.join(state, "harnesses.json");
  const codex = path.join(root, "fixture-codex");
  const claude = path.join(root, "fixture-claude");
  const missing = path.join(root, "missing");
  fs.mkdirSync(home, { mode: 0o700 });
  fs.writeFileSync(codex, fs.readFileSync(path.join(__dirname, "../fixtures/welcome_codex.rb"), "utf8"), { mode: 0o700 });
  fs.writeFileSync(claude, '#!/bin/sh\ncase "$*" in\n "--version") echo "claude-fixture 1.2.3";;\n "--help") echo "--effort <level> Choice (low, medium, high, xhigh, max)";;\n *) exit 1;;\nesac\n', { mode: 0o700 });
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const { port } = listener.address();
  await new Promise(resolve => listener.close(resolve));
  const base = "http://127.0.0.1:" + port;
  let child, closed, logs;

  const custom = {
    key: "wrapper", adapter: "codex",
    execution_command: ["env", "WELCOME_WRAPPER=fixture-marker", codex],
    prompt_transport: { version: 1, mode: "stdin" },
  };

  function configure() {
    const file = original ? config : registry;
    const current = original ? {} : JSON.parse(readSetting(file) || "{}");
    const encoded = JSON.stringify({ ...current, custom_harnesses: [custom] });
    if (original) fs.writeFileSync(file, encoded, { mode: 0o600 });
    else writeSetting(file, encoded);
  }

  async function start(installed) {
    if (!original) fs.mkdirSync(state, { mode: 0o700, recursive: true });
    const env = { PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter), HOME: home, TMPDIR: root,
      LANG: "en_US.UTF-8" };
    const provider = original ? "TYCHO_" : "TNEXT_";
    for (const name of builtins) {
      const executable = installed && name === "codex" ? codex : installed && name === "claude" ? claude : missing;
      env[provider + name.toUpperCase() + (original ? "_BIN" : "")] = executable;
    }
    if (original) Object.assign(env, { TYCHO_HOME: state, TYCHO_PROJECT_TEST_HOME: home,
      TYCHO_REMOTE_TOKEN: "", TYCHO_GH_BIN: missing, TYCHO_TAILSCALE_BIN: missing,
      GEM_PATH: process.env.GEM_PATH });
    else Object.assign(env, { TNEXT_STATE_DIR: state, TNEXT_PORT: String(port) });
    const command = original ? [ruby, path.join(source, "test/browser/project_creation_server.rb"),
      "serve", "--host", "127.0.0.1", "--port", String(port)] : target === "--ruby" ? [ruby, server] : [path.resolve(input)];
    child = spawn(command[0], command.slice(1), { cwd: source || root, env });
    logs = "";
    child.stderr.on("data", bytes => { logs = (logs + bytes).slice(-3000); });
    closed = once(child, "close");
    for (let i = 0; i < 120; i++) {
      if (child.exitCode !== null || child.signalCode) break;
      if (await fetch(base + "/ui").then(response => response.ok).catch(() => false)) return;
      await delay(100);
    }
    throw Error("Disposable host did not start. " + logs);
  }

  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timeout = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await closed; } finally { clearTimeout(timeout); child = null; }
  }

  async function api(route, method = "GET", body = {}, expected = 200) {
    const response = await fetch(base + route, {
      method, headers: { "Content-Type": "application/json", Connection: "close" },
      body: method === "GET" ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(15000),
    }).catch(error => { throw Error(method + " " + route + " " + error.message); });
    assert.equal(response.status, expected, route + " " + logs);
    return response.json();
  }

  return { root, state, workspace, base, registry, codex, configure, start, stop, api, diagnostics: () => logs };
}

async function checkGuides(page, guides) {
  const card = page.locator("#onboarding");
  const choices = card.getByRole("group", { name: "Agent CLI" });
  assert.equal(await choices.getByRole("button").count(), 5);
  assert.equal(await card.getByText("Step 1 · Choose an agent CLI", { exact: true }).isVisible(), true);
  const content = card.locator("#setup-guide-content");
  for (const guide of guides) {
    const choice = choices.getByRole("button", { name: guide.name, exact: true });
    await choice.press("Enter");
    assert.equal(await choice.getAttribute("aria-pressed"), "true");
    assert.equal(await choice.evaluate(button => button === document.activeElement), true);
    assert.equal(await content.getByText(guide.name + " CLI not found", { exact: true }).isVisible(), true);
    for (const text of [guide.install_command, guide.verify_command, guide.setup]) {
      assert((await content.innerText()).includes(text), text);
    }
    const docs = content.getByRole("link", { name: "Open official " + guide.name + " documentation" });
    assert.equal(await docs.getAttribute("href"), guide.documentation_url);
  }
}

async function checkInstalledGuide(page, codex, guide) {
  const card = page.locator("#onboarding");
  const content = card.locator("#setup-guide-content");
  await content.getByText("Codex CLI found", { exact: true }).waitFor();
  assert.equal(await content.getByText(codex, { exact: true }).isVisible(), true);
  assert.equal(await content.getByText("Account authentication has not been checked.").isVisible(), true);
  const help = content.locator("summary");
  await card.getByRole("group", { name: "Agent CLI" }).getByRole("button").last().focus();
  await page.keyboard.press("Tab");
  assert(await help.evaluate(element => element === document.activeElement));
  await page.keyboard.press("Space");
  for (const text of [guide.install_command, guide.verify_command, guide.setup]) {
    assert((await content.innerText()).includes(text), text);
  }
  for (const name of ["Open official Codex documentation", "New project", "Create Welcome Sandbox", "Settings"]) {
    await page.keyboard.press("Tab");
    const control = card.getByText(name, { exact: true });
    assert(await control.evaluate(element => {
      const { left, right, top, bottom } = element.getBoundingClientRect();
      return element === document.activeElement && left >= 0 && right <= innerWidth && top >= 0 && bottom <= innerHeight;
    }), name);
  }
}

async function check(browser, width, height) {
  const vm = await fixture();
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1, colorScheme: "dark",
    hasTouch: width === 390, isMobile: width === 390, serviceWorkers: "block", reducedMotion: "reduce" });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
  const errors = [];
  async function newPage() {
    const next = await context.newPage();
    next.setDefaultTimeout(15000);
    next.on("pageerror", error => errors.push(error.message));
    return next;
  }
  let page = await newPage();
  let welcome = page.getByRole("button", { name: "Create Welcome Sandbox", exact: true });
  const data = "/setup/welcome";
  const starter = path.dirname(vm.workspace);
  const readme = path.join(vm.workspace, "README.md");
  const notes = path.join(vm.workspace, "notes.md");
  const sizes = [];
  const measure = async label => {
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    assert(overflow <= 1, label + " overflows by " + overflow + " px");
    sizes.push([label, overflow]);
  };
  async function result(key, count) {
    const deadline = Date.now() + 25000;
    for (;;) {
      const { agent } = await vm.api("/agents/" + key);
      if (agent.run_count === count && !agent.running && agent.last_exit_code !== null) {
        assert.equal(agent.last_exit_code, 0, JSON.stringify(agent));
        return;
      }
      assert(Date.now() < deadline, "Timed out waiting for run " + count);
      await delay(100);
    }
  }
  try {
    assert(!fs.existsSync(vm.state), "The home must begin with no state");
    await vm.start(false);
    assert.deepEqual((await vm.api("/projects")).projects, []);
    const { setup } = await vm.api("/setup");
    assert(setup.onboarding.active);
    assert.equal(setup.onboarding.welcome_workspace_path, vm.workspace);
    assert.deepEqual(setup.harnesses.map(item => item.name), builtins);
    assert.deepEqual(setup.harnesses.map(item => item.ready), builtins.map(() => false));
    assert.deepEqual(setup.harnesses.map(item => item.reasoning_effort_suggestions), effortDefaults);
    await page.goto(vm.base + "/ui");
    await welcome.waitFor();
    await page.getByText(vm.workspace, { exact: true }).waitFor();
    await page.getByText("codex --version", { exact: true }).waitFor();
    if (!original) await checkGuides(page, setup.onboarding.agent_cli_guides);
    await page.getByRole("button", { name: "Claude Code", exact: true }).click();
    await page.getByText("claude --version", { exact: true }).waitFor();
    await measure("welcome");
    await page.getByRole("button", { name: "New project", exact: true })
      .or(page.getByRole("link", { name: "New project", exact: true })).filter({ visible: true }).click();
    await page.waitForURL("**#projects/new");
    await page.getByLabel("Project Name", { exact: true }).waitFor();
    await page.goto(vm.base + "/ui");
    fs.writeFileSync(starter, "workspace blocker");
    let reply = page.waitForResponse(response => response.url() === vm.base + data && response.request().method() === "POST");
    await welcome.click();
    assert.equal((await reply).status(), 400);
    const guidance = page.getByText("Choose a directory, not a file", { exact: true }).filter({ visible: true });
    if (!original) await guidance.waitFor();
    else console.log("Reference filesystem error text visible", await guidance.count() > 0);
    assert.equal(fs.readFileSync(starter, "utf8"), "workspace blocker");
    assert.deepEqual((await vm.api("/projects")).projects, []);
    fs.unlinkSync(starter);

    await page.close();
    await vm.stop();
    vm.configure();
    await vm.start(true);
    page = await newPage();
    welcome = page.getByRole("button", { name: "Create Welcome Sandbox", exact: true });
    await page.goto(vm.base + "/ui#settings");
    if (original) {
      await welcome.waitFor();
      await page.getByRole("button", { name: "Codex", exact: true }).click();
      await page.getByText("Codex is ready", { exact: true }).waitFor();
    } else {
      await page.getByRole("heading", { name: "Automation", exact: true }).waitFor();
      await page.getByRole("button", { name: "Refresh catalogs", exact: true }).waitFor();
      await page.locator('[data-harness="codex"] > summary').getByText("Codex", { exact: true }).waitFor();
      await page.goto(vm.base + "/ui");
      await page.getByRole("button", { name: "Codex", exact: true }).click();
      await checkInstalledGuide(page, vm.codex, setup.onboarding.agent_cli_guides[0]);
      await measure("installed CLI");
      await page.reload();
      await page.getByRole("button", { name: "Codex", exact: true }).click();
      await page.getByText("Codex CLI found", { exact: true }).waitFor();
      assert.equal(await page.locator("#onboarding #welcome-create").count(), 1);
      await page.locator("#onboarding").getByRole("link", { name: "Settings" }).click();
      await page.getByRole("heading", { name: "Automation", exact: true }).waitFor();
      await vm.api("/setup/harnesses/codex/auth-check", "POST");
      await page.goBack();
      await page.locator("#setup-guide-content").getByText("Authentication confirmed.", { exact: true }).waitFor();
    }

    reply = page.waitForResponse(response => response.url() === vm.base + data && response.request().method() === "POST");
    await welcome.click();
    assert.equal((await reply).status(), 201);
    await page.waitForURL("**#project/welcome");
    assert.deepEqual(fs.readdirSync(vm.workspace).sort(), ["README.md", "notes.md"]);
    assert(fs.readFileSync(readme, "utf8").includes("safe place for first managed-agent runs"));
    assert(fs.readFileSync(notes, "utf8").startsWith("# First Run Notes\n"));
    fs.appendFileSync(notes, "\nPreserved edit.\n");
    const duplicate = await vm.api(data, "POST", {}, 201);
    assert.equal(duplicate.project.path, vm.workspace);
    assert.equal(duplicate.project.group, "Getting Started");
    assert(fs.readFileSync(notes, "utf8").endsWith("Preserved edit.\n"));
    if (!original) {
      const catalog = path.join(vm.state, "state.sqlite3");
      const moved = catalog + ".missing";
      fs.renameSync(catalog, moved);
      try {
        await vm.api("/projects", "GET", {}, 500);
        await vm.api(data, "POST", {}, 503);
        assert(!fs.existsSync(catalog));
      } finally {
        fs.renameSync(moved, catalog);
      }
    }

    const options = await vm.api("/quick-agent/options");
    assert.deepEqual(options.harnesses.map(item => item.name), builtins.concat("wrapper"));
    assert.equal(options.quick_agent.effective_project_key, "welcome");
    const discovered = await vm.api("/harnesses/wrapper/catalog");
    assert.deepEqual(discovered.model_suggestions.map(item => item.value), ["fixture-model"]);
    assert.equal(discovered.model_suggestions[0].default_reasoning_effort, "medium");
    if (!original) assert.deepEqual(discovered.model_suggestions[0].effort_options, { allowed: ["low", "medium"], default: "medium" });
    for (const [key, expected] of [["wrapper", "authenticated"], ["claude", "unauthenticated"], ["agy", "unknown"], ["pi", "unknown"]]) {
      const checked = await vm.api("/setup/harnesses/" + key + "/auth-check", "POST");
      assert.equal(checked.setup.harnesses.find(item => item.name === key).auth_snapshot.state, expected);
    }
    await vm.api("/setup/harnesses/wrapper/catalog", "PATCH", { models: ["extra-model", "extra-model"], reasoning_efforts: ["HIGH"] });
    const updated = await vm.api("/quick-agent/options");
    assert.deepEqual(updated.harnesses.find(item => item.name === "wrapper").configured_model_suggestions, ["extra-model"]);
    assert.deepEqual(updated.harnesses.find(item => item.name === "wrapper").configured_reasoning_effort_suggestions, ["high"]);
    if (!original) {
      const catalog = await vm.api("/harnesses/wrapper/catalog");
      assert.deepEqual(catalog.model_suggestions[0].effort_options, { allowed: ["low", "medium", "high"], default: "medium" });
    }

    const first = page.getByRole("button", { name: "New agent", exact: true })
      .or(page.getByRole("link", { name: "New agent", exact: true })).filter({ visible: true });
    await first.click();
    await page.waitForURL("**#project/welcome/agent/new");
    const form = page.locator(original ? "#agent-form" : "#task-form");
    await form.getByLabel("Prompt", { exact: true }).fill("Inspect the Welcome notes");
    if (original) {
      await form.locator(".agent-options > summary").click();
      await form.locator(".agent-advanced-config > summary").click();
    } else {
      await form.getByRole("button", { name: "Options" }).click();
      await form.locator("#task-advanced > summary").click();
    }
    await form.locator('select[name="agent"]').selectOption("wrapper");
    const model = form.locator(original ? 'select[name="model"]' : 'select[name="suggested_model"]');
    await model.locator('option[value="fixture-model"]').waitFor({ state: "attached" });
    await model.selectOption("fixture-model");
    const effort = form.locator('select[name="reasoning_effort"]');
    await effort.selectOption("medium");
    await measure("first agent");
    reply = page.waitForResponse(response => response.url() === vm.base + "/agents" && response.request().method() === "POST");
    await form.getByRole("button", { name: /Create and run/i }).click();
    const firstResult = await reply;
    assert(firstResult.ok());
    const { agent } = await firstResult.json();
    const key = encodeURIComponent(agent.key);
    await result(key, 1);
    const launches = () => fs.readFileSync(path.join(vm.workspace, "launches.jsonl"), "utf8").trim().split("\n").map(JSON.parse);
    assert.equal(launches()[0].model, "fixture-model");
    assert.equal(launches()[0].effort, 'model_reasoning_effort="medium"');
    assert.equal(launches()[0].fixture, "fixture-marker");

    await page.close();
    await vm.stop();
    await vm.start(true);
    assert.equal((await vm.api("/projects")).projects.length, 1);
    assert.equal((await vm.api(data, "POST", {}, 201)).project.key, "welcome");
    assert.equal((await vm.api("/setup")).setup.harnesses.find(item => item.name === "wrapper").auth_snapshot.state, "authenticated");
    assert.equal((await vm.api("/quick-agent/options")).harnesses.find(item => item.name === "wrapper").configured_model_suggestions[0], "extra-model");
    page = await newPage();
    await page.goto(vm.base + "/ui#agent/" + key);
    const send = page.getByRole("button", { name: "Send prompt", exact: true });
    const composer = page.locator(original ? "#agent-message" : "#task-composer textarea");
    if (!(await composer.count())) {
      await send.waitFor();
      await page.locator("form").filter({ has: send }).locator("textarea").fill("Inspect the Welcome notes again");
    } else {
      await composer.fill("Inspect the Welcome notes again");
    }
    const sent = page.waitForResponse(response => response.request().method() === "POST" &&
      new URL(response.url()).pathname.match(/\/agents\/[^/]+\/(messages|prompt)$/));
    await send.click();
    const accepted = await sent;
    assert(accepted.ok(), "Later prompt rejected " + await accepted.text());
    await result(key, 2);
    assert.deepEqual(launches().map(item => item.resumed), [false, true]);
    assert.equal(launches()[1].fixture, "fixture-marker");

    if (!original) {
      await page.goto(vm.base + "/ui#settings");
      const wrapper = page.locator('[data-harness="wrapper"]');
      const outer = wrapper.locator(":scope > summary");
      await outer.waitFor();
      if (!(await wrapper.getAttribute("open") === "")) await outer.click();
      await wrapper.getByText("Custom models and efforts", { exact: false }).click();
      await wrapper.getByLabel("Custom models", { exact: true }).fill("invalid model");
      await wrapper.getByRole("button", { name: "Save catalog" }).click();
      await page.getByRole("alert").getByText("Invalid model ID", { exact: true }).waitFor();
      assert.equal(await wrapper.getByLabel("Custom models", { exact: true }).inputValue(), "invalid model");
      await wrapper.getByLabel("Custom models", { exact: true }).fill("from-settings");
      await wrapper.getByRole("button", { name: "Save catalog" }).click();
      await page.getByText("Catalog saved.", { exact: true }).waitFor();
      const saved = await vm.api("/quick-agent/options");
      assert.deepEqual(saved.harnesses.find(item => item.name === "wrapper").configured_model_suggestions, ["from-settings"]);
      const stored = readSetting(vm.registry);
      writeSetting(vm.registry, '{"custom_harnesses":[{"key":"codex"}]}');
      await page.getByRole("button", { name: "Refresh catalogs", exact: true }).click();
      await page.getByRole("alert").getByText("Invalid, reserved or duplicate custom harness key", { exact: true }).waitFor();
      writeSetting(vm.registry, stored);
      await page.getByRole("button", { name: "Refresh catalogs", exact: true }).click();
      await page.getByText("Harnesses refreshed.", { exact: true }).waitFor();
      await vm.api("/projects", "POST", { key: "second", name: "Second project" }, 201);
      await page.goto(vm.base + "/ui#project/second/edit");
      await page.reload();
      const edit = page.getByRole("form", { name: "Edit project", exact: true });
      await edit.getByLabel("Default harness").selectOption("wrapper");
      const suggested = edit.getByRole("combobox", { name: "Suggested model", exact: true });
      await suggested.locator('option[value="from-settings"]').waitFor({ state: "attached" });
      await suggested.selectOption("from-settings");
      await edit.getByLabel("Default effort").selectOption("high");
      await edit.getByRole("button", { name: "Save project" }).click();
      await page.waitForURL("**#project/second");
      const { project: savedProject } = await vm.api("/projects/second");
      assert.deepEqual([savedProject.agent, savedProject.model, savedProject.reasoning_effort],
        ["wrapper", "from-settings", "high"]);

      await page.goto(vm.base + "/ui#settings");
      const defaultProject = page.getByRole("combobox", { name: "Default project" });
      await defaultProject.selectOption("second");
      await page.getByRole("button", { name: "Save default", exact: true }).click();
      await page.getByText("Default project saved.", { exact: true }).waitFor();
      assert.equal((await vm.api("/quick-agent/options")).quick_agent.default_project_key, "second");
      await measure("settings");

      await page.goto(vm.base + "/ui#agents");
      const create = page.getByRole("button", { name: "Create", exact: true });
      await create.focus();
      await create.press("ArrowDown");
      await page.getByRole("menuitem", { name: "New agent", exact: true }).press("Enter");
      const dialog = page.getByRole("dialog", { name: "New agent", exact: true });
      await dialog.getByRole("button", { name: "Options" }).click();
      const project = dialog.getByRole("combobox", { name: "Project" });
      await project.locator('option[value="second"]').waitFor({ state: "attached" });
      assert.equal(await project.inputValue(), "second");
      assert.equal(await dialog.getByRole("textbox", { name: "Model" }).inputValue(), "from-settings");
      assert.equal(await dialog.getByRole("combobox", { name: "Effort" }).inputValue(), "high");
      await dialog.getByRole("textbox", { name: "Name (optional)" }).fill("Draft name");
      await dialog.getByRole("textbox", { name: "Prompt" }).fill("Draft prompt");
      await project.selectOption("welcome");
      assert.equal(await dialog.getByRole("textbox", { name: "Name (optional)" }).inputValue(), "Draft name");
      assert.equal(await dialog.getByRole("textbox", { name: "Prompt" }).inputValue(), "Draft prompt");
      await page.keyboard.press("Escape");
      await dialog.waitFor({ state: "hidden" });
      await page.waitForFunction(() => document.activeElement === document.querySelector("#task-create > button"),
        null, { timeout: 3000 });

      await page.route("**/quick-agent/options", route => route.fulfill({ status: 503, json: { error: "Fixture options unavailable" } }), { times: 1 });
      await page.keyboard.press("c");
      await dialog.getByRole("alert").getByText("Fixture options unavailable", { exact: true }).waitFor();
      await dialog.getByRole("textbox", { name: "Prompt" }).fill("Draft during failure");
      await dialog.getByRole("button", { name: "Retry options" }).click();
      await dialog.getByRole("button", { name: "Create and run" }).waitFor();
      await dialog.getByRole("button", { name: "Options" }).click();
      await project.locator('option[value="second"]').waitFor({ state: "attached" });
      assert.equal(await project.inputValue(), "second");
      assert.equal(await dialog.getByRole("textbox", { name: "Prompt" }).inputValue(), "Draft during failure");
      await page.keyboard.press("Escape");
      await page.goto(vm.base + "/ui#project/welcome/agent/new");
      const scoped = page.locator("#task-full-entry #task-form");
      await scoped.getByRole("button", { name: "Options" }).click();
      const scopedProject = scoped.locator('select[name="project_key"]');
      await scopedProject.locator('option[value="welcome"]').waitFor({ state: "attached" });
      assert.equal(await scopedProject.inputValue(), "welcome");

      await page.goto(vm.base + "/ui#schedule/new");
      const schedule = page.locator("#schedule-form");
      await schedule.getByLabel("Harness", { exact: true }).selectOption("wrapper");
      await schedule.getByLabel("Model", { exact: true }).locator('option[value="from-settings"]').waitFor({ state: "attached" });
      await schedule.getByLabel("Model", { exact: true }).locator('option[value="fixture-model"]').waitFor({ state: "attached" });
    }
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ target, width, height, overflow_px: sizes, run_count: 2,
      welcome_statuses: [400, 201, 201, 201], auth_states: ["authenticated", "unauthenticated", "unknown", "unavailable"] }));
  } catch (error) {
    const visible = await page.locator("body").innerText({ timeout: 1200 }).catch(() => "");
    console.error("Fixture UI at failure", page.url(), visible.slice(0, 1800),
      "page errors", errors, "server errors", vm.diagnostics());
    throw error;
  } finally {
    await context.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
}

(async () => {
  const browser = await chromium.launch(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : { channel: "chrome" });
  console.log("Chrome " + browser.version());
  try {
    const widths = process.env.ONBOARDING_WIDTH ? [Number(process.env.ONBOARDING_WIDTH)] : [1440, 390];
    for (const width of widths) await check(browser, width, width === 390 ? 844 : 1000);
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
