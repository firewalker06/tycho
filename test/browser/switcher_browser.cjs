"use strict";

const { readCatalog, writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture, pin } = require("../support/attachment_fixture.cjs");
const { browserContext } = require("./original_access.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [mode, target] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(mode) && target,
  "Usage: switcher_browser.cjs --original REPO | --ruby SERVER_RB | --binary EXECUTABLE");
const original = mode === "--original";
const prompt = "Collect the attachment examples.";
const resultText = "Collected the attachment examples.";
const agentHash = key => "#agent/" + encodeURIComponent(key);
const orderOnly = process.env.SWITCHER_ORDER_ONLY === "1";

async function activity(vm, ids) {
  const { agents } = await vm.json("/agents");
  return Object.fromEntries(Object.entries(ids).map(([label, key]) => {
    const agent = agents.find(item => item.key === key);
    assert(agent, label + " is present in the public agent list");
    const { updated_at, finished_at, started_at, created_at, awaiting_input, last_result } = agent;
    return [label, { updated_at, finished_at, started_at, created_at, awaiting_input, last_result }];
  }));
}

async function create(vm, project, name, parent, start = false) {
  const response = await vm.request("/agents", { method: "POST", data: {
    project_key: project, agent: "codex", template_key: "custom", name, prompt, start, client_request_id: randomUUID(),
    ...(parent ? { parent_agent_key: parent } : {}),
  } });
  const body = await response.json();
  assert(response.ok && body.agent?.key, "Create a switcher fixture agent. HTTP " + response.status + " " + JSON.stringify(body));
  return body.agent.key;
}

async function setup(vm, longLabels) {
  const catalog = path.join(vm.root, "state", "catalog.json");
  const config = path.join(vm.root, "hq.yml");
  const birchWorkspace = path.join(vm.root, "birch");
  fs.mkdirSync(birchWorkspace, { mode: 0o700 });
  for (const file of [catalog, config]) {
    const data = JSON.parse(file === catalog ? readCatalog(file) : fs.readFileSync(file, "utf8"));
    const name = longLabels ? "Birch" + "Project".repeat(12) : "Birch";
    data.projects.push({ key: "birch", name, path: birchWorkspace, agent: "codex" });
    if (file === catalog) writeCatalog(file, JSON.stringify(data));
    else fs.writeFileSync(file, JSON.stringify(data));
  }
  await vm.start();
  const { projects } = await vm.json("/projects");
  assert.deepEqual(projects.map(project => project.key).sort(), ["atlas", "birch"]);
}

async function seed(vm, longLabels) {
  const parent = await create(vm, "atlas", "Coordinator");
  const child = await create(vm, "atlas", "Needle child", parent);
  // A direct Start keeps the tree link and prevents a callback from updating the parent during the sort check.
  await vm.json("/agents/" + child + "/start", 200, { method: "POST", data: { client_request_id: randomUUID() } });
  const record = (await vm.json("/agents/" + child)).agent;
  assert.equal(record.delegation?.parent?.key || record.delegation?.parent?.agent_key, parent,
    "The public create response produced a child with a parent");
  assert.equal(record.delegation.parent.owner, "user", "Direct Start keeps report delivery under user control");
  await vm.completed(child);
  const reader = await create(vm, "atlas", "Recent report", null, true);
  const completedReader = await vm.completed(reader);
  // The pinned server reports activity at whole-second precision.
  const nextActivity = Date.parse(completedReader.updated_at) + (original ? 1000 : 1);
  await delay(Math.max(0, nextActivity - Date.now()));
  const other = await create(vm, "birch", longLabels ? "Helper".repeat(12) : "Latest helper");
  for (const key of [child, reader]) {
    const { conversation } = await vm.json("/agents/" + key + "/conversation");
    assert(conversation.some(block => block.role === "assistant" && block.content.includes(resultText)), "Saved assistant result missing");
  }
  const roots = await Promise.all([parent, reader, other].map(async key => (await vm.json("/agents/" + key)).agent));
  assert.equal(roots[1].unread, true, "The direct saved run starts unread");
  return { parent, child, reader, other };
}

async function checkDelegatedLayout(vm, panel, trigger) {
  const chain = [await create(vm, "atlas", "Chain coordinator")];
  for (let depth = 1; depth <= 5; depth++) {
    chain.push(await create(vm, "atlas", "Delegate " + depth, chain.at(-1)));
  }
  await trigger.click();
  const expand = panel.getByRole("button", { name: /^Expand delegated agents \(/ });
  await expand.click();
  await panel.locator(`[data-switcher-agent="${chain.at(-1)}"]`).waitFor();
  for (const key of chain.slice(1, -1)) {
    const link = panel.locator(`[data-switcher-agent="${key}"]`);
    const row = link.locator("..");
    assert.equal(await row.locator("button").count(), 2);
    const layout = await link.evaluate(el => {
      const name = el.querySelector("strong > span:last-child").getBoundingClientRect();
      const status = el.querySelector(".switcher-label small").getBoundingClientRect();
      const mark = el.querySelector(".switcher-status-icon").getBoundingClientRect();
      const title = el.querySelector("strong").getBoundingClientRect();
      return { nameWidth: name.width, separated: name.bottom <= status.top,
        inset: mark.left - el.closest("li").getBoundingClientRect().left,
        gap: title.left - mark.right, slot: mark.width, overflow: el.scrollWidth - el.clientWidth };
    });
    assert(layout.nameWidth >= 40 && layout.separated && layout.overflow <= 0, JSON.stringify(layout));
    assert.deepEqual([layout.inset, layout.gap, layout.slot], [13, 10, 42]);
  }
}

async function measure(panel, search) {
  const geometry = await panel.evaluate(element => {
    const b = element.getBoundingClientRect();
    const viewport = visualViewport;
    return { x: b.x, y: b.y, right: b.right, bottom: b.bottom, width: viewport.width, height: viewport.height,
      overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth };
  });
  assert(geometry.x >= 0 && geometry.y >= 0 && geometry.right <= geometry.width + 1 && geometry.bottom <= geometry.height + 1,
    JSON.stringify(geometry));
  assert.equal(geometry.overflow, 0);
  const focus = await search.evaluate(el => {
    const style = getComputedStyle(el.closest(".search-box") || el);
    return { active: document.activeElement === el, width: parseFloat(style.outlineWidth), style: style.outlineStyle };
  });
  assert(focus.active && focus.width >= 2 && focus.style !== "none", JSON.stringify(focus));
  console.log(JSON.stringify({ mode, geometry, focus }));
}

async function focused(locator) {
  await locator.evaluate(el => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  assert(await locator.evaluate(el => document.activeElement === el), "Expected keyboard focus on the visible control");
}

async function checkCreateMenu(page, navigate, panel, search) {
  const feature = Promise.withResolvers();
  const catalog = Promise.withResolvers();
  const featureArrived = Promise.withResolvers();
  const catalogArrived = Promise.withResolvers();
  await page.route("**/ui-feature/lifecycle-*.js", async route => {
    featureArrived.resolve();
    await feature.promise;
    await route.continue();
  });
  await page.route(url => url.pathname === "/ui/fragments/catalog" && url.searchParams.get("view") === "agents", async route => {
    catalogArrived.resolve();
    await catalog.promise;
    await route.continue();
  });
  const create = page.locator('#task-create > button[aria-controls="task-create-menu"]');
  const menu = page.getByRole("menu", { name: "Create", exact: true });
  const newAgent = menu.getByRole("menuitem", { name: "New agent", exact: true });
  try {
    await navigate();
    await Promise.all([
      featureArrived.promise, catalogArrived.promise,
      page.locator("#feature-status").waitFor(),
      page.getByText("Loading agents…", { exact: true }).waitFor()
    ]);
    await create.click();
    await focused(newAgent);
    feature.resolve();
    await page.locator("#feature-status").waitFor({ state: "hidden" });
    assert(await newAgent.isVisible(), "Create stays open while the same Agents route renders");
    await focused(newAgent);

    await page.keyboard.press("Control+k");
    await search.waitFor();
    await focused(search);
    assert.equal(await create.getAttribute("aria-expanded"), "false");
    assert.equal(await menu.isVisible(), false);

    catalog.resolve();
    await page.getByText(/\d+ agents in/).waitFor();
    await focused(search);
    const expand = panel.getByRole("button", { name: /^Expand delegated agents \(/ });
    await expand.focus();
    await page.keyboard.press("c");
    const dialog = page.getByRole("dialog", { name: "New agent" });
    assert.equal(await dialog.isVisible(), false, "Create shortcut leaves the switcher in control");
    await focused(expand);
    await page.keyboard.press("Escape");
    await panel.waitFor({ state: "hidden" });
    await focused(create);
    await page.keyboard.press("ArrowDown");
    await page.keyboard.press("Enter");
    await dialog.waitFor();
    await page.keyboard.press("Escape");
    await dialog.waitFor({ state: "hidden" });
  } finally {
    feature.resolve();
    catalog.resolve();
  }
}

async function dismissOverMenu(page, panel, search, menu, returnControl) {
  await page.keyboard.press("Meta+k");
  await focused(search);
  await menu.waitFor({ state: "hidden" });
  await page.keyboard.type("no matching fixture");
  await page.keyboard.press("Escape");
  assert.equal(await search.inputValue(), "");
  await focused(search);
  await page.keyboard.press("Escape");
  await panel.waitFor({ state: "hidden" });
  await focused(returnControl);
  await menu.waitFor({ state: "hidden" });
}

async function checkConversationMenu(page, panel, search, activate) {
  const trigger = page.locator("#task-conversation-actions > summary");
  const menu = page.locator("#task-conversation-actions").getByRole("menu");
  const refresh = menu.getByRole("menuitem", { name: "Refresh conversation", exact: true });
  for (const openWithPointer of [false, true]) {
    if (openWithPointer) await activate(trigger);
    await trigger.press("ArrowDown");
    await focused(refresh);
    await dismissOverMenu(page, panel, search, menu, trigger);
    await page.keyboard.press("Enter");
    await menu.waitFor();
    await focused(trigger);
    await page.keyboard.press("Escape");
    await menu.waitFor({ state: "hidden" });
  }
}

async function checkMobileBulkMenu(page, panel, search, activate) {
  const menu = page.locator("#agent-catalog-actions");
  const row = page.getByRole("checkbox", { name: "Select Coordinator", exact: true });
  for (const openWithPointer of [false, true]) {
    await page.getByRole("button", { name: "Select agents", exact: true }).click();
    if (openWithPointer) await activate(row);
    else await row.press("Space");
    assert(await row.isChecked());
    await menu.getByText("1 selected", { exact: true }).waitFor();
    await page.keyboard.press("Meta+k");
    await focused(search);
    await page.keyboard.press("Escape");
    await panel.waitFor({ state: "hidden" });
    await focused(row);
    assert(await row.isChecked());
    await menu.getByRole("button", { name: "Done" }).click();
    await focused(page.getByRole("button", { name: "Select agents", exact: true }));
    assert.equal(await row.isVisible(), false);
    assert.equal(await page.locator("[data-agent-select]:checked").count(), 0);
  }
}

function switcherCatalog(url) {
  return url.pathname === "/ui/fragments/catalog" &&
    url.searchParams.get("view") === "switcher" && !url.searchParams.has("summary");
}

async function checkEmptyList(page, panel, search) {
  const empty = panel.getByText("No agents", { exact: true });
  await page.keyboard.press("Control+k");
  await empty.waitFor();
  await search.fill("missing");
  await panel.getByText("No matching agents", { exact: true }).waitFor();
  await panel.locator("#switcher-clear").click();
  await empty.waitFor();
  await page.keyboard.press("Escape");
  const release = Promise.withResolvers();
  await page.route(switcherCatalog, async route => {
    await release.promise;
    await route.continue().catch(() => {});
  }, { times: 1 });
  try {
    const started = page.waitForRequest(request => switcherCatalog(new URL(request.url())));
    await page.keyboard.press("Control+k");
    await started;
    assert(await empty.isVisible(), "The saved empty list displays its status before refresh");
  } finally {
    release.resolve();
  }
  await page.keyboard.press("Escape");
}

async function checkLinkedChanges(vm, page, panel, search) {
  const owner = await create(vm, "atlas", "Link owner");
  const active = await create(vm, "atlas", "Match A", owner);
  const archived = await create(vm, "atlas", "Match Z", owner);
  const archive = key => vm.json("/agents/" + key + "/archive", 200, { method: "POST", data: {} });
  await archive(archived);
  await create(vm, "atlas", "Newer agent");
  const row = key => panel.locator(`[data-switcher-agent="${key}"]`);
  const openLinked = async () => {
    await page.keyboard.press("Control+k");
    await panel.locator(`[data-switcher-link="${owner}"]`).press("Enter");
    await row(archived).waitFor();
    await search.fill("match");
  };
  await openLinked();
  assert.equal(await row(active).getAttribute("aria-current"), "true", "Tied matches follow the linked list order");
  await search.press("Enter");
  await page.waitForURL(url => url.hash === agentHash(active));
  await page.getByRole("heading", { name: "Match A", exact: true, level: 1 }).waitFor();
  await panel.waitFor({ state: "hidden" });

  await openLinked();
  await archive(owner);
  await panel.getByText("Agents", { exact: true }).waitFor();
  await row(active).waitFor();
  assert.equal(await row(owner).count(), 0);
  assert.equal(await row(archived).count(), 0);
  assert.equal(await panel.locator("#switcher-retry").isVisible(), false);
  await page.keyboard.press("Escape");
}

async function checkSavedSearch(vm, page, panel, search, ids, requests) {
  const row = key => panel.locator(`[data-switcher-agent="${key}"]`);
  const selected = () => panel.locator('[aria-current="true"]').getAttribute("data-switcher-agent");
  const retry = panel.getByRole("button", { name: "Retry" });
  const added = await create(vm, "birch", "Atlas helper");
  const release = Promise.withResolvers();
  await page.route(switcherCatalog, async route => {
    await release.promise;
    await route.continue();
  }, { times: 1 });
  try {
    const started = page.waitForRequest(request => switcherCatalog(new URL(request.url())));
    await page.keyboard.press("Control+k");
    await started;
    assert(await row(ids.parent).isVisible(), "Reopen displays the saved list before the refresh");
    assert.equal(await row(added).count(), 0);
    const count = requests.length;
    await search.fill("Birch");
    await search.fill("  aTLAS  ");
    assert(await row(ids.child).isVisible(), "Search includes collapsed agents");
    assert.equal(await row(ids.other).count(), 0);
    assert.equal(requests.length, count);
    release.resolve();
    await row(added).waitFor();
    assert.equal(await search.inputValue(), "  aTLAS  ");
    assert.equal(await selected(), added, "An agent name outranks a project name");
  } finally {
    release.resolve();
  }
  await page.keyboard.press("Escape");
  await page.keyboard.press("Escape");
  await vm.json("/agents/" + added + "/archive", 200, { method: "POST", data: {} });
  await page.route(switcherCatalog, route => route.fulfill({ status: 503 }), { times: 1 });
  await page.keyboard.press("Control+k");
  await retry.waitFor();
  await search.fill("Atlas");
  assert.equal(await selected(), added);
  assert(await retry.isVisible(), "Search keeps retry available");
  await retry.click();
  await row(added).waitFor({ state: "detached" });
  assert.equal(await search.inputValue(), "Atlas");
  assert(await row(ids.child).isVisible());
  assert.equal(await retry.isVisible(), false);
  const result = await selected();
  const matches = await panel.locator("[data-switcher-agent]").evaluateAll(rows => rows.map(row => row.hash).sort());
  await page.keyboard.press("Escape");
  await page.keyboard.press("Escape");
  await page.getByRole("navigation", { name: "Primary navigation" }).getByRole("link", { name: "Agents" }).click();
  const filter = page.locator("#filter");
  await filter.waitFor();
  const response = page.waitForResponse(reply => {
    const params = new URL(reply.url()).searchParams;
    return params.get("view") === "agents" && params.get("q") === "Atlas";
  });
  await filter.fill("Atlas");
  await response;
  await page.locator("#results").filter({ hasText: "match" }).waitFor();
  const agents = await page.locator(".catalog-agent > a").evaluateAll(rows => rows.map(row => row.hash));
  assert.equal(agentHash(result), agents[0], "The first selection agrees with the Agents page");
  assert.deepEqual(matches, agents.sort(), "The switcher finds the same Atlas agents");

  await page.evaluate(() => dispatchEvent(new StorageEvent("storage", { key: "hq.remote.token" })));
  await page.route(switcherCatalog, route => route.fulfill({ status: 503 }), { times: 1 });
  await page.keyboard.press("Control+k");
  await retry.waitFor();
  assert.equal(await panel.locator("[data-switcher-agent]").count(), 0, "A new credential context starts empty");
  await retry.click();
  await row(ids.parent).waitFor();
  await page.keyboard.press("Escape");
}

async function checkPendingNavigation(page, panel, search, navigate, destination) {
  const responseReady = Promise.withResolvers();
  const release = Promise.withResolvers();
  const delivered = Promise.withResolvers();
  const hold = async route => {
    try {
      const response = await route.fetch();
      responseReady.resolve(response);
      await release.promise;
      await route.fulfill({ response }).catch(() => {}); // The browser can cancel the old request.
    } catch (error) {
      responseReady.reject(error);
    } finally {
      delivered.resolve();
    }
  };
  await page.route(switcherCatalog, hold, { times: 1 });
  try {
    const started = page.waitForRequest(request => switcherCatalog(new URL(request.url())));
    await page.keyboard.press("Control+k");
    await started;
    assert((await responseReady.promise).ok());
    await search.fill("Nothing pending");
    await focused(search);
    await navigate();
    await page.waitForURL(url => url.hash === "#schedules");
    await page.getByRole("heading", { name: "Create your first schedule", exact: true }).waitFor();
    release.resolve();
    await delivered.promise;
    await panel.waitFor({ state: "hidden" });
    await focused(destination);
    assert.equal(new URL(page.url()).hash, "#schedules");
  } finally {
    release.resolve();
    await page.unroute(switcherCatalog, hold);
  }
}

async function check(browser, vm, width, height) {
  const context = await browserContext(browser, vm.base, width, height, width < 400 ? { colorScheme: "light", reducedMotion: "no-preference" } : {});
  try {
    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
    const page = await context.newPage();
    page.setDefaultTimeout(18000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const requests = [];
    page.on("request", request => {
      const params = new URL(request.url()).searchParams;
      if (params.get("view") === "switcher" && !params.has("summary")) requests.push(params);
    });
    const trigger = page.locator(original ? "#header-mark" : "#agent-switcher-trigger");
    const panel = page.locator(original ? "#unread-agents-panel" : "#agent-switcher");
    const search = panel.getByRole("searchbox");
    const keyAttr = original ? "data-open-agent" : "data-switcher-agent";
    const entries = panel.locator(`[${keyAttr}]`);
    const row = key => panel.locator(`[${keyAttr}="${key}"]`);
    const unread = key => row(key).locator('.switcher-unread, [aria-label="Unread"]');
    const roots = () => entries.evaluateAll((elements, attr) => elements.map(el => el.getAttribute(attr)), keyAttr);
    const activate = control => width < 400 ? control.tap() : control.click();
    const heading = text => page.getByRole("heading", { name: text, exact: true, level: 1 });
    const nav = name => page.getByRole("navigation", { name: "Primary navigation" }).getByRole(original ? "button" : "link", { name, exact: true });
    const goto = hash => page.goto(vm.base + "/ui" + hash);
    const match = (field, value) => page.waitForFunction(({ attr, key }) => {
      const row = document.querySelector(`[${attr}="${key}"]`);
      return row?.getAttribute("aria-current") === "true" || row?.getAttribute("aria-selected") === "true";
    }, { attr: field, key: value });

    if (!original) {
      await goto("#now");
      await heading("Needs attention").waitFor();
      await checkEmptyList(page, panel, search);
    }
    const ids = await seed(vm, width === 320);
    await goto("#now");
    await heading("Needs attention").waitFor();
    await nav("Now").focus();
    if (!original) {
      const hint = trigger.locator("kbd");
      assert.equal(await hint.isVisible(), false);
      for (const modifier of ["Meta", "Control"]) {
        await page.keyboard.down(modifier);
        await hint.waitFor();
        assert.equal(await hint.innerText(), "K");
        await page.keyboard.up(modifier);
        await hint.waitFor({ state: "hidden" });
      }
    }
    await page.keyboard.press("Meta+k");
    await search.waitFor();
    await row(ids.parent).waitFor();
    await focused(search);
    await measure(panel, search);
    const initial = await roots();
    const labels = new Map(Object.entries(ids).map(([label, key]) => [key, label]));
    console.log(JSON.stringify({ mode, width, order: initial.map(key => labels.get(key)), activity: await activity(vm, ids) }));
    assert.deepEqual(initial, [ids.other, ids.reader, ids.parent], "The collapsed roots appear in descending activity order");
    if (orderOnly) return;
    if (!original) {
      const shortcut = await page.evaluate(() => /Mac|iPhone|iPad|iPod/.test(navigator.platform) ? "Cmd+K" : "Ctrl+K");
      assert.equal(await panel.locator("#switcher-shortcut").innerText(), shortcut);
      assert((await trigger.getAttribute("title")).includes(shortcut));
      const idle = row(ids.other);
      const layout = await idle.evaluate(el => {
        const panel = el.closest("#agent-switcher");
        const bounds = node => node.getBoundingClientRect();
        const row = bounds(el.closest("li"));
        const mark = bounds(el.querySelector(".switcher-status-icon"));
        const name = bounds(el.querySelector("strong"));
        return {
          inset: mark.left - row.left, slot: mark.width, gap: name.left - mark.right,
          nameOffset: name.left - row.left, header: bounds(panel.querySelector(".switcher-header")).height,
          listOffset: row.top - bounds(panel).top, height: row.height,
          searchInset: parseFloat(getComputedStyle(panel.querySelector("input")).paddingLeft) + 1,
        };
      });
      assert.equal(layout.inset, 13);
      assert.equal(layout.slot, 42);
      assert.equal(layout.gap, 10);
      assert.equal(layout.nameOffset, 65);
      assert.equal(layout.header, 44);
      assert.equal(layout.searchInset, 35);
      assert(Math.abs(layout.listOffset - 146) <= 1, JSON.stringify(layout));
      if (width >= 390) {
        assert.equal(layout.height, 60);
        assert.equal(await row(ids.parent).evaluate(el => el.closest("li").getBoundingClientRect().height), 60);
      }
      const coordinator = row(ids.parent);
      const report = row(ids.reader);
      const statusIcon = item => item.locator(".switcher-status-icon svg");
      const role = item => item.getByRole("img", { name: "Orchestrator" });
      await statusIcon(idle).waitFor();
      assert.equal(await role(idle).count(), 0);
      await role(coordinator).waitFor();
      assert.equal(await statusIcon(idle).innerHTML(), await statusIcon(coordinator).innerHTML());
      assert.notEqual(await statusIcon(idle).innerHTML(), await statusIcon(report).innerHTML());
      assert.equal(await statusIcon(report).getAttribute("aria-hidden"), "true");
      const linkName = (await report.ariaSnapshot()).split("\n")[0];
      assert.match(linkName, /link "Unread Recent report .*"/);
      assert.equal(linkName.match(/Unread/g).length, 1);
      assert.match(await idle.innerText(), /\d+s \/ Birch(?:Project)* \/ codex/i);
      assert.equal(await idle.locator(".switcher-status-icon").getAttribute("aria-label"), "Never run");
      assert(await idle.evaluate(el => el.scrollWidth <= el.clientWidth && el.closest("section").scrollWidth <= el.closest("section").clientWidth),
        "The name, metadata and status fit inside the switcher");
      const age = idle.locator("time");
      const initialAge = await age.innerText();
      await page.waitForFunction(({ key, initialAge }) =>
        document.querySelector(`[data-switcher-agent="${key}"] time`)?.textContent !== initialAge,
      { key: ids.other, initialAge });
      await focused(search);
      await match(keyAttr, ids.other);
    }
    await unread(ids.reader).waitFor();
    await page.getByRole("button", { name: /[1-9]\d* unread agents? \/ Open agent switcher/i }).waitFor();

    let group = panel.getByRole("button", { name: /expand delegated agents for Coordinator/i });
    await activate(group);
    await row(ids.child).waitFor();
    if (!original) {
      assert.match(await row(ids.child).innerText(), /\d+s \/ Atlas \/ codex/);
      await row(ids.child).getByRole("img", { name: "Taken-over subagent" }).waitFor();
    }
    assert.equal(await panel.getByRole("button", { name: /collapse delegated agents for Coordinator/i }).getAttribute("aria-expanded"), "true");
    group = panel.getByRole("button", { name: /collapse delegated agents for Coordinator/i });
    if (!original) {
      await group.focus();
      const age = await row(ids.child).locator("time").innerText();
      await page.waitForFunction(({ key, age }) =>
        document.querySelector(`[data-switcher-agent="${key}"] time`)?.textContent !== age, { key: ids.child, age });
      await focused(group);
      assert.equal(await group.getAttribute("aria-expanded"), "true");
      assert.equal(await row(ids.child).count(), 1);
    }
    await activate(group);
    await row(ids.child).waitFor({ state: "hidden" });

    if (!original) {
      const expand = panel.locator("#switcher-expand");
      await activate(expand);
      await search.fill("Birch");
      await search.fill("");
      assert.equal(await expand.getAttribute("aria-expanded"), "true");
      assert(await row(ids.child).isVisible());
      await activate(expand);
      await row(ids.child).waitFor({ state: "hidden" });
    }
    await search.fill("Birch");
    if (!original) {
      assert(await row(ids.other).isVisible());
      assert(!await row(ids.parent).isVisible());
    }
    await match(keyAttr, ids.other);
    await row(ids.parent).waitFor({ state: "hidden" });
    assert.deepEqual(await roots(), [ids.other], "Project search selects Birch's agent");
    await search.fill("nothing-matches");
    await panel.getByText("No matching agents", { exact: true }).waitFor();

    await page.keyboard.press("Escape");
    assert.equal(await search.inputValue(), "");
    await row(ids.other).waitFor();
    await focused(search);
    await page.keyboard.press("Tab");
    assert(await panel.evaluate(el => el.contains(document.activeElement)), "Tab reaches a switcher control");
    await page.keyboard.press("Escape");
    await panel.waitFor({ state: "hidden" });
    await focused(nav("Now"));
    assert.equal(new URL(page.url()).hash, "#now");

    const openAgents = async () => {
      await activate(nav("Agents"));
    };
    if (original) await openAgents();
    else {
      await checkCreateMenu(page, openAgents, panel, search);
      const sort = page.locator(".project-sort > summary");
      await activate(sort);
      await page.locator(".catalog-toolbar-menu").waitFor();
      await page.keyboard.press("Meta+k");
      await focused(search);
      assert.equal(await page.locator(".catalog-toolbar-menu").isVisible(), false);
      await page.keyboard.press("Escape");
      await panel.waitFor({ state: "hidden" });
      await focused(sort);
      if (width < 400) await checkMobileBulkMenu(page, panel, search, activate);
    }
    await heading("Agents").waitFor();
    await activate(trigger);
    await search.waitFor();
    await search.fill("Coordinator");
    await match(keyAttr, ids.parent);
    await page.keyboard.press("Alt+ArrowRight");
    await panel.getByText(/Linked agents/, { exact: false }).first().waitFor();
    await row(ids.child).waitFor();
    assert.deepEqual(await roots(), [ids.child]);
    if (!original) {
      await search.fill("Birch");
      await panel.getByText("No matching agents", { exact: true }).waitFor();
      await search.fill("  NEEDLE  ");
      await match(keyAttr, ids.child);
    }
    await activate(panel.getByRole("button", { name: "Show all agents", exact: true }));
    await search.waitFor();
    if (!original) {
      await row(ids.parent).waitFor();
      const before = requests.length;
      await search.fill("Needle child");
      await search.press("Backspace");
      await panel.locator("#switcher-clear").click();
      await search.fill("Needle child");
      assert.equal(await row(ids.child).getAttribute("aria-current"), "true");
      await search.press("Enter");
      await page.waitForURL(url => url.hash === agentHash(ids.child));
      assert.equal(requests.length, before, "Typing, deleting, clearing and submitting use the saved list");
      await heading("Needle child").waitFor();
      await activate(trigger);
      await row(ids.parent).waitFor();
    }
    await search.fill("Needle child");
    await match(keyAttr, ids.child);
    assert.deepEqual(await roots(), [ids.parent, ids.child]);
    await page.keyboard.press("ArrowUp");
    await match(keyAttr, ids.parent);
    await page.keyboard.press("ArrowDown");
    await match(keyAttr, ids.child);
    await page.keyboard.press("Enter");
    await page.waitForURL(url => url.hash === agentHash(ids.child));
    await (original ? page.locator("#screen-title").getByText("Needle child", { exact: true }) : heading("Needle child")).waitFor();
    await page.getByText(resultText, { exact: true }).first().waitFor();
    await panel.waitFor({ state: "hidden" });
    if (!original) await checkConversationMenu(page, panel, search, activate);

    assert.equal(await page.locator("#task-dock-resources").count(), 0);

    await page.keyboard.press("Control+k");
    await search.fill("Recent report");
    await match(keyAttr, ids.reader);
    await unread(ids.reader).waitFor();
    await page.keyboard.press("Enter");
    await page.waitForURL(url => url.hash === agentHash(ids.reader));
    await page.getByText(resultText, { exact: true }).first().waitFor();
    await page.waitForFunction(async ({ key, token }) => {
      const reply = await fetch(`/agents/${encodeURIComponent(key)}`, { headers: { Authorization: `Bearer ${token}` } });
      return reply.ok && (await reply.json()).agent.unread === false;
    }, { key: ids.reader, token: vm.token });
    await page.keyboard.press("Control+k");
    await search.fill("Recent report");
    await match(keyAttr, ids.reader);
    await unread(ids.reader).waitFor({ state: "hidden" });
    await page.keyboard.press("Escape");
    await page.keyboard.press("Escape");
    await panel.waitFor({ state: "hidden" });
    assert.equal(new URL(page.url()).hash, agentHash(ids.reader), "Dismissing keeps the source Conversation");

    await goto("#schedules");
    await heading("Schedules").waitFor();
    const more = page.locator(original ? "#header-more-button" : "#shell-more > summary");
    const moreOpen = () => more.evaluate(el => el.localName === "summary" ? el.parentElement.open : el.getAttribute("aria-expanded") === "true");
    if (width < 400) {
      await activate(more);
      assert(await moreOpen());
    }
    await page.keyboard.press("Control+k");
    await search.waitFor();
    if (width < 400) {
      assert.equal(await moreOpen(), false, "The switcher closes the earlier popover");
      await page.setViewportSize({ width: 320, height: 740 });
      await measure(panel, search);
      await page.setViewportSize({ width: 740, height: 320 });
      await measure(panel, search);
      await page.setViewportSize({ width, height });
    }
    await heading("Schedules").click();
    await panel.waitFor({ state: "hidden" });
    assert.equal(new URL(page.url()).hash, "#schedules", "Outside dismissal retains the source route");
    if (!original) {
      await openAgents();
      await heading("Agents").waitFor();
      await checkPendingNavigation(page, panel, search, () => activate(nav("Schedules")), nav("Schedules"));
    }

    await goto(agentHash(ids.child) + "/summary");
    await page.getByRole("region", { name: "Summary", exact: true })
      .getByText("Field notes", { exact: true }).filter({ visible: true }).first().waitFor();
    await activate(trigger);
    await search.waitFor();
    await page.keyboard.press("Escape");
    await panel.waitFor({ state: "hidden" });
    await focused(trigger);
    const close = page.getByRole(original ? "button" : "link", { name: "Close detail view", exact: true });
    if (width >= 1100) {
      await close.waitFor();
      const source = new URL(page.url()).hash;
      const control = await close.evaluate(el => ({ id: el.id, title: el.getAttribute("title"), href: el.getAttribute("href") }));
      await close.click();
      try { await page.waitForURL(url => url.hash === agentHash(ids.child)); }
      catch (error) {
        console.log(JSON.stringify({ mode, issue: "Desktop Close detail timeout", source, control,
          expected: agentHash(ids.child), actual: new URL(page.url()).hash }));
        if (!original) throw error;
      }
    }
    if (!original) {
      await vm.json("/schedules", 201, { method: "POST", data: {
        key: "daily", name: "Daily", project_key: "atlas", agent_key: ids.parent,
        agent: "codex", cron: "0 9 * * *", timezone: "UTC", message: prompt,
      } });
      await goto("#now");
      await heading("Needs attention").waitFor();
      await activate(trigger);
      const coordinator = row(ids.parent);
      await coordinator.getByRole("img", { name: "Scheduled agent" }).waitFor();
      await coordinator.getByRole("img", { name: "Orchestrator" }).waitFor();
      await page.keyboard.press("Escape");
      await panel.waitFor({ state: "hidden" });
      if (width < 400) await checkDelegatedLayout(vm, panel, trigger);
      await checkSavedSearch(vm, page, panel, search, ids, requests);
      await checkLinkedChanges(vm, page, panel, search);
    }
    assert.deepEqual(requests.filter(params => params.has("q")), [], "No search requests");
    assert.deepEqual(errors, []);
    console.log(`${mode} ${width}x${height} passed logo, shortcuts, tree, search, sort, unread, focus, source routes and geometry`);
  } finally { await context.close(); }
}

async function main() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-switcher-"));
  let browser;
  try {
    let product = path.resolve(target);
    if (original) {
      product = path.join(root, "reference");
      fs.mkdirSync(product);
      const archive = path.join(root, "reference.tar");
      execFileSync("git", ["-C", target, "archive", "-o", archive, pin, "bin", "lib", "config",
        "test/browser/project_creation_server.rb", "test/support/test_environment.rb", "Gemfile", "Gemfile.lock"]);
      execFileSync("tar", ["-xf", archive, "-C", product]);
    }
    browser = await chromium.launch(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : { channel: "chrome" });
    console.log(`Chrome ${browser.version()} ${os.type()} ${os.arch()}`);
    const profiles = original ? [[1440, 900], [390, 844]] : [[1440, 900], [390, 844], [320, 568]];
    for (const [width, height] of profiles) {
      const vm = await fixture(original ? "--reference" : mode, product);
      try {
        await setup(vm, width === 320);
        await check(browser, vm, width, height);
      } finally { try { await vm.stop(); } finally { fs.rmSync(vm.root, { recursive: true, force: true }); } }
    }
  } finally {
    try { await browser?.close(); } finally { fs.rmSync(root, { recursive: true, force: true }); }
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
