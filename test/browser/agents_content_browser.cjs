"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { run, browserContext, VIEWPORTS } = require("./original_access.cjs");

const prompt = "Verify Atlas shipping and prepare the delivery report.";
const guideUrl = "https://example.test/atlas-shipping";
const output = process.env.AGENTS_CONTENT_EVIDENCE;
const worker = path.join(__dirname, "../fixtures/agent_panels_worker.rb");

async function api(vm, route, payload) {
  const headers = { Authorization: "Bearer " + vm.token };
  if (payload) headers["Content-Type"] = "application/json";
  const response = await fetch(vm.base + route, {
    headers, method: payload ? "POST" : "GET", body: payload && JSON.stringify(payload)
  });
  assert(response.ok, route + " returned " + response.status);
  return response.json();
}

async function releaseReview(vm, original) {
  const { agent } = await api(vm, "/agents", {
    project_key: "atlas", name: "Atlas release review", template_key: "custom",
    prompt, start: true, client_request_id: randomUUID()
  });
  for (let attempt = 0; attempt < 100; attempt++) {
    const { agent: current } = await api(vm, "/agents/" + agent.key);
    if (current.finished_at && !current.running) {
      if (original) await api(vm, "/servers/resources/refresh", { force: true, tokens: {} });
      return current;
    }
    await delay(100);
  }
  throw new Error("Atlas release review did not finish");
}

async function scenario(browser, vm, agent, original, width, height) {
  const context = await browserContext(browser, vm.base, width, height);
  await context.addInitScript(token => {
    localStorage.setItem("hq.remote.token", token);
    localStorage.setItem("hq.remote.appearance", "dark");
  }, vm.token);
  const page = await context.newPage();
  page.setDefaultTimeout(8000);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const capture = label => output && page.screenshot({
    path: path.join(output, (original ? "original" : "candidate") + "-" + width + "-" + label + ".png"),
    animations: "disabled"
  });
  try {
    await page.goto(vm.base + "/ui#agent/" + agent.key);
    const conversation = page.locator(original ? "[data-agent-conversation-pane]" : '[data-agent-pane="conversation"]');
    const groups = conversation.locator(original ? ".message-group" : ".task-event-group");
    const system = groups.filter({ has: page.locator("summary").filter({ hasText: /^System context/i }) });
    const activity = groups.filter({ has: page.locator("summary").filter({ hasText: /^Agent activity/i }) });
    await system.locator(":scope > summary").press("Enter");
    const systemText = (await system.innerText()).replace(/\s+/g, " ");
    assert(systemText.includes("Key: atlas") && systemText.includes("Name: Atlas") && systemText.includes("Path: " + vm.workspace), systemText);
    await conversation.getByText(prompt, { exact: true }).waitFor();
    await activity.locator(":scope > summary").click();
    assert.equal(await activity.getAttribute("open"), "");
    assert.match(await activity.innerText(), /turn.completed/i);
    await capture("expanded-transcript");

    const composer = page.locator(original ? "#composer" : "#task-composer");
    await composer.getByLabel(/^Show (?:composer )?attachments$/).press("Enter");
    const list = page.locator(original ? "#agent-attachment-flyout" : "#task-editor-attachments");
    await list.getByRole("button", { name: "All (2)", exact: true }).waitFor();
    await list.getByText("2 of 2 shown", { exact: true }).waitFor();
    const file = list.getByRole("link", { name: /^Shipping checklist/ });
    const guide = list.getByRole("link", { name: /^Shipping guide/ });
    await file.waitFor();
    assert.equal(await guide.getAttribute("href"), guideUrl);
    await capture("all-attachments");
    await list.getByRole("button", { name: "Links (1)", exact: true }).click();
    await list.getByText("1 of 2 shown", { exact: true }).waitFor();
    assert.equal(await file.isVisible(), false);
    assert.equal(await guide.getAttribute("href"), guideUrl);
    await capture("link-filter");
    await page.keyboard.press("Escape");

    const open = conversation.getByRole(original ? "button" : "link", { name: "Open full summary" });
    await open.press("Enter");
    const summary = page.locator(original ? '[data-side-kind="summary"]' : '[data-agent-pane="summary"]');
    const metric = summary.locator(original ? ".summary-outcome-grid > :last-child" : "#task-metrics > :last-child");
    assert.equal((await metric.innerText()).replace(/\s+/g, " "), "Attachments 2");
    await capture("saved-summary");
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ width, systemContext: true, authoredPrompt: true, turnCompleted: true,
      all: 2, links: 1, summaryAttachments: 2, guideUrl }));
  } finally {
    await context.close();
  }
}

if (output) fs.mkdirSync(output, { recursive: true });
run(process.argv.slice(2), async (browser, fixture, original) => {
  await fixture(true, async vm => {
    const agent = await releaseReview(vm, original);
    for (const [width, height] of VIEWPORTS) await scenario(browser, vm, agent, original, width, height);
  }, 2, worker);
}, { trackWorkers: true }).catch(error => {
  console.error(error);
  process.exitCode = 1;
});
