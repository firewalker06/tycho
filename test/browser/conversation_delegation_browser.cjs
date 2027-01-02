"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { fixture } = require("../support/attachment_fixture.cjs");
const { writeAgent } = require("../support/local_state.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
const legacy = target === "--reference";
const evidence = process.env.TYCHO_DELEGATION_SCREENSHOTS;
const before = process.env.TYCHO_DELEGATION_BASELINE === "1";

const historyKey = "atlas-agent-000000000000000000001604";
const longPrompt = "Check the release notes for " + "ReleaseCandidate".repeat(8);

function seedHistory({ state, workspace }) {
  const stamp = "2025-01-01T12:00:00Z";
  const grouped = { kind: "message", role: "user", created_at: stamp, metadata: {
    delegation_callback: true, delegation_reports: [
      { child: { name: "Review release" }, summary: "See [release notes](https://example.test/notes)." },
      { child: { name: "Check archive" }, summary: "Archive verified." },
    ],
  } };
  const started = { kind: "delegation_event", created_at: stamp, metadata: { event: "agent_started" } };
  const first = { id: "first", state: "completed", prompt: longPrompt };
  const second = { id: "second", source: "schedule", state: "processing", prompt: "Verify the archive." };
  const read = (id, entries) => ({ kind: "queue_read", created_at: stamp, metadata: {
    read_id: id, prompt_queue_entries: entries,
  } });
  const transcript = [started, read("single", [first]), read("mixed", [first, second]), grouped];
  for (let index = 0; index < 51; index++) {
    transcript.push({ kind: "message", role: "assistant", content: "History marker " + index, created_at: stamp });
  }
  for (const state of ["missing", "hidden", "offline"]) {
    transcript.push({ kind: "delegation_callback", created_at: stamp, metadata: {
      agent_reference: { state, name: state === "hidden" ? undefined : "Release".repeat(20) },
      delegation_report: { summary: "Unavailable " + state },
    } });
  }
  const agent = { key: historyKey, name: "History fixture", project_key: "atlas", agent: "codex", workspace,
    phase: "finished", result: "success", summary: "History saved", current_run_id: randomUUID(), run_count: 1,
    prompt: "Review.", revision: 1, created_at: stamp, updated_at: stamp, started_at: stamp, finished_at: stamp, transcript };
  writeAgent(path.join(state, "agent-runs", historyKey + ".json"), JSON.stringify(agent));
}

async function checkReadQueue(page, group) {
  const cards = page.locator("[data-queue-read]");
  assert.equal(await cards.count(), 2);
  const reference = await group.boundingBox();
  for (const [index, count] of [1, 2].entries()) {
    const card = cards.nth(index);
    const rows = card.locator("[data-read-entry]");
    assert.equal(await rows.count(), count);
    assert.deepEqual(await rows.locator(".conversation-status").allTextContents(),
      ["Queued message · completed", "Scheduled prompt · processing"].slice(0, count));
    assert.deepEqual(await rows.locator(".task-markdown").allTextContents(),
      [longPrompt, "Verify the archive."].slice(0, count));
    const header = card.locator(".delegation-heading");
    assert.equal(await header.locator(".delegation-brand").innerText(), "READ QUEUE");
    assert.equal(await header.locator("time").getAttribute("datetime"), "2025-01-01T12:00:00Z");
    const bounds = await card.boundingBox();
    assert.equal(bounds.x, reference.x);
    assert.equal(bounds.width, reference.width);
    const left = (await header.boundingBox()).x;
    for (const row of await rows.all()) {
      assert.equal(await row.evaluate(el => getComputedStyle(el).listStyleType), "none");
      assert.equal((await row.locator(".conversation-status").boundingBox()).x, left);
      assert.equal((await row.locator(".task-markdown").boundingBox()).x, left);
    }
    assert(await card.evaluate(el => el.scrollWidth <= el.clientWidth + 1));
  }
}

async function checkHistory(page, base) {
  await page.goto(base + "/ui#agent/" + historyKey);
  const cards = page.locator(".delegation-result");
  for (const state of ["missing", "hidden", "offline"]) {
    const card = cards.filter({ hasText: "Unavailable " + state });
    await card.waitFor();
    assert.equal(await card.locator(".delegation-open").getAttribute("aria-disabled"), "true");
    assert.equal(await card.locator("a").count(), 0);
    assert(await card.evaluate(el => el.scrollWidth <= el.clientWidth + 1));
  }
  const older = page.getByRole("button", { name: "Load older messages" });
  await older.focus();
  await older.press("Enter");
  const group = cards.filter({ hasText: "2 delegated agents" });
  await group.getByRole("heading", { name: "Review release" }).waitFor();
  assert.equal(await group.locator(".delegation-brand").innerText(), "DELEGATED");
  await checkReadQueue(page, group);
  await group.getByRole("heading", { name: "Check archive" }).waitFor();
  assert.equal(await group.getByRole("link", { name: "release notes" }).getAttribute("href"), "https://example.test/notes");
  assert.equal(await page.locator("#task-messages [data-delegation-event]").getByText("Started", { exact: true }).count(), 0);
  const markers = await page.locator("#task-messages .task-message-content p").allTextContents();
  assert.deepEqual(markers.filter(text => text.startsWith("History marker")), Array.from({ length: 51 }, (_, i) => "History marker " + i));
}

(async () => {
  const vm = await fixture(target, path.resolve(product), {
    configure(options) {
      fs.copyFileSync(path.join(__dirname, "../fixtures/conversation_delegation_worker.rb"), path.join(options.root, "codex"));
      fs.chmodSync(path.join(options.root, "codex"), 0o700);
      if (!legacy && !before) seedHistory(options);
    },
  });
  const browser = await chromium.launch({ executablePath: process.env.ENTRY_CHROME || process.env.CHROME_PATH });
  try {
    await vm.start();
    const parent = await vm.create("Release review", { start: false });
    const children = new Map();
    for (const name of ["Check archive", "Verify" + "Release".repeat(10), "Check tests"]) {
      children.set(name, await vm.create(name, { start: false, parent_agent_key: parent }));
    }
    const child = children.get("Check tests");
    const send = async (prompt, fields = {}) => {
      const response = await vm.request("/agents/" + child + "/messages", { method: "POST",
        data: { parent_agent_key: parent, prompt, start: true, client_request_id: randomUUID(), ...fields } });
      assert(response.ok, "Send failed with HTTP " + response.status);
      return response.json();
    };
    const message = "Verify the release checklist.\nRecord the result.";
    const followup = "Check the release notes.";
    await send(message);
    await send(followup, { delay: 3600 });
    vm.write("release-child", "");
    await vm.completed(child, 1, 0);
    await vm.completed(parent, 1, 0);

    for (const [width, height] of [[1440, 900], [390, 844]]) {
      const page = await browser.newPage({ viewport: { width, height }, reducedMotion: "reduce" });
      await page.goto(vm.base + "/ui#agent/" + parent);
      await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
      await page.getByRole("button", { name: "Save", exact: true }).click();
      const report = page.locator(legacy ? ".delegation-callback-event" : '[data-delegation-event="delegation_callback"]').first();
      await report.waitFor({ timeout: 15000 });
      const first = legacy ? page.locator(".delegation-send-event").first() : before ?
        page.locator('[data-delegation-event="delegation_event"]').first() : page.locator(".delegation-send").first();
      await first.evaluate(el => el.scrollIntoView({ block: "start" }));
      await page.evaluate(() => document.fonts.ready);
      if (evidence) await page.screenshot({ path: path.join(evidence, process.env.TYCHO_DELEGATION_LABEL + "-" + width + ".png") });
      if (!legacy && !before) {
        const sent = page.locator(".delegation-send").filter({ hasText: message.split("\n")[0] });
        const queued = page.locator(".delegation-send").filter({ hasText: followup });
        const created = page.locator(".delegation-send").filter({ has: page.locator(".delegation-brand", { hasText: "Created" }) });
        for (let attempt = 0; attempt < 2; attempt++) {
          await sent.waitFor();
          assert.equal(await created.count(), children.size);
          assert.equal(await created.locator(".delegation-prompt").count(), 0);
          for (const [name, key] of children) {
            const event = created.filter({ has: page.getByRole("link", { name: "Open subagent " + name, exact: true }) });
            assert.equal(await event.locator(".delegation-brand").innerText(), "CREATED");
            assert.match(await event.locator("time[data-delegation-time]").innerText(), /^\d+[smh]$/);
            const card = event.locator(".delegation-card");
            assert.equal(await card.getAttribute("href"), "#agent/" + key);
            assert.equal(await card.locator("strong").textContent(), name);
            assert.equal(await card.locator("small").textContent(), (key === child ? "Succeeded" : "Idle") + " · Atlas");
            assert.equal(await card.locator("svg").count(), 1);
            assert(await card.evaluate(el => el.scrollWidth <= el.clientWidth + 1));
          }
          assert.equal(await sent.locator("pre").textContent(), message);
          assert.equal(await sent.locator(".delegation-brand").innerText(), "SENT");
          assert.equal(await queued.locator(".delegation-brand").innerText(), "QUEUED");
          assert.equal(await report.locator(".delegation-brand").innerText(), "DELEGATED");
          assert.equal(await report.getByRole("link", { name: "Open subagent Check tests" }).count(), 1);
          assert.equal(await page.locator("#task-messages [data-delegation-event]").getByText("Started", { exact: true }).count(), 0);
          assert.equal(await sent.count(), 1);
          assert.equal(await queued.count(), 1);
          if (attempt === 0) await page.reload();
        }
        const open = report.getByRole("link", { name: "Open subagent Check tests" });
        await open.focus();
        await open.press("Enter");
        await page.waitForURL(url => url.hash === "#agent/" + child);
        for (const [name, key] of children) {
          await page.goto(vm.base + "/ui#agent/" + parent);
          const card = created.getByRole("link", { name: "Open subagent " + name, exact: true });
          await card.click();
          await page.waitForURL(url => url.hash === "#agent/" + key);
        }
        await checkHistory(page, vm.base);
      }
      await page.close();
    }
  } finally {
    vm.write("release-child", "");
    await browser.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
