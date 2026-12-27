"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { readFile, unlink, writeFile } = require("node:fs/promises");
const { isAbsolute, relative, resolve } = require("node:path");
const { run, browserContext } = require("./original_access.cjs");

const sections = () => [
  { title: "Release checks", subtitle: "Verify the Atlas export", items: [
    { title: "Inspect the export", subtitle: "Read the generated report", attachments: [
      { type: "link", title: "Report guide", url: "https://example.test/atlas-guide" },
    ] },
    { title: "Check totals" },
  ] },
  { title: "Notes", items: [{ title: "Record the result" }] },
  { title: "Preparation", completed: true, items: [{ title: "Build the sample", completed: true }] },
];
const button = (root, name) => root.getByRole("button", { name, exact: true });
const item = (root, name) => root.getByRole("checkbox", { name: "Complete item: " + name, exact: true });

async function checkBoardControls(focus) {
  const check = item(focus, "Inspect the export");
  const geometry = await check.evaluate(input => {
    const box = node => [node.offsetWidth, node.offsetHeight];
    const label = input.labels[0];
    return { target: label && box(label), checkbox: box(input), aboveGuide: getComputedStyle(input).zIndex !== "auto" };
  });
  assert.deepEqual(geometry, { target: [44, 44], checkbox: [16, 16], aboveGuide: true });
  for (const [name, expanded] of [["Collapse group: Release checks", true], ["Expand group: Preparation", false]]) {
    const disclosure = button(focus, name);
    const caret = await disclosure.evaluate(node => {
      const [status, arrow] = node.querySelectorAll("svg");
      const size = icon => { const { width, height } = icon.getBoundingClientRect(); return [width, height]; };
      return [size(status), size(arrow.parentElement), size(arrow), getComputedStyle(arrow).transform];
    });
    assert.deepEqual(caret, [[18, 18], [18, 18], [16, 16], expanded ? "matrix(0, 1, -1, 0, 0, 0)" : "none"]);
  }
}

// Compare the link card with its item text, the vertical guide and the panel.
async function checkLinkCard(page, focus, sizes, state) {
  const viewport = page.viewportSize();
  const evidence = process.env.FOCUS_LINK_EVIDENCE;
  for (const [width, height] of sizes) {
    await page.setViewportSize({ width, height });
    const link = focus.getByRole("link", { name: "Report guide", exact: true });
    await link.scrollIntoViewIfNeeded();
    assert.equal(await link.locator("svg").count(), 1);
    assert.equal(await link.locator("small").innerText(), "link");
    assert.equal(await focus.locator(".focus-disclosure:not(:has(svg))").count(), 0);
    const box = await link.evaluate(anchor => {
      const edges = node => { const { left, right, top, bottom } = node.getBoundingClientRect(); return { left, right, top, bottom }; };
      const row = anchor.closest(".focus-item");
      const group = anchor.closest(".focus-group");
      const guide = getComputedStyle(group, "::before");
      const attachments = [...row.querySelectorAll(".focus-attachments > li")];
      const gaps = attachments.slice(1).flatMap((entry, index) => [entry, attachments[index]].some(node => node.matches(".focus-link"))
        ? [edges(entry).top - edges(attachments[index]).bottom] : []);
      return { card: edges(anchor.closest("li")), gaps, link: edges(anchor), title: edges(row.querySelector(".focus-entry-copy strong")),
        subtitle: edges(row.querySelector(".focus-entry-copy span")), panel: edges(group),
        guide: group.getBoundingClientRect().left + parseFloat(guide.left) + parseFloat(guide.width) };
    });
    console.log(JSON.stringify({ state, width, height, ...box }));
    if (evidence) {
      const group = focus.locator(".focus-group").first();
      await group.screenshot({ path: resolve(evidence, `focus-${state}-${width}x${height}.png`) });
    }
    assert(Math.abs(box.card.left - box.title.left) <= 2, "The card must align with the item title");
    assert(box.card.left > box.guide && box.link.left > box.guide, "The card must stay clear of the guide");
    assert(box.card.top >= box.subtitle.bottom, "The card must be below the item subtitle");
    assert.equal(box.gaps.length, state === "archived" ? 2 : 0);
    assert(box.gaps.every(gap => gap >= 8), "Link cards must not touch other attachments");
    assert(box.card.right <= box.panel.right && box.link.right <= box.panel.right, "The card must stay inside the panel");
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  }
  await page.setViewportSize(viewport);
}

async function main(browser, fixture, original, width) {
  const { base, token, restart } = fixture;
  const viewport = [width, width < 900 ? 844 : 900];
  const linkSizes = width < 900 ? [[390, 844], [320, 740]] : [[1440, 1000]];
  const first = await browserContext(browser, base, ...viewport);
  const second = await browserContext(browser, base, ...viewport);
  const headers = token ? { Authorization: "Bearer " + token } : {};
  async function api(path, method = "GET", data, status = 200) {
    const response = await first.request.fetch(base + path, { method, data, headers, timeout: 10000 });
    const raw = await response.text();
    assert.equal(response.status(), status, method + " " + path + " " + raw);
    return JSON.parse(raw);
  }

  const payload = { project_key: "atlas", name: "Atlas release desk", agent: "codex",
    template_key: "custom", prompt: "Check the Atlas export.", start: false, client_request_id: randomUUID() };
  const { agent } = await api("/agents", "POST", payload, 201);
  const url = base + "/ui#agent/" + agent.key;
  const path = "/agents/" + agent.key + "/focus";
  const writePath = original ? path : path + "/operation";
  const read = async () => (await api(path)).focus;
  const write = async proposed => (await api(path, "PUT", { sections: proposed, revision: (await read()).revision })).focus;
  let page, other;
  const errors = [];
  const focus = view => view.locator(original ? "[data-agent-focus]" : "#task-focus");
  const empty = view => view.getByText("Nothing in the Focus board", { exact: true });
  const toggle = view => view.locator(original ? '.side-conversation-controls [data-side-conversation="focus"]' : "#task-focus-toggle");
  const form = view => focus(view).locator(original ? "[data-focus-edit-form]" : "[data-focus-edit]:visible");
  const confirm = (view, name) => original ? view.locator("[data-confirmation-accept]") :
    view.getByRole("dialog").getByRole("button", { name, exact: true });
  const cancel = view => original ? view.locator("[data-confirmation-cancel]") :
    button(view.getByRole("dialog"), "Cancel");

  async function open(context) {
    const view = await context.newPage();
    view.on("pageerror", error => errors.push(error.message));
    view.setDefaultTimeout(12000);
    await view.goto(url);
    if (token) {
      const field = view.getByLabel("Remote token", { exact: true });
      await field.fill(token);
      await button(view, "Save").click();
    }
    await toggle(view).waitFor();
    return view;
  }

  async function reveal(view) {
    if (width < 900 && !await focus(view).isVisible()) await toggle(view).click();
    await focus(view).waitFor();
  }

  async function action(view, name) {
    const hit = focus(view).getByRole("button", { name, exact: true });
    if (await hit.isVisible()) return hit.click();
    await focus(view).getByLabel("Focus actions", { exact: true }).click();
    await focus(view).getByRole("menuitem", { name, exact: true }).click();
  }

  async function groupAction(view, title, name) {
    const trigger = focus(view).getByLabel("Actions for group " + title, { exact: true });
    await trigger.click();
    const menuItem = focus(view).getByRole("menuitem", { name, exact: true });
    if (!original) {
      await menuItem.waitFor();
      const menu = menuItem.locator("..");
      await view.waitForFunction(node => {
        const bounds = node.closest(".focus-groups").getBoundingClientRect();
        const box = node.getBoundingClientRect();
        return box.top >= bounds.top && box.bottom <= bounds.bottom;
      }, await menu.elementHandle());
    }
    await menuItem.click();
  }

  const saved = (view, status = 200) => view.waitForResponse(response => new URL(response.url()).pathname === writePath &&
    response.request().method() === "PUT" && response.status() === status);
  const title = (view, value) => form(view).getByLabel(value + " title", { exact: true });
  const description = (view, value) => form(view).getByLabel(value + " description", { exact: true });
  async function edit(view, type, name) {
    await button(focus(view), "Edit " + type.toLowerCase() + ": " + name).click();
    await title(view, type).waitFor();
  }

  async function holdWrite(view) {
    let arrived, release;
    const started = new Promise(resolve => { arrived = resolve; });
    const gate = new Promise(resolve => { release = resolve; });
    const routeURL = base + writePath;
    let claimed = false;
    await view.route(routeURL, async route => {
      if (claimed || route.request().method() !== "PUT") return route.fallback();
      claimed = true;
      arrived();
      await gate;
      await route.continue();
    });
    return { started, release };
  }

  async function settle(predicate) {
    for (let i = 0; i < 120; i++) {
      const data = await read();
      if (predicate(data)) return data;
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    throw Error("The public Focus document did not reach the expected state.");
  }

  async function verifyRaces() {
    const current = await write([
      { title: "Checks", subtitle: "North warehouse", items: [{ title: "Compare totals", subtitle: "North" }] },
      { title: "Checks", subtitle: "South warehouse", items: [{ title: "Compare totals", subtitle: "South" },
        { title: "Compare totals", subtitle: "Returns" }] },
    ]);
    if (original) {
      await page.reload();
      await reveal(page);
    } else await action(page, "Refresh Focus");
    const groupSelector = original ? ".agent-focus-section" : "[data-focus-group]";
    const groups = focus(page).locator(groupSelector);
    const disclosure = groups.first().getByRole("button", { name: "Collapse group: Checks", exact: true });
    await disclosure.click();
    const collapsed = groups.first().getByRole("button", { name: "Expand group: Checks", exact: true });
    await collapsed.waitFor();

    const secondGroup = groups.nth(1);
    await button(secondGroup, "Edit item: Compare totals").nth(1).click();
    await title(page, "Item").fill("Count returns");
    const firstWrite = await holdWrite(page);
    await title(page, "Item").press("Enter");
    await firstWrite.started;
    await title(page, "Item").fill("Count accepted returns");
    await title(page, "Item").press("Enter");
    firstWrite.release();
    const afterEdits = await settle(doc => doc.sections[1]?.items[1]?.title === "Count accepted returns");
    assert.equal(afterEdits.revision, current.revision + 2);
    assert.equal(afterEdits.sections[0].items[0].title, "Compare totals");
    assert.equal(afterEdits.sections[1].items[0].title, "Compare totals");
    await button(secondGroup, "Edit item: Count accepted returns").waitFor();
    assert.equal(await button(secondGroup, "Edit item: Count accepted returns").evaluate(node => node === document.activeElement), true);
    await collapsed.waitFor();

    const checkbox = item(secondGroup, "Compare totals");
    const originalNode = await checkbox.elementHandle();
    const checkboxWrite = await holdWrite(page);
    await checkbox.press("Space");
    await checkboxWrite.started;
    await page.keyboard.down(" ");
    try {
      checkboxWrite.release();
      await settle(doc => doc.sections[1].items[0].completed === true);
      await page.waitForTimeout(150);
      assert.equal(await originalNode.evaluate(node => node.isConnected && node === document.activeElement), true);
    } finally {
      await page.keyboard.up(" ");
      await originalNode.dispose();
    }
    await settle(doc => doc.revision >= afterEdits.revision + 2 && !doc.sections[1].items[0].completed);
    await collapsed.waitFor();
    await checkbox.and(page.locator(":focus")).waitFor();

    await other.reload();
    await reveal(other);
    await button(secondGroup, "Edit item: Count accepted returns").click();
    await title(page, "Item").fill("Late count draft");
    const late = await holdWrite(page);
    await title(page, "Item").press("Enter");
    await late.started;
    try {
      await edit(other, "Item", "Count accepted returns");
      await title(other, "Item").fill("Confirmed returns");
      const peerSave = saved(other);
      await title(other, "Item").press("Enter");
      await peerSave;
    } finally {
      late.release();
    }
    await page.getByText(/Focus changed/i).first().waitFor();
    assert.equal(await title(page, "Item").inputValue(), "Late count draft");
    assert.equal((await read()).sections[1].items[1].title, "Confirmed returns");
    await title(page, "Item").press("Escape");
    await collapsed.waitFor();
    console.log(width + "px: duplicate rows, ordered late saves, held Space, collapsed group and stale second browser");
  }

  async function verifyQueuedCheckAgainstPeer(change) {
    const beforeFirstSave = change === "stale-success";
    const replacesItem = change === "replacement";
    const name = replacesItem ? "Run export" : "Prepare export";
    const initial = await write([{ title: "Release checks", items: [
      { title: "Prepare export" }, { title: "Run export" },
    ] }]);
    for (const view of [page, other]) {
      await view.reload();
      await reveal(view);
    }

    const checkbox = item(focus(page), name);
    const delayed = await holdWrite(page);
    const first = saved(page);
    const followup = page.waitForResponse(response => new URL(response.url()).pathname === writePath &&
      response.request().method() === "PUT" && response.request().postDataJSON().operation.value === false);
    followup.catch(() => {});
    let accepted;
    let peer;
    try {
      await checkbox.press("Space");
      await delayed.started;
      if (beforeFirstSave) {
        await checkbox.press("Space");
      } else {
        await page.keyboard.down(" ");
        delayed.release();
        accepted = await (await first).json();
        assert.equal(accepted.focus.revision, initial.revision + 1);
        assert.equal(accepted.chainable_check, true);
        await other.reload();
        await reveal(other);
      }

      if (replacesItem) {
        await button(focus(other), "Delete item: " + name).click();
        const removed = saved(other);
        await confirm(other, "Delete item").click();
        await removed;
        await button(focus(other), "Add item").click();
        await other.getByRole("dialog").getByLabel("Item title", { exact: true }).fill(name);
        const added = saved(other);
        await confirm(other, "Add item").click();
        await added;
        const checked = saved(other);
        await item(focus(other), name).click();
        await checked;
      } else {
        const done = saved(other);
        await groupAction(other, "Release checks", "Complete group");
        await done;
      }
      peer = await read();
      assert.equal(peer.sections[0].items[replacesItem ? 1 : 0].completed, true);

      if (beforeFirstSave) {
        delayed.release();
        accepted = await (await first).json();
        assert.deepEqual(accepted.focus, peer);
        assert.equal(accepted.chainable_check, undefined);
      } else {
        await page.keyboard.up(" ");
      }

      const rejected = await followup;
      assert.equal(rejected.status(), 409);
      const request = rejected.request().postDataJSON();
      assert.equal(request.revision, beforeFirstSave ? initial.revision : accepted.focus.revision);
      assert.equal(request.operation.exact_revision, true);
      await page.getByText(/Focus changed in another session/).waitFor();
      assert.deepEqual(await read(), peer);
    } finally {
      delayed.release();
      if (!beforeFirstSave) await page.keyboard.up(" ");
    }
    console.log(width + "px: queued check preserved peer " + change);
  }

  async function verifyConcurrentCompletion() {
    const initial = await write([
      { title: "Approval", items: [{ title: "Review export", subtitle: "Warehouse" }, { title: "Review export", subtitle: "Returns" }] },
      { title: "Checklist notes", items: [{ title: "Keep this group closed" }] },
    ]);
    for (const view of [page, other]) {
      await view.reload();
      await reveal(view);
    }
    const collapseNotes = button(focus(page), "Collapse group: Checklist notes");
    await collapseNotes.click();
    const checks = item(focus(page), "Review export");
    const late = await holdWrite(page);
    const accepted = saved(page);
    await checks.nth(1).click();
    await late.started;
    try {
      const firstCheck = saved(other);
      await item(focus(other), "Review export").first().click();
      await firstCheck;
      const doc = await read();
      assert.equal(doc.sections[0].items[0].completed, true);
      assert.equal(doc.sections[0].items[1].completed, undefined);
      assert.equal(doc.sections[0].completed, undefined);
    } finally {
      late.release();
    }
    const response = await accepted;
    if (!original) {
      const intent = response.request().postDataJSON();
      assert.equal(intent.revision, initial.revision);
      assert.equal(intent.operation.kind, "check");
      assert.equal(intent.operation.item, 1);
      assert.equal(intent.operation.value, true);
      assert.equal(intent.sections, undefined);
    }
    const completed = await settle(doc => doc.sections[0].completed === true);
    assert.equal(completed.revision, initial.revision + 2);
    assert.deepEqual(completed.sections[0].items.map(row => row.completed), [true, true]);
    const disclosure = button(focus(page), "Expand group: Approval");
    await disclosure.waitFor();
    await button(focus(page), "Expand group: Checklist notes").waitFor();
    assert.equal(await disclosure.getAttribute("aria-expanded"), "false");

    await restart(token);
    await page.reload();
    await reveal(page);
    await disclosure.waitFor();
    assert.deepEqual(await read(), completed);
    await disclosure.click();
    const unavailable = route => route.request().method() === "PUT"
      ? route.fulfill({ status: 503, json: { error: "Fixture Focus write unavailable." } })
      : route.fallback();
    await page.route(base + writePath, unavailable, { times: 1 });
    const failed = saved(page, 503);
    await checks.nth(1).click();
    await failed;
    await page.getByText(/Fixture Focus write unavailable/).first().waitFor();
    await focus(page).getByRole("checkbox", { name: "Complete item: Review export", exact: true, checked: true }).nth(1).waitFor();
    assert.deepEqual(await read(), completed);
    const retried = saved(page);
    if (original) await checks.nth(1).click();
    else await button(focus(page), "Retry Focus save").click();
    await retried;
    const reopened = await settle(doc => !doc.sections[0].completed);
    assert.equal(reopened.revision, completed.revision + 1);
    assert.equal(reopened.sections[0].items[0].completed, true);
    assert.equal(reopened.sections[0].items[1].completed, undefined);

    await other.reload();
    await reveal(other);
    const remove = focus(page).getByRole("button", { name: "Delete item: Review export", exact: true }).nth(1);
    await remove.click();
    const deletion = await holdWrite(page);
    await confirm(page, "Delete item").click();
    await deletion.started;
    try {
      const noteSaved = saved(other);
      await item(focus(other), "Keep this group closed").click();
      await noteSaved;
    } finally {
      deletion.release();
    }
    const afterDelete = await settle(doc => doc.sections[0].items.length === 1);
    assert.equal(afterDelete.revision, reopened.revision + 2);
    assert.equal(afterDelete.sections[0].items[0].subtitle, "Warehouse");
    assert.equal(afterDelete.sections[0].completed, true);
    assert.equal(afterDelete.sections[1].completed, true);
    console.log(width + "px: concurrent checks of repeated titles, final completion, collapse, restart, 503 undo and retry, safe stale deletion");
  }

  const reportText = "Atlas release report. Totals verified.";
  const reportBytes = Buffer.from(reportText + "\n");
  let reportResource;

  async function verifyProtectedFile(resource) {
    for (const endpoint of [path, "/ui/fragments" + path, resource, resource + "/blob"]) {
      const response = await fetch(base + endpoint);
      assert.equal(response.status, 401, endpoint);
      await response.arrayBuffer();
    }
  }

  async function verifyUnavailable(name) {
    const unavailable = button(focus(page), name + " (unavailable)");
    await unavailable.waitFor();
    assert.equal(await unavailable.isDisabled(), true);
    assert.equal(await button(focus(page), "Open " + name + " in new panel").count(), 0);
    assert.equal(await button(focus(page), "Download " + name).count(), 0);
  }

  async function seedFiles() {
    const names = ["atlas-report.txt", "retired-report.txt", "missing-report.txt"];
    const route = "/agents/" + agent.key;
    const message = await first.request.post(base + route + "/messages", { headers, data: {
      prompt: "Read these composer files.", start: true, client_request_id: randomUUID(),
      attachments: names.map(filename => ({
        filename, mime_type: "text/plain", content_base64: reportBytes.toString("base64"),
      })),
    } });
    assert(message.ok(), await message.text());
    let updated;
    for (let attempt = 0; attempt < 100; attempt++) {
      ({ agent: updated } = await api(route));
      if (updated.finished_at && !updated.running) break;
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    assert.equal(updated.summary, "Child recorded the composer filenames and bytes.");
    const [report, retired, missing] = names.map(filename => updated.attachments.find(file => file.filename === filename));
    assert(report && retired && missing, JSON.stringify(updated.attachments));
    reportResource = "/attachments/" + report.id;
    const board = sections();
    const reportRefs = board[0].items[0].attachments;
    reportRefs.push({ type: "file", title: "Atlas report", path: report.path },
      { type: "file", title: "Retired report", path: retired.path },
      { type: "file", title: "Missing report", path: missing.path },
      { type: "link", title: "Release notes", url: "https://example.test/atlas-notes" });
    const before = await write(board);
    await page.reload();
    await reveal(page);
    const preview = button(focus(page), "Open Missing report in new panel");
    await preview.waitFor();

    const source = relative(fixture.root, missing.path);
    assert(source && !source.startsWith("..") && !isAbsolute(source));
    await unlink(missing.path);
    await action(page, "Refresh Focus");
    await verifyUnavailable("Missing report");
    assert.deepEqual(await read(), before);
    const resource = "/attachments/" + missing.id;
    await verifyProtectedFile(resource);
    await api(resource, "GET", undefined, 404);
    assert.equal((await fetch(base + resource + "/blob", { headers })).status, 404);
    assert((await api(route)).agent.attachments.some(file => file.id === missing.id));

    await writeFile(missing.path, "");
    await action(page, "Refresh Focus");
    await preview.waitFor();
    assert.equal(await button(focus(page), "Download Missing report").isEnabled(), true);
    assert.deepEqual(await read(), before);
    await unlink(missing.path);

    await api("/attachments/" + retired.id, "DELETE");
    await page.reload();
    await reveal(page);
    await verifyUnavailable("Retired report");
    await verifyUnavailable("Missing report");

    await edit(page, "Item", "Check totals");
    await title(page, "Item").fill("Check final totals");
    const changed = page.waitForResponse(response => new URL(response.url()).pathname === writePath &&
      response.request().method() === "PUT");
    await title(page, "Item").press("Enter");
    const result = await changed;
    assert.equal(result.status(), 200, await result.text());
    const after = await read();
    assert.equal(after.revision, before.revision + 1);
    assert.equal(after.sections[0].items[1].title, "Check final totals");
    assert.deepEqual(after.sections[0].items[0].attachments, reportRefs);

    const duplicate = structuredClone(after.sections);
    duplicate[0].items[1].attachments = [reportRefs.find(entry => entry.title === "Retired report")];
    await api(path, "PUT", { revision: after.revision, sections: duplicate }, 422);
    assert.deepEqual(await read(), after);
    await action(page, "Refresh Focus");
    await button(focus(page), "Edit item: Check final totals").waitFor();
    await verifyUnavailable("Missing report");
    return after;
  }

  async function verifyReport() {
    const download = page.waitForEvent("download");
    await button(focus(page), "Download Atlas report").click();
    const file = await download;
    assert.equal(file.suggestedFilename(), "atlas-report.txt");
    assert.deepEqual(await readFile(await file.path()), reportBytes);
    await button(focus(page), "Open Atlas report in new panel").click();
    await page.getByText(reportText, { exact: true }).filter({ visible: true }).waitFor();
  }

  try {
    assert.deepEqual(await read(), { revision: 0, updated_at: null, sections: [] });
    page = await open(first);
    if (original) await page.locator("[data-agent-conversation-pane], .agent-conversation-pane").first().waitFor({ state: "attached" });
    assert.equal(await empty(page).isVisible(), false);
    await toggle(page).click();
    await empty(page).waitFor();
    if (!original) {
      const image = focus(page).locator('img[alt=""]');
      await image.evaluate(node => node.decode());
      assert.equal(await image.evaluate(node => node.width), 192);
    }
    const initial = await write(sections());
    assert.equal(initial.revision, 1);
    const retry = await api(path, "PUT", { revision: 0, sections: sections() });
    assert.equal(retry.focus.revision, 1);
    await page.reload();
    await toggle(page).waitFor();
    if (width < 900) {
      assert.equal(await focus(page).isVisible(), false);
      await toggle(page).click();
    }
    await focus(page).waitFor();
    await item(focus(page), "Inspect the export").waitFor();
    const guide = focus(page).getByRole("link", { name: /Report guide/ });
    assert.equal(await guide.getAttribute("href"), "https://example.test/atlas-guide");
    assert.equal(await guide.getAttribute("target"), "_blank");
    if (!original) {
      await checkBoardControls(focus(page));
      await checkLinkCard(page, focus(page), linkSizes, "editable");
      await button(focus(page), "Delete item: Inspect the export").focus();
      await page.keyboard.press("Tab");
      assert.equal(await guide.evaluate(link => link === document.activeElement), true, "Tab must reach the link");
    }
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);

    await action(page, "Collapse all");
    await item(focus(page), "Inspect the export").waitFor({ state: "hidden" });
    await action(page, "Expand all");
    await item(focus(page), "Inspect the export").waitFor();
    const disclosure = button(focus(page), "Collapse group: Notes");
    await disclosure.press("Space");
    await item(focus(page), "Record the result").waitFor({ state: "hidden" });

    await edit(page, "Group", "Release checks");
    await title(page, "Group").fill("Publish release");
    await description(page, "Group").fill("Confirm the Atlas totals");
    let response = saved(page);
    await description(page, "Group").press("Enter");
    await response;
    await button(focus(page), "Edit group: Publish release").waitFor();

    await edit(page, "Item", "Inspect the export");
    let attempts = 0;
    const count = request => { if (request.method() === "PUT" && new URL(request.url()).pathname === writePath) attempts++; };
    page.on("request", count);
    for (const [field, limit] of [[title(page, "Item"), 40], [description(page, "Item"), 60]]) {
      await field.fill("📄".repeat(limit + 1));
      await field.press("Enter");
      assert.match(await field.evaluate(node => node.validationMessage), new RegExp(limit + " characters"));
      assert.equal(attempts, 0);
      await field.fill("📄".repeat(limit));
    }
    await title(page, "Item").fill("Inspect the release export");
    response = saved(page);
    await title(page, "Item").press("Enter");
    await response;
    assert.equal((await read()).sections[0].items[0].subtitle, "📄".repeat(60));
    page.off("request", count);
    const onBoard = button(focus(page), "Edit item: Inspect the release export");
    await onBoard.waitFor();
    await edit(page, "Item", "Inspect the release export");
    await title(page, "Item").fill("Canceled edit");
    await title(page, "Item").press("Escape");
    await onBoard.waitFor();
    assert.equal((await read()).sections[0].items[0].title, "Inspect the release export");

    const add = focus(page).locator(original ? ".agent-focus-section" : ".focus-group")
      .filter({ hasText: "Publish release" }).getByRole("button", { name: "Add item", exact: true });
    response = saved(page);
    if (original) page.once("dialog", dialog => dialog.accept("Confirm final checksum"));
    await add.click();
    if (!original) {
      await page.getByRole("dialog").getByLabel("Item title", { exact: true }).fill("Confirm final checksum");
      await confirm(page, "Add item").click();
    }
    await response;
    const added = item(focus(page), "Confirm final checksum");
    await added.waitFor();
    response = saved(page);
    await added.press("Space");
    await response;
    assert.equal((await read()).sections[0].items.at(-1).completed, true);
    response = saved(page);
    if (original) await added.click();
    else {
      const label = focus(page).locator("label").filter({ has: item(page, "Confirm final checksum") });
      const title = button(focus(page), "Edit item: Confirm final checksum").locator("strong");
      await focus(page).getByRole("checkbox", { name: "Complete item: Confirm final checksum", checked: true }).waitFor();
      assert.equal(await title.evaluate(node => getComputedStyle(node).textDecorationLine), "line-through");
      assert.match(await added.evaluate(node => getComputedStyle(node).backgroundImage), /svg/);
      await label.click({ position: { x: 4, y: 22 } });
    }
    await response;
    assert.equal((await read()).sections[0].items.at(-1).completed, undefined);

    response = saved(page);
    await groupAction(page, "Publish release", "Complete group");
    await response;
    const completed = button(focus(page), "Expand group: Publish release");
    await completed.waitFor();
    assert.equal(await completed.getAttribute("aria-expanded"), "false");
    await completed.click();
    assert.equal(await added.isChecked(), true);
    response = saved(page);
    await groupAction(page, "Publish release", "Reopen group");
    await response;
    await focus(page).getByRole("checkbox", { name: "Complete item: Confirm final checksum", exact: true, checked: false }).waitFor();

    await button(focus(page), "Delete item: Confirm final checksum").click();
    await cancel(page).click();
    await added.waitFor();
    await button(focus(page), "Delete item: Confirm final checksum").click();
    response = saved(page);
    await confirm(page, "Delete item").click();
    await response;
    await added.waitFor({ state: "hidden" });

    const persisted = await read();
    assert.equal(persisted.sections[0].title, "Publish release");
    await restart(token);
    await page.reload();
    await toggle(page).waitFor();
    await reveal(page);
    await onBoard.waitFor();
    assert.deepEqual(await read(), persisted);

    other = await open(second);
    await reveal(other);
    await edit(page, "Item", "Inspect the release export");
    await edit(other, "Item", "Inspect the release export");
    await title(page, "Item").fill("Accepted release check");
    await title(other, "Item").fill("Stale release check");
    response = saved(page);
    await title(page, "Item").press("Enter");
    await response;
    response = saved(other, 409);
    await title(other, "Item").press("Enter");
    await response;
    assert.equal(await title(other, "Item").inputValue(), "Stale release check");
    assert.equal((await read()).sections[0].items[0].title, "Accepted release check");
    await title(other, "Item").press("Escape");
    await action(other, "Refresh Focus");
    await button(focus(other), "Edit item: Accepted release check").waitFor();

    const invalid = structuredClone((await read()).sections);
    const revision = (await read()).revision;
    invalid[0].items[0].title = "📄".repeat(41);
    await api(path, "PUT", { revision, sections: invalid }, 422);
    assert.equal((await read()).revision, revision);

    response = saved(page);
    await groupAction(page, "Notes", "Delete group");
    await confirm(page, "Delete group").click();
    await response;
    assert.equal((await read()).sections.some(group => group.title === "Notes"), false);

    await action(page, "Clear all Focus work");
    await cancel(page).click();
    assert.equal((await read()).sections.length, 2);
    await action(page, "Clear all Focus work");
    response = saved(page);
    await confirm(page, "Clear all").click();
    await response;
    await empty(page).waitFor();
    assert.deepEqual((await read()).sections, []);

    if (process.env.TYCHO_FOCUS_RACES === "1") {
      await verifyRaces();
      await verifyConcurrentCompletion();
      if (!original) {
        await verifyQueuedCheckAgainstPeer("group completion");
        await verifyQueuedCheckAgainstPeer("replacement");
        await verifyQueuedCheckAgainstPeer("stale-success");
      }
    }

    const archive = original ? await write(sections()) : await seedFiles();
    if (!original) await verifyReport();
    if (original) await api("/agents/" + agent.key, "DELETE");
    else {
      const schedule = "archive-atlas-release";
      await api("/schedules", "POST", { key: schedule, name: "Atlas archive test", cron: "0 9 * * 1", timezone: "local",
        project_key: "atlas", agent_key: agent.key, agent: "codex", message_source: "inline", message: "Review the Atlas release." }, 201);
      const result = await api("/schedules/" + schedule + "/archive-session", "POST", {});
      assert.equal(result.archived, true);
    }
    assert.deepEqual(await read(), archive);
    await api(path, "PUT", { revision: archive.revision, sections: [] }, 409);
    await page.goto(url);
    await page.reload();
    await toggle(page).waitFor();
    await reveal(page);
    await focus(page).getByText("Inspect the export", { exact: true }).waitFor();
    if (!original) {
      assert.equal(await button(focus(page), "Edit item: Inspect the export").count(), 0);
      await checkLinkCard(page, focus(page), linkSizes, "archived");
      await verifyProtectedFile(reportResource);
      await api(reportResource, "DELETE", undefined, 403);
      await verifyUnavailable("Missing report");
      await verifyUnavailable("Retired report");
      await verifyReport();
      console.log(width + "px: unavailable file retained through editing, active and archived report preview and download");
    }
    assert.deepEqual(errors, []);
    console.log(width + "px: empty, refreshed, edits, limits, collapse, completed, add, delete, clear, restart, stale 409, archived read");
  } finally {
    await first.close();
    await second.close();
  }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  const worker = resolve(__dirname, "../fixtures/attachment_worker.rb");
  for (const width of [1440, 390]) await fixture(true, sample => main(browser, sample, original, width), 1, worker);
}).catch(error => { console.error(error); process.exitCode = 1; });
