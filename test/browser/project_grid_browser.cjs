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
    page.setDefaultTimeout(4500);
    await page.goto(host.base + "/ui#agents");
    page.on("pageerror", error => console.error(error));
    const cards = page.locator("#projects > li");
    const agents = page.locator("#catalog-results .catalog-agent");
    const projectsTab = page.locator('[data-catalog-tab="projects"]');
    const agentsTab = page.locator('[data-catalog-tab="agents"]');
    const results = page.locator("#results");
    const capture = async state => {
      if (process.env.GRID_EVIDENCE) await page.screenshot({
        path: path.join(process.env.GRID_EVIDENCE, state + "-" + width + ".png") });
    };
    await agents.first().waitFor();
    assert.equal(await cards.count(), 0);
    await capture("agents");
    const toggle = page.getByRole("button", { name: "Select agents", exact: true });
    await toggle.press("Space");
    const checkbox = agents.first().getByRole("checkbox");
    if (width === 390) await checkbox.tap();
    else await checkbox.press("Space");
    await page.getByText("1 selected", { exact: true }).waitFor();
    await page.getByRole("button", { name: "Select all visible" }).click();
    assert.equal(await page.locator("#agent-selection").innerText(), "6 selected");
    await capture("selection");
    await page.locator(".project-sort summary").click();
    await page.getByRole("radio", { name: "Agents A-Z" }).click();
    await agents.first().getByRole("link", { name: "Check release", exact: true }).waitFor();
    assert.equal(await page.locator("[data-agent-select]:checked").count(), 6);
    assert.equal(await page.locator("#agent-selection").innerText(), "6 selected");
    await page.getByRole("button", { name: "Deselect all" }).click();
    await page.getByRole("button", { name: "Done" }).click();
    assert(await toggle.evaluate(node => node === document.activeElement));
    assert.equal(await checkbox.isVisible(), false);
    await toggle.click();
    await checkbox.check();
    await toggle.click();
    assert.equal(await checkbox.isVisible(), false);
    assert.equal(await page.locator("[data-agent-select]:checked").count(), 0);
    assert.equal(await agents.locator(".catalog-row-menu").count(), 0);
    const row = agents.first();
    for (const [title, metadata] of [[true, false], [false, true], [true, true]]) {
      await row.evaluate((node, long) => {
        const fields = node.querySelectorAll("strong > span:last-child, small");
        fields.forEach((field, index) => {
          field.textContent = long[index] ? "Long agent field ".repeat(40) : "Short";
          const style = getComputedStyle(field);
          assertField(style.whiteSpace === "nowrap" && style.textOverflow === "ellipsis");
          assertField((field.scrollWidth > field.clientWidth) === long[index]);
        });
        function assertField(condition) {
          if (!condition) throw new Error("Expected independent single-line truncation");
        }
      }, [title, metadata]);
    }
    await capture("long");
    await page.reload();
    await row.getByRole("link", { name: "Check release", exact: true }).waitFor();
    await toggle.click();
    await checkbox.check();
    await projectsTab.click();
    await cards.nth(59).waitFor();
    assert.equal(await toggle.isVisible(), false);
    assert.equal(await page.locator("#agent-select-toggle").getAttribute("aria-pressed"), "false");
    await page.evaluate(() => document.fonts.ready);
    if (process.env.GRID_EVIDENCE) await page.screenshot({
      path: path.join(process.env.GRID_EVIDENCE, "after-" + width + ".png") });
    const boxes = await cards.evaluateAll(nodes => nodes.map(node => node.getBoundingClientRect().toJSON()));
    assert.equal(boxes.filter(box => box.y === boxes[0].y).length, width === 390 ? 1 : width === 768 ? 2 : 3);
    assert(boxes.every(box => Math.abs(box.width - boxes[0].width) <= 1));
    assert(boxes[0].height <= 54);
    const gap = width === 390 ? boxes[1].top - boxes[0].bottom : boxes[1].left - boxes[0].right;
    assert(Math.abs(gap - 10) <= 1);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
    await results.getByText("60 projects", { exact: true }).waitFor();
    const occupied = cards.filter({ has: page.getByRole("link", { name: "Clip Studio", exact: true }) });
    assert.equal(await occupied.locator(".catalog-project-count").innerText(), "3");
    assert.equal(await occupied.locator(".catalog-owner").getAttribute("title"), "Host");
    await occupied.locator(".catalog-row-menu summary").click();
    await occupied.getByRole("link", { name: "New agent", exact: true }).waitFor();
    await page.keyboard.press("Escape");
    await page.reload();
    await agents.first().getByRole("link", { name: "Check release", exact: true }).waitFor();
    await projectsTab.click();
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
    await page.getByRole("radio", { name: "Projects descending" }).click();
    await cards.nth(59).waitFor();
    assert.equal(await agents.count(), 0);
    const search = page.locator("#filter");
    await search.fill("Beacon");
    await results.getByText("1 project match “Beacon”", { exact: true }).waitFor();
    await cards.first().locator(".catalog-project-link").focus();
    await page.keyboard.press("Tab");
    assert.equal(await page.locator(":focus").getAttribute("aria-label"), "New agent for Beacon");
    await page.keyboard.press("Enter");
    await page.waitForURL("**#project/fixture-01/agent/new");
    await page.goto(host.base + "/ui#agents");
    await agentsTab.click();
    await agents.first().waitFor();
    await search.fill("Export review");
    await results.getByText("1 agent match “Export review”", { exact: true }).waitFor();
    await search.fill("no-such-project");
    await page.getByText("No matches", { exact: true }).waitFor();
    assert.equal(await cards.count(), 0);
  } finally { await context.close(); }
}

run(process.argv.slice(2), async (browser, fixture) => {
  await fixture(true, async host => {
    await seed(host);
    for (const width of [1280, 768, 390]) await sample(browser, host, width);
  }, 60);
}).catch(error => { console.error(error); process.exitCode = 1; });
