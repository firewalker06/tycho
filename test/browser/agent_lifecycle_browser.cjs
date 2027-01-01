"use strict";

const { readCatalog, writeCatalog, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");

const reference = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const [target, input] = process.argv.slice(2);
assert(["--original", "--original-style", "--ruby", "--binary"].includes(target) && input,
  "Usage: agent_lifecycle_browser.cjs --original[-style] REPOSITORY | --ruby SERVER_RB | --binary EXECUTABLE");
const product = path.resolve(input);
const styleOnly = target === "--original-style";
const original = target === "--original" || styleOnly;
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gemPath = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const plan = [];
const observations = {};

function check(width, name, actual, expected = true) {
  const id = target.slice(2) + ":" + width + ":" + name;
  plan.push({ check: id, samples: 1, op: "eq", expect: expected });
  observations[id] = [actual];
  assert.equal(actual, expected, id);
}

async function until(label, attempt, timeout = 18000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const value = await attempt();
    if (value) return value;
    await delay(120);
  }
  throw new Error("Timed out: " + label);
}

async function host(root, source) {
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const worker = path.join(root, "codex");
  fs.mkdirSync(root, { mode: 0o700 });
  for (const dir of [home, state]) fs.mkdirSync(dir, { mode: 0o700 });
  fs.copyFileSync(path.join(__dirname, "../fixtures/lifecycle_codex.rb"), worker);
  fs.chmodSync(worker, 0o700);
  const keys = original ? ["parent", "child", "held", "late"] : ["parent", "child", "held", "late", "inquiry"];
  const projects = keys.map(key => {
    const workspace = path.join(root, key);
    fs.mkdirSync(workspace, { mode: 0o700 });
    return { key, name: key, agent: "codex", path: workspace };
  });
  const config = path.join(root, "hq.yml");
  const schedules = path.join(root, "schedules.yml");
  const token = randomUUID();
  fs.writeFileSync(config, JSON.stringify({ projects }), { mode: 0o600 });
  const catalog = path.join(state, "catalog.json");
  writeCatalog(catalog, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  fs.writeFileSync(schedules, "schedules: []\n", { mode: 0o600 });
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const port = listener.address().port;
  await new Promise(resolve => listener.close(resolve));
  const origin = "http://127.0.0.1:" + port;
  const env = { HOME: home, TMPDIR: root, PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter) };
  const command = original ? [ruby, path.join(source, "test/browser/project_creation_server.rb"),
    "serve", "--host", "127.0.0.1", "--port", String(port)] : target === "--ruby" ? [ruby, product] : [product];
  if (original) Object.assign(env, {
    GEM_PATH: gemPath, TYCHO_HOME: state, TYCHO_LOGS_ROOT: path.join(state, "logs"),
    TYCHO_CONFIG_PATH: config, TYCHO_SCHEDULES_PATH: schedules, TYCHO_REMOTE_TOKEN: token,
    TYCHO_PROJECT_TEST_HOME: home, TYCHO_RESPONSE_STYLE_PATH: path.join(state, "response-style.md"),
    TYCHO_CODEX_BIN: worker, TYCHO_GH_BIN: "/usr/bin/false",
  });
  else {
    Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: worker });
    writeSetting(path.join(state, "harnesses.json"), JSON.stringify({ custom_harnesses: [{
      key: "fixture-harness", adapter: "codex", execution_command: ["env", "LIFECYCLE_WRAPPER=registry", worker],
      prompt_transport: { version: 1, mode: "stdin" },
    }], harness_catalogs: {
      codex: { reasoning_efforts: ["high"] },
      "fixture-harness": { reasoning_efforts: ["deep"] },
    } }), { mode: 0o600 });
  }

  async function api(route, body, method = body ? "POST" : "GET", expected) {
    const options = { method, headers: { Authorization: "Bearer " + token }, signal: AbortSignal.timeout(10000) };
    if (body) {
      options.body = JSON.stringify(body);
      options.headers["Content-Type"] = "application/json";
    }
    const response = await fetch(origin + route, options);
    const value = await response.json();
    assert(expected ? [expected].flat().includes(response.status) : response.ok, method + " " + route + ": " + response.status + " " + (value.error || ""));
    return value;
  }

  let process, closed;
  async function start() {
    process = spawn(command[0], command.slice(1), { cwd: source || root, env, stdio: ["ignore", "ignore", "pipe"] });
    closed = once(process, "close");
    let errors = "";
    process.stderr.on("data", chunk => { errors = (errors + chunk).slice(-2500); });
    await until("fixture host", async () => {
      assert(process.exitCode === null, "Host stopped: " + errors);
      return api("/projects").catch(() => null);
    });
  }
  async function stop() {
    if (!process) return;
    const child = process;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 4800);
    try { await closed; } finally { clearTimeout(timer); process = null; }
  }

  const create = async (name, fields = {}) => (await api("/agents", {
    project_key: "parent", agent: "codex", template_key: "custom",
    name, prompt: "Lifecycle parent task", ...fields,
  })).agent;
  const detail = async key => (await api("/agents/" + key)).agent;
  const conversation = async key => api("/agents/" + key + "/conversation");
  const complete = (key, runs) => until("terminal run " + runs, async () => {
    const agent = await detail(key);
    return agent.run_count === runs && !agent.running && agent.finished_at ? agent : null;
  }, 35000);
  const traces = key => {
    const trace = path.join(root, key, "trace.jsonl");
    return fs.existsSync(trace) ? fs.readFileSync(trace, "utf8").trim().split("\n").filter(Boolean).map(line => JSON.parse(line)) : [];
  };
  return { origin, token, api, start, stop, create, detail, conversation, complete, traces, catalog,
    release: key => fs.writeFileSync(path.join(root, key, "release"), "") };
}

async function originalResponseStyle(vm) {
  await vm.api("/settings/response-style", { content: "LIFECYCLE-STYLE-FIXTURE" }, "PATCH");
  const modes = {};
  for (const [mode, project] of [["global", "parent"], ["disabled", "child"]]) {
    const agent = await vm.create("Response style " + mode, { project_key: project, response_style_mode: mode, start: true });
    const first = await vm.complete(agent.key, 1);
    const traces = vm.traces(project);
    assert.equal(traces.length, 1);
    assert.equal(first.status, "succeeded");
    assert.equal(traces[0].schema, true);
    assert.equal(traces[0].style_marker, mode === "global");
    modes[mode] = { status: first.status, runs: first.run_count, schema: traces[0].schema, style_marker: traces[0].style_marker };

    const next = mode === "global" ? "disabled" : "global";
    const route = "/agents/" + agent.key;
    await vm.api(route, { response_style_mode: next }, "PATCH");
    await vm.api(route + "/messages", { prompt: "Check the new response style", client_request_id: randomUUID(), start: true });
    const resumed = await vm.complete(agent.key, 2);
    const later = vm.traces(project);
    assert.equal(later.length, 2);
    assert.equal(resumed.status, "succeeded");
    assert.equal(resumed.session_id, first.session_id);
    assert.equal(later[1].resume, true);
    assert.equal(later[1].session, traces[0].session);
    assert.equal(later[1].schema, true);
    assert.equal(later[1].style_marker, next === "global");
    modes[mode].after_edit = { mode: next, status: resumed.status, runs: resumed.run_count,
      same_session: true, schema: later[1].schema, style_marker: later[1].style_marker };
  }
  console.log(JSON.stringify({ reference, modes }));
}

const routeFor = agent => "#agent/" + encodeURIComponent(agent.key);
async function delegationGroup(browser, vm, width, height, nestedGroup) {
  const page = await browser.newPage({ viewport: { width, height }, isMobile: width === 390, hasTouch: width === 390 });
  const root = await vm.create("Design System Audit and Release Verification", { start: true });
  await vm.complete(root.key, 1);
  const child = await vm.create("Check tests", { project_key: "child", parent_agent_key: root.key, start: true });
  await vm.complete(child.key, 1);
  const held = { project_key: "held", parent_agent_key: nestedGroup ? child.key : root.key, prompt: "Lifecycle worker held", start: true };
  try {
    await vm.create("Review changes for the narrowest supported mobile device", held);
    await page.goto(vm.origin + "/ui#agents");
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    const tree = page.locator('.catalog-delegates[data-tree="' + root.key + '"]');
    const toggle = tree.locator(":scope > summary");
    const nested = tree.locator(".catalog-delegates > summary").last();
    const childLink = tree.getByRole("link", { name: child.name, exact: true });
    const group = tree.locator("..");
    const badge = group.locator(":scope > a .delegated-running-count");
    const snapshot = async state => {
      if (process.env.LIFECYCLE_CAPTURES) await page.screenshot({
        path: path.join(process.env.LIFECYCLE_CAPTURES, width + (nestedGroup ? "-nested-" : "-direct-") + state + ".png")
      });
    };
    async function verify(open, running) {
      await until("delegation state", async () => await toggle.getAttribute("aria-expanded") === String(open));
      assert.equal(await toggle.getAttribute("aria-label"), (open ? "Hide " : "Show ") + root.name + " with 2 delegated agents");
      assert.equal(await toggle.innerText(), "2");
      assert.equal(await badge.innerText(), String(running));
      assert.equal(await childLink.isVisible(), open);
    }
    await toggle.waitFor();
    await verify(false, 1);
    await snapshot("collapsed");
    await toggle.press("Enter");
    await verify(true, 1);
    if (nestedGroup) {
      assert.equal(await nested.innerText(), "1");
      await nested.click();
    }
    await group.getByText(/^Review changes/).first().waitFor();
    assert(await group.evaluate(node => node.scrollWidth <= node.clientWidth && node.getBoundingClientRect().right <= innerWidth));
    assert(await tree.locator("li").evaluateAll(rows => rows.length === 2 && rows.every(row =>
      getComputedStyle(row).borderRadius === "0px" && getComputedStyle(row).borderTopWidth === "1px" &&
      getComputedStyle(row.parentElement).borderLeftWidth === "2px")));
    await snapshot("expanded");
    await vm.api("/agents/" + child.key + "/messages", {
      prompt: "Lifecycle worker held", start: true, client_request_id: randomUUID()
    });
    await until("both descendants running", async () => await badge.innerText() === "2");
    await verify(true, 2);
    await toggle.click();
    await verify(false, 2);
    vm.release("child");
    await until("one descendant running", async () => await badge.innerText() === "1");
    await verify(false, 1);
    await page.reload();
    await toggle.waitFor();
    await verify(false, 1);
    await toggle.press("Space");
    await verify(true, 1);
  } finally {
    vm.release("child");
    vm.release("held");
    await page.close();
  }
}

async function trial(browser, vm, width, height) {
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", isMobile: width === 390, hasTouch: width === 390, serviceWorkers: "block" });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(14000);
  const where = hash => vm.origin + "/ui" + hash;
  const open = hash => page.goto(where(hash));
  const button = name => page.getByRole("button", { name, exact: true });
  const title = name => page.getByRole("heading", { name, exact: true }).first().waitFor();
  const form = original ? "#agent-form" : "[data-agent-settings]";
  const settings = name => page.locator(form + ' [name="' + name + '"]');
  const active = async key => (await vm.api("/agents")).agents.some(agent => agent.key === key);
  const archived = async key => (await vm.api("/agents/archived")).agents.some(agent => agent.key === key);
  const confirm = () => page.locator(original ? "[data-confirmation-accept]" : "#agent-archive-confirmation [type=submit]");
  const dismiss = () => page.locator(original ? "[data-confirmation-cancel]" : '#agent-archive-confirmation [data-lifecycle="cancel"]');
  const client = Math.floor(width);
  async function confirmAfterNavigation(agent, tab) {
    const path = vm.origin + "/ui/fragments/agents/archive-review/confirm";
    const pending = Promise.withResolvers();
    const row = page.getByRole("link", { name: agent.name, exact: true });
    const select = name => page.locator('[data-catalog-tab="' + name + '"]').click();
    const announcement = page.locator("#action-announcement").filter({ hasText: "Archive complete." });
    await announcement.waitFor({ state: "hidden" });
    await page.route(path, async route => {
      await pending.promise;
      await route.continue();
    }, { times: 1 });
    try {
      await Promise.all([page.waitForRequest(path), confirm().click()]);
      await page.evaluate(() => { location.hash = "#agents"; });
      await row.waitFor();
      if (tab === "archived") {
        await select("archived");
        await row.waitFor({ state: "hidden" });
        await page.locator(".catalog-agent > a").first().waitFor();
      }
      const refresh = page.waitForRequest(request => {
        const url = new URL(request.url());
        return url.pathname === "/ui/fragments/catalog" &&
          (url.searchParams.get("archived") === "true") === (tab === "archived");
      });
      pending.resolve();
      await Promise.all([refresh, announcement.waitFor()]);
      await row.waitFor({ state: tab === "archived" ? "visible" : "hidden" });
      assert.equal(await page.locator('[data-catalog-tab="' + tab + '"]').getAttribute("aria-pressed"), "true");
      assert.doesNotMatch(await page.locator("#agent-bulk-result").textContent(), /Archived \d/);
      if (tab === "agents") {
        await capture("late-archive-agents");
        await select("archived");
      }
      await row.waitFor();
      assert.equal(await row.count(), 1);
      if (tab === "archived") await capture("late-archive-archived");
      await select("agents");
      await row.waitFor({ state: "hidden" });
      assert.equal(page.url(), where("#agents"));
    } finally { pending.resolve(); }
  }
  async function rejectWhilePending(url, method, action, pending) {
    const held = Promise.withResolvers();
    const matches = request => request.url() === url && request.method() === method;
    let requests = 0;
    await page.route(url, async route => {
      if (!matches(route.request())) return route.fallback();
      requests++;
      await held.promise;
      await route.fulfill({ status: 422, json: { error: "Fixture action refused." } });
    });
    try {
      await Promise.all([page.waitForRequest(matches), action.click()]);
      const busy = page.getByRole("button", { name: pending, exact: true });
      await busy.waitFor();
      assert(await busy.isDisabled());
      assert(await settings("name").isDisabled());
      await page.locator(form).evaluate(node => node.requestSubmit());
      await capture(method === "PATCH" ? "saving" : "cloning");
    } finally {
      held.resolve();
      await page.unrouteAll({ behavior: "wait" });
    }
    assert.equal(requests, 1);
    await page.getByRole("alert").getByText("Fixture action refused.").waitFor();
    assert(await action.isEnabled());
  }
  async function capture(name, control) {
    if (control) {
      await control.click({ trial: true });
      const fits = await control.evaluate(element => {
        const bounds = element.getBoundingClientRect();
        return bounds.width > 0 && bounds.left >= -1 && bounds.right <= innerWidth + 1;
      });
      check(client, name + "-control-within-viewport", fits);
    }
    check(client, name + "-horizontal-overflow-css-px", await page.evaluate(() =>
      Math.max(0, document.documentElement.scrollWidth - innerWidth)), 0);
    if (process.env.LIFECYCLE_CAPTURES) await page.screenshot({ path: path.join(process.env.LIFECYCLE_CAPTURES, target.slice(2) + "-" + width + "-" + name + ".png") });
  }

  async function archiveActionsFit(dialog, focused) {
    const actions = await dialog.locator(".lifecycle-actions button").evaluateAll(controls => controls.map(control => {
      const rect = control.getBoundingClientRect();
      const clip = control.closest("dialog").getBoundingClientRect();
      const style = getComputedStyle(control);
      const ring = style.outlineStyle === "none" ? 0 : parseFloat(style.outlineWidth) + parseFloat(style.outlineOffset);
      const x = rect.left + rect.width / 2;
      return { text: control.textContent, active: document.activeElement === control, ring,
        fits: rect.left - ring >= clip.left && rect.right + ring <= clip.right &&
          rect.top - ring >= clip.top && rect.bottom + ring <= clip.bottom,
        hit: [rect.top + 2, rect.top + rect.height / 2, rect.bottom - 2].every(y =>
          control.contains(document.elementFromPoint(x, y))) };
    }));
    assert.equal(actions.length, 2);
    assert(actions.every(action => action.fits && action.hit), JSON.stringify(actions));
    if (focused) assert(actions.some(action => action.text === focused && action.active && action.ring >= 2), JSON.stringify(actions));
  }

  try {
    const parent = await vm.create("Lifecycle parent", { start: true });
    const first = await vm.complete(parent.key, 1);
    const timeline = await vm.conversation(parent.key);
    const firstBlock = (timeline.run_summaries || timeline.conversation.filter(block => block.kind === "run_summary"))[0];
    const firstSummary = firstBlock.metadata.summary_id || firstBlock.created_at;
    const summaryPath = routeFor(parent) + "/summary/" + encodeURIComponent(firstSummary);
    await open(routeFor(parent));
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await button("Save").click();

    await page.locator(original ? "#header-more-button" : 'summary[aria-label="Conversation actions"]').click();
    await page.locator(original ? "[data-edit-agent]:visible" : 'a[href$="/edit"]:visible').filter({ hasText: "Edit agent" }).click();
    await settings("name").fill("Discard this name");
    await capture("edit", settings("name"));
    await page.getByText("Cancel", { exact: true }).filter({ visible: true }).click();
    check(width, "cancel-keeps-saved-name", (await vm.detail(parent.key)).name, parent.name);
    await open(routeFor(parent) + "/edit");
    await settings("name").fill("Lifecycle parent edited");
    await settings("prompt").fill("An edited future prompt");
    await page.locator(form + " summary").first().click();
    await settings("reasoning_effort").selectOption("high");
    await settings("response_style_mode").selectOption("disabled");
    if (!original) {
      await rejectWhilePending(vm.origin + "/agents/" + parent.key, "PATCH", button("Save agent"), "Saving…");
      assert.equal(await settings("name").inputValue(), "Lifecycle parent edited");
      assert.equal(await settings("prompt").inputValue(), "An edited future prompt");
    }
    await button("Save agent").click();
    await page.waitForURL(where(routeFor(parent)));
    if (!original) await page.locator('[data-agent-result][data-title="Lifecycle parent edited"]').waitFor();
    const edited = await vm.detail(parent.key);
    check(width, "edit-persisted", edited.name === "Lifecycle parent edited" && edited.prompt === "An edited future prompt" &&
      edited.reasoning_effort === "high" && (edited.response_style_mode === "disabled" || edited.response_style === false));
    check(width, "edit-preserves-run-and-native-session", edited.current_run_id === first.current_run_id && edited.session_id === first.session_id);

    const child = await vm.create("Lifecycle child", { project_key: "child", prompt: "Lifecycle child task", parent_agent_key: parent.key });
    if (!original) {
      await open("#agents");
      const tree = page.locator(".catalog-delegates[data-tree='" + parent.key + "']");
      const caret = tree.locator(":scope > summary");
      await caret.waitFor();
      const row = tree.getByRole("link", { name: child.name, exact: true });
      check(width, "delegated-catalog-child-collapsed", await row.isVisible(), false);

      const parentBox = page.getByRole("checkbox", { name: "Select " + edited.name, exact: true });
      const childBox = tree.getByRole("checkbox", { name: "Select " + child.name, exact: true });
      await button("Select agents").press("Enter");
      await parentBox.press("Space");
      const box = await parentBox.boundingBox();
      const toggle = await caret.boundingBox();
      check(width, "delegated-controls-aligned", box.width === 20 && toggle.width >= 44 &&
        Math.abs(box.y + box.height / 2 - toggle.y - toggle.height / 2) < 1);
      check(width, "selection-keeps-tree-closed", await parentBox.isChecked() && !await row.isVisible());
      await caret.click();
      await row.waitFor();
      await childBox.check();
      await capture("delegated-selection", childBox);
      await caret.press("Enter");
      check(width, "collapse-keeps-selection", !await row.isVisible() && await page.locator("#agent-selection").innerText() === "2 selected");
      await caret.press("Space");
      check(width, "delegated-catalog-child-disclosed", await row.isVisible() && await childBox.isChecked() && await parentBox.isChecked());
      await childBox.uncheck();
      await parentBox.press("Space");
      check(width, "clear-keeps-tree-open", await row.isVisible() && await page.locator("#agent-selection").innerText() === "0 selected" &&
        page.url() === where("#agents"));
      await row.click();
      await page.waitForURL(where(routeFor(child)));
    }
    await open(routeFor(parent));
    if (original) await page.reload();
    const linked = page.locator(original ? "[data-toggle-linked-agents]" : "#task-linked-agents");
    const flyout = page.locator(original ? "#agent-linked-agents-flyout" : "#task-linked-picker");
    if (!original) {
      const prompt = page.locator("#task-turn-prompt");
      const skill = page.locator("#task-skill-button");
      const picker = page.locator("#task-skill-picker");
      const actions = page.getByRole("group", { name: "Prompt actions", exact: true });
      assert.equal(await actions.getByLabel("Agent resources").count(), 0);
      assert.equal(await actions.getByText("Discard draft").count(), 0);
      await prompt.fill("Review the draft.");
      await page.locator("#task-upload-input").setInputFiles({ name: "draft.txt", mimeType: "text/plain", buffer: Buffer.from("Draft") });
      await page.getByRole("button", { name: "Remove draft.txt", exact: true }).waitFor();
      assert.equal(await page.locator("#task-discard-confirmation, #task-discard-draft, #task-dock-resources").count(), 0);
      const send = page.locator("#task-send-prompt");
      const position = await send.boundingBox();
      await linked.press("Enter");
      await flyout.getByText("1 agent", { exact: true }).waitFor();
      assert(await flyout.getByRole("link").first().evaluate(link =>
        getComputedStyle(link).color === getComputedStyle(link.closest(".linked-copy")).color));
      assert.equal(await linked.locator("[data-link-count]").innerText(), "1");
      await skill.click();
      await picker.waitFor();
      assert.equal(await linked.getAttribute("aria-expanded"), "false");
      await linked.click();
      assert.equal(await picker.isVisible(), false);
      assert.deepEqual(await send.boundingBox(), position);
      const bounds = await flyout.boundingBox();
      assert(bounds.y >= 0 && bounds.y + bounds.height <= position.y);
      await linked.click();
      assert.equal(await flyout.isVisible(), false);
      await linked.press("Enter");
      await page.keyboard.press("Escape");
      assert.equal(await linked.getAttribute("aria-expanded"), "false");
      assert(await linked.evaluate(node => node === document.activeElement));
      await skill.click();
      await page.locator("#title").click();
      assert.equal(await picker.isVisible(), false);
      assert.equal(await prompt.inputValue(), "Review the draft.");
      assert.match(await page.locator("#task-upload-list").innerText(), /draft.txt/);
    }
    await linked.click();
    await flyout.getByRole("link", { name: /Lifecycle child/ }).click();
    await page.waitForURL(where(routeFor(child)));
    if (original) await linked.click();
    else {
      const shortcut = page.getByRole("button", { name: "Show linked agents" });
      await page.reload();
      await shortcut.waitFor();
      await page.locator("#task-editor-open").click();
      assert(await shortcut.isDisabled());
      await page.locator(width >= 900 ? "#task-editor-open" : "#task-editor-close").click();
      await shortcut.click();
    }
    await flyout.getByText("Started by", { exact: true }).waitFor();
    await capture("linked", linked);
    const linkedParent = (await vm.detail(child.key)).delegation.parent;
    check(width, "linked-parent-has-same-key", linkedParent.agent_key || linkedParent.key, parent.key);
    await flyout.getByRole("button", { name: "Disconnect delegation reports" }).click();
    await button("Disconnect").click();
    await until("disconnected", async () => (await vm.detail(child.key)).delegation.parent.connected === false);
    if (original) {
      await page.reload();
      await linked.click();
    }
    const history = flyout.getByText(/Archived or disconnected/);
    if (!original && !await flyout.isVisible()) await linked.click();
    if (!original) {
      assert.equal(await linked.locator("[data-link-count]").innerText(), "0");
      assert.equal(await flyout.getByRole("button", { name: "Reconnect delegation reports" }).isVisible(), false);
    }
    await history.click();
    const reconnect = flyout.getByRole("button", { name: "Reconnect delegation reports" });
    await reconnect.waitFor();
    if (!original) await flyout.getByText(/Reports disconnected/).waitFor();
    if (original) await vm.api("/agents/" + child.key + "/delegation", { connected: true }, "PATCH");
    else await reconnect.click();
    await until("reconnected", async () => (await vm.detail(child.key)).delegation.parent.connected === true);
    check(width, "connection-id-retained", Boolean((await vm.detail(child.key)).delegation.parent.relationship_id));

    const childIntent = { parent_agent_key: parent.key, client_request_id: randomUUID() };
    await vm.api("/agents/" + child.key + "/start", childIntent);
    await vm.complete(child.key, 1);
    const resumed = await vm.complete(parent.key, 2);
    await open(routeFor(parent));
    await page.getByText("Child delivered a structured result", { exact: true }).first().waitFor();
    const parentResume = vm.traces("parent").filter(run => run.session === first.session_id && run.resume);
    if (original) {
      check(width, "callback-visible-and-parent-turn-recorded", resumed.run_count, 2);
      check(width, "callback-turn-retains-original-session-id", resumed.session_id === first.session_id);
      console.log("Reference callback native outcome:", resumed.status, "fixture resumes:", parentResume.length);
    } else {
      check(width, "callback-resumes-the-same-native-session-once", parentResume.length, 1);
      check(width, "callback-delivers-structured-fields-to-native-input", parentResume[0].structured_report);
      check(width, "disabled-style-keeps-result-schema", parentResume[0].schema);
      check(width, "disabled-style-callback-run-succeeds", resumed.status, "succeeded");
    }
    if (!original) {
      await page.locator('[data-delegation-event="delegation_callback"]').getByRole("link", { name: "Fixture result link", exact: true }).waitFor();
      const parentTimeline = await vm.conversation(parent.key);
      const parentHistory = parentTimeline.conversation;
      const callbackResult = parentTimeline.run_summaries.find(block => block.metadata.summary_id === resumed.current_run_id);
      check(width, "disabled-style-callback-saves-structured-result", callbackResult?.metadata.status === "success" &&
        callbackResult.metadata.summary_sections?.some(section => section.text === "## Structured fixture output") &&
        callbackResult.metadata.attachments?.some(attachment => attachment.title === "Fixture result link"));
      const blocks = parentHistory.filter(block => block.kind.startsWith("delegation_"));
      check(width, "callback-used-protected-queue-work", parentHistory.some(block => block.kind === "queue_read" &&
        block.metadata.prompt_queue_entries.some(entry => entry.source === "delegation_callback" && entry.protected)));
      check(width, "callback-creation-and-result-order", blocks.map(block => block.metadata.event || block.kind).join(","),
        "agent_created,delegation_callback");
      check(width, "callback-report-has-run-and-session-ids", Boolean(blocks.at(-1).metadata.delegation_report.native_session_id &&
        blocks.at(-1).metadata.delegation_report.run_id && blocks.at(-1).metadata.delegation_report.report_id));
      await vm.stop();
      await vm.start();
      await vm.api("/agents/" + child.key + "/start", childIntent);
      await delay(350);
      check(width, "callback-restart-and-retry-no-second-resume",
        vm.traces("parent").filter(run => run.resume && run.session === first.session_id).length, 1);
      const edge = (await vm.detail(child.key)).delegation.parent;
      await vm.api("/agents/" + child.key + "/messages", {
        prompt: "Direct instruction from the user", start: true, client_request_id: randomUUID()
      });
      await vm.complete(child.key, 2);
      const taken = (await vm.detail(child.key)).delegation.parent;
      check(width, "direct-user-takeover-advances-generation", taken.owner === "user" &&
        taken.relationship_id === edge.relationship_id && taken.ownership_generation > edge.ownership_generation);
      const reclaim = {
        parent_agent_key: parent.key, prompt: "Lifecycle child task again", start: true, client_request_id: randomUUID()
      };
      const accepted = await vm.api("/agents/" + child.key + "/messages", reclaim);
      const replayed = await vm.api("/agents/" + child.key + "/messages", reclaim);
      await vm.complete(child.key, 3);
      await vm.complete(parent.key, 3);
      check(width, "parent-reclaim-resumes-one-run", replayed.replayed && replayed.run_id === accepted.run_id &&
        (await vm.detail(child.key)).delegation.parent.owner === "parent" &&
        vm.traces("parent").filter(run => run.resume && run.session === first.session_id).length === 2);
    }

    if (original) {
      await open(routeFor(parent) + "/archive");
    } else {
      await open(routeFor(parent));
      await page.locator("#task-conversation-actions > summary").click();
      await page.getByRole("menuitem", { name: "Archive agent", exact: true }).click();
      await page.waitForURL(where(routeFor(parent) + "/archive"));
    }
    const shortLandscape = !original && width === 390;
    if (!original) {
      if (shortLandscape) await page.setViewportSize({ width: 740, height: 320 });
      const previewPath = vm.origin + "/ui/fragments/agents/archive-review";
      const previewReady = Promise.withResolvers();
      await page.route(previewPath, async route => {
        await previewReady.promise;
        if (!shortLandscape) return route.continue();
        const reply = await route.fetch();
        const data = await reply.json();
        const rows = Array.from({ length: 16 }, (_, i) => "<li>Selected agent " + (i + 1) + "</li>").join("");
        assert(data.html.includes("</ul>"));
        data.html = data.html.replace("</ul>", rows + "</ul>");
        await route.fulfill({ response: reply, json: data });
      }, { times: 1 });
      const delegate = page.getByRole("checkbox", { name: child.name, exact: true });
      try {
        const requested = page.waitForRequest(previewPath);
        await button("Archive selected").focus();
        await page.keyboard.press("Enter");
        await requested;
        assert(await delegate.isDisabled());
        await capture("preparing-archive");
      } finally { previewReady.resolve(); }
      await confirm().waitFor();
      assert(await delegate.isEnabled());
    } else await button("Archive selected").click();
    await confirm().waitFor();
    if (!original) {
      const archiveDialog = page.locator("#agent-archive-confirmation");
      const delegate = archiveDialog.locator("li").filter({ hasText: child.name });
      check(width, "archive-confirmation-identifies-selected-delegate",
        await delegate.getByText("Selected delegate.", { exact: true }).isVisible());
      await page.keyboard.press("c");
      check(width, "archive-confirmation-owns-create-shortcut",
        await archiveDialog.isVisible() && await dismiss().evaluate(el => el === document.activeElement) &&
        !await page.locator("#task-dialog").isVisible());
      if (shortLandscape) {
        await archiveActionsFit(archiveDialog, "Cancel");
        const details = archiveDialog.getByRole("region", { name: "Archive details" });
        await details.focus();
        await page.keyboard.press("End");
        await page.waitForFunction(el => el.scrollTop > 0, await details.elementHandle());
        await archiveActionsFit(archiveDialog);
      }

      let release;
      const held = new Promise(resolve => { release = resolve; });
      const confirmPath = vm.origin + "/ui/fragments/agents/archive-review/confirm";
      await page.route(confirmPath, async route => {
        await held;
        await route.fulfill({ status: 422, json: { error: "Fixture archive refused." } });
      }, { times: 1 });
      try {
        const submitted = page.waitForRequest(confirmPath);
        await confirm().focus();
        await page.keyboard.press("Enter");
        await submitted;
        await archiveDialog.locator("form").evaluate(node => node.requestSubmit());
        if (!shortLandscape) await capture("archiving");
        check(width, "archive-announces-pending-and-keeps-focus",
          await archiveDialog.getByRole("status").textContent() === "Archiving agents…" &&
          await confirm().isDisabled() && await archiveDialog.evaluate(el => el.contains(document.activeElement)));
        if (shortLandscape) await archiveActionsFit(archiveDialog);
        await page.keyboard.press("Escape");
        check(width, "pending-archive-keeps-dialog-open", await archiveDialog.isVisible());
      } finally { release(); }
      await archiveDialog.getByText("Fixture archive refused.").waitFor();
      check(width, "archive-announces-error-and-restores-retry-focus",
        await archiveDialog.getByRole("alert").textContent() === "Fixture archive refused." &&
        await confirm().evaluate(el => el === document.activeElement));
      if (shortLandscape) {
        await archiveActionsFit(archiveDialog, "Archive agents");
        await page.setViewportSize({ width, height });
      }
    }
    await capture("archive-confirmation", confirm());
    await dismiss().click();
    check(width, "archive-cancel-keeps-both-agents", await active(parent.key) && await active(child.key));

    await page.getByText("Clone instead", { exact: true }).click();
    await settings("name").fill("Lifecycle replacement");
    const cloneButton = button("Clone and archive");
    await capture("clone", cloneButton);
    const cloneUrl = vm.origin + "/agents/" + parent.key + "/clone";
    if (!original) {
      await rejectWhilePending(cloneUrl, "POST", cloneButton, "Cloning…");
      assert.equal(await settings("name").inputValue(), "Lifecycle replacement");
    }
    await page.route(cloneUrl, async interception => {
      if (!original) await interception.fetch();
      await interception.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ error: "Fixture response lost" }) });
    }, { times: 1 });
    const rejectedClone = page.waitForResponse(response => response.url().endsWith("/clone") && response.status() === 503);
    await cloneButton.click();
    await rejectedClone;
    if (original) await page.waitForFunction(() => !document.querySelector('#agent-form button[value="clone"]').disabled);
    else await page.getByText(/Fixture response lost/).filter({ visible: true }).first().waitFor();
    check(width, "clone-retry-keeps-draft", await settings("name").inputValue(), "Lifecycle replacement");
    if (!original) { await vm.stop(); await vm.start(); }
    await cloneButton.click();
    const replacement = await until("replacement", async () => (await vm.api("/agents")).agents.find(row => row.name === "Lifecycle replacement"));
    await page.waitForURL(where(routeFor(replacement)));
    if (!original) await page.locator('[data-agent-result][data-title="Lifecycle replacement"]').waitFor();
    check(width, "clone-and-archive-one-fresh-target", replacement.run_count === 0 && !replacement.session_id && replacement.key !== parent.key);
    check(width, "archive-and-clone-scope", await archived(parent.key) && await active(child.key));
    check(width, "clone-retry-count", (await vm.api("/agents")).agents.filter(row => row.name === "Lifecycle replacement").length, 1);

    await open(summaryPath);
    const summaryText = original ? /Structured fixture output|Parent finished its local task/ : "Structured fixture output";
    await page.getByText(summaryText, { exact: true }).filter({ visible: true }).first().waitFor();
    check(width, "archived-summary-url-unchanged", page.url(), where(summaryPath));
    if (!original) check(width, "archived-summary-keeps-attachment",
      await page.getByRole("region", { name: "Summary", exact: true })
        .getByRole("link", { name: "Fixture result link", exact: true }).getAttribute("href"), "https://example.test/result");
    await open(routeFor(parent));
    if (!original) await page.getByText("Archived session.", { exact: true }).waitFor();
    check(width, "archived-native-session-retained", (await vm.detail(parent.key)).session_id, first.session_id);
    const rejectedEdit = await vm.api("/agents/" + parent.key, { name: "Invalid edit" }, "PATCH",
      original ? [400, 404, 409, 500] : 409);
    check(width, "archived-edit-rejected", Boolean(rejectedEdit.error) &&
      (await vm.detail(parent.key)).name === "Lifecycle parent edited");

    const guarded = await vm.create("Lifecycle held", { project_key: "held", prompt: "Lifecycle worker held", start: true });
    await until("held fixture", async () => vm.traces("held").length === 1);
    const running = await vm.detail(guarded.key);
    check(width, "running-edit-rejected", Boolean((await vm.api("/agents/" + guarded.key, { name: "Invalid edit" }, "PATCH", 409)).error));
    if (!original) {
      await vm.api("/agents/" + guarded.key + "/messages", { prompt: "Ordinary queued input", start: false, client_request_id: randomUUID() });
      check(width, "clone-archive-guards-running-and-queued",
        Boolean((await vm.api("/agents/" + guarded.key + "/clone", { archive_source: true }, "POST", 409)).error));
    }
    await open(routeFor(guarded) + "/archive");
    await button("Archive selected").click();
    if (original) await confirm().click();
    else await confirmAfterNavigation(guarded, "agents");
    await until("stopped and archived", async () => (await vm.detail(guarded.key)).archived === true);
    check(width, "confirmed-running-archive-keeps-run", (await vm.detail(guarded.key)).current_run_id, running.current_run_id);
    if (!original) check(width, "archive-preserves-unperformed-prompt",
      (await vm.conversation(guarded.key)).conversation.some(block => block.kind === "archived_work" &&
        block.metadata.entries.some(entry => entry.prompt === "Ordinary queued input")));

    const bulkA = await vm.create("Lifecycle bulk A");
    const bulkB = await vm.create("Lifecycle bulk B");
    await open("#agents");
    if (!original) {
      for (const agent of [bulkA, bulkB]) await page.getByRole("link", { name: agent.name, exact: true }).waitFor();
    }
    const menu = page.locator(original ? (width === 390 ? ".agent-mobile-toolbar-trigger:visible" : ".agent-bulk-select-button:visible") : "[data-agent-select]:visible");
    if (original) await menu.click();
    if (original && width === 390) await page.locator("[data-toggle-bulk-archive]:visible").first().click();
    const openBulk = async () => {
      if (original) await menu.click();
    };
    if (!original) {
      await button("Select agents").click();
      await menu.first().check();
      await button("Select all visible").click();
      check(width, "bulk-select-visible", await page.locator("[data-agent-select]:checked:visible").count(),
        await page.locator("[data-agent-select]:visible").count());
      await openBulk();
      await button("Deselect all").click();
      check(width, "bulk-clear-selection", await page.locator("[data-agent-select]:checked:visible").count(), 0);
    }
    for (const agent of [bulkA, bulkB]) {
      await page.locator(original ? `[data-select-agent="${agent.key}"]:visible` : `[data-agent-select][value="${agent.key}"]:visible`).check();
    }
    const archiveSelection = page.locator(original ? "[data-run-bulk-archive]:visible" : '[data-lifecycle="preview"]:visible').first();
    if (original && width === 390) {
      await page.waitForFunction(() => !state.refreshInFlight);
      for (let attempt = 0; attempt < 2 && !(await archiveSelection.isVisible()); attempt++) await menu.press("Enter");
      if (await archiveSelection.isVisible()) {
        await archiveSelection.click();
      } else {
        console.log("Reference phone: the menu did not expose Archive agents. Invoking its controller for comparison.");
        await page.evaluate(() => { void archiveSelectedAgents(); });
      }
    } else {
      if (!(await archiveSelection.isVisible())) await openBulk();
      await archiveSelection.click();
    }
    await confirm().waitFor();
    await capture("bulk", confirm());
    if (!original) {
      await page.keyboard.press("Escape");
      await confirm().waitFor({ state: "hidden" });
      check(width, "bulk-archive-escape-restores-menu-focus", await menu.first().evaluate(el => el === document.activeElement));
      await openBulk();
      await archiveSelection.click();
      await confirm().waitFor();
      await vm.api("/agents/" + bulkB.key + "/messages", { prompt: "Changed after preview", start: false, client_request_id: randomUUID() });
      await confirm().click();
      const outcome = page.locator("#agent-bulk-result");
      await outcome.filter({ hasText: "Lifecycle bulk B" }).waitFor();
      assert.doesNotMatch(await outcome.textContent(), /Archived \d/);
      check(width, "bulk-partial-keeps-failed-selection", await active(bulkB.key) && await archived(bulkA.key));
      await page.getByRole("link", { name: bulkA.name, exact: true }).waitFor({ state: "hidden" });
      const failed = page.locator('[data-agent-select][value="' + bulkB.key + '"]');
      check(width, "bulk-partial-focuses-failed-selection", await failed.evaluate(input =>
        input.checked && input === document.activeElement));
      await capture("partial-archive");
      const showArchived = button("Archived").filter({ visible: true });
      if (await showArchived.count()) await showArchived.click();
      await page.getByRole("link", { name: bulkA.name, exact: true }).waitFor();
      check(width, "archived-catalog-omits-active-agent", await page.getByRole("link", { name: bulkB.name, exact: true }).count(), 0);
      await page.locator('[data-catalog-tab="agents"]').click();
      await page.getByRole("link", { name: replacement.name, exact: true }).waitFor();
      await open(routeFor(replacement) + "/clone");
      await settings("name").fill("Plain clone");
      const plainUrl = vm.origin + "/agents/" + replacement.key + "/clone";
      const delayedClone = Promise.withResolvers();
      await page.route(plainUrl, async route => {
        await delayedClone.promise;
        await route.continue();
      }, { times: 1 });
      const replied = page.waitForResponse(plainUrl);
      try {
        await Promise.all([page.waitForRequest(plainUrl), button("Clone agent").click()]);
        await page.evaluate(() => { location.hash = "#agents"; });
        await page.getByRole("link", { name: replacement.name, exact: true }).waitFor();
      } finally { delayedClone.resolve(); }
      const cloneReply = await replied;
      const { agent: plain } = await cloneReply.json();
      const cloneRow = page.getByRole("link", { name: plain.name, exact: true });
      await cloneRow.waitFor();
      assert.equal(page.url(), where("#agents"));
      assert.equal(await cloneRow.count(), 1);
      check(width, "plain-clone-keeps-both-configured", await active(plain.key) && await active(replacement.key) && !plain.session_id);

      const scopeParent = await vm.create("Review scope before archive");
      const preview = await vm.api("/agents/archive/preview", { keys: [scopeParent.key] });
      const newDescendant = await vm.create("Added after preview", { parent_agent_key: scopeParent.key });
      const changedScope = await vm.api("/agents/archive", {
        keys: [scopeParent.key], expected_descendant_scope: preview.scope,
        expected_work_states: { [scopeParent.key]: preview.agents[0].archive_work_token },
      }, "POST", 409);
      check(width, "changed-descendant-scope-needs-a-new-preview", changedScope.details.scope_changed &&
        await active(scopeParent.key) && await active(newDescendant.key));

      const archiveParent = await vm.create("Archive before the callback", { start: true });
      const beforeArchive = await vm.complete(archiveParent.key, 1);
      const late = await vm.create("Late delegated work", {
        project_key: "late", prompt: "Lifecycle worker held", start: true, parent_agent_key: archiveParent.key
      });
      await until("late child running", async () => vm.traces("late").length === 1);
      await open(routeFor(archiveParent) + "/archive");
      await page.getByRole("checkbox", { name: late.name, exact: true }).uncheck();
      await button("Archive selected").click();
      await confirmAfterNavigation(archiveParent, "archived");
      await page.waitForURL(where("#agents"));
      await page.getByRole("link", { name: late.name, exact: true }).waitFor();
      await page.getByRole("link", { name: archiveParent.name, exact: true }).waitFor({ state: "hidden" });
      await until("archive before arrival", async () => (await vm.detail(archiveParent.key)).archived);
      vm.release("late");
      await vm.complete(late.key, 1);
      await open(routeFor(archiveParent));
      await page.getByText("Parent archived. Tycho kept this report in history.", { exact: true }).waitFor();
      check(width, "archived-parent-keeps-callback-without-a-native-resume",
        vm.traces("parent").filter(run => run.session === beforeArchive.session_id).length, 1);
      check(width, "archive-delegate-exclusion-keeps-child-active", await active(late.key));
      await open(routeFor(late));
      await linked.click();
      assert.equal(await linked.locator("[data-link-count]").innerText(), "0");
      await flyout.getByText("Archived or disconnected (1)", { exact: true }).click();
      await flyout.getByRole("link", { name: archiveParent.name }).waitFor();
      await flyout.getByText("Archived", { exact: true }).waitFor();
      for (let index = 0; index < 23; index++) {
        const saved = await vm.create("Archive page fixture " + index);
        await vm.api("/agents/" + saved.key + "/archive", {});
      }
      await open("#agents");
      if (await page.locator('[data-catalog-tab="archived"]').getAttribute("aria-pressed") !== "true") {
        await button("Archived").filter({ visible: true }).click();
      }
      await page.getByText("Page 1 · 25 agents shown").waitFor();
      const controls = page.locator(".archive-pages button");
      assert.deepEqual(await controls.allTextContents(), ["Previous", "Next", "Refresh"]);
      assert(await controls.evaluateAll(buttons => buttons.every(button =>
        button.offsetTop === buttons[0].offsetTop && button.offsetHeight >= 44 && button.offsetWidth >= 44 &&
        button.scrollWidth <= button.clientWidth && button.querySelector('svg[aria-hidden="true"]')
      )), "archive controls fit in one row with 44px targets and decorative icons");
      const archivedRows = page.locator(".catalog-agent > a");
      check(width, "archive-first-page-length", await archivedRows.count(), 25);
      const reads = [];
      const archiveRequest = url => url.pathname === "/ui/fragments/catalog" && url.searchParams.get("archived") === "true";
      page.on("request", request => {
        const url = new URL(request.url());
        if (archiveRequest(url)) reads.push(url.searchParams.get("page"));
      });
      await button("Next").press("Enter");
      await page.getByText("Page 2 · 2 agents shown").waitFor();
      check(width, "archive-second-page-length", await archivedRows.count(), 2);
      const prompts = (await vm.api("/settings/managed-prompts")).managed_prompts;
      await vm.api("/settings/managed-prompts", { revision: prompts.revision, prompts: { run_output: "Custom output" } }, "PATCH");
      await delay(1000);
      assert.deepEqual(reads, ["2"]);
      await page.getByText("Page 2 · 2 agents shown").waitFor();
      await button("Agents").click();
      await button("Select agents").waitFor();
      await button("Archived").click();
      await page.getByText("Page 2 · 2 agents shown").waitFor();
      assert.deepEqual(reads, ["2"]);
      await button("Previous").click();
      await page.getByText("Page 1 · 25 agents shown").waitFor();
      assert.deepEqual(reads, ["2", "1"]);
      const filter = page.locator("#filter");
      await filter.fill("Archive page fixture 1");
      await page.getByText("Page 1 · 11 agents shown").waitFor();
      assert.deepEqual(reads, ["2", "1", "1"]);
      await page.route(archiveRequest, route => route.fulfill({ status: 503 }), { times: 1 });
      await page.locator('[data-page="refresh"]').click();
      await page.locator("#catalog-retry").waitFor();
      assert.deepEqual(reads, ["2", "1", "1", "1"]);
      await page.locator("#catalog-retry").click();
      await page.getByText("Page 1 · 11 agents shown").waitFor();
      assert.deepEqual(reads, ["2", "1", "1", "1", "1"]);
      await filter.fill("");
      await page.getByText("Page 1 · 25 agents shown").waitFor();
      const stale = Promise.withResolvers();
      const release = Promise.withResolvers();
      const fresh = await vm.create("Archived during a request");
      await page.route(archiveRequest, async route => {
        const response = await route.fetch();
        stale.resolve();
        await release.promise;
        await route.fulfill({ response });
      }, { times: 1 });
      const beforeRefresh = reads.length;
      await page.locator('[data-page="refresh"]').click();
      await stale.promise;
      await vm.api("/agents/" + fresh.key + "/archive", {});
      await delay(1000);
      release.resolve();
      await page.getByRole("link", { name: fresh.name, exact: true }).waitFor();
      assert.deepEqual(reads.slice(beforeRefresh), ["1", "1"]);

      const working = await vm.create("Archive with an unanswered inquiry", {
        project_key: "inquiry", prompt: "Lifecycle inquiry task"
      });
      const route = "/agents/" + working.key;
      await open(routeFor(working) + "/edit");
      await page.locator(form + " summary").first().click();
      await settings("agent").selectOption("fixture-harness");
      await settings("reasoning_effort").selectOption("deep");
      await button("Save agent").click();
      await page.waitForURL(where(routeFor(working)));
      await vm.api(route + "/start", {});
      const waiting = await vm.complete(working.key, 1);
      check(width, "lifecycle-edit-start-uses-configured-harness", waiting.agent === "fixture-harness" &&
        waiting.reasoning_effort === "deep" && vm.traces("inquiry").some(run => run.session === waiting.session_id && run.wrapper === "registry") &&
        waiting.latest_inquiry?.message === "Confirm the archive proof.");

      const clonePath = route + "/clone";
      const approval = { archive_source: true, archive_unresolved_inquiry: true, expected_work_token: waiting.archive_work_token };
      await vm.api(clonePath, { archive_source: true }, "POST", 409);
      await vm.api(clonePath, { ...approval, expected_work_token: "stale" }, "POST", 409);
      await open(routeFor(working) + "/clone");
      const confirmation = page.locator("#agent-clone-confirmation");
      await button("Clone and archive").click();
      await confirmation.getByRole("button", { name: "Cancel" }).click();
      await page.reload();
      await button("Clone and archive").click();
      await confirmation.waitFor();
      const cancelRect = await confirmation.getByRole("button", { name: "Cancel" }).boundingBox();
      const archiveRect = await confirmation.getByRole("button", { name: "Clone and archive" }).boundingBox();
      if (width === 390) assert(archiveRect.y >= cancelRect.y + cancelRect.height);
      else assert.equal(archiveRect.y, cancelRect.y);
      const approved = await vm.create("Approved inquiry", {
        project_key: "inquiry", agent: "fixture-harness", prompt: "Lifecycle inquiry task", start: true
      });
      const ready = await vm.complete(approved.key, 1);
      await vm.api(route + "/messages", { prompt: "Queued while an inquiry is active", start: true,
        client_request_id: randomUUID() }, "POST", 202);
      await confirmation.getByRole("button", { name: "Clone and archive" }).click();
      await page.locator("[data-lifecycle-error]").getByText(/work changed/i).waitFor();
      check(width, "stale-inquiry-approval", !await archived(working.key) && (await vm.detail(working.key)).latest_inquiry.id === waiting.latest_inquiry.id);
      await vm.api(clonePath, { ...approval, expected_work_token: (await vm.detail(working.key)).archive_work_token }, "POST", 409);
      await open(routeFor(approved) + "/clone");
      await button("Clone and archive").click();
      const approvedPath = "/agents/" + approved.key + "/clone";
      const posted = page.waitForResponse(response => response.url() === vm.origin + approvedPath && response.request().method() === "POST");
      await confirmation.getByRole("button", { name: "Clone and archive" }).click();
      const response = await posted;
      const intent = response.request().postDataJSON();
      assert.equal(intent.expected_work_token, ready.archive_work_token);
      const copy = await response.json();
      const again = await vm.api(approvedPath, intent);
      await page.waitForURL(where(routeFor(copy.agent)));
      check(width, "confirmed-inquiry-clone-once", copy.agent.key === again.agent.key && await archived(approved.key));
      const resultHash = routeFor(working) + "/summary/" + waiting.current_run_id;
      await open(resultHash);
      const fileLink = page.locator("#task-result").getByRole("link", { name: "Prior result file", exact: true });
      await fileLink.waitFor();
      const fileHash = await fileLink.getAttribute("href");
      const fileID = waiting.attachments.find(item => item.title === "Prior result file").id;
      check(width, "prior-result-link-uses-scoped-attachment-id", fileHash, routeFor(working) + "/attachment/" + fileID);

      const scheduled = "/schedules/while-inquiry";
      await vm.api("/schedules", { key: "while-inquiry", name: "Wait for the decision", cron: "0 9 * * *",
        timezone: "UTC", project_key: "inquiry", agent_key: working.key, agent: "fixture-harness",
        message: "Scheduled work must wait." });
      const missed = await vm.api(scheduled + "/run", {}, "POST", 409);
      check(width, "schedule-and-ordinary-queue-respect-active-inquiry", Boolean(missed.error) &&
        (await vm.detail(working.key)).run_count === 1 && (await vm.detail(working.key)).prompt_queue.pending_count === 1);
      await vm.api(route + "/archive", {}, "POST", 409);
      await vm.api(route + "/clone", { archive_source: true }, "POST", 409);
      check(width, "archive-guards-open-work-before-confirmation", await active(working.key));

      const foreign = await vm.api("/agents", { project_key: "inquiry", name: "Foreign authority",
        prompt: "Foreign authority", agent: "fixture-harness", parent_agent_key: working.key,
        parent_server_id: randomUUID() }, "POST", 409);
      check(width, "foreign-parent-server-id-rejected", /same server/.test(foreign.error));

      const unauthorized = await fetch(vm.origin + route + "/archive", { method: "POST", body: "{}" });
      check(width, "lifecycle-write-requires-token", unauthorized.status, 401);
      await open(routeFor(working) + "/archive");
      await button("Archive selected").click();
      await page.getByText(/will cancel the unanswered inquiry/).waitFor();
      await page.getByText(/queued entry will be marked as unperformed/).waitFor();
      await confirm().click();
      await until("inquiry archive", async () => await archived(working.key));
      const history = (await vm.conversation(working.key)).conversation.find(block => block.kind === "archived_work");
      check(width, "confirmed-archive-retains-inquiry-and-queued-work", history.metadata.inquiry.id === waiting.latest_inquiry.id &&
        history.metadata.entries[0].prompt === "Queued while an inquiry is active");
      await vm.api(route + "/inquiries/" + waiting.latest_inquiry.id + "/answer", {}, "POST", 409);
      await vm.api(route + "/messages", { prompt: "Attempt against archive", start: true }, "POST", 409);
      await vm.api("/attachments/" + fileID, undefined, "DELETE", 403);
      check(width, "archived-inquiry-queue-and-file-writes-are-protected", (await vm.detail(working.key)).run_count, 1);
      const unbound = (await vm.api(scheduled)).schedule;
      check(width, "scheduled-target-clears-after-general-archive", unbound.previous_target_key === working.key &&
        !unbound.agent_key && !unbound.last_target_key);
      const nextScheduled = await vm.api(scheduled + "/run", {});
      const scheduledRun = await vm.complete(nextScheduled.agent.key, 1);
      check(width, "schedule-runs-with-a-new-registry-session-after-archive", scheduledRun.key !== working.key &&
        scheduledRun.agent === "fixture-harness" && scheduledRun.status === "succeeded");

      await open(resultHash);
      check(width, "archived-result-keeps-scoped-file-link", await fileLink.getAttribute("href"), fileHash);
      await open(fileHash);
      await page.getByText("Saved prior result fixture", { exact: false }).filter({ visible: true }).waitFor();
      const bytes = await fetch(vm.origin + "/attachments/" + fileID + "/blob", { headers: { Authorization: "Bearer " + vm.token } });
      check(width, "archived-file-bytes-are-readable", await bytes.text(), "Saved prior result fixture\n");

      async function saveRegistryAnswer(name, checkName) {
        const agent = await vm.create(name, {
          project_key: "inquiry", agent: "fixture-harness", prompt: "Lifecycle inquiry task", start: true
        });
        const waiting = await vm.complete(agent.key, 1);
        const route = "/agents/" + agent.key;
        const answerPath = route + "/inquiries/" + waiting.latest_inquiry.id + "/answer";
        const intent = {
          client_request_id: randomUUID(), expected_server_id: waiting.inquiry_server_id,
          intent_created_at: new Date().toISOString(), answer: { decision: "Continue" }, start: false
        };
        const saved = await vm.api(answerPath, intent);
        const replay = await vm.api(answerPath, intent);
        check(width, checkName, saved.answer_receipt.start_result === "not_requested" &&
          saved.agent.answer_saved && saved.agent.current_run_id === waiting.current_run_id &&
          replay.answer_receipt.replayed && replay.answer_receipt.client_request_id === intent.client_request_id);
        return { waiting, route, answerPath, intent };
      }

      const answerable = await saveRegistryAnswer("Answer with registry harness", "saved-answer-before-start-replays");
      await vm.api(answerable.route + "/start", { client_request_id: randomUUID() });
      const toAnswer = answerable.waiting;
      const answered = await vm.complete(toAnswer.key, 2);
      check(width, "saved-answer-start-uses-actual-harness-and-session", answered.status === "succeeded" &&
        answered.session_id === toAnswer.session_id && vm.traces("inquiry").some(run =>
          run.session === toAnswer.session_id && run.resume && run.wrapper === "registry"));

      const held = await saveRegistryAnswer("Archive with a saved answer", "saved-answer-before-archive-replays");
      await vm.api(held.route + "/archive", {}, "POST", 409);
      await vm.api(held.route + "/clone", { archive_source: true }, "POST", 409);
      await open(routeFor(held.waiting) + "/archive");
      await button("Archive selected").click();
      await page.getByText("Tycho will archive the saved answer without running it.", { exact: true }).waitFor();
      await confirm().click();
      await until("saved answer archive", async () => await archived(held.waiting.key));
      await page.waitForURL(where("#agents"));
      await page.getByRole("link", { name: bulkB.name, exact: true }).waitFor();
      await page.getByRole("link", { name: held.waiting.name, exact: true }).waitFor({ state: "hidden" });
      assert.equal(await page.locator("#agent-bulk-result").boundingBox(), null);
      await capture("single-archive");
      await page.reload();
      await page.getByRole("link", { name: bulkB.name, exact: true }).waitFor();
      assert.equal(await page.getByRole("link", { name: held.waiting.name, exact: true }).count(), 0);
      assert.equal(await page.locator("#agent-bulk-result").boundingBox(), null);
      await vm.api(held.route + "/start", {}, "POST", 409);
      const heldArchive = await vm.detail(held.waiting.key);
      const heldHistory = (await vm.conversation(held.waiting.key)).conversation;
      check(width, "archive-keeps-a-saved-answer-in-history", !heldArchive.answer_saved &&
        heldArchive.current_run_id === held.waiting.current_run_id && heldArchive.session_id === held.waiting.session_id &&
        heldHistory.some(block => block.metadata?.inquiry_intent_id === held.intent.client_request_id));

      const backup = readCatalog(vm.catalog);
      writeSetting(vm.catalog, "{}");
      try {
        await vm.api("/projects", undefined, "GET", 500);
        await vm.api("/setup/welcome", {}, "POST", 503);
        check(width, "catalog-loss-does-not-create-a-new-catalog", readCatalog(vm.catalog) === "{}");
      } finally {
        writeCatalog(vm.catalog, backup);
      }
      await vm.stop();
      await vm.start();
      check(width, "catalog-recovery-preserves-archived-run-and-file", (await vm.detail(working.key)).current_run_id === waiting.current_run_id &&
        (await vm.api("/attachments/" + fileID)).attachment.agent_key === working.key);
    } else {
      await confirm().click();
      await until("bulk archived", async () => await archived(bulkA.key) && await archived(bulkB.key));
      check(width, "bulk-archive-removes-selected", !await active(bulkA.key) && !await active(bulkB.key));
    }
    check(width, "uncaught-browser-errors", errors.length, 0);
    console.log(target, width, "passed");
  } finally { await context.close(); }
}

async function main() {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-lifecycle-proof-")));
  let browser;
  let source;
  try {
    if (original) {
      source = path.join(root, "reference");
      fs.mkdirSync(source);
      const data = execFileSync("git", ["-C", product, "archive", reference, "bin", "lib", "config", "test/browser", "test/support", "Gemfile", "Gemfile.lock"], { maxBuffer: 48 * 1024 * 1024 });
      execFileSync("tar", ["-xf", "-", "-C", source], { input: data });
    }
    if (styleOnly) {
      const vm = await host(path.join(root, "style-run"), source);
      try { await vm.start(); await originalResponseStyle(vm); }
      finally { await vm.stop(); }
      return;
    }
    const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
    const chrome = process.env.ENTRY_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
    browser = await chromium.launch({ executablePath: chrome, headless: true });
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      if (!original) {
        for (const nested of [false, true]) {
          const group = await host(path.join(root, "tree-" + width + "-" + nested), source);
          try { await group.start(); await delegationGroup(browser, group, width, height, nested); }
          finally { await group.stop(); }
        }
      }
      const vm = await host(path.join(root, "run-" + width), source);
      try { await vm.start(); await trial(browser, vm, width, height); }
      finally { await vm.stop(); }
    }
  } finally {
    await browser?.close();
    if (browser && process.env.LIFECYCLE_RESULTS) fs.writeFileSync(process.env.LIFECYCLE_RESULTS,
      JSON.stringify({ browser: browser.version(), plan, observations }, null, 2) + "\n");
    fs.rmSync(root, { recursive: true, force: true });
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
