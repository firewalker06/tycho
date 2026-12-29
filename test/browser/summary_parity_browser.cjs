"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture } = require("../support/attachment_fixture.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
const viewports = [{ width: 1440, height: 900 }, { width: 390, height: 844 }];
const initialResult = "The field report is ready for review.";
const laterResult = "The field report review is complete.";

async function until(read) {
  const deadline = Date.now() + 12000;
  while (Date.now() < deadline) {
    const value = await read();
    if (value) return value;
    await delay(100);
  }
  throw Error("Fixture did not reach the expected run state");
}

async function verify(browser, viewport) {
  const vm = await fixture(target, product, {
    configure({ root }) {
      const worker = path.join(root, "codex");
      fs.copyFileSync(path.join(__dirname, "../fixtures/summary_worker.rb"), worker);
      fs.chmodSync(worker, 0o700);
    },
  });
  const context = await browser.newContext({
    viewport, isMobile: viewport.width === 390, hasTouch: viewport.width === 390, reducedMotion: "reduce",
  });
  try {
    await context.route("**/*", route =>
      new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
    vm.write("field-notes.md", "# Field notes\nWater level stayed constant.\n");
    await vm.start();

    const launched = name => until(() => fs.existsSync(path.join(vm.workspace, "launched-" + name)));
    const summaries = async key => (await vm.json("/agents/" + key + "/conversation")).run_summaries;
    const post = (key, action, expected, fields) => vm.json("/agents/" + key + "/" + action, expected,
      { method: "POST", data: { client_request_id: randomUUID(), ...fields } });
    const delegate = (parent, name) => vm.create(name, {
      start: false, parent_agent_key: parent, prompt: "Check the field notes.",
    });
    const parent = await vm.create("Field report", { prompt: "Plan the field report." });
    await launched("first");
    const child = await delegate(parent, "Notes agent");
    const draft = await delegate(parent, "Draft agent");
    await post(child, "start", 200, { parent_agent_key: parent });
    await launched("child");
    const message = { parent_agent_key: parent, prompt: "Check the field notes.", start: true, delay: 300,
      client_request_id: randomUUID() };
    await post(child, "messages", 202, message);
    await post(child, "messages", 202, message);
    vm.write("release-first", "");
    const first = (await until(async () => (await summaries(parent))[0])).metadata.summary_id;

    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    const address = vm.base + "/ui#agent/" + parent;
    const cards = page.getByRole("region", { name: "Conversation", exact: true }).locator('[data-message-role="summary"]');
    const summary = page.getByRole("region", { name: "Summary", exact: true });
    const actions = summary.getByRole("region", { name: "Delegated actions", exact: true });
    const actionRows = actions.getByRole("listitem");
    const shown = text => summary.getByText(text, { exact: true }).waitFor();
    await page.goto(address);
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    // The completion can open Summary automatically. The Conversation control
    // gives both viewport sizes the same way back to the saved run card.
    const firstCard = cards.filter({ hasText: initialResult });
    await page.locator("#task-conversation-link").waitFor();
    if (!await firstCard.isVisible()) {
      await page.locator("#task-conversation-link").click();
    }
    await firstCard.waitFor();
    const activity = page.locator(".task-event-group").filter({ hasText: "Turn completed" });
    const toggle = activity.locator(":scope > summary");
    assert.doesNotMatch(await toggle.innerText(), /turn completed/i);
    const completion = activity.locator('.ui-status[data-intent="success"]');
    assert.equal(await completion.count(), 1);
    assert.equal(await completion.isVisible(), false);
    await toggle.press("Enter");
    await completion.waitFor();
    assert.equal(await completion.innerText(), "Turn completed");
    assert(await completion.locator("..").locator("time[datetime]").isVisible());
    await toggle.click();
    const more = firstCard.getByLabel("Message actions");
    const open = firstCard.getByLabel("Open full summary");
    const center = async control => {
      const box = await control.boundingBox();
      return box.x + box.width / 2;
    };
    assert(Math.abs(await center(more.locator("svg")) - await center(open)) < 1);
    if (viewport.width === 390) await more.tap();
    else await more.press("Enter");
    const copy = firstCard.getByRole("button", { name: "Copy text" });
    await copy.waitFor();
    await copy.press("Escape");
    assert(await more.evaluate(node => node === document.activeElement));
    const delegatedMenu = firstCard.getByLabel("Show delegated actions (3)", { exact: true });
    await delegatedMenu.click();
    const menu = firstCard.getByRole("region", { name: "Summary delegated actions", exact: true });
    await menu.getByText("Queued", { exact: true }).waitFor();
    await delegatedMenu.press("Escape");
    await menu.waitFor({ state: "hidden" });
    const attachmentMenu = firstCard.getByLabel("Choose summary attachment", { exact: true });
    await attachmentMenu.click();
    const attachmentRegion = firstCard.getByRole("region", { name: "Summary attachments", exact: true });
    await attachmentRegion.getByText("Field notes (first)", { exact: true }).waitFor();
    await attachmentMenu.press("Escape");
    await attachmentRegion.waitFor({ state: "hidden" });
    await firstCard.getByRole("link", { name: "Open full summary", exact: true }).click();
    await shown(initialResult);
    const section = summary.getByLabel("Structured summary details");
    assert.match(await section.innerText(), /The field report is ready for review\.[\s\S]*Report reference \(first\)[\s\S]*Field notes \(first\)[\s\S]*End of the first report\./);
    assert.equal(await section.getByRole("link", { name: "Report reference (first)", exact: true }).getAttribute("href"), "https://example.invalid/first");
    assert.equal(await summary.getByText("Est. total cost", { exact: true }).count(), 1);
    assert.equal(await actionRows.count(), 3);
    assert.equal(await actionRows.filter({ hasText: "Notes agent" }).getByText("Started", { exact: true }).count(), 1);
    assert.equal(await actionRows.filter({ hasText: "Notes agent" }).getByText("Queued", { exact: true }).count(), 1);
    assert.equal(await actionRows.filter({ hasText: "Draft agent" }).getByText("Created", { exact: true }).count(), 1);
    assert.equal(await actionRows.getByRole("link", { name: "Draft agent", exact: true }).getAttribute("href"), "#agent/" + draft);

    await post(parent, "messages", 200, { prompt: "Review the field report.", start: true });
    await launched("second");
    await delegate(parent, "Review agent");
    await post(child, "messages", 202, message);
    const update = summary.getByRole("button", { name: "Update summary", exact: true });
    const latest = summary.getByRole("link", { name: "View latest summary", exact: true });
    await update.waitFor();
    const refreshed = page.waitForResponse(response => new URL(response.url()).pathname === "/ui/fragments/agents/" + parent);
    await update.click();
    assert((await refreshed).ok());
    await shown(initialResult);
    assert.equal(requestedRun(page), first);
    vm.write("release-second", "");
    const second = (await until(async () => (await summaries(parent))[1])).metadata.summary_id;
    await latest.waitFor();
    await shown(initialResult);
    await page.reload();
    await latest.waitFor();
    await shown(initialResult);
    assert.equal(await actionRows.count(), 3);
    assert.equal(await summary.getByText("Newer summary available", { exact: true }).count(), 1);
    assert.equal(await summary.locator('.ui-alert[data-intent="info"] [role="status"]').count(), 1);
    if (viewport.width === 390) await latest.tap();
    else await latest.press("Enter");
    await shown(laterResult);
    assert.equal(requestedRun(page), second);
    assert.equal(await actionRows.count(), 1);
    assert.equal(await actionRows.getByText("Review agent", { exact: true }).count(), 1);
    assert.equal(await latest.count(), 0);
    await summary.getByRole("link", { name: "Previous summary", exact: true }).click();
    await shown(initialResult);
    await summary.getByRole("link", { name: "Next summary", exact: true }).click();
    await shown(laterResult);

    const invalid = await vm.create("Invalid field report", { prompt: "Return an invalid result." });
    const failed = (await until(async () => (await summaries(invalid))[0])).metadata;
    assert.equal(failed.status, "failed");
    assert.equal(failed.delegated_actions, undefined);
    const invalidResponse = await vm.json("/agents/" + invalid + "/conversation");
    const diagnostics = invalidResponse.conversation.filter(block => block.kind === "validation_retry");
    assert.equal(diagnostics.at(-1).metadata.will_retry, false);
    assert(diagnostics.at(-1).metadata.errors.some(error => error.path === "$.status"));
    await page.goto(vm.base + "/ui#agent/" + invalid + "/summary/" + failed.summary_id);
    await summary.getByText(/Structured output validation failed/).waitFor();
    assert.equal(await summary.getByLabel("Structured summary details").count(), 0);

    // Let the child finish before removing its state. Disconnect the fixture
    // callback so finishing the child does not start a third parent run.
    await vm.json("/agents/" + child + "/delegation", 200, { method: "PATCH", data: { connected: false } });
    vm.write("release-child", "");
    await vm.completed(child, 1, 0);
    console.log(`Summary controls passed at ${viewport.width} × ${viewport.height}`);
  } finally {
    for (const name of ["first", "second", "child"]) vm.write("release-" + name, "");
    await context.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true, maxRetries: 5 });
  }
}

function requestedRun(page) {
  return new URL(page.url()).hash.split("/").at(-1);
}

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || process.env.ENTRY_CHROME });
  try {
    for (const viewport of viewports) await verify(browser, viewport);
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
