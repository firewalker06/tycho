"use strict";

const { writeCatalog, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { execFileSync, spawn } = require("node:child_process");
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
const stopOnly = process.env.LIFECYCLE_STOP_ONLY === "1";
const legacyPeer = process.env.LIFECYCLE_LEGACY_PEER;
const product = path.resolve(input);
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gemPath = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
const templateStyle = "Use the Audit response style.";
const legacyStyle = "Keep the saved response style.";
const cloneGuidance = "Clone agent keeps the source active. Clone and archive archives the source after Tycho creates the copy.";
const templates = [
  { key: "custom", name: "Custom", prompt: "Default custom request." },
  { key: "audit", name: "Audit", prompt: "Default audit request.", model: "fixture/audit-default",
    reasoning_effort: "high", response_style: templateStyle },
  { key: "quiet", name: "Quiet", prompt: "Default quiet request.", response_style: false },
  { key: "retired", name: "Retired", prompt: "Default retired request.", response_style: legacyStyle },
];
const expectedOptions = { custom: "Custom", audit: "Audit", quiet: "Quiet", retired: "Retired" };
const evidence = [];
const keys = ["template_key", "prompt", "agent", "model", "reasoning_effort", "sandbox_mode", "response_style"];
const snapshot = record => Object.fromEntries(keys.map(key => [key, record[key]]));
const labelFor = { template: "Prompt template (Custom)", disabled: "Disabled", current: "Current custom style" };

async function until(label, check) {
  const end = Date.now() + 12000;
  while (Date.now() < end) {
    const value = await check();
    if (value) return value;
    await delay(75);
  }
  throw new Error("Timed out waiting for " + label);
}

async function freePort() {
  const socket = net.createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  return port;
}

async function trial(browser, reference, root, width, height) {
  const dir = path.join(root, String(width));
  const home = path.join(dir, "home");
  const state = path.join(dir, "state");
  const workspace = path.join(dir, "atlas");
  const catalog = path.join(state, "catalog.json");
  const codex = path.join(dir, "codex");
  const token = randomUUID();
  await fs.mkdir(dir, { mode: 0o700 });
  await Promise.all([home, state, workspace].map(name => fs.mkdir(name, { mode: 0o700 })));
  await fs.copyFile(path.join(__dirname, "../fixtures/lifecycle_codex.rb"), codex);
  await fs.chmod(codex, 0o700);
  await fs.writeFile(path.join(state, "remote-token"), token, { mode: 0o600 });
  const schedules = path.join(dir, "schedules.yml");
  await fs.writeFile(schedules, "schedules: []\n");
  function config(entries) {
    return writeCatalog(catalog, JSON.stringify({ projects: [{
      key: "atlas", name: "Atlas", path: workspace, agent: "codex", agent_templates: entries,
    }] }));
  }
  await config(templates);
  const port = await freePort();
  const origin = "http://127.0.0.1:" + port;
  const env = { HOME: home, TMPDIR: dir, PATH: toolPath, LANG: "en_US.UTF-8", TZ: "UTC" };
  const cmd = original ? [ruby, path.join(reference, "test/browser/project_creation_server.rb"),
    "serve", "--host", "127.0.0.1", "--port", String(port)] :
    mode === "--ruby" ? [ruby, product] : [product];
  if (original) Object.assign(env, {
    TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_LOGS_ROOT: path.join(state, "logs"),
    TYCHO_CONFIG_PATH: catalog, TYCHO_SCHEDULES_PATH: schedules, TYCHO_REMOTE_TOKEN: token,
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
  async function api(route, method = "GET", data, status = 200) {
    const response = await context.request.fetch(origin + route, { headers, method, data, timeout: 3000 });
    assert.equal(response.status(), status, method + " " + route + " " + await response.text());
    return response.json();
  }
  let child, closed, log = "";
  async function start() {
    child = spawn(cmd[0], cmd.slice(1), { cwd: reference || dir, env, stdio: ["ignore", "pipe", "pipe"] });
    closed = once(child, "close");
    child.stdout.on("data", chunk => { log += chunk; });
    child.stderr.on("data", chunk => { log += chunk; });
    await until("disposable project", async () => {
      assert(child.exitCode === null, "Host exited during startup");
      const data = await api("/projects").catch(() => null);
      return data?.projects.some(project => project.path === workspace);
    });
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await closed; } finally { clearTimeout(timer); child = null; }
  }
  const encoded = item => encodeURIComponent(item.key);
  const apiPath = item => "/agents/" + encoded(item);
  const agentURL = (item, suffix = "") => origin + "/ui#agent/" + encoded(item) + suffix;
  const detail = async item => (await api(apiPath(item))).agent;
  const make = async (key, overrides = {}) => (await api("/agents", "POST", {
    project_key: "atlas", template_key: key, name: "Initial " + key, agent: "codex",
    prompt: "Saved prompt for " + key + ".", model: "fixture/" + key + "-saved",
    reasoning_effort: "medium", sandbox_mode: "read-only", start: false, client_request_id: randomUUID(),
    ...overrides,
  }, 201)).agent;

  async function guardedStop() {
    const { agent } = await api("/agents", "POST", {
      project_key: "atlas", template_key: "audit", name: "Running Audit fixture", agent: "codex",
      prompt: "Lifecycle worker held", start: true, client_request_id: randomUUID(),
    }, 201);
    const active = await until("running fixture worker", async () => {
      const current = await detail(agent);
      const trace = await fs.readFile(path.join(workspace, "trace.jsonl"), "utf8").catch(error => {
        if (error.code !== "ENOENT") throw error;
      });
      return current.running && trace?.includes("Held result") && current;
    });
    await page.goto(agentURL(agent, "/edit"));
    await page.getByText("Stop before editing", { exact: true }).waitFor();
    await page.getByText("Open agent", { exact: true }).waitFor();
    const save = page.getByRole("button", { name: "Save agent", exact: true });
    assert.equal(await save.isVisible(), false, "Running settings stayed editable");
    await api(apiPath(agent), "PATCH", { name: "Premature edit" }, 409);
    const stop = page.getByRole("button", { name: "Stop agent", exact: true });
    const endpoint = origin + apiPath(agent) + "/stop";
    const posts = [];
    page.on("request", request => {
      if (request.url() === endpoint && request.method() === "POST") posts.push(request);
    });
    const [reply] = await Promise.all([
      page.waitForResponse(response => response.url() === endpoint && response.request().method() === "POST"),
      stop.click(),
    ]);
    assert(reply.ok(), await reply.text());
    const terminal = await until("stopped fixture worker", async () => {
      const current = await detail(agent);
      return !current.running && current;
    });
    assert.equal(terminal.run_count, 1);
    assert.equal(terminal.name, active.name);
    if (!original) {
      assert.equal(terminal.status, "stopped");
      assert(active.current_run_id);
      assert.equal(posts[0].postDataJSON().run_id, active.current_run_id);
    }
    await save.waitFor();
    assert.equal(page.url(), agentURL(agent, "/edit"));
    assert.equal(await stop.isVisible(), false);
    assert.equal(await page.locator("[name=template_key]").inputValue(), "audit");
    assert.equal(posts.length, 1);
    return { mode, width, height, guard: "Stop before editing", action: "Stop agent", posts: posts.length,
      runIdGuard: !original, status: terminal.status, editUnlocked: true, template: terminal.template_key };
  }

  async function formValues(item, action, styleMode, expectedTemplates) {
    await page.goto(agentURL(item, "/" + action));
    const form = original ? page.locator("#agent-form") : page.locator("form[data-agent-settings=" + action + "]");
    await form.locator("summary").filter({ hasText: "Advanced" }).click();
    const template = form.locator("[name=template_key]");
    assert.equal(await template.inputValue(), item.template_key);
    const options = await template.locator("option").evaluateAll(elements =>
      Object.fromEntries(elements.map(option => [option.value, option.textContent.trim()])));
    if (!original || action === "edit") assert.deepEqual(options, expectedTemplates);
    const value = form.getByRole("combobox", { name: "Response style", exact: true });
    assert.equal(await value.inputValue(), styleMode);
    assert.equal(await value.locator("option:checked").innerText(), labelFor[styleMode]);
    assert.equal(await form.getByRole("textbox", { name: "Prompt", exact: true }).inputValue(), item.prompt);
    assert.equal(await form.locator("[name=agent]").inputValue(), item.agent);
    assert.equal(await form.locator("[name=model]").inputValue(), item.model);
    assert.equal(await form.locator("[name=reasoning_effort]").inputValue(), item.reasoning_effort);
    assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "form has horizontal overflow");
    return { form, values: { options, styleMode, styleLabel: await value.locator("option:checked").innerText() } };
  }

  async function delayedCatalogEdit() {
    const parent = await make("audit", { name: "Parent with pending work", prompt: "Lifecycle inquiry task", start: true });
    await until("unanswered inquiry", async () => {
      const current = await detail(parent);
      return !current.running && current.awaiting_input && current.latest_inquiry?.id;
    });
    const children = [];
    for (const name of ["First linked child", "Second linked child"]) {
      children.push(await make("custom", { name, parent_agent_key: parent.key }));
    }
    const prompts = ["First pending prompt", "Second pending prompt"];
    for (const prompt of prompts) {
      await api(apiPath(parent) + "/messages", "POST", { prompt, start: true, client_request_id: randomUUID() }, 202);
    }
    const before = await detail(parent);
    assert.deepEqual([before.agent, before.model, before.reasoning_effort], ["codex", "fixture/audit-saved", "medium"]);
    assert.deepEqual(before.delegation.children.map(child => child.key).sort(), children.map(child => child.key).sort());
    assert(before.delegation.children.every(child => child.relationship_id));
    assert.equal(before.prompt_queue.pending_count, prompts.length);
    assert.deepEqual(before.prompt_queue.entries.map(entry => entry.prompt), prompts);
    assert(before.prompt_queue.entries.every(entry => entry.id));
    assert(before.awaiting_input && before.latest_inquiry?.id);

    const catalogURL = origin + "/harnesses/codex/catalog";
    const gate = Promise.withResolvers();
    await page.route(catalogURL, async route => {
      const response = await route.fetch();
      await gate.promise;
      await route.fulfill({ response });
    }, { times: 1 });
    const requested = page.waitForRequest(catalogURL);
    const renamed = "Renamed parent with pending work";
    const form = page.locator('form[data-agent-settings="edit"]');
    const name = form.getByRole("textbox", { name: "Name", exact: true });
    const suggestion = form.locator('[data-lifecycle-model-suggestion] option[value="fixture-model"]');
    try {
      await page.goto(agentURL(parent, "/edit"));
      await requested;
      assert.equal(await name.inputValue(), before.name);
      await name.fill(renamed);
      assert(await name.evaluate(element => element === document.activeElement));
      assert.equal(await suggestion.count(), 0, "Catalog options arrived before release");
      gate.resolve();
      await suggestion.waitFor({ state: "attached" });
      assert.equal(await name.inputValue(), renamed);
      assert(await name.evaluate(element => element === document.activeElement), "Late catalog must preserve name focus");
      assert.equal(await form.locator("[name=agent]").inputValue(), before.agent);
      assert.equal(await form.locator("[name=model]").inputValue(), before.model);
      assert.equal(await form.locator("[name=reasoning_effort]").inputValue(), before.reasoning_effort);
    } finally {
      gate.resolve();
    }

    const endpoint = origin + apiPath(parent);
    const isEdit = request => request.url() === endpoint && request.method() === "PATCH";
    const edits = [];
    const recordEdit = request => { if (isEdit(request)) edits.push(request.postDataJSON()); };
    page.on("request", recordEdit);
    try {
      const [saved] = await Promise.all([
        page.waitForResponse(response => isEdit(response.request())),
        form.getByRole("button", { name: "Save agent", exact: true }).click(),
      ]);
      assert(saved.ok(), await saved.text());
      await page.waitForURL(agentURL(parent));
      await page.reload();
      await page.getByRole("heading", { name: renamed, exact: true }).waitFor();
      const after = await detail(parent);
      const editable = ["name", ...keys.filter(key => key !== "response_style"), "response_style_mode"];
      const expected = Object.fromEntries(editable.map(key => [key, key === "name" ? renamed : before[key]]));
      assert.deepEqual(edits, [expected], "Submit the name change once with the saved configuration");
      assert.deepEqual(Object.fromEntries(editable.map(key => [key, after[key]])), expected);
      assert.deepEqual(snapshot(after), snapshot(before));
      assert.deepEqual(after.delegation, before.delegation);
      assert.deepEqual(after.prompt_queue.entries, before.prompt_queue.entries);
      assert.equal(after.prompt_queue.pending_count, before.prompt_queue.pending_count);
      assert.equal(after.awaiting_input, true);
      assert.deepEqual(after.latest_inquiry, before.latest_inquiry);
      assert.equal(after.run_count, before.run_count);
      assert.equal(after.current_run_id, before.current_run_id);
    } finally {
      page.off("request", recordEdit);
    }
    console.log(width + "x" + height + " delayed catalog name-only edit preserves focus and pending work");
  }

  async function switchHarness() {
    const agent = await make("audit");
    const { form } = await formValues(agent, "edit", "template", expectedOptions);
    const field = name => form.locator('[name="' + name + '"]');
    const model = field("model");
    const suggested = form.locator("[data-lifecycle-model-suggestion]");
    const effort = field("reasoning_effort");
    const option = (select, value) => select.locator('option[value="' + value + '"]');
    await option(suggested, "fixture-model").waitFor({ state: "attached" });
    assert.equal(await model.inputValue(), agent.model);
    assert.equal(await effort.inputValue(), agent.reasoning_effort);
    await suggested.selectOption("fixture-model");
    assert.equal(await model.inputValue(), "fixture-model");
    assert.equal(await effort.inputValue(), "low");
    assert.equal(await option(suggested, "").evaluate(item => item.disabled), true);
    assert.equal(await option(effort, "medium").count(), 0);

    const codexCatalog = origin + "/harnesses/codex/catalog";
    const late = Promise.withResolvers();
    const intercepted = Promise.withResolvers();
    await page.route(codexCatalog, async route => {
      intercepted.resolve();
      await late.promise;
      await route.continue();
    }, { times: 1 });
    await field("agent").selectOption("pi");
    await field("agent").selectOption("codex");
    await intercepted.promise;
    await field("agent").selectOption("claude");
    await option(suggested, "claude-sonnet-5").waitFor({ state: "attached" });
    const lateReply = page.waitForResponse(codexCatalog);
    late.resolve();
    await (await lateReply).finished();
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    assert.equal(await model.inputValue(), "");
    assert.equal(await effort.inputValue(), "");
    assert.equal(await option(suggested, "fixture-model").count(), 0);

    await model.fill("fixture/custom-claude");
    await effort.selectOption("high");
    await form.getByRole("button", { name: "Save agent", exact: true }).click();
    await page.waitForURL(agentURL(agent));
    await page.reload();
    const saved = await detail(agent);
    assert.deepEqual([saved.agent, saved.model, saved.reasoning_effort], ["claude", "fixture/custom-claude", "high"]);
    const clone = await formValues(saved, "clone", "template", expectedOptions);
    await clone.form.locator('[name="agent"]').selectOption("codex");
    const cloneSuggestions = clone.form.locator("[data-lifecycle-model-suggestion]");
    await option(cloneSuggestions, "fixture-model").waitFor({ state: "attached" });
    await cloneSuggestions.selectOption("fixture-model");
    await clone.form.getByRole("button", { name: "Clone agent", exact: true }).click();
    await page.waitForURL(url => /^#agent\/[^/]+$/.test(url.hash));
    await page.reload();
    const copy = await detail({ key: decodeURIComponent(new URL(page.url()).hash.split("/").pop()) });
    assert.deepEqual([copy.agent, copy.model, copy.reasoning_effort], ["codex", "fixture-model", "low"]);
    const source = await detail(agent);
    assert.equal(source.model, "fixture/custom-claude");
    assert.equal(source.archived, false);
    console.log(width + "x" + height + " lifecycle model suggestions passed");
  }

  async function switchPeerHarness(legacyServer) {
    const { fixture } = require("./connected_servers_browser.cjs");
    const peerMode = legacyServer ? "--ruby" : mode;
    const server = legacyServer ? path.resolve(legacyServer) : product;
    const peerKind = legacyServer ? "older-peer" : "peer";
    const peer = await fixture(peerMode, peerMode === "--ruby" ? ruby : product,
      path.join(dir, peerKind), "Peer Atlas", peerKind, false, server);
    const codexModel = "fixture-peer-codex";
    const claudeModel = "fixture-peer-claude";
    writeSetting(path.join(peer.root, "harnesses.json"), JSON.stringify({
      harness_catalogs: {
        codex: { models: [codexModel] },
        claude: { models: [claudeModel], reasoning_efforts: ["fixture-effort"] },
      },
    }));
    const peerToken = randomUUID();
    const readPeer = async agent => (await (await peer.api(apiPath(agent))).json()).agent;
    try {
      await peer.start(peerToken);
      const registration = await api("/servers", "POST", { name: "Peer", url: peer.base, token: peerToken }, 201);
      const owner = registration.server.key;
      const scope = "/servers/" + owner;
      await api(scope + "/credentials", "POST", { token: peerToken });
      for (const [action, button, archiveSource] of [
        ["edit", "Save agent", false], ["clone", "Clone agent", false], ["clone", "Clone and archive", true],
      ]) {
        const custom = "fixture/custom-peer";
        const created = await peer.api("/agents", "POST", {
          project_key: "atlas", name: "Peer source for " + button, prompt: "Disposable peer prompt.",
          agent: "codex", model: custom, reasoning_effort: "medium", start: false,
        });
        assert.equal(created.status, 201);
        const { agent } = await created.json();
        const scoped = { key: owner + "/" + agent.key };
        const fragment = page.waitForResponse(origin + scope + "/ui/fragments" + apiPath(agent) + "/" + action);
        const openedCatalog = page.waitForResponse(origin + scope + "/harnesses/codex/catalog");
        await page.goto(agentURL(scoped, "/" + action));
        const response = await fragment;
        assert.equal(response.status(), 200);
        if (legacyServer) assert.doesNotMatch(await response.text(), /data-lifecycle-model-suggestion/);
        const form = page.locator('form[data-agent-settings="' + action + '"]');
        const field = name => form.locator('[name="' + name + '"]');
        const suggestions = form.getByRole("combobox", { name: "Suggested model", exact: true });
        const option = (control, value) => control.locator('option[value="' + value + '"]');
        await form.locator("summary").filter({ hasText: "Advanced" }).click();
        assert.equal((await openedCatalog).status(), 200);
        await option(suggestions, codexModel).waitFor({ state: "attached" });
        assert.equal(await field("model").inputValue(), custom);
        assert.equal(await field("reasoning_effort").inputValue(), "medium");

        const changedCatalog = page.waitForResponse(origin + scope + "/harnesses/claude/catalog");
        await field("agent").selectOption("claude");
        assert.equal((await changedCatalog).status(), 200);
        await option(suggestions, claudeModel).waitFor({ state: "attached" });
        assert.equal(await option(suggestions, codexModel).count(), 0);
        assert.equal(await field("model").inputValue(), "");
        assert.equal(await field("reasoning_effort").inputValue(), "");
        await suggestions.selectOption(claudeModel);
        assert.equal(await field("model").inputValue(), claudeModel);
        const model = action === "edit" ? "fixture/custom-claude" : claudeModel;
        if (action === "edit") await field("model").fill(model);
        await field("reasoning_effort").selectOption("fixture-effort");
        if (action === "clone") {
          assert.deepEqual(await form.locator(":scope > p:not([data-lifecycle-error])").allTextContents(), [cloneGuidance]);
        }
        await form.getByRole("button", { name: button, exact: true }).click();
        await page.waitForURL(url => /^#agent\/[^/]+$/.test(url.hash));
        await page.reload();
        const target = decodeURIComponent(new URL(page.url()).hash.slice("#agent/".length));
        assert(target.startsWith(owner + "/"));
        const saved = await readPeer({ key: target.slice(owner.length + 1) });
        assert.deepEqual([saved.agent, saved.model, saved.reasoning_effort], ["claude", model, "fixture-effort"]);
        assert.equal(saved.key === agent.key, action === "edit");
        const source = await readPeer(agent);
        assert.equal(source.archived, archiveSource);
        if (action === "clone") assert.equal(source.model, custom);
        assert.deepEqual(errors, []);
        console.log(width + "x" + height + " " + peerKind + " " + button + " uses both owner catalogs and preserves source state");
      }
    } finally {
      await peer.stop();
    }
  }

  async function operate(source, styleMode, options, cloneOnly = false) {
    const before = await detail(source);
    assert.equal(before.run_count, 0);
    if (!original) assert.equal(before.response_style_mode, styleMode);
    const edit = await formValues(before, "edit", styleMode, options);
    const renamed = "Renamed " + before.template_key;
    await edit.form.getByRole("textbox", { name: "Name", exact: true }).fill(renamed);
    const [saved] = await Promise.all([
      page.waitForResponse(response => response.url() === origin + apiPath(before) &&
        ["PATCH", "PUT"].includes(response.request().method())),
      edit.form.getByRole("button", { name: "Save agent", exact: true }).click(),
    ]);
    assert(saved.ok(), await saved.text());
    const sentEdit = saved.request().postDataJSON();
    assert.equal(sentEdit.template_key, before.template_key);
    assert.equal(sentEdit.response_style_mode, styleMode);
    await page.waitForURL(agentURL(before));
    const after = await detail(before);
    assert.equal(after.name, renamed);
    assert.deepEqual(snapshot(after), snapshot(before));
    if (!original) assert.equal(after.response_style_mode, styleMode);

    const clone = await formValues(after, "clone", styleMode, options);
    const cloneName = "Cloned " + after.template_key;
    await clone.form.getByRole("textbox", { name: "Name", exact: true }).fill(cloneName);
    const button = cloneOnly ? "Clone agent" : "Clone and archive";
    const [created] = await Promise.all([
      page.waitForResponse(response => response.url() === origin + apiPath(after) + "/clone" &&
        response.request().method() === "POST"),
      clone.form.getByRole("button", { name: button, exact: true }).click(),
    ]);
    assert(created.ok(), await created.text());
    const sentClone = created.request().postDataJSON();
    assert.equal(sentClone.template_key, after.template_key);
    assert.equal(sentClone.response_style_mode, styleMode);
    const { agent } = await created.json();
    await page.waitForURL(agentURL(agent));
    const cloned = await detail(agent);
    assert.notEqual(cloned.key, before.key);
    assert.equal(cloned.name, cloneName);
    assert.equal(cloned.run_count, 0);
    assert.deepEqual(snapshot(cloned), snapshot(before));
    if (!original) assert.equal(cloned.response_style_mode, styleMode);
    if (cloneOnly) assert.deepEqual(snapshot(await detail(after)), snapshot(before));
    return { cloned, row: { template: before.template_key, edit: edit.values, clone: clone.values,
      sent: { edit: sentEdit.response_style_mode, clone: sentClone.response_style_mode }, saved: snapshot(cloned), button } };
  }
  try {
    await start();
    const response = await api("/projects/atlas");
    const project = response.project || response;
    assert.deepEqual(Object.fromEntries(project.agent_template_summaries.map(row => [row.key, row.name])), expectedOptions);
    await page.goto(origin + "/ui#project/atlas");
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    await page.getByLabel("Remote token", { exact: true }).fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    if (stopOnly) {
      const passed = await guardedStop();
      assert.deepEqual(errors, []);
      evidence.push(passed);
      console.log(JSON.stringify(passed));
      return;
    }
    if (!original) {
      await delayedCatalogEdit();
      await switchHarness();
      await switchPeerHarness();
      if (legacyPeer) await switchPeerHarness(legacyPeer);
    }
    const audit = await operate(await make("audit"), "template", expectedOptions);
    const quiet = await operate(await make("quiet"), "disabled", expectedOptions);
    assert.equal(audit.cloned.response_style, templateStyle);
    assert.equal(quiet.cloned.response_style, false);

    const retired = original ? null : await make("retired");
    const pid = child.pid;
    await stop();
    const remaining = original ? templates : templates.filter(item => item.key !== "retired");
    await config(remaining);
    await start();
    assert.notEqual(child.pid, pid);
    const visibleOptions = Object.fromEntries(remaining.map(item => [item.key, item.name]));
    for (const [result, styleMode] of [[audit, "template"], [quiet, "disabled"]]) {
      const reopened = await detail(result.cloned);
      assert.deepEqual(snapshot(reopened), snapshot(result.cloned));
      result.row.reopened = (await formValues(reopened, "edit", styleMode, visibleOptions)).values;
    }
    const rows = [audit.row, quiet.row];
    if (retired) {
      const legacyOptions = { ...visibleOptions, retired: "retired (saved)" };
      const legacy = await operate(retired, "current", legacyOptions, true);
      assert.equal(legacy.cloned.response_style, legacyStyle);
      rows.push(legacy.row);
      await stop();
      await start();
      const reopened = await detail(legacy.cloned);
      assert.deepEqual(snapshot(reopened), snapshot(legacy.cloned));
      legacy.row.reopened = (await formValues(reopened, "edit", "current", legacyOptions)).values;
    }
    assert.deepEqual(errors, []);
    const passed = { mode, width, height, rows };
    evidence.push(passed);
    console.log(JSON.stringify(passed));
  } catch (error) {
    console.error((await page.locator("body").ariaSnapshot().catch(() => "")).replaceAll(token, "[redacted]").slice(0, 3000));
    console.error(log.replaceAll(token, "[redacted]").slice(-2200));
    throw error;
  } finally {
    try {
      if (stopOnly) await fs.writeFile(path.join(workspace, "release"), "");
      await context.close();
    } finally { await stop(); }
  }
}

async function main() {
  const root = await fs.realpath(await fs.mkdtemp(path.join(os.tmpdir(), "tnext-lifecycle-template-")));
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
    for (const [width, height] of [[1440, 900], [390, 844]]) await trial(browser, reference, root, width, height);
    if (process.env.LIFECYCLE_TEMPLATE_EVIDENCE) {
      await fs.writeFile(process.env.LIFECYCLE_TEMPLATE_EVIDENCE, JSON.stringify(evidence, null, 2) + "\n");
    }
  } finally {
    try { await browser?.close(); } finally { await fs.rm(root, { recursive: true, force: true }); }
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
