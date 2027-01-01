"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { execFileSync, spawn } = require("node:child_process");
const fs = require("node:fs");
const net = require("node:net");
const { once } = require("node:events");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const [target, file] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(target) && file,
  "Use --original REPO, --ruby RUBY, or --binary BINARY");
const original = target === "--original";
const ruby = target === "--ruby" ? path.resolve(file) :
  execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
const globalCold = "CONFIGURATION-STYLE-GLOBAL-COLD";
const globalResume = "CONFIGURATION-STYLE-GLOBAL-RESUME";
const templateStyle = "CONFIGURATION-STYLE-TEMPLATE";
const coldLoopMarker = "CONFIGURATION-TURN-LOOP-COLD";
const loopMarker = "CONFIGURATION-TURN-REUSABLE-LOOP";
const viewports = [[1440, 900], [390, 844]];

async function poll(callback, label) {
  const until = Date.now() + 20000;
  while (Date.now() < until) {
    const result = await callback();
    if (result) return result;
    await delay(80);
  }
  throw Error("Timed out waiting for " + label);
}

async function portNumber() {
  const socket = net.createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  return port;
}

async function fixture(root) {
  const state = path.join(root, "state");
  const workspace = path.join(root, "atlas");
  const second = path.join(root, "boreal");
  const home = path.join(root, "home");
  for (const directory of [root, state, workspace, second, home]) fs.mkdirSync(directory, { mode: 0o700 });
  const codex = path.join(root, "codex");
  const catalog = path.join(state, "catalog.json");
  fs.copyFileSync(path.join(__dirname, "../fixtures/configuration_codex.rb"), codex);
  fs.chmodSync(codex, 0o700);
  const projects = [
    { key: "atlas", name: "Atlas", path: workspace, agent: "codex", model: "fixture/atlas",
      reasoning_effort: "medium", response_style: templateStyle },
    { key: "boreal", name: "Boreal", path: second, agent: "codex" },
  ];
  if (!original) {
    projects[0].response_style = null;
    projects[0].agent_templates = [
      { key: "custom", name: "Custom prompt", response_style: templateStyle },
      { key: "review", name: "Review", prompt: "Check the review fixture.", response_style: false },
    ];
    projects[1].agent_templates = [{ key: "verify", name: "Verify", agent: "codex", model: "fixture/verify",
      reasoning_effort: "high", prompt: "Read the configured verification prompt.", response_style: false }];
    projects.push({ key: "private", name: "Private", path: workspace, hidden: true });
    projects.push({ key: "legacy", name: "Legacy effort", path: workspace, agent: "codex", model: "fixture/atlas",
      reasoning_effort: "legacy-effort" });
    projects.push({ key: "unavailable", name: "Unavailable harness", path: workspace, agent: "unlisted-fixture-harness" });
  }
  writeCatalog(catalog, JSON.stringify({ projects }));
  const stylePath = path.join(state, "response_style.md");
  const port = await portNumber();
  const base = "http://127.0.0.1:" + port;
  const env = { HOME: home, TMPDIR: root, PATH: toolPath, LANG: "en_US.UTF-8", TZ: "UTC" };
  let command;
  let cwd = root;
  if (original) {
    cwd = path.resolve(file);
    assert.equal(execFileSync("git", ["rev-parse", "HEAD"], { cwd, encoding: "utf8" }).trim(), pin);
    const prompts = path.join(root, "prompts.yml");
    const schedules = path.join(root, "schedules.yml");
    fs.writeFileSync(prompts, 'custom: ""\n');
    fs.writeFileSync(schedules, "schedules: []\n");
    command = [ruby, "test/browser/project_creation_server.rb", "serve", "--host", "127.0.0.1", "--port", String(port)];
    Object.assign(env, { GEM_PATH: execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" }),
      TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_CONFIG_PATH: catalog, TYCHO_SYSTEM_PROMPTS_PATH: prompts,
      TYCHO_SCHEDULES_PATH: schedules, TYCHO_LOGS_ROOT: path.join(state, "logs"), TYCHO_RESPONSE_STYLE_PATH: stylePath,
      TYCHO_REMOTE_TOKEN: "", TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false" });
  } else {
    clock("2031-03-10T09:00:00Z");
    command = target === "--ruby" ? [ruby, path.resolve(__dirname, "../../app/server.rb")] : [path.resolve(file)];
    Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: codex,
      TYCHO_SCHEDULE_CLOCK_FILE: path.join(state, "clock") });
  }

  function clock(value) {
    const draft = path.join(state, "clock-next");
    fs.writeFileSync(draft, value + "\n");
    fs.renameSync(draft, path.join(state, "clock"));
  }
  let child, closed, log;
  async function api(endpoint, { method = "GET", body, status = 200 } = {}) {
    const reply = await fetch(base + endpoint, { method, body: JSON.stringify(body), signal: AbortSignal.timeout(3000),
      headers: { "Content-Type": "application/json", Connection: "close" } });
    const payload = await reply.json();
    assert.equal(reply.status, status, method + " " + endpoint + " " + JSON.stringify(payload));
    return payload;
  }
  async function start() {
    log = "";
    child = spawn(command[0], command.slice(1), { cwd, env });
    closed = once(child, "close");
    child.stdout.on("data", data => { log += data; });
    child.stderr.on("data", data => { log += data; });
    await poll(() => {
      assert.equal(child.exitCode, null, log);
      return api("/projects").catch(() => null);
    }, "host");
  }
  async function stop() {
    if (!child) return;
    if (!original) {
      const schedules = await api("/schedules").catch(() => null);
      if (schedules?.daemon.pid) await api("/schedules/daemon/stop", { method: "POST", status: 202 });
    }
    child.kill("SIGTERM");
    const timeout = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await closed; } finally { clearTimeout(timeout); child = null; }
  }

  function captures() {
    const output = path.join(workspace, "configuration-launches.jsonl");
    return fs.existsSync(output) ? fs.readFileSync(output, "utf8").trim().split("\n").map(JSON.parse) : [];
  }

  return { api, base, start, stop, captures, projects, clock };
}

async function verifyTurn(vm, key, marker, style, source, resumed, previousSession) {
  const expected = "Result for " + marker;
  const run = await poll(async () => {
    const data = await vm.api("/agents/" + key + "/conversation");
    const found = [...(data.conversation || []), ...(data.run_summaries || [])]
      .find(block => block.kind === "run_summary" && (typeof block.content === "string" ? block.content : "") === expected);
    return found;
  }, expected);
  const capture = vm.captures().find(entry => entry.result.summary === expected);
  assert(capture, "The local provider must record the delivered turn");
  assert.equal(capture.resumed, resumed);
  if (resumed) assert.equal(capture.session, previousSession);
  const marked = capture.prompt.match(/CONFIGURATION-STYLE-[A-Z-]+/g) || [];
  assert.deepEqual(marked, style ? [style] : []);
  if (style) assert(capture.prompt.includes("RESPONSE STYLE:\n" + style));
  const { agent } = await vm.api("/agents/" + key);
  assert.equal(agent.session_id, capture.session);
  assert.equal(agent.response_style_source, source);
  assert.equal(capture.result.status, "success");
  assert.equal(run.metadata.status, "success");
  return { marker, style: style || null, source, session: capture.session, resumed,
    requiredSchemaFields: capture.required, result: expected };
}

function button(page, name) {
  return page.getByRole("button", { name, exact: true });
}

async function saveStyle(page, content, exists) {
  await button(page, exists ? "Edit response style" : "Add response style").click();
  await page.getByRole("textbox", { name: "Global policy" }).fill(content);
  await button(page, exists ? "Save response style" : "Create response style").click();
  await button(page, "Edit response style").waitFor();
}

async function openForm(page, base, project = "atlas") {
  await page.goto(base + "/ui#project/" + project);
  if (original) {
    await page.locator('[data-create-agent="atlas"]').filter({ visible: true }).first().click();
    await page.locator("#agent-form").waitFor();
    await page.locator("#agent-form summary").filter({ hasText: /^Options$/ }).click();
    await page.locator("#agent-form summary").filter({ hasText: "Advanced" }).click();
    return page.locator("#agent-form");
  }
  await page.locator("#project-new-agent").click();
  const form = page.locator("#task-full-entry #task-form");
  const options = form.getByRole("button", { name: "Options", exact: true });
  await options.waitFor();
  if (await options.getAttribute("aria-expanded") === "false") await options.click();
  const advanced = form.locator("#task-advanced");
  if (await advanced.getAttribute("open") === null) await advanced.locator("summary").click();
  return form;
}

async function selectDisabledWithDelayedOptions(page, base, marker) {
  const options = Promise.withResolvers();
  const catalog = Promise.withResolvers();
  const catalogURL = base + "/harnesses/codex/catalog";
  await page.route(base + "/quick-agent/options", async route => {
    await options.promise;
    await route.fulfill({ status: 503, json: { error: "Delayed fixture options unavailable" } });
  }, { times: 1 });
  await page.route(catalogURL, async route => {
    await catalog.promise;
    const response = await route.fetch();
    const data = await response.json();
    data.model_suggestions.push({ value: "fixture/delayed", label: "Delayed fixture model" });
    await route.fulfill({ response, json: data });
  }, { times: 1 });

  try {
    const form = await openForm(page, base);
    const style = form.getByRole("combobox", { name: "Response style" });
    const run = button(form, "Create and run");
    const prompt = form.getByRole("textbox", { name: "Prompt", exact: true });
    const name = form.getByRole("textbox", { name: "Name (optional)" });
    const retry = button(form, "Retry options");
    await form.getByText("Loading options…", { exact: true }).waitFor();
    assert.equal(await style.isEnabled(), false, "Response style must be disabled while project options load");
    assert.equal(await style.locator("option").count(), 0, "The new form must start without choices from the previous visit");
    assert.equal(await run.isEnabled(), false);
    await prompt.fill(marker);
    await name.fill("Delayed options draft");

    options.resolve();
    await retry.waitFor();
    assert.equal(await style.isEnabled(), false);
    const discovered = page.waitForRequest(catalogURL);
    await retry.click();
    await discovered;
    assert.equal(await style.inputValue(), "template");
    await style.selectOption("disabled");
    catalog.resolve();
    await form.getByRole("combobox", { name: "Model", exact: true })
      .locator('option[value="fixture/delayed"]').waitFor({ state: "attached" });
    assert.equal(await style.inputValue(), "disabled");
    assert.equal(await prompt.inputValue(), marker);
    assert.equal(await name.inputValue(), "Delayed options draft");
    return form;
  } finally {
    options.resolve();
    catalog.resolve();
  }
}

async function styleFlow(page, vm, width, height) {
  await page.goto(vm.base + "/ui#settings");
  await saveStyle(page, globalCold, false);
  const records = [];
  for (const mode of ["global", "template", "disabled"]) {
    const marker = "CONFIGURATION-TURN-" + mode.toUpperCase() + "-COLD";
    const delayed = !original && mode === "disabled";
    const form = delayed ? await selectDisabledWithDelayedOptions(page, vm.base, marker) : await openForm(page, vm.base);
    if (!delayed) {
      await form.getByRole("combobox", { name: "Response style" }).selectOption(mode);
      await form.getByRole("textbox", { name: "Prompt", exact: true }).fill(marker);
    }
    const reply = page.waitForResponse(response => response.url() === vm.base + "/agents" && response.request().method() === "POST");
    await form.getByRole("button", { name: /^Create and Run$/i }).click();
    const response = await reply;
    const body = await response.json();
    assert.equal(response.status(), 201, JSON.stringify(body));
    const posted = response.request().postDataJSON();
    assert.equal(posted.response_style_mode, mode);
    if (delayed) assert.equal(posted.name, "Delayed options draft");
    const key = body.agent.key;
    const source = mode === "template" ? "custom" : mode;
    const style = { global: globalCold, template: templateStyle }[mode];
    records.push({ key, mode, cold: await verifyTurn(vm, key, marker, style, source, false) });
  }

  await page.goto(vm.base + "/ui#settings");
  await saveStyle(page, globalResume, true);
  await vm.stop();
  await vm.start();
  const style = await vm.api("/settings/response-style");
  assert.equal(style.response_style.content, globalResume);
  for (const entry of records) {
    const marker = "CONFIGURATION-TURN-" + entry.mode.toUpperCase() + "-RESUME";
    const message = { prompt: marker, start: true, client_request_id: randomUUID() };
    const response = await fetch(vm.base + "/agents/" + entry.key + "/messages", { method: "POST",
      headers: { "Content-Type": "application/json" }, body: JSON.stringify(message) });
    assert(response.ok, await response.text());
    const expectedStyle = { global: globalResume, template: templateStyle }[entry.mode];
    entry.resume = await verifyTurn(vm, entry.key, marker, expectedStyle, entry.cold.source, true, entry.cold.session);
  }

  return { viewport: [width, height], delayedOptions: !original ? ["locked", "retry and draft", "retained through catalog"] : undefined,
    style: records.map(({ mode, cold, resume }) => ({ mode, cold, resume })) };
}

async function recheckSettings(page, vm) {
  await button(page, "More actions").click();
  const refresh = page.waitForResponse(response => response.url() === vm.base + "/ui/fragments/settings");
  await button(page, "Recheck status").click();
  await (await refresh).finished();
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
}

async function settingsFlow(page, vm, width, height) {
  const settings = () => page.goto(vm.base + "/ui#settings");
  const style = () => vm.api("/settings/response-style");
  const loops = async () => (await vm.api("/settings/session-loops")).session_loops;
  const quick = async () => (await vm.api("/quick-agent/options")).quick_agent;
  const defaultProject = page.getByRole("combobox", { name: "Default project", exact: true });
  const checkWidth = () => page.evaluate(() => Math.max(0, document.documentElement.scrollWidth - innerWidth));

  await settings();
  const prompts = page.locator("#managed-prompt-settings");
  await prompts.locator("summary").click();
  const promptFields = await prompts.locator(".managed-prompt-group textarea").evaluateAll(fields => fields.map(field => field.name));
  const promptDefaults = (await vm.api("/settings/managed-prompts")).managed_prompts.defaults;
  assert.deepEqual(promptFields.sort(), Object.keys(promptDefaults).sort());
  assert.equal(promptFields.length, 21);
  const agentContext = prompts.locator('[name="agent_context"]');
  assert.equal(await prompts.locator("h4").first().textContent(), "Every managed run");
  const output = prompts.locator('[name="run_output"]');
  const reset = button(prompts, "Reset agent context");
  const comparison = field => field.locator("xpath=ancestor::div[@class='managed-prompt']").locator("[data-prompt-default]");
  assert.equal(await reset.isVisible(), false);
  assert.equal(await comparison(agentContext).isVisible(), false);
  await agentContext.fill("Agent %{unknown}");
  await button(page, "Save Tycho prompts").click();
  await prompts.getByRole("alert").getByText(/Unknown placeholder/).waitFor();
  await agentContext.fill("Agent %{agent_key}");
  await button(page, "Save Tycho prompts").click();
  await prompts.getByRole("alert").getByText(/parent_context/).waitFor();
  const promptTab = await page.context().newPage();
  await promptTab.goto(vm.base + "/ui#settings");
  const secondPrompts = promptTab.locator("#managed-prompt-settings");
  await secondPrompts.locator("summary").click();
  const resume = secondPrompts.locator('[name="resume"]');
  const resumeDraft = "Resume this agent with its current state.";
  await resume.fill(resumeDraft);
  const promptEndpoint = "/settings/managed-prompts";
  const staleRevision = (await vm.api(promptEndpoint)).managed_prompts.revision;
  const savedContext = "Agent %{agent_key} and %{parent_context}";
  await agentContext.fill(savedContext);
  await output.fill("Report the result.");
  await button(page, "Save Tycho prompts").click();
  await page.locator("#action-announcement").filter({ hasText: "Tycho prompts saved." }).waitFor();
  assert.equal(await prompts.locator("[data-configuration-status]").isVisible(), false);
  for (const field of [agentContext, output]) {
    assert(await comparison(field).isVisible());
    assert.equal(await comparison(field).textContent(), promptDefaults[await field.getAttribute("name")]);
  }
  for (const revision of [undefined, staleRevision]) {
    await vm.api(promptEndpoint, { method: "PATCH", body: { revision, prompts: { resume: resumeDraft } }, status: 409 });
  }
  await recheckSettings(promptTab, vm);
  assert.equal(await resume.inputValue(), resumeDraft);
  await button(promptTab, "Save Tycho prompts").click();
  await secondPrompts.getByRole("alert").getByText(/Settings changed/).waitFor();
  assert.equal(await resume.inputValue(), resumeDraft);
  const firstSave = (await vm.api(promptEndpoint)).managed_prompts.prompts;
  assert.equal(firstSave.agent_context, savedContext);
  assert.notEqual(firstSave.resume, resumeDraft);
  await button(promptTab, "Reload saved settings").click();
  await secondPrompts.getByText("Saved settings loaded. Review your draft before saving.").waitFor();
  assert.equal(await secondPrompts.locator('[name="agent_context"]').inputValue(), savedContext);
  assert.equal(await resume.inputValue(), resumeDraft);
  await button(promptTab, "Save Tycho prompts").click();
  await promptTab.locator("#action-announcement").filter({ hasText: "Tycho prompts saved." }).waitFor();
  await promptTab.reload();
  await secondPrompts.locator("summary").click();
  assert.equal(await secondPrompts.locator('[name="agent_context"]').inputValue(), savedContext);
  assert.equal(await resume.inputValue(), resumeDraft);
  await promptTab.close();
  await reset.click();
  await prompts.getByRole("alert").getByText(/Settings changed/).waitFor();
  assert.equal((await vm.api(promptEndpoint)).managed_prompts.prompts.agent_context, savedContext);
  await page.reload();
  await prompts.locator("summary").click();
  assert.equal(await agentContext.inputValue(), savedContext);
  const otherDraft = "Keep this draft.";
  await output.fill(otherDraft);
  await reset.click();
  await page.locator("#action-announcement").filter({ hasText: "Reset agent context to default." }).waitFor();
  assert.equal(await agentContext.inputValue(), promptDefaults.agent_context);
  assert.equal(await reset.isVisible(), false);
  assert.equal(await comparison(agentContext).isVisible(), false);
  assert.equal(await output.inputValue(), otherDraft);
  await recheckSettings(page, vm);
  assert.equal(await output.inputValue(), otherDraft);
  await page.reload();
  await prompts.locator("summary").click();
  assert.equal(await agentContext.inputValue(), promptDefaults.agent_context);
  assert.equal(await output.inputValue(), "Report the result.");
  assert(await comparison(output).isVisible());
  assert.equal(await prompts.locator("[data-prompt-reset]:visible").count(), 2);
  assert.equal(await checkWidth(), 0);
  await prompts.locator("summary").click();
  await button(page, "Edit response style").click();
  const policy = page.getByRole("textbox", { name: "Global policy" });
  await policy.fill("cancel this draft");
  await button(page, "Cancel").click();
  assert.equal((await style()).response_style.content, globalResume);
  await button(page, "Edit response style").click();
  assert.equal(await policy.inputValue(), globalResume);
  await policy.fill("x".repeat(65_537));
  const badStyle = page.waitForResponse(response => response.url() === vm.base + "/settings/response-style" &&
    response.request().method() === "PATCH");
  await button(page, "Save response style").click();
  assert.equal((await badStyle).status(), 400);
  await page.getByRole("alert").getByText("Response style must be 64 KB or smaller.").waitFor();
  assert.equal((await style()).response_style.content, globalResume);
  assert.equal((await policy.inputValue()).length, 65_537);
  await button(page, "Cancel").click();
  const otherTab = await page.context().newPage();
  await otherTab.goto(vm.base + "/ui#settings");
  await button(otherTab, "Edit response style").click();
  const styleDraft = otherTab.getByRole("textbox", { name: "Global policy" });
  await styleDraft.fill("Draft B");
  const stale = (await style()).response_style.revision;
  await button(page, "Edit response style").click();
  await policy.fill("Saved A");
  await button(page, "Save response style").click();
  await page.locator("#action-announcement").filter({ hasText: "Response style saved." }).waitFor();
  const endpoint = "/settings/response-style";
  for (const method of ["PATCH", "DELETE"]) {
    await vm.api(endpoint, { method, body: { revision: stale, content: "Stale" }, status: 409 });
  }
  await recheckSettings(otherTab, vm);
  if (!await styleDraft.isVisible()) await button(otherTab, "Edit response style").click();
  assert.equal(await styleDraft.inputValue(), "Draft B");
  const rejected = otherTab.waitForResponse(response => response.url() === vm.base + endpoint &&
    response.request().method() === "PATCH");
  await button(otherTab, "Save response style").click();
  assert.equal((await rejected).status(), 409);
  await otherTab.getByRole("alert").getByText(/Settings changed/).waitFor();
  assert.equal(await styleDraft.inputValue(), "Draft B");
  assert.equal((await style()).response_style.content, "Saved A");
  const capture = async (state, selector = "[data-response-style]") => {
    if (!process.env.CONFIGURATION_CAPTURE_DIR) return;
    await otherTab.locator(selector).evaluate(node => node.scrollIntoView({ block: "center" }));
    await otherTab.screenshot({ path: path.join(process.env.CONFIGURATION_CAPTURE_DIR, width + "-" + state + ".png") });
  };
  await capture("conflict");
  await button(otherTab, "Reload saved settings").click();
  assert.equal(await styleDraft.inputValue(), "Draft B");
  await button(otherTab, "Save response style").click();
  await otherTab.locator("#action-announcement").filter({ hasText: "Response style saved." }).waitFor();
  await capture("retry");
  await otherTab.reload();
  await button(otherTab, "Edit response style").click();
  assert.equal(await styleDraft.inputValue(), "Draft B");
  const staleProject = otherTab.getByRole("combobox", { name: "Default project", exact: true });
  await page.reload();
  await button(page, "Edit response style").click();
  await policy.fill(globalResume);
  await button(page, "Save response style").click();
  await page.locator("#action-announcement").filter({ hasText: "Response style saved." }).waitFor();
  await button(page, "Remove response style").click();
  await button(page, "Cancel").click();
  assert.equal((await style()).response_style.exists, true);
  await button(page, "Remove response style").click();
  await button(page, "Remove").click();
  await button(page, "Add response style").waitFor();
  assert.equal((await style()).response_style.exists, false);

  const oldDefault = (await vm.api("/settings/quick-agent")).quick_agent.revision;
  await staleProject.selectOption("atlas");
  await defaultProject.selectOption("boreal");
  await button(page, "Save default").click();
  await page.locator("#action-announcement").filter({ hasText: "Default project saved." }).waitFor();
  assert.equal((await quick()).default_project_key, "boreal");
  await recheckSettings(otherTab, vm);
  assert.equal(await staleProject.inputValue(), "atlas");
  await button(otherTab, "Save default").click();
  await button(otherTab, "Reload saved settings").waitFor();
  await recheckSettings(otherTab, vm);
  assert.equal(await staleProject.inputValue(), "atlas");
  await capture("default-conflict", "#setup-quick-default");
  await button(otherTab, "Reload saved settings").click();
  await otherTab.getByText(/Saved settings loaded/).waitFor();
  assert.equal(await staleProject.inputValue(), "atlas");
  await otherTab.getByText("Session loop defaults", { exact: true }).click();
  const otherDefaults = otherTab.locator("[data-loop-defaults]");
  const otherInterval = otherDefaults.getByRole("spinbutton", { name: "Default interval" });
  await otherInterval.fill("4");
  await otherTab.locator("summary").filter({ hasText: /^Prompt templates/ }).click();
  const otherTemplates = otherTab.locator("[data-loop-templates]");
  await button(otherTemplates, "Add prompt template").click();
  await otherTemplates.getByLabel("Template name").last().fill("Draft template");
  await vm.api("/settings/quick-agent", { method: "PATCH", body: { default_project_key: "atlas", revision: oldDefault }, status: 409 });
  const revision = (await vm.api("/settings/quick-agent")).quick_agent.revision;
  await vm.api("/settings/quick-agent", { method: "PATCH", body: { default_project_key: "private", revision }, status: 400 });
  assert.equal((await quick()).default_project_key, "boreal");
  assert(!(await quick()).projects.some(project => project.key === "private"));

  const defaults = page.locator("[data-loop-defaults]");
  const interval = defaults.getByRole("spinbutton", { name: "Default interval" });
  const time = defaults.getByLabel("Default stop time");
  await page.getByText("Session loop defaults", { exact: true }).click();
  assert.equal(await interval.inputValue(), "10");
  const previousLoops = await loops();
  await interval.fill("2");
  await time.fill("09:06");
  await defaults.getByRole("button", { name: "Save loop defaults" }).click();
  await page.locator("#action-announcement").filter({ hasText: "Loop defaults saved." }).waitFor();
  await recheckSettings(otherTab, vm);
  assert.equal(await otherInterval.inputValue(), "4");
  const staleDefaults = otherTab.waitForResponse(response => response.url().endsWith("/settings/session-loops/defaults"));
  await button(otherDefaults, "Save loop defaults").click();
  assert.equal((await staleDefaults).status(), 409);
  assert.equal((await loops()).interval_minutes, 2);
  await button(otherDefaults, "Reload saved settings").waitFor();
  await recheckSettings(otherTab, vm);
  await capture("loop-conflict", "[data-loop-defaults]");
  await button(otherDefaults, "Reload saved settings").click();
  await otherDefaults.getByText(/Saved settings loaded/).waitFor();
  assert.equal(await otherInterval.inputValue(), "4");
  await button(otherDefaults, "Save loop defaults").click();
  await otherTab.locator("#action-announcement").filter({ hasText: "Loop defaults saved." }).waitFor();
  assert.equal((await loops()).interval_minutes, 4);
  await capture("loop-retry", "[data-loop-defaults]");
  await page.reload();
  await page.getByText("Session loop defaults", { exact: true }).click();
  await interval.fill("2");
  await button(defaults, "Save loop defaults").click();
  await page.locator("#action-announcement").filter({ hasText: "Loop defaults saved." }).waitFor();
  await vm.api("/settings/session-loops/defaults", { method: "PATCH", body: { interval_minutes: 60, end_time: "09:10", version: (await loops()).defaults_version }, status: 400 });
  await vm.api("/settings/session-loops", { method: "PATCH", body: previousLoops, status: 409 });
  assert.equal((await loops()).interval_minutes, 2);
  await interval.fill("3");
  await defaults.getByRole("button", { name: "Cancel", exact: true }).click();
  assert.equal(await interval.inputValue(), "2");

  const templates = page.locator("[data-loop-templates]");
  const saveTemplates = templates.getByRole("button", { name: "Save templates" });
  const templatesSection = page.locator("summary").filter({ hasText: /^Prompt templates/ });
  const row = name => templates.locator("[data-loop-row]").filter({ has: page.getByText(name, { exact: true }) });
  await templatesSection.click();
  assert((await loops()).prompt_templates.some(template => template.key === "pull-request-review"));
  await templates.getByRole("button", { name: "Add prompt template" }).click();
  const added = row("New prompt template");
  await added.getByLabel("Template name").fill("Run fixture");
  await saveTemplates.click();
  await templates.getByRole("alert").getByText(/requires a name and a prompt/).waitFor();
  assert.equal(await added.getByLabel("Template name").inputValue(), "Run fixture");
  assert(!(await loops()).prompt_templates.some(template => template.key === "run-fixture"));
  await added.getByRole("textbox", { name: "Prompt", exact: true }).fill("CONFIGURATION-TURN-STALE-LOOP");
  await saveTemplates.click();
  await row("Run fixture").waitFor();
  assert.equal((await loops()).prompt_templates.find(item => item.key === "run-fixture").prompt, "CONFIGURATION-TURN-STALE-LOOP");
  await recheckSettings(otherTab, vm);
  assert.equal(await otherTemplates.getByLabel("Template name").last().inputValue(), "Draft template");
  assert.equal(await otherTemplates.getAttribute("data-version"), previousLoops.templates_version);
  await otherTab.close();
  const savedTemplate = row("Run fixture");
  await savedTemplate.locator("summary").click();
  await savedTemplate.getByLabel("Template name").fill("Canceled rename");
  await templates.getByRole("button", { name: "Cancel", exact: true }).click();
  await savedTemplate.locator("summary").click();
  assert.equal(await savedTemplate.getByLabel("Template name").inputValue(), "Run fixture");
  await savedTemplate.getByRole("button", { name: "Remove prompt template" }).click();
  await templates.getByRole("button", { name: "Cancel", exact: true }).click();
  assert.equal(await savedTemplate.count(), 1);
  assert.equal(await checkWidth(), 0);

  await vm.stop();
  await vm.start();
  await settings();
  assert.equal(await defaultProject.inputValue(), "boreal");
  assert.equal((await loops()).end_time, "09:06");
  assert.equal((await style()).response_style.exists, false);

  const quickForm = page.getByRole("dialog", { name: "New agent" });
  const project = quickForm.getByRole("combobox", { name: "Project", exact: true });
  const openQuick = async () => {
    const create = button(page, "Create");
    await create.press("ArrowDown");
    await page.getByRole("menuitem", { name: "New agent", exact: true }).press("Enter");
    await quickForm.getByRole("button", { name: "Options", exact: true }).click();
  };
  const quickURL = vm.base + "/ui#agents";
  const optionsRoute = vm.base + "/quick-agent/options";
  await page.goto(quickURL);
  await page.route(optionsRoute, route => route.abort(), { times: 1 });
  await openQuick();
  const draft = quickForm.getByRole("textbox", { name: "Prompt", exact: true });
  const name = quickForm.getByRole("textbox", { name: "Name (optional)" });
  await draft.fill("Keep this draft");
  await name.fill("Keep this name");
  await quickForm.getByRole("button", { name: "Retry options", exact: true }).click();
  await project.locator('option[value="boreal"]').waitFor({ state: "attached" });
  assert.equal(await project.inputValue(), "boreal");
  assert.deepEqual(await project.locator("option").evaluateAll(items => items.map(item => item.value)),
    ["atlas", "boreal", "legacy", "unavailable"]);
  await project.selectOption("legacy");
  const oldEffort = quickForm.getByRole("combobox", { name: "Effort" });
  assert.equal(await oldEffort.inputValue(), "legacy-effort");
  assert.equal(await oldEffort.locator("option:checked").innerText(), "legacy-effort · Saved");
  await project.selectOption("unavailable");
  const unavailable = quickForm.locator('select[name="agent"]');
  assert.equal(await unavailable.inputValue(), "unlisted-fixture-harness");
  assert.equal(await unavailable.locator("option:checked").innerText(), "unlisted-fixture-harness · Saved");
  assert.equal(await button(quickForm, "Create and run").isEnabled(), false);
  assert.equal(await button(quickForm, "Create").isEnabled(), false);
  const catalog = Promise.withResolvers();
  const catalogURL = vm.base + "/harnesses/codex/catalog";
  await page.route(catalogURL, async route => {
    await catalog.promise;
    await route.fulfill({ json: {
      model_suggestions: [
        { label: "Atlas Pro", value: "fixture/atlas" },
        { label: "Atlas Pro", value: "fixture/atlas-v2" },
      ],
      reasoning_effort_suggestions: ["medium", "high"],
    } });
  }, { times: 1 });
  const harness = quickForm.getByRole("combobox", { name: "Harness", exact: true });
  const model = quickForm.getByRole("combobox", { name: "Model", exact: true });
  const manual = quickForm.getByRole("textbox", { name: "Custom model ID" });
  try {
    await project.selectOption("atlas");
    assert.equal(await harness.locator("option:checked").innerText(), "Codex (codex)");
    await model.press("Home");
    await model.press("End");
    await model.press("Tab");
    assert.equal(await manual.evaluate(input => input === document.activeElement), true);
    await manual.fill("local/manual-id");
    await oldEffort.selectOption("high");
    catalog.resolve();
    await model.locator('option[value="fixture/atlas-v2"]').waitFor({ state: "attached" });
    assert.deepEqual(await model.locator("option").allTextContents(),
      ["Default", "Atlas Pro (fixture/atlas)", "Atlas Pro (fixture/atlas-v2)", "Custom ID…"]);
    assert.equal(await manual.inputValue(), "local/manual-id");
    assert.equal(await oldEffort.inputValue(), "high");
    assert.equal(await project.inputValue(), "atlas");
    assert.equal(await draft.inputValue(), "Keep this draft");
    assert.equal(await name.inputValue(), "Keep this name");
    await model.selectOption("fixture/atlas-v2");
    assert.equal(await model.inputValue(), "fixture/atlas-v2");
    assert.equal(await manual.isVisible(), false);
    await model.selectOption({ label: "Default" });
    assert.equal(await model.inputValue(), "");
    await harness.selectOption("claude");
    assert.equal(await harness.locator("option:checked").innerText(), "Claude Code (claude)");
    assert.equal(await model.locator('option[value="fixture/atlas-v2"]').count(), 0);
    assert.equal(await model.inputValue(), "");
    assert.equal(await draft.inputValue(), "Keep this draft");
  } finally {
    catalog.resolve();
  }
  await page.keyboard.press("Escape");
  await quickForm.waitFor({ state: "hidden" });
  await page.waitForFunction(() => document.activeElement?.getAttribute("aria-label") === "Create");

  await page.goto(vm.base + "/ui#project/atlas");
  await page.locator("#project-new-agent").waitFor();
  await page.locator("#project-new-agent").press("c");
  await quickForm.getByRole("button", { name: "Options", exact: true }).click();
  await project.locator('option[value="atlas"]').waitFor({ state: "attached" });
  assert.equal(await project.inputValue(), "atlas");
  await page.keyboard.press("Escape");
  await quickForm.waitFor({ state: "hidden" });

  const scoped = await openForm(page, vm.base, "atlas");
  const scopedProject = scoped.locator('select[name="project_key"]');
  await scopedProject.locator('option[value="atlas"]').waitFor({ state: "attached" });
  assert.equal(await scopedProject.inputValue(), "atlas");

  const boreal = vm.projects.find(project => project.key === "boreal");
  fs.renameSync(boreal.path, boreal.path + "-offline");
  try {
    await page.goto(quickURL);
    await openQuick();
    await project.locator('option[value="atlas"]').waitFor({ state: "attached" });
    assert.equal(await project.inputValue(), "atlas");
    assert.equal(await project.locator('option[value="boreal"]').count(), 0);
    assert.equal((await quick()).default_project_key, "boreal");
    assert.equal((await quick()).effective_project_key, "atlas");
    await page.keyboard.press("Escape");
  } finally {
    fs.renameSync(boreal.path + "-offline", boreal.path);
  }
  await settings();
  await defaultProject.selectOption("");
  await button(page, "Save default").click();
  await page.locator("#action-announcement").filter({ hasText: "Default project saved." }).waitFor();
  assert.equal((await quick()).default_project_key, null);

  const before = (await vm.api("/agents")).agents.length;
  const configured = await openForm(page, vm.base, "boreal");
  await configured.locator("#task-create-idle:enabled").waitFor();
  const prompt = configured.getByRole("textbox", { name: "Prompt", exact: true });
  assert.equal(await prompt.inputValue(), "Read the configured verification prompt.");
  assert.equal(await configured.getByRole("textbox", { name: "Custom model ID", exact: true }).inputValue(), "fixture/verify");
  assert.equal(await configured.getByRole("combobox", { name: "Effort" }).inputValue(), "high");
  assert.equal(await configured.getByRole("combobox", { name: "Response style" }).inputValue(), "template");
  assert.equal(await checkWidth(), 0);
  await button(configured, "Cancel").click();
  await page.waitForURL("**#project/boreal");
  assert.equal((await vm.api("/agents")).agents.length, before);

  const form = await openForm(page, vm.base);
  await button(form, "Create").click();
  await form.getByRole("alert").getByText("Prompt is required.").waitFor();
  assert.equal((await vm.api("/agents")).agents.length, before);
  await form.getByRole("textbox", { name: "Prompt", exact: true }).fill(coldLoopMarker);
  await form.getByRole("textbox", { name: "Name (optional)" }).fill("Reusable loop fixture");
  await form.getByRole("combobox", { name: "Response style" }).selectOption("disabled");
  const created = page.waitForResponse(response => response.url() === vm.base + "/agents" && response.request().method() === "POST");
  await button(form, "Create").click();
  const { agent } = await (await created).json();
  assert.equal(agent.status, "idle");
  assert.equal(agent.run_count, 0);
  assert.equal(agent.template_key, "custom");
  assert.equal(agent.model, "fixture/atlas");
  assert.equal(agent.reasoning_effort, "medium");
  assert.equal(agent.name, "Reusable loop fixture");
  const agentURL = vm.base + "/ui#agent/" + agent.key;
  await page.waitForURL(agentURL);
  // Tycho Next no longer shows a separate Start control: a created-but-unrun
  // agent's saved prompt is only reachable through the /start route directly.
  await vm.api("/agents/" + agent.key + "/start", { method: "POST", body: { client_request_id: randomUUID() } });
  const cold = await verifyTurn(vm, agent.key, coldLoopMarker, null, "disabled", false);

  await page.locator("#task-conversation-actions > summary").click();
  await page.getByRole("menuitem", { name: "Loop session", exact: true }).click();
  const loopForm = page.locator("#schedule-loop-form");
  const loopPick = loopForm.getByRole("combobox", { name: "Prompt template", exact: true });
  const loopPrompt = loopForm.getByRole("textbox", { name: "Prompt sent on every run", exact: true });
  await loopPick.selectOption("run-fixture");
  assert.equal(await loopPrompt.inputValue(), "CONFIGURATION-TURN-STALE-LOOP");
  assert.equal(await loopForm.getByRole("spinbutton", { name: "Run every" }).inputValue(), "2");
  assert.equal(await loopForm.getByLabel("Stop after", { exact: true }).inputValue(), "2031-03-10T09:06");

  const other = await page.context().newPage();
  try {
    await other.goto(vm.base + "/ui#settings");
    const otherForm = other.locator("[data-loop-templates]");
    await other.locator("summary").filter({ hasText: /^Prompt templates/ }).click();
    const otherRow = otherForm.locator("[data-loop-row]").filter({ has: other.getByText("Run fixture", { exact: true }) });
    await otherRow.locator("summary").click();
    await otherRow.getByRole("textbox", { name: "Prompt", exact: true }).fill(loopMarker);
    await button(otherForm, "Save templates").click();
    await other.locator("#action-announcement").filter({ hasText: "Prompt templates saved." }).waitFor();
    assert.equal((await loops()).prompt_templates.find(item => item.key === "run-fixture").prompt, loopMarker);

    const staleStart = page.waitForResponse(response => response.url() === vm.base + "/agents/" + agent.key + "/loop-schedule" &&
      response.request().method() === "POST");
    await button(loopForm, "Start loop now").click();
    assert.equal((await staleStart).status(), 409);
    await loopForm.getByRole("alert").getByText(/The prompt template changed/).waitFor();
    assert.equal((await vm.api("/schedules")).schedules.length, 0);
    await other.reload();
    await other.locator("summary").filter({ hasText: /^Prompt templates/ }).click();
    const removable = otherForm.locator("[data-loop-row]").filter({ has: other.getByText("Wait for PR review", { exact: true }) });
    await removable.locator("summary").click();
    await button(removable, "Remove prompt template").click();
    await button(otherForm, "Save templates").click();
    await other.locator("#action-announcement").filter({ hasText: "Prompt templates saved." }).waitFor();
    assert.deepEqual((await loops()).prompt_templates.map(item => item.key), ["run-fixture"]);
  } finally { await other.close(); }

  await page.reload();
  await loopPrompt.waitFor();
  assert.equal(await loopPrompt.inputValue(), loopMarker);
  assert.equal(await loopPick.locator('option[value="pull-request-review"]').count(), 0);
  await button(loopForm, "Start loop now").click();
  await page.waitForURL(agentURL);
  const resumed = await verifyTurn(vm, agent.key, loopMarker, null, "disabled", true, cold.session);
  const scheduled = await vm.api("/schedules");
  const loop = scheduled.schedules.find(item => item.last_target_key === agent.key);
  assert.equal(loop.cron, "*/2 * * * *");
  assert(scheduled.daemon.pid);
  const launches = vm.captures().length;
  vm.clock("2031-03-10T09:06:00Z");
  const expired = await poll(async () => {
    const { schedule } = await vm.api("/schedules/" + loop.key);
    return schedule.last_status === "expired" && schedule;
  }, "loop cutoff");
  assert.equal(expired.status, "stopped");
  assert.equal(vm.captures().length, launches);

  return { viewport: [width, height], managedPrompts: { fields: 21, staleSave: 409, draftMergedAfterReload: true },
    styleEditor: ["cancel", "oversize 400", "remove confirms", "removed after restart"],
    quickDefault: ["save Boreal", "reject hidden", "retry options", "ordered projects", "keep old effort", "keep missing harness",
      "preserve draft and name", "scope Atlas", "fallback Atlas", "clear"],
    fullForm: ["optional name", "required prompt", "configured defaults", "cancel", "create idle", "start saved run"],
    geometry: { horizontalOverflowCssPixels: 0 },
    loop: { defaults: [2, "09:06"], badIntervalStatus: 400, templates: ["add", "invalid draft", "cancel", "edit", "remove"],
      staleLaunchStatus: 409, cron: loop.cron, daemonStarted: true, cutoff: expired.status, cold, resumed } };
}

async function main() {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-configuration-")));
  let browser;
  try {
    browser = await chromium.launch({ executablePath: process.env.CHROME_PATH ||
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", env: { HOME: root, TMPDIR: root, PATH: toolPath } });
    console.log(JSON.stringify({ chrome: browser.version(), target, ruby, originalPin: original ? pin : undefined }));
    for (const [width, height] of viewports) {
      const vm = await fixture(path.join(root, String(width)));
      const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
        isMobile: width === 390, hasTouch: width === 390, colorScheme: "dark", timezoneId: "UTC",
        reducedMotion: "reduce", serviceWorkers: "block" });
      await context.route("**/*", route => new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
      context.setDefaultTimeout(10000);
      try {
        await vm.start();
        const page = await context.newPage();
        console.log(JSON.stringify(await styleFlow(page, vm, width, height)));
        if (!original) console.log(JSON.stringify(await settingsFlow(page, vm, width, height)));
      } finally {
        await context.close();
        await vm.stop();
      }
    }
  } finally {
    await browser?.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

main().catch(error => { console.error(error.stack); process.exitCode = 1; });
