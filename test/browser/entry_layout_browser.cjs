"use strict";

const assert = require("node:assert/strict");
const { mkdirSync, writeFileSync } = require("node:fs");
const { join } = require("node:path");
const { run, browserContext } = require("./original_access.cjs");
const { readPhoneOnboarding } = require("./entry_phone_geometry.cjs");

const [target, executable] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(target) && executable,
  "Use --original REPO, --ruby RUBY_PATH, or --binary BINARY_PATH");
const original = target === "--original";

const desktop = { width: 1440, height: 900 };
const phone = { width: 390, height: 844 };
// The catalog uses the approved project grid from issue 609.
const catalogCases = [
  [desktop, { x: 169, y: 232, width: 1258, height: 54 }],
  [phone, { x: 12, y: 275, width: 366, height: 118 }],
];
const phoneCard = { x: 18, y: 18, width: 354 };
const tolerance = 2;
const resultsDir = process.env.ENTRY_LAYOUT_RESULTS_DIR;

async function measure(sample, target, expected, requireNoOverflow = false) {
  const bounds = await target.evaluate(async element => {
    await document.fonts.ready;
    const { x, y, width, height } = element.getBoundingClientRect();
    const overflow = document.documentElement.scrollWidth - document.documentElement.clientWidth;
    return { x, y, width, height, overflow };
  });
  const delta = Object.fromEntries(Object.entries(expected).map(([name, value]) => [name, Math.abs(bounds[name] - value)]));
  Object.assign(sample, { bounds, expected, delta, tolerance,
    geometryPassed: (!requireNoOverflow || bounds.overflow === 0) && Object.values(delta).every(value => value <= tolerance) });
}

async function openEntry(browser, { base, token }, viewport, hash, check) {
  const context = await browserContext(browser, base, viewport.width, viewport.height);
  try {
    if (hash === "#agents") {
      await context.addInitScript(() => sessionStorage.setItem("hq.remote.agentSort", "project_asc"));
    }
    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    await page.goto(base + "/ui" + hash);
    const input = page.getByLabel("Remote token", { exact: true });
    await input.fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await input.waitFor({ state: "hidden" });
    await page.locator(original ? "#tycho-boot-shell" : "#boot").waitFor({ state: "hidden" });
    await check(page);
  } finally {
    await context.close();
  }
}

async function checkCatalog(page, sample, expected) {
  await page.locator('[data-catalog-tab="projects"]').click();
  const list = page.getByRole("list", { name: "Project list" });
  const rows = list.locator(".catalog-project-link");
  const names = ["Atlas", "Fixture project 01"];
  await rows.last().waitFor();
  assert.deepEqual(await rows.allTextContents(), names);
  const filter = page.getByRole("searchbox", { name: "Search projects" });
  assert.equal(await filter.inputValue(), "");
  await measure(sample, list, expected, true);

  await filter.fill("Fixture project");
  await page.getByText("1 project match “Fixture project”", { exact: true }).waitFor();
  assert.deepEqual(await rows.allTextContents(), names.slice(1));
  sample.actions.push("search");
  await filter.fill("");
  await page.locator('[data-catalog-tab="agents"]').click();
  await page.getByRole("button", { name: "Archived agents", exact: true }).click();
  await page.getByText("No archived agents", { exact: true }).waitFor();
  sample.actions.push("Archived");
  await page.getByRole("button", { name: "Active agents", exact: true }).click();
  await page.locator('[data-catalog-tab="projects"]').click();
  await rows.last().waitFor();
  assert.deepEqual(await rows.allTextContents(), names);
  sample.actions.push("Active");
  await page.locator(".project-sort summary").click();
  await page.getByRole("radio", { name: "Projects descending" }).check();
  await rows.first().filter({ hasText: names[1] }).waitFor();
  assert.deepEqual(await rows.allTextContents(), [...names].reverse());
  sample.actions.push("descending sort");
  await rows.filter({ hasText: "Atlas" }).click();
  await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
  assert.equal(new URL(page.url()).hash, "#project/atlas");
  sample.actions.push("open Atlas");
}

async function checkOnboarding(page, sample) {
  const card = page.locator(original ? ".onboarding-panel" : ".onboarding");
  await card.getByRole("heading", { name: "Coding agent orchestrations using your own harness", exact: true }).waitFor();
  const workspace = card.locator(original ? ".onboarding-workspace code" : "#welcome-path");
  await workspace.and(page.getByText(/tycho-projects\/welcome/)).waitFor();
  const welcome = card.getByRole("button", { name: "Create Welcome Sandbox", exact: true });
  const newProject = card.getByRole(original ? "button" : "link", { name: "New project", exact: true });
  await measure(sample, card, phoneCard, !original);
  const layout = await readPhoneOnboarding(page, card, workspace, { welcome, newProject });
  sample.phone = layout;
  const fixedViewport = Object.values(layout.offsets).every(offset => offset === 0);
  const reachable = Object.values(layout.controls).every(control =>
    control.focused && control.hit && control.enabled && control.fitsHorizontally);
  const pathFits = layout.path.left >= sample.bounds.x && layout.path.right <= sample.bounds.x + sample.bounds.width;
  const pathIsClipped = original && ["clip", "hidden"].includes(layout.path.overflowX);
  sample.geometryPassed &&= fixedViewport && reachable && layout.document.outside.length === 0 &&
    (pathFits || pathIsClipped);

  await newProject.tap();
  await page.waitForURL("**#projects/new");
  await page.getByLabel("Project Name", { exact: true }).waitFor();
  sample.actions.push("open New project");
}

run(process.argv.slice(2), async (browser, fixture) => {
  const mode = target.slice(2);
  const evidence = { mode, chrome: browser.version(), samples: [], passed: false };
  try {
    if (!original) {
      await fixture(true, async host => {
        for (const [viewport, expected] of catalogCases) {
          const sample = { case: "Agents project list", viewport, actions: [] };
          evidence.samples.push(sample);
          await openEntry(browser, host, viewport, "#agents", page => checkCatalog(page, sample, expected));
        }
      }, 2);
    }
    await fixture(true, async host => {
      const sample = { case: "Phone onboarding card", viewport: phone, actions: [] };
      evidence.samples.push(sample);
      await openEntry(browser, host, phone, "", page => checkOnboarding(page, sample));
    }, 0);
    const failed = evidence.samples.filter(sample => !sample.geometryPassed);
    assert.equal(failed.length, 0, failed.map(sample =>
      sample.case + " at " + sample.viewport.width + " CSS px").join(", "));
    evidence.passed = true;
  } finally {
    const json = JSON.stringify(evidence, null, 2);
    console.log(json);
    if (resultsDir) {
      mkdirSync(resultsDir, { recursive: true });
      writeFileSync(join(resultsDir, "entry-layout-" + mode + ".json"), json + "\n");
    }
  }
}).catch(error => { console.error(error); process.exitCode = 1; });
