"use strict";

const assert = require("node:assert/strict");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { run, browserContext } = require("./original_access.cjs");
const { readCatalog, writeCatalog } = require("../support/local_state.cjs");

async function seed(host) {
  const file = path.join(host.root, "catalog.json");
  const catalog = JSON.parse(readCatalog(file));
  const names = ["Atlas", "Beacon", "Browser Tools", "Canvas", "Clip Studio", "Compass"];
  catalog.projects.forEach((project, index) => {
    project.name = names[index] || (index === 6 ? "Project-" + "LongName".repeat(12) : "Project " + index);
  });
  writeCatalog(file, JSON.stringify(catalog));
  let parent;
  for (const [index, name] of [[4, "Export review"], [4, "Review child"], [4, "Review notes"],
    [12, "Refresh topics"], [24, "Check release"], [33, "Run checks"], [45, "Read notes"]]) {
    const response = await fetch(host.base + "/agents", { method: "POST", headers: {
      "Content-Type": "application/json", Authorization: "Bearer " + host.token
    }, body: JSON.stringify({ name, project_key: catalog.projects[index].key, agent: "codex",
      parent_agent_key: name === "Review child" ? parent : undefined, start: false,
      template_key: "custom", prompt: "Check the sample.", client_request_id: randomUUID() }) });
    assert(response.ok, await response.clone().text());
    if (name === "Export review") parent = (await response.json()).agent.key;
  }
}

async function sample(browser, host, width) {
  const context = await browserContext(browser, host.base, width, 840, { colorScheme: "dark" });
  try {
    await context.addInitScript(token => {
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", "dark");
    }, host.token);
    const page = await context.newPage();
    await page.goto(host.base + "/ui#agents");
    const cards = page.locator("#projects > li");
    await cards.nth(59).waitFor();
    await page.evaluate(() => document.fonts.ready);
    if (process.env.GRID_EVIDENCE) await page.screenshot({
      path: path.join(process.env.GRID_EVIDENCE, "after-" + width + ".png") });
    const boxes = await cards.evaluateAll(nodes => nodes.map(node => node.getBoundingClientRect().toJSON()));
    assert.equal(boxes.filter(box => box.y === boxes[0].y).length, width === 390 ? 1 : 3);
    assert(boxes.every(box => Math.abs(box.width - boxes[0].width) <= 1));
    assert(boxes[0].height <= 54);
    const gap = width === 390 ? boxes[1].top - boxes[0].bottom : boxes[1].left - boxes[0].right;
    assert(Math.abs(gap - 10) <= 1);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
    const results = page.locator("#results");
    await results.getByText("7 agents in 5 projects · 55 empty", { exact: true }).waitFor();
    const occupied = cards.filter({ has: page.getByRole("link", { name: "Clip Studio", exact: true }) });
    assert.equal(await occupied.locator(".catalog-project-count").innerText(), "3");
    assert.equal(await occupied.locator(".catalog-owner").getAttribute("title"), "Host");
    await page.locator(width === 390 ? ".project-sort summary" : "#agent-catalog-actions summary").click();
    await page.getByRole("button", { name: "Select agents", exact: true }).click();
    const parent = occupied.getByRole("checkbox", { name: "Select Export review", exact: true });
    await parent.press("Space");
    assert(await parent.isChecked());
    await occupied.locator(".catalog-delegates summary").press("Enter");
    await occupied.getByRole("link", { name: "Review child", exact: true }).waitFor();
    await page.reload();
    await cards.nth(59).waitFor();
    assert.equal(await cards.count(), 60);
    const actions = await cards.locator(".catalog-project-create").evaluateAll(links => links.map(link => {
      const icon = link.querySelector("svg");
      const stroke = icon.querySelector("path").getBBox();
      return [link.offsetWidth, link.offsetHeight, icon.clientWidth, icon.clientHeight, stroke.width, stroke.height];
    }));
    assert.equal(actions.length, 60);
    for (const action of actions) assert.deepEqual(action, [44, 44, 20, 20, 18, 18]);
    await page.locator(".project-sort summary").click();
    await page.getByRole("radio", { name: "Agents A-Z" }).click();
    await cards.nth(54).waitFor();
    assert.equal(await cards.count(), 55);
    await page.reload();
    await cards.nth(54).waitFor();
    await results.getByText("7 agents in 5 projects · 55 empty", { exact: true }).waitFor();
    const search = page.locator("#filter");
    await search.fill("Beacon");
    await results.getByText("0 agents and 1 project match “Beacon”", { exact: true }).waitFor();
    await cards.first().locator(".catalog-project-link").focus();
    await page.keyboard.press("Tab");
    assert.equal(await page.locator(":focus").getAttribute("aria-label"), "New agent for Beacon");
    await page.keyboard.press("Enter");
    await page.waitForURL("**#project/fixture-01/agent/new");
    await page.goto(host.base + "/ui#agents");
    await search.fill("Export review");
    await results.getByText("1 agent and 1 project match “Export review”", { exact: true }).waitFor();
    await search.fill("no-such-project");
    await page.getByText("No matches", { exact: true }).waitFor();
    assert.equal(await cards.count(), 0);
  } finally { await context.close(); }
}

run(process.argv.slice(2), async (browser, fixture) => {
  await fixture(true, async host => {
    await seed(host);
    for (const width of [1280, 390]) await sample(browser, host, width);
  }, 60);
}).catch(error => { console.error(error); process.exitCode = 1; });
