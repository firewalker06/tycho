const { readCatalog } = require("../support/local_state.cjs");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture, reference, target } = require("../support/project_management_fixture.cjs");

const path = "/settings/hidden";
const keys = records => records.map(item => item.key).sort();
const change = (vm, scope, key, hidden, status = 200) => vm.json(path, "PATCH", { scope, key, hidden }, status);
const plan = [], observations = {};

async function checkSettingsMenu(page, vm) {
  const more = page.locator("#shell-more summary");
  const shortcuts = page.locator("#more-notifications, #more-catalogs");
  const recheck = page.locator("#recheck-settings");
  const checkDisabled = async reason => {
    assert.deepEqual(await shortcuts.evaluateAll(rows => rows.map(row => row.disabled)), [true, true]);
    assert.deepEqual(await shortcuts.locator("small").allTextContents(), [reason, reason]);
  };
  let release;
  const pending = new Promise(resolve => { release = resolve; });
  await page.route("**/ui/fragments/settings", async route => {
    await pending;
    await route.fulfill({ status: 500, body: "Fixture unavailable" });
  }, { times: 1 });
  await page.route("**/ui-feature/settings-*.js", route => route.fulfill({ status: 500 }), { times: 1 });
  await page.goto(vm.base + "/ui#settings");
  await page.locator("#retry-feature").waitFor();
  await more.click();
  await checkDisabled("Settings script failed. Select Retry.");
  assert(await recheck.isDisabled());
  await page.keyboard.press("Escape");
  await page.locator("#retry-feature").click();
  await page.locator("#settings-status").waitFor();
  await more.click();
  try {
    await checkDisabled("Loading Settings…");
    assert(await recheck.isEnabled());
  } finally {
    release();
  }
  await page.locator("#retry-settings").waitFor();
  await checkDisabled("Settings unavailable. Select Retry.");
  await page.keyboard.press("Escape");
  await page.locator("#retry-settings").click();
  await page.locator(".settings-section-nav").waitFor();
  await more.click();
  assert.deepEqual(await shortcuts.evaluateAll(rows => rows.map(row => row.disabled)), [false, false]);
  assert.deepEqual(await shortcuts.locator("small").allTextContents(), ["Jump to browser alerts", "Reload models and efforts"]);
  const hidden = page.locator("#more-hidden-projects");
  const count = hidden.locator("small");
  assert.equal(await count.innerText(), "0 hidden");
  await page.keyboard.press("Escape");
  await checkHarnessBusy(page, more);
  await page.getByRole("button", { name: "Servers", exact: true }).click();
  await page.getByLabel("Server actions", { exact: true }).click();
  await page.getByRole("button", { name: "Add server", exact: true }).click();
  const draft = page.locator('[data-server-form="add"]').getByLabel("Name", { exact: true });
  await draft.fill("Unsent server");
  await more.click();
  const waitForCount = text => hidden.getByText(text, { exact: true }).waitFor({ timeout: 8000 });
  await change(vm, "project", "alpha", true);
  await waitForCount("1 hidden");
  const context = page.context();
  const restart = page.locator('[data-shell-host="restart"]');
  assert(await restart.isDisabled());
  await context.setOffline(true);
  await change(vm, "project", "neighbor", true);
  await vm.stop();
  await vm.start({ restartable: true });
  const reconnected = page.waitForEvent("websocket");
  await context.setOffline(false);
  await reconnected;
  await waitForCount("2 hidden");
  await restart.getByText("Reload Remote UI").waitFor({ timeout: 5000 });
  assert(await restart.isEnabled());
  await restart.click();
  const dialog = page.locator("#shell-host-dialog");
  const confirm = dialog.getByRole("button", { name: "Restart server" });
  assert(await confirm.isEnabled());
  await context.setOffline(true);
  await vm.stop();
  await vm.start();
  const replacement = page.waitForEvent("websocket");
  await context.setOffline(false);
  await replacement;
  await dialog.getByText("This host does not support restart").waitFor({ timeout: 5000 });
  assert(await confirm.isDisabled());
  await dialog.getByRole("button", { name: "Cancel" }).click();
  await more.click();
  await restart.getByText("This host does not support restart").waitFor({ timeout: 5000 });
  assert(await restart.isDisabled());
  assert.equal(await draft.inputValue(), "Unsent server");
  assert.equal(await hidden.getAttribute("aria-describedby"), "hidden-project-count");
  assert.equal(await (await vm.json("/ui/fragments/catalog?view=projects&include=hidden_count")).hidden_count, 2);
  await change(vm, "project", "alpha", null);
  await change(vm, "project", "neighbor", null);
  await waitForCount("0 hidden");
  await page.keyboard.press("Escape");
  await checkRestartAuthorization(page, vm);
}

async function checkRestartAuthorization(page, vm) {
  const more = page.locator("#shell-more summary");
  const restart = page.locator('[data-shell-host="restart"]');
  const dialog = page.locator("#shell-host-dialog");
  const confirm = page.locator("#shell-host-confirm");
  const token = page.locator("#auth").getByLabel("Remote token", { exact: true });
  const reconnect = async restartable => {
    await page.context().setOffline(true);
    await vm.stop();
    await vm.start({ restartable });
    const connected = page.waitForEvent("websocket");
    await page.context().setOffline(false);
    await connected;
  };
  await reconnect(true);
  await more.click();
  await restart.getByText("Reload Remote UI").waitFor();
  await restart.click();
  assert(await confirm.isEnabled());
  let restartRequests = 0;
  await page.route("**/server/restart", route => {
    restartRequests++;
    return route.fulfill({ status: 409 });
  });
  await page.route("**/setup/summary", route => route.fulfill({ status: 401 }), { times: 1 });
  await reconnect(false);
  await token.waitFor();
  assert.equal(await dialog.isVisible(), false);
  assert(await confirm.isDisabled());
  assert(await token.evaluate(input => document.activeElement === input));
  await confirm.evaluate(button => button.click());
  await token.press("Enter");
  await page.locator(".settings-section-nav").waitFor();
  await more.click();
  await restart.getByText("This host does not support restart").waitFor();
  assert(await restart.isDisabled());
  assert.equal(restartRequests, 0);
  await page.keyboard.press("Escape");
}

async function checkHarnessBusy(page, more) {
  const catalogs = page.locator("#more-catalogs");
  let release;
  const pending = new Promise(resolve => { release = resolve; });
  await page.route("**/setup/harnesses/codex/auth-check", async route => {
    await pending;
    await route.continue();
  }, { times: 1 });
  await page.getByRole("button", { name: "Automation", exact: true }).click();
  await page.locator('[data-harness-actions="codex"] summary').click();
  await page.locator('[data-auth-check="codex"]').click();
  await more.click();
  try {
    assert(await catalogs.isDisabled());
    assert.equal(await catalogs.locator("small").innerText(), "Checking authentication…");
    assert(await page.locator("#more-notifications").isEnabled());
  } finally {
    release();
  }
  await page.waitForFunction(() => !document.querySelector("#more-catalogs").disabled);
  assert.equal(await catalogs.locator("small").innerText(), "Reload models and efforts");
  const refresh = page.waitForResponse(reply => reply.url().endsWith("/setup/harnesses/refresh") && reply.ok());
  await catalogs.click();
  await refresh;
  await page.locator("#action-announcement").filter({ hasText: "Harnesses refreshed." }).waitFor();
}

async function check(browser, vm, width, height) {
  const [alpha, neighbor] = await vm.agents();
  const { context, page } = await vm.pageFor(browser, width, height);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const heading = name => page.getByRole("heading", { name, exact: true });
  const visibility = name => page.getByRole("group", { name, exact: true });
  const button = (name, label) => visibility(name).getByRole("button", { name: label, exact: true });
  const go = hash => page.goto(vm.base + "/ui#" + hash);
  const counts = (projects, agents) => page.getByText(`${projects} hidden projects / ${agents} hidden agents`, { exact: true });
  const press = async (name, choice) => {
    const [reply] = await Promise.all([
      page.waitForResponse(response => response.url() === vm.base + path && response.request().method() === "PATCH"),
      button(name, choice).click(),
    ]);
    assert.equal(reply.status(), 200);
    await page.waitForFunction(([name, choice]) => [...document.querySelectorAll('[data-hidden-scope][aria-pressed="true"]')]
      .some(node => node.closest('[role="group"]').getAttribute("aria-label") === name &&
        (node.getAttribute("aria-label") || node.textContent.trim()) === choice), [name, choice]);
  };
  const group = "Group visibility for Trial";
  const project = "Project visibility for Alpha";
  const hidden = async () => (await vm.json(path)).hidden;
  const catalogKeys = async () => keys((await vm.json("/projects")).projects);
  const agentKeys = async () => keys((await vm.json("/agents")).agents);
  const selectedProjects = async () => keys((await vm.json("/quick-agent/options")).projects);
  try {
    if (!reference) await checkSettingsMenu(page, vm);
    await go("settings");
    await heading("Settings").waitFor();
    await page.locator(reference ? "#header-more-button" : "#shell-more summary").click();
    await page.locator(reference ? "[data-open-hidden-settings]" : "#more-hidden-projects").click();
    await heading("Hidden").waitFor();
    await counts(0, 0).waitFor();
    if (!reference) {
      const details = page.locator('details[data-visibility-group="Trial"]');
      await details.locator("summary").click();
      assert.equal(await details.getAttribute("open"), "");
      await details.getByText("Alpha, Neighbor", { exact: true }).waitFor();
    }
    await press("Project visibility for Neighbor", "Visible");
    await press(group, "Hidden");
    await counts(1, 1).waitFor();
    assert.deepEqual(await catalogKeys(), ["neighbor"]);
    assert.deepEqual(await agentKeys(), [neighbor.key]);
    assert.deepEqual(await selectedProjects(), ["neighbor"]);
    await vm.json("/projects/alpha", "GET", undefined, 404);
    await vm.json(`/agents/${encodeURIComponent(alpha.key)}`);
    const inherited = await hidden();
    assert.deepEqual(inherited.counts, { groups: 1, hidden_groups: 1, projects: 2, hidden_projects: 1, agents: 2, hidden_agents: 1 });
    assert.equal(inherited.projects.find(item => item.key === "alpha").visibility_source, "group");
    assert.equal(inherited.projects.find(item => item.key === "neighbor").visibility_source, "project");
    if (!reference) {
      await go("settings");
      await page.locator(".settings-section-nav").waitFor();
      await page.locator("#shell-more summary").click();
      assert.equal(await page.locator("#more-hidden-projects small").innerText(), "1 hidden");
    }
    await go("agents");
    await page.reload();
    await heading("Agents").waitFor();
    await page.getByText("Neighbor Agent", { exact: true }).first().waitFor();
    assert.equal(await page.getByText("Alpha Agent", { exact: true }).count(), 0);
    await page.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    await page.getByRole("button", { name: "Options", exact: true }).click();
    const picker = page.getByRole("combobox", { name: "Project", exact: true });
    await picker.waitFor();
    const options = await picker.locator("option").allTextContents();
    assert(options.some(text => text.includes("Neighbor")));
    assert(!options.some(text => text.includes("Alpha")));
    await go("setup/hidden");
    await counts(1, 1).waitFor();
    await page.reload();
    await counts(1, 1).waitFor();
    await press(project, "Visible");
    await counts(0, 0).waitFor();
    await press(project, "Hidden");
    await counts(1, 1).waitFor();
    await press(group, "Visible");
    await press(project, "Inherit");
    await counts(0, 0).waitFor();
    assert.deepEqual(await selectedProjects(), ["alpha", "neighbor"]);

    const stored = reference ? vm.config : vm.catalog;
    const snapshot = () => reference ? fs.readFileSync(stored) : readCatalog(stored);
    const previous = snapshot();
    await page.route("**/settings/hidden", route => route.request().method() === "PATCH" ? route.fulfill({
      status: 503, contentType: "application/json", body: JSON.stringify({ error: "Fixture visibility save failed" }),
    }) : route.continue());
    const [rejected] = await Promise.all([
      page.waitForResponse(response => response.url() === vm.base + path && response.request().method() === "PATCH"),
      button(project, "Hidden").click(),
    ]);
    assert.equal(rejected.status(), 503);
    if (!reference) await page.getByText("Fixture visibility save failed", { exact: true }).waitFor();
    await counts(0, 0).waitFor();
    assert.equal(await button(project, "Inherit").getAttribute("aria-pressed"), "true");
    assert.deepEqual(snapshot(), previous);
    await page.unroute("**/settings/hidden");
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    const measurement = `${width}x${height}:visibility:overflow-px`;
    plan.push({ check: measurement, samples: 1, op: "le", expect: 0 });
    observations[measurement] = [overflow];
    assert(overflow <= 0);

    await change(vm, "project", "neighbor", null);
    assert.deepEqual(await catalogKeys(), ["alpha", "neighbor"]);
    await change(vm, "group", "Trial", true);
    assert.deepEqual(await catalogKeys(), []);
    assert.deepEqual(await selectedProjects(), []);
    assert.deepEqual((await hidden()).counts, { groups: 1, hidden_groups: 1, projects: 2, hidden_projects: 2, agents: 2, hidden_agents: 2 });
    await go("now");
    await page.reload();
    await heading("Coding agent orchestrations using your own harness").waitFor();
    const setup = (await vm.json("/setup")).setup;
    assert.deepEqual([setup.counts.projects, setup.counts.hidden_projects, setup.onboarding.active], [0, 2, false]);
    await change(vm, "group", "Trial", null);
    await vm.stop();
    await vm.start();
    await go("setup/hidden");
    await counts(0, 0).waitFor();
    assert.deepEqual(await agentKeys(), [alpha.key, neighbor.key].sort());
    vm.workspacesIntact();
    assert.deepEqual(errors, []);
    console.log(`${width}x${height} PASS settings entry, legacy reload, group and project counts, filtered Agents and picker API, failed PATCH, all-hidden onboarding, restart, 0 px overflow`);
  } catch (error) {
    console.error((await page.locator("body").innerText()).slice(0, 2400));
    throw error;
  } finally { await context.close(); }
}

async function main() {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  console.log(`${target} Chrome ${browser.version()}`);
  try {
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      const vm = await fixture();
      try { await vm.start(); await check(browser, vm, width, height); }
      finally { await vm.stop(); fs.rmSync(vm.root, { recursive: true, force: true }); }
    }
    const evidence = process.env.PROJECT_MANAGEMENT_EVIDENCE;
    if (evidence) for (const [name, data] of [["plan", plan], ["results", observations]]) {
      fs.writeFileSync(`${evidence}/visibility-${target.slice(2)}-${name}.json`, JSON.stringify(data, null, 2) + "\n");
    }
  } finally { await browser.close(); }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
