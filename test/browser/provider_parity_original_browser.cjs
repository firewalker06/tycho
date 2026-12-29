"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const { chromium } = require(process.env.TASK_PLAYWRIGHT || "playwright");

const agentHash = row => "#agent/" + encodeURIComponent(row.key);
const summaryHash = row => agentHash(row) + "/summary/" + encodeURIComponent(row.summary_id);
const summaryCard = (page, row) => page.locator(`[data-run-summary-id=${JSON.stringify(row.summary_id)}]`);

function summaryView(page) {
  const panel = page.getByRole("region", { name: "Summary", exact: true });
  const heading = panel.locator(".agent-summary-heading .section-label > span");
  const cost = panel.locator(".summary-outcome-grid .kv").filter({
    has: page.getByText("Est. total cost", { exact: true }),
  }).locator("strong");
  return { heading, cost };
}

async function observeLegacyRoute(page, origin, row) {
  if (row.summary_id === row.run_id) return;

  const hash = summaryHash({ ...row, summary_id: row.run_id });
  await page.goto(origin + "/ui" + hash);
  const { heading, cost } = summaryView(page);
  await cost.waitFor({ timeout: 10000 });
  console.log(JSON.stringify({
    check: "previous probe used the run ID",
    hash: new URL(page.url()).hash,
    selected_run: await heading.innerText(),
    rendered_cost: await cost.innerText(),
  }));
}

async function observeSelectedSummary(page, row, check) {
  await page.waitForURL(url => url.hash === summaryHash(row));
  const { heading, cost } = summaryView(page);
  await heading.filter({ hasText: new RegExp(`^Run #${row.run_number}(?: /|$)`) }).waitFor();
  await cost.waitFor();
  const value = await cost.innerText();
  console.log(JSON.stringify({
    check,
    hash: new URL(page.url()).hash,
    run_number: row.run_number,
    rendered_cost: value,
  }));
  assert.equal(value, row.expected, `Cost on run #${row.run_number} at ${summaryHash(row)}`);
}

async function check() {
  const probe = JSON.parse(fs.readFileSync(0, "utf-8"));
  const browser = await chromium.launch({
    headless: true,
    executablePath: process.env.TASK_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  });
  try {
    const context = await browser.newContext({ serviceWorkers: "block", locale: "en-US" });
    await context.route("**/*", route => new URL(route.request().url()).origin === probe.origin
      ? route.continue() : route.abort());
    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), probe.token);
    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    if (process.env.TASK_COMPARE_LEGACY_SUMMARY_ROUTE === "1") {
      await observeLegacyRoute(page, probe.origin, probe.rows[0]);
    }
    for (const row of probe.rows) {
      await page.goto(probe.origin + "/ui" + agentHash(row));
      const card = summaryCard(page, row);
      const open = card.getByRole("button", { name: "Open full summary", exact: true });
      await open.click();
      await observeSelectedSummary(page, row, "original selected Summary");
      if (row === probe.rows[0]) {
        await page.reload();
        await observeSelectedSummary(page, row, "original selected Summary after reload");
      }
    }
    await page.goto(probe.origin + "/ui#agent/" + probe.data_key);
    await page.getByText("Before fixture tools", { exact: true }).first().waitFor();
    await page.getByRole("button", { name: "Open full summary", exact: true }).waitFor();
    await page.goto(probe.origin + "/ui" + agentHash(probe.stopped));
    const stopped = summaryCard(page, probe.stopped);
    await stopped.getByText("Stopped", { exact: true }).waitFor();
    await stopped.getByText("This run returned without a usable structured summary.", { exact: true }).waitFor();
    await page.goto(probe.origin + "/ui#agent/" + probe.mixed_key);
    const usage = page.locator('[aria-label="Agent usage metrics"]');
    const usageGroup = page.locator("details.message-group").filter({ has: usage }).first();
    if (await usageGroup.getAttribute("open") === null) await usageGroup.locator(":scope > summary").click();
    const usageCost = usageGroup.locator(".turn-completed-metric").filter({
      has: page.getByText("Cost", { exact: true }),
    }).locator("strong");
    await usageCost.waitFor();
    const historyAmount = await usageCost.innerText();
    console.log(JSON.stringify({ check: "original History reported cost", rendered_cost: historyAmount }));
    assert.equal(historyAmount, "~$1.50");
    console.log("Original Remote History and selected Summary rendered");
  } finally {
    await browser.close();
  }
}

check().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
