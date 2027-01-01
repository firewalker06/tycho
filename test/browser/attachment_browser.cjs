"use strict";

const { readAgent, writeAgent } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture, packet, notes, png } = require("../support/attachment_fixture.cjs");

const [target, input] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && input);
const original = target === "--reference";
const queuedHistory = process.argv.includes("--queued-history");
const liveRefresh = process.argv.includes("--live-refresh");
const directLinkOnly = process.argv.includes("--direct-link");
assert(!queuedHistory || !original, "Use the integrated product for the history check");

const oldParagraph = "Prepared for the attachment check.";
const newParagraph = "Updated for the live attachment check.";
const oldNotes = notes("First draft");
const newNotes = oldNotes.replace("**Prepared** for the attachment check.", newParagraph);
const paragraph = (viewer, text) => viewer.locator("p").filter({ hasText: text });

async function signIn(page, vm, hash) {
  await page.goto(vm.base + "/ui" + hash);
  if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
  await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
  await page.getByRole("button", { name: "Save", exact: true }).click();
}

async function originalControls(page, vm, key, items) {
  const id = items["Field notes"].id;
  const agent = "#agent/" + key;
  const collection = page.getByRole("button", { name: "Show attachments", exact: true });
  await collection.click();
  await page.getByRole("button", { name: /^Images \(1\)/ }).click();
  await page.locator("#agent-attachment-flyout").getByText("Sample image").waitFor();
  await page.getByRole("button", { name: /^All \(7\)/ }).click();
  await page.locator("#agent-attachment-flyout").getByText("Field notes").click();
  await page.waitForURL("**/attachment/" + id);
  await page.locator(".agent-attachment-viewer").getByText("First draft", { exact: false }).first().waitFor();
  const drawer = page.locator(".attachment-nav-drawer");
  if (await drawer.getAttribute("open") === null) await drawer.locator("summary").press("Enter");
  await page.locator(".attachment-nav-list").getByText("Sample data").waitFor();
  await page.getByLabel("Attachment actions", { exact: true }).press("Enter");
  await page.locator("[data-refresh-attachment]:visible").waitFor();
  const menu = await page.locator("[data-overlay-kind=menu] button:visible").allTextContents();
  let refresh;
  if (liveRefresh) {
    const viewer = page.locator(".agent-attachment-viewer");
    const oldText = viewer.getByText("for the attachment check.", { exact: false });
    const newText = viewer.getByText(newParagraph, { exact: false });
    await oldText.waitFor();
    vm.write("reports/notes.md", newNotes);
    await vm.json("/projects/atlas", 200, { method: "PATCH", data: { name: "Atlas original attachment" } });
    const blob = await vm.request("/attachments/" + id + "/blob");
    assert.equal(await blob.text(), newNotes);
    assert(await oldText.isVisible());
    await page.locator("[data-refresh-attachment]:visible").click();
    await newText.waitFor();
    assert.equal(await oldText.count(), 0);
    assert.equal(new URL(page.url()).hash, agent + "/attachment/" + id);
    const actions = page.getByLabel("Attachment actions", { exact: true });
    const copy = page.locator("[data-copy-attachment-content]:visible");
    if (!await copy.isVisible()) await actions.press("Enter");
    await copy.click();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), newNotes);
    console.log(JSON.stringify({ original: true, width: page.viewportSize().width, staleBeforeCacheRefresh: true,
      explicitCacheRefresh: true, copyMatchesFile: true }));
    refresh = true;
  }
  await page.goto(vm.base + "/ui" + agent + "/summary");
  await page.locator("[data-agent-summary-page] .summary-attachment-row").filter({ hasText: "Field notes" }).waitFor();
  await page.goto(vm.base + "/ui#attachment/" + id);
  await page.locator(".attachment-viewer").waitFor();
  return { menu: menu.map(label => label.trim()), collection: true, summary: true, direct: true, scoped: true, refresh };
}

async function checkDirectLink(context, page, key, item) {
  const savedLink = "#attachment/" + item.id;
  const target = "https://example.invalid/reference";
  const popup = context.waitForEvent("page", { timeout: 8000 });
  void popup.catch(() => {});
  await page.evaluate(hash => { location.hash = hash; }, savedLink);
  const fallback = page.getByRole("link", { name: "Open link", exact: true });
  await fallback.waitFor();
  assert.equal(await fallback.getAttribute("href"), target);
  try {
    await page.waitForFunction(() => window.fixturePopupCount === 1);
  } catch (error) {
    const markup = await fallback.evaluate(link => link.closest("section").outerHTML.slice(0, 600));
    throw Error("The saved-link viewer did not request a new tab: " + markup, { cause: error });
  }
  const opened = await popup;
  try {
    await opened.waitForURL(target);
    assert.equal(await opened.evaluate(() => window.opener), null);
    await opened.getByText("Local browser fixture").waitFor();
    await page.evaluate(hash => { location.hash = hash; }, "#agent/" + key);
    await fallback.waitFor({ state: "hidden" });
    await page.evaluate(hash => { location.hash = hash; }, savedLink);
    await fallback.waitFor();
    assert.equal(await page.evaluate(() => window.fixturePopupCount), 1);
  } finally {
    await opened.close();
  }
}

async function checkLiveAttachment(page, vm, document, scoped, key, id, liveFrames) {
  await page.bringToFront();
  await waitForFixture("a protected stream update", () => liveFrames() > 0);
  const actions = page.getByLabel("Attachment actions", { exact: true });
  await actions.press("Enter");
  const refresh = page.getByRole("button", { name: "Refresh cache", exact: true });
  await refresh.waitFor();
  const localImage = document.getByRole("img", { name: "Workspace dot", exact: true });
  const url = await localImage.getAttribute("src");
  const fragment = "/ui/fragments/agents/" + key + "?attachment=" + id + "&embedded=1";
  let blobRequests = 0, fragmentRequests = 0;
  page.on("request", event => {
    const route = new URL(event.url());
    if (/\/(?:blob|workspace\/image)$/.test(route.pathname)) blobRequests++;
    if (route.pathname + route.search === fragment) fragmentRequests++;
  });
  await paragraph(document, oldParagraph).waitFor();
  vm.write("reports/notes.md", newNotes);
  const patch = name => vm.json("/projects/atlas", 200, { method: "PATCH", data: { name } });
  const before = liveFrames();
  await patch("Atlas live attachment");
  const response = await vm.request(fragment);
  assert.equal(response.status, 200);
  assert((await response.text()).includes("<p>" + newParagraph + "</p>"));
  try {
    await paragraph(document, newParagraph).waitFor();
  } catch (error) {
    console.log(JSON.stringify({ width: page.viewportSize().width, protectedFrames: liveFrames() - before,
      fragmentStatus: response.status, fragmentHasNewParagraph: true, browserFragmentRequests: fragmentRequests,
      browserHasOldParagraph: await paragraph(document, oldParagraph).isVisible(), hashRetained: new URL(page.url()).hash === scoped,
      menuVisible: await refresh.isVisible(), actionFocused: await actions.evaluate(node => node === window.document.activeElement) }));
    throw error;
  }
  assert(liveFrames() > before);
  assert(fragmentRequests > 0);
  assert.equal(await paragraph(document, oldParagraph).count(), 0);
  assert.equal(new URL(page.url()).hash, scoped);
  assert(await refresh.isVisible());
  assert(await actions.evaluate(node => node.parentElement.open && node === window.document.activeElement));
  assert.equal(await localImage.getAttribute("src"), url);
  assert.equal(blobRequests, 0);
  await page.getByRole("button", { name: "Copy content", exact: true }).press("Enter");
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), newNotes);

  vm.write("reports/local.png", "Fixture image with invalid bytes.");
  await refresh.click();
  const failure = document.getByText("Workspace dot (image unavailable)", { exact: true });
  await failure.waitFor();
  const afterFailure = blobRequests;
  vm.write("reports/local.png", png);
  vm.write("reports/notes.md", oldNotes);
  const failedFrame = liveFrames();
  await patch("Atlas live attachment restored");
  await paragraph(document, oldParagraph).waitFor();
  assert.equal(await paragraph(document, newParagraph).count(), 0);
  assert(liveFrames() > failedFrame);
  assert(await failure.isVisible());
  assert.equal(blobRequests, afterFailure);
  await refresh.click();
  await localImage.waitFor();
  assert.equal(await localImage.evaluate(image => image.naturalWidth), 1);
  assert(!await failure.isVisible());
  assert.equal(blobRequests - afterFailure, 2);
  await actions.press("Enter");
  return { protectedRefresh: true, scopedRouteRetained: true, focusedMenuRetained: true,
    newAndOldParagraphs: true, readyImageRequestsOnLiveRefresh: 0, failedImageRequestsOnLiveRefresh: 0,
    imageRequestsOnCacheRefresh: 2, currentCopySource: true };
}

async function checkLinkBlock(page, summary) {
  const row = summary.locator('#task-result [data-attachment-kind="links"]');
  const link = row.getByRole("link", { name: "Example reference", exact: true });
  assert.equal(await row.locator("a, button").count(), 1);
  const source = page.url();
  const opened = [];
  const record = popup => opened.push(popup);
  page.on("popup", record);
  async function activate(action) {
    const [popup] = await Promise.all([page.waitForEvent("popup"), action()]);
    await popup.waitForLoadState();
    assert.equal(popup.url(), "https://example.invalid/reference");
    await popup.close();
    assert.equal(page.url(), source);
  }
  await row.evaluate(node => node.scrollIntoView({ block: "center" }));
  const { width, height } = await row.boundingBox();
  await activate(() => row.click({ position: { x: 16, y: height / 2 } }));
  await activate(() => link.click());
  await activate(() => row.click({ position: { x: width - 6, y: height / 2 } }));
  await link.press("Shift+Tab");
  await page.keyboard.press("Tab");
  assert(await link.evaluate(node => node.matches(":focus-visible") &&
    getComputedStyle(node, "::after").outlineStyle !== "none"));
  await activate(() => page.keyboard.press("Enter"));
  page.off("popup", record);
  assert.equal(opened.length, 4);
}

async function rebuiltControls(page, vm, key, items, width, liveFrames) {
  const id = items["Field notes"].id;
  const agent = "#agent/" + key;
  const scoped = agent + "/attachment/" + id;
  const collection = page.getByLabel("Show attachments", { exact: true });
  await collection.press("Enter");
  const nav = page.getByRole("navigation", { name: "Attachment navigation" });
  const panel = page.locator(".attachment-collection[open] .attachment-collection-panel");
  await panel.waitFor({ state: "visible" });
  const bounds = await panel.boundingBox();
  assert(bounds && bounds.x >= 0 && bounds.x + bounds.width <= width + 1, JSON.stringify(bounds));
  const anchor = await collection.boundingBox();
  assert(bounds.y + bounds.height <= anchor.y + 1, JSON.stringify({ bounds, anchor }));
  assert(bounds.height <= 442, JSON.stringify(bounds));
  assert.deepEqual(await nav.getByRole("link").allTextContents(), [
    "Example reference", "Removed source", "Binary sample", "Sample image", "HTML card", "Sample data", "Field notes"
  ]);
  assert.equal(await nav.locator("[data-remove-file]").count(), 7);
  assert.match(await nav.innerText(), /example.invalid\/reference/);
  assert.equal(await nav.evaluate(node => node.scrollWidth <= node.clientWidth + 1), true);
  await page.getByRole("button", { name: "Images (1)", exact: true }).click();
  assert.deepEqual(await nav.getByRole("link").allTextContents(), ["Sample image"]);
  await page.getByRole("button", { name: "Files (5), excluding images", exact: true }).click();
  assert.equal(await nav.getByRole("link").count(), 5);
  await page.getByRole("button", { name: "Links (1)", exact: true }).click();
  await nav.getByRole("link", { name: "Example reference", exact: true }).waitFor();
  await collection.press("Enter");

  const composer = page.getByRole("form", { name: "Send an instruction" });
  const draft = composer.getByRole("textbox", { name: "Prompt" });
  const editorDraft = "Draft stays in the editor";
  await draft.fill(editorDraft);
  const panelEditor = width >= 900;
  if (panelEditor) {
    const expanded = page.locator("#task-composer-slot[data-expanded]");
    await composer.getByRole("button", { name: "Expand editor to panel height", exact: true }).click();
    await expanded.waitFor();
    assert.equal(await expanded.getByRole("textbox", { name: "Prompt", exact: true }).inputValue(), editorDraft);
    await composer.getByRole("button", { name: "Collapse editor", exact: true }).click();
    await expanded.waitFor({ state: "hidden" });
  } else {
    await composer.getByRole("button", { name: "Open full-screen editor", exact: true }).click();
    const editor = page.getByRole("dialog", { name: "Full-screen editor", exact: true });
    await editor.getByLabel("Show attachments", { exact: true }).press("Enter");
    await editor.getByRole("button", { name: "All (7)", exact: true }).click();
    await editor.getByRole("link", { name: "Field notes", exact: true }).click();
    const editorPreview = page.getByRole("dialog", { name: "Attachment preview", exact: true });
    await editorPreview.getByRole("heading", { name: "First draft", exact: true }).waitFor();
    await editorPreview.getByRole("button", { name: "Close preview", exact: true }).click();
    await editorPreview.waitFor({ state: "hidden" });
    assert.equal(await editor.getByRole("textbox", { name: "Prompt", exact: true }).inputValue(), editorDraft);
    await editor.getByRole("button", { name: "Close full-screen editor", exact: true }).click();
  }
  assert.equal(await draft.inputValue(), editorDraft);
  console.log(JSON.stringify({ width, editorMode: panelEditor ? "panel" : "full-screen", draftRetained: true,
    modalAttachmentPreview: !panelEditor }));
  await draft.fill("");
  assert.equal(new URL(page.url()).hash, agent);

  const transcript = page.getByRole("region", { name: "Conversation" });
  const summaryLink = transcript.getByRole("link", { name: "Open full summary", exact: true });
  const summaryHash = await summaryLink.getAttribute("href");
  assert(summaryHash.startsWith(agent + "/summary/"));
  if (liveRefresh) {
    await summaryLink.click();
    assert.equal(new URL(page.url()).hash, summaryHash);
    await page.getByRole("region", { name: "Summary", exact: true }).getByText("Collected the attachment examples.", { exact: true }).waitFor();
    await page.goBack();
    await page.waitForURL("**" + agent);
  }
  await transcript.getByLabel("Choose summary attachment", { exact: true }).press("Enter");
  const saved = transcript.getByRole("region", { name: "Summary attachments" });
  const savedLink = saved.locator('[data-attachment-kind="links"]');
  await savedLink.waitFor();
  assert.equal(await savedLink.locator("a, button").count(), 1);
  assert.equal(await savedLink.getByRole("link").getAttribute("href"), "https://example.invalid/reference");
  await saved.getByRole("link", { name: "Field notes", exact: true }).click();
  await page.getByRole("link", { name: "Open attachment", exact: true }).click();
  await page.waitForURL("**" + scoped);
  const heading = name => page.getByRole("heading", { name, exact: true });
  const document = page.getByRole("region", { name: "Attachment preview", exact: true });
  await heading("First draft").waitFor();
  await document.getByRole("term").first().waitFor();
  assert((await document.innerText()).includes("Field report"));
  for (const name of ["Local dot", "Workspace dot"]) {
    const image = document.getByRole("img", { name, exact: true });
    await image.evaluate(element => element.decode());
    assert.equal(await image.evaluate(element => element.naturalWidth), 1);
  }
  const live = liveRefresh ? await checkLiveAttachment(page, vm, document, scoped, key, id, liveFrames) : undefined;
  const ruby = document.locator(".attachment-code").filter({ hasText: "ruby" });
  await ruby.locator(".token.string").getByText('"fixture"', { exact: true }).waitFor();
  await ruby.getByLabel("Code actions").press("Enter");
  await ruby.getByRole("button", { name: "Copy code" }).click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), 'puts "fixture"\n');
  assert.equal(await document.getByRole("link", { name: "Reference", exact: true }).getAttribute("href"),
    "https://example.invalid/reference");
  assert((await document.getByRole("link", { name: "Sample data", exact: true }).getAttribute("href")).endsWith(items["Sample data"].id));
  await document.getByRole("link", { name: "Heading", exact: true }).click();
  assert.equal(new URL(page.url()).hash, scoped);
  assert(await document.evaluate(element => element.scrollHeight > element.clientHeight && element.scrollTop > 0));

  const viewer = page.getByRole("region", { name: "Field notes", exact: true });
  assert.equal(await viewer.locator("[data-panel-layout]").count(), 0);
  assert(!await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth));
  await page.reload();
  await heading("First draft").waitFor();
  assert.equal(await viewer.locator("[data-panel-layout]").count(), 0);
  // The chart is requested on demand. An unsupported chart keeps its source.
  for (const chart of await document.locator(".attachment-code:has([data-chart])").all()) {
    await chart.getByLabel("Code actions").click();
    await chart.getByRole("button", { name: "Preview chart" }).click();
    await chart.locator("iframe.attachment-chart-frame").contentFrame().locator("svg").waitFor();
    await chart.getByLabel("Code actions").click();
    await chart.getByRole("button", { name: "Show code" }).click();
  }
  await document.locator("pre").filter({ hasText: "sequenceDiagram" }).waitFor();

  const actions = page.getByLabel("Attachment actions", { exact: true });
  await actions.press("Enter");
  await page.getByRole("button", { name: "Copy absolute path", exact: true }).click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), path.join(vm.workspace, "reports/notes.md"));
  await page.getByRole("button", { name: "Copy content", exact: true }).click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), notes("First draft"));
  vm.write("reports/notes.md", notes("Second draft").replace("tags: field, sample", "tags: [field, sample]"));
  await page.getByRole("button", { name: "Refresh cache", exact: true }).click();
  await heading("Second draft").waitFor();
  await document.getByLabel("Frontmatter source", { exact: true }).waitFor();

  await page.goto(vm.base + "/ui" + summaryHash);
  const summary = page.getByRole("region", { name: "Summary", exact: true });
  await summary.getByRole("link", { name: "Field notes", exact: true }).waitFor();
  assert.equal(await summary.getByLabel("Choose summary attachment").count(), 0);
  assert.equal(await summary.locator("#task-result .attachment-row").count(), 7);
  const numbers = await summary.locator("#task-result .attachment-row .attachment-copy small").allTextContents();
  assert.deepEqual(numbers.map(text => text.split(" / ")[0]), ["#1", "#2", "#3", "#4", "#5", "#6", "#7"]);
  assert.match(await summary.innerText(), /#1 \/ file \/ .*notes\.md/);
  assert.match(await summary.innerText(), /#3 \/ file \/ .*card\.html/);
  assert.match(await summary.innerText(), /#2 \/ file \/ 25 B \/ .*data.json/);
  assert.match(await summary.innerText(), /#7 \/ link \/ example.invalid\/reference/);
  await checkLinkBlock(page, summary);
  assert.equal(await summary.getByRole("button", { name: "Download Field notes" }).count(), 1);
  const file = summary.getByRole("link", { name: "Field notes", exact: true });
  await file.focus();
  for (const action of ["Preview Field notes", "Download Field notes"]) {
    await page.keyboard.press("Tab");
    const control = summary.locator('[aria-label="' + action + '"]');
    assert(await control.evaluate(node => node.matches(":focus-visible") &&
      getComputedStyle(node).outlineStyle !== "none"));
  }
  await summary.getByRole("link", { name: "Preview Field notes", exact: true }).press("Enter");
  assert.equal(new URL(page.url()).hash, summaryHash);
  const preview = page.getByRole("complementary", { name: "Attachment preview panel" });
  await preview.getByRole("heading", { name: "Second draft" }).waitFor();
  if (live) {
    await page.bringToFront();
    const newSummaryParagraph = "Changed while the saved Summary preview was open.";
    const updated = notes("Second draft").replace("tags: field, sample", "tags: [field, sample]")
      .replace("**Prepared** for the attachment check.", newSummaryParagraph);
    await paragraph(preview, oldParagraph).waitFor();
    const actions = preview.getByLabel("Attachment actions", { exact: true });
    const copy = preview.getByRole("button", { name: "Copy content", exact: true });
    await actions.press("Enter");
    await copy.waitFor();
    vm.write("reports/notes.md", updated);
    const before = liveFrames();
    await vm.json("/projects/atlas", 200, { method: "PATCH", data: { name: "Atlas summary preview" } });
    await paragraph(preview, newSummaryParagraph).waitFor();
    assert(liveFrames() > before);
    assert.equal(new URL(page.url()).hash, summaryHash);
    assert.equal(await paragraph(preview, oldParagraph).count(), 0);
    assert(await copy.isVisible());
    assert(await actions.evaluate(node => node === window.document.activeElement));
    await copy.press("Enter");
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), updated);
    await actions.press("Enter");
    live.summaryLink = true;
    live.openSummaryPreviewUpdated = true;
  }
  await preview.getByRole("button", { name: "Close preview" }).click();
  await page.locator("#task-result").getByRole("link", { name: "Field notes", exact: true }).waitFor();

  const attachment = title => agent + "/attachment/" + items[title].id;
  await page.goto(vm.base + "/ui" + attachment("Sample image"));
  const image = document.getByRole("img", { name: "Sample image", exact: true });
  const copyImage = page.getByRole("button", { name: "Copy image", exact: true });
  await image.waitFor();
  await actions.press("Enter");
  await copyImage.click();
  const imageStatus = page.locator("[data-attachment-message]");
  await page.locator("#action-announcement").filter({ hasText: "Copied image to clipboard." }).waitFor();
  assert.equal(await imageStatus.boundingBox(), null);
  const imageSize = await page.evaluate(async () => {
    const [item] = await navigator.clipboard.read();
    const bitmap = await createImageBitmap(await item.getType("image/png"));
    return [bitmap.width, bitmap.height];
  });
  assert.deepEqual(imageSize, [1, 1]);
  await page.reload();
  await image.waitFor();
  if (!await copyImage.isVisible()) await actions.press("Enter");
  await copyImage.waitFor();
  assert.equal(await copyImage.count(), 1);
  vm.write("pixel.png", "Invalid image data");
  await copyImage.click();
  await imageStatus.getByText("Could not copy image.", { exact: true }).waitFor();
  vm.write("pixel.png", png);

  await page.goto(vm.base + "/ui" + attachment("Sample data"));
  const json = document.locator("code");
  await json.locator(".token.boolean").getByText("true", { exact: true }).waitFor();
  assert.equal(await json.textContent(), '{\n  "active": true,\n  "count": 7\n}');
  const foreground = token => json.locator(token).first().evaluate(node => getComputedStyle(node).color);
  assert.notEqual(await foreground(".token.property"), await foreground(".token.boolean"));
  assert.notEqual(await foreground(".token.property"), await foreground(".token.punctuation"));
  await document.getByRole("button", { name: "Copy code", exact: true }).click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), await json.textContent());
  await actions.press("Enter");
  await page.getByRole("button", { name: "Copy content", exact: true }).click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), '{"active":true,"count":7}');
  const changedJson = '{"label":"<sample>& ","updated":false}';
  vm.write("data.json", changedJson);
  await page.getByRole("button", { name: "Refresh cache", exact: true }).click();
  await json.locator(".token.boolean").getByText("false", { exact: true }).waitFor();
  assert.equal(await json.textContent(), '{\n  "label": "<sample>& ",\n  "updated": false\n}');
  assert.notEqual(await foreground(".token.string"), await foreground(".token.punctuation"));
  if (await page.getByRole("button", { name: "Refresh cache", exact: true }).isVisible()) await actions.press("Enter");
  await document.getByRole("button", { name: "Copy code", exact: true }).click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), await json.textContent());
  vm.write("data.json", '{"number":1e2,"duplicate":true,"duplicate":false}');
  await page.reload();
  await json.locator(".token.number").getByText("1e2", { exact: true }).waitFor();
  assert.equal(await json.textContent(), '{"number":1e2,"duplicate":true,"duplicate":false}');
  vm.write("data.json", "{incomplete");
  await page.reload();
  await document.locator("code").filter({ hasText: "{incomplete" }).waitFor();
  await page.goto(vm.base + "/ui" + attachment("HTML card"));
  const frame = page.locator("iframe");
  assert.equal(await frame.getAttribute("sandbox"), "allow-popups allow-scripts");
  await frame.contentFrame().getByRole("heading", { name: "Sample HTML card" }).waitFor();
  await page.goto(vm.base + "/ui" + attachment("Binary sample"));
  await document.getByText("This file type cannot be previewed.").waitFor();
  const [download] = await Promise.all([
    page.waitForEvent("download"), document.getByRole("button", { name: "Download file", exact: true }).click()
  ]);
  assert.equal(download.suggestedFilename(), "packet.bin");
  assert.deepEqual(fs.readFileSync(await download.path()), packet);
  await page.goto(vm.base + "/ui" + attachment("Example reference"));
  await actions.press("Enter");
  await page.getByRole("button", { name: "Copy link", exact: true }).click();
  assert.equal(await page.evaluate(() => navigator.clipboard.readText()), "https://example.invalid/reference");
  await page.getByRole("button", { name: "Copy link", exact: true }).waitFor({ state: "hidden" });
  const link = document.getByRole("link", { name: "Open link" });
  assert.equal(await link.getAttribute("target"), "_blank");
  assert.equal(await link.getAttribute("href"), "https://example.invalid/reference");
  const [popup] = await Promise.all([page.waitForEvent("popup"), link.click()]);
  await popup.close();

  await page.goto(vm.base + "/ui#attachment/" + id);
  await heading("Second draft").waitFor();
  await page.reload();
  await heading("Second draft").waitFor();
  const selector = page.getByLabel("Attachments", { exact: true });
  const markdown = page.getByRole("region", { name: "Attachment preview" });
  assert.equal(await heading("Second draft").evaluate(node => getComputedStyle(node).fontSize), "22px");
  const paragraphStyle = await markdown.locator("p").first().evaluate(node => {
    const style = getComputedStyle(node);
    return [style.fontSize, style.lineHeight, style.marginBottom];
  });
  assert.deepEqual(paragraphStyle, ["14px", "23.1px", "14px"]);
  const reference = markdown.getByRole("link", { name: "Reference", exact: true });
  assert.equal(await reference.evaluate(node => getComputedStyle(node).color), "rgb(255, 121, 198)");
  const selectorBox = await selector.boundingBox();
  const viewerBox = await page.locator("[data-attachment-viewer]:visible").boundingBox();
  assert(selectorBox.y + selectorBox.height <= viewerBox.y + 1, "the direct selector sits above the file");
  await selector.press("Enter");
  await nav.getByRole("link", { name: "Sample data" }).waitFor();
  assert.match(await nav.innerText(), /file \/ 11 B \/ .*data.json/);
  assert.match(await nav.innerText(), /image \/ 67 B \/ .*pixel.png/);
  await page.keyboard.press("Escape");
  const resume = page.getByRole("link", { name: "Continue conversation" });
  assert.equal(await resume.getAttribute("href"), agent);
  assert.equal(await page.locator("#title").innerText(), "Attachment check");
  const { project } = await vm.json("/projects/atlas");
  assert.equal(await page.locator("#connection-text").innerText(), "Succeeded / Host / " + project.name + " / codex");
  const codeMenu = page.getByLabel("Code actions", { exact: true }).first();
  await codeMenu.scrollIntoViewIfNeeded();
  const target = await codeMenu.boundingBox();
  assert(target.width >= 44 && target.height >= 44);
  await codeMenu.press("Enter");
  await page.getByRole("button", { name: "Copy code", exact: true }).first().waitFor();
  await page.keyboard.press("Escape");
  const widths = [viewerBox.width];
  for (const choice of ["Widen detail", "Full view"]) {
    await page.getByLabel("Attachment layout", { exact: true }).first().press("Enter");
    await page.getByRole("button", { name: choice, exact: true }).click();
    widths.push((await page.locator("[data-attachment-viewer]:visible").boundingBox()).width);
  }
  if (page.viewportSize().width >= 900) {
    assert(widths[0] < widths[1] && widths[1] < widths[2], "each desktop layout widens the direct viewer: " + widths);
  } else {
    assert(widths.every(width => width === widths[0]), "all layouts keep the full phone width");
  }
  await selector.press("Enter");
  await nav.getByRole("link", { name: "Sample data" }).waitFor();
  assert.match(await nav.innerText(), /file \/ 11 B \/ .*data.json/);
  assert.match(await nav.innerText(), /image \/ 67 B \/ .*pixel.png/);
  await page.keyboard.press("Escape");
  await resume.press("Enter");
  await collection.press("Enter");
  await page.getByRole("button", { name: "All (7)", exact: true }).click();
  const remove = nav.getByRole("button", { name: "Delete Binary sample" });
  await remove.press("Enter");
  const confirm = page.getByRole("dialog", { name: "Delete Binary sample?" });
  await confirm.getByRole("button", { name: "Cancel" }).click();
  await collection.press("Enter");
  await remove.click();
  await confirm.getByRole("button", { name: "Delete attachment" }).click();
  await page.locator("#task-editor-attachments summary span").getByText("6", { exact: true }).waitFor();
  assert.equal((await vm.request("/attachments/" + items["Binary sample"].id)).status, 404);
  assert(fs.existsSync(path.join(vm.workspace, "packet.bin")));
  return { collection: true, summary: true, direct: true, scoped: true, copy: true,
    binaryDownload: packet.length, markdown: true, json: true, html: true, mermaid: true, external: true, live };
}

async function waitForFixture(label, read) {
  for (let attempt = 0; attempt < 120; attempt++) {
    const result = await read();
    if (result) return result;
    await delay(100);
  }
  throw Error("Fixture did not reach " + label);
}

async function integratedHistory(vm, context, width, height) {
  vm.write("hold-initial", "");
  vm.write("hold-later", "");
  const key = await vm.create();
  const agentPath = "/agents/" + key;
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const hash = "#agent/" + key;
  const open = (tab, route) => tab.goto(vm.base + "/ui" + route);
  await signIn(page, vm, hash);
  const asset = (await context.request.get(vm.base + "/ui")).headers()["x-tycho-asset-version"];
  const sources = await page.locator("[data-shell-asset]").evaluateAll(elements => elements.map(element => element.src || element.href));
  assert(sources.length >= 3, "The page must load its signed-in shell assets");
  for (const url of sources) {
    assert.equal(new URL(url).searchParams.get("v"), asset, url);
    const response = await context.request.get(url);
    assert.equal(response.status(), 200, url);
    assert.equal(response.headers()["x-tycho-asset-version"], asset, url);
  }
  assert.equal((await context.request.get(vm.base + "/ui.css?v=" + asset)).headers()["x-tycho-asset-version"], asset);

  const running = await vm.json(agentPath);
  const firstRun = running.agent.current_run_id;
  const composer = page.getByRole("form", { name: "Send an instruction" });
  await composer.getByRole("textbox", { name: "Prompt" }).fill("Collect the later attachment.");
  const [queueReply] = await Promise.all([
    page.waitForResponse(reply => reply.url() === vm.base + agentPath + "/messages" && reply.request().method() === "POST"),
    composer.getByRole("button", { name: "Queue", exact: true }).click()
  ]);
  assert.equal(queueReply.status(), 202);
  const queued = await queueReply.json();
  assert(queued.queued && !queued.run_id);
  vm.write("release-initial", "");
  const firstSaved = await waitForFixture("initial result with later turn started", async () => {
    const { agent } = await vm.json(agentPath);
    return agent.running && agent.current_run_id !== firstRun && agent.attachments.find(item => item.title === "Field notes");
  });
  const id = firstSaved.id;
  const direct = "#attachment/" + id;
  const scoped = hash + "/attachment/" + id;
  const summary = hash + "/summary/" + firstRun;
  const blob = "/attachments/" + id + "/blob";
  const heading = tab => tab.getByRole("heading", { name: "First draft", exact: true });
  const scopedFragment = "/ui/fragments/agents/" + key + "?attachment=" + id;
  assert.equal((await vm.request(scopedFragment, { authenticated: false })).status, 401);
  assert.equal((await vm.json("/attachments/" + id)).attachment.agent_key, key);

  const transcript = page.getByRole("region", { name: "Conversation", exact: true });
  await transcript.locator('a[href="' + summary + '"]').click();
  const result = page.getByRole("region", { name: "Summary", exact: true });
  await result.getByText("Collected the attachment examples.", { exact: true }).waitFor();
  assert.equal(await result.getByRole("link", { name: "Field notes", exact: true }).getAttribute("href"), scoped);

  vm.write("release-later", "");
  const finished = await vm.completed(key, 2);
  assert.notEqual(finished.current_run_id, firstRun);
  const saved = await vm.json(agentPath + "/conversation");
  assert.deepEqual(saved.run_summaries.map(block => block.metadata.summary_id), [firstRun, finished.current_run_id]);
  assert.equal(saved.run_summaries[0].metadata.attachments.find(item => item.title === "Field notes").id, id);
  assert.equal(saved.run_summaries[1].metadata.attachments[0].title, "Later notes");
  assert.deepEqual(Buffer.from(await (await vm.request(blob)).arrayBuffer()), Buffer.from(notes("First draft")));

  const fresh = await context.newPage();
  await open(fresh, direct);
  await heading(fresh).waitFor();
  await fresh.close();
  await open(page, summary);
  await result.getByRole("link", { name: "Field notes", exact: true }).click();
  await heading(page).waitFor();
  await page.getByRole("link", { name: "Open attachment", exact: true }).click();
  await page.waitForURL("**" + scoped);
  await page.getByRole("link", { name: "Workspace guide", exact: true }).click();
  await page.getByText("Workspace guide revision one.", { exact: true }).waitFor();
  assert(new URL(page.url()).hash.includes("#project/atlas/files?file="));

  await vm.stop();
  await vm.start();
  const restarted = await context.newPage();
  await open(restarted, direct);
  await heading(restarted).waitFor();
  await open(restarted, summary);
  const historical = restarted.getByRole("region", { name: "Summary", exact: true });
  await historical.getByText("Collected the attachment examples.", { exact: true }).waitFor();
  assert.equal(await historical.getByRole("link", { name: "Field notes", exact: true }).getAttribute("href"), scoped);
  assert.equal(await historical.getByRole("link", { name: "Example reference", exact: true }).getAttribute("href"),
    "https://example.invalid/reference");
  assert.deepEqual(Buffer.from(await (await vm.request(blob)).arrayBuffer()), Buffer.from(notes("First draft")));

  // Archive the same session through the product's schedule lifecycle.
  const loop = await vm.json(agentPath + "/loop-schedule", 201, { method: "POST", data: {
    schedule_key: "attachment-archive", name: "Archive fixture", interval_minutes: 5,
    ends_at: new Date(Date.now() + 3600000).toISOString(), message: "Archive attachment fixture."
  }});
  assert(loop);
  const scheduledRun = await vm.completed(key, 3);
  const later = scheduledRun.attachments.find(item => item.title === "Later notes");
  assert(later && later.id !== id);
  const laterPath = "/attachments/" + later.id;
  const laterBytes = Buffer.from(await (await vm.request(laterPath + "/blob")).arrayBuffer());
  const archive = () => vm.request("/schedules/attachment-archive/archive-session", { method: "POST" });
  const remove = () => vm.request(laterPath, { method: "DELETE" });
  const archiveFirst = width >= 900;
  const pair = archiveFirst ? [archive(), remove()] : [remove(), archive()];
  const replies = await Promise.all(pair);
  const [archiveReply, deleteReply] = archiveFirst ? replies : replies.reverse();
  assert.equal(archiveReply.status, 200);
  assert.equal((await archiveReply.json()).archived, true);
  assert([200, 403].includes(deleteReply.status));
  assert.equal((await vm.json(agentPath)).agent.archived, true);
  const laterRead = await vm.request(laterPath + "/blob");
  if (deleteReply.status === 403) {
    assert.equal(laterRead.status, 200);
    assert.deepEqual(Buffer.from(await laterRead.arrayBuffer()), laterBytes);
  } else {
    assert.equal(laterRead.status, 404);
  }
  console.log(JSON.stringify({ width, archiveFirst, archiveStatus: archiveReply.status, concurrentDeleteStatus: deleteReply.status,
    subsequentBlobStatus: laterRead.status }));
  await open(restarted, hash);
  await restarted.getByText("Archived session.", { exact: true }).waitFor();
  assert.equal(await restarted.getByRole("form", { name: "Send an instruction" }).count(), 0);
  await open(restarted, direct);
  await heading(restarted).waitFor();
  await restarted.getByLabel("Attachment actions", { exact: true }).press("Enter");
  assert.equal(await restarted.getByRole("button", { name: "Delete attachment", exact: true }).count(), 0);
  assert.equal((await vm.request("/attachments/" + id, { method: "DELETE" })).status, 403);
  assert.deepEqual(Buffer.from(await (await vm.request(blob)).arrayBuffer()), Buffer.from(notes("First draft")));

  console.log(JSON.stringify({ width, height, queued: 202, completedRuns: 2, freshDirect: true, restart: true,
    stableSummary: true, stableAttachment: true, authenticated: 401, archivedDelete: 403, workspaceLink: true, versionedAssets: true }));
}

async function checkWidth(browser, width, height) {
  const vm = await fixture(target, path.resolve(input));
  const context = await browser.newContext({
    viewport: { width, height }, deviceScaleFactor: 1, colorScheme: "dark",
    reducedMotion: "reduce", isMobile: width === 390, hasTouch: width === 390,
    serviceWorkers: original ? "block" : "allow", permissions: ["clipboard-read", "clipboard-write"],
  });
  await context.route("**/*", route => {
    const url = new URL(route.request().url());
    if (url.origin === vm.base) return route.continue();
    if (url.origin === "https://example.invalid") return route.fulfill({ contentType: "text/plain", body: "Local browser fixture" });
    return route.abort();
  });
  try {
    await vm.start();
    if (queuedHistory) {
      await integratedHistory(vm, context, width, height);
      return;
    }
    const key = await vm.create();
    const agent = await vm.completed(key);
    const items = Object.fromEntries(agent.attachments.map(item => [item.title, item]));
    assert.equal(Object.keys(items).length, 7);
    const api = "/attachments/" + items["Field notes"].id;
    const missing = "/attachments/" + items["Removed source"].id;
    for (const resource of [api, api + "/blob"]) {
      assert.equal((await vm.request(resource, { authenticated: false })).status, 401);
    }
    assert.equal((await vm.request(api, { authenticated: false, method: "DELETE" })).status, 401);
    assert.deepEqual(Buffer.from(await (await vm.request(api + "/blob")).arrayBuffer()), Buffer.from(notes("First draft")));
    await context.addInitScript(() => {
      const open = window.open.bind(window);
      window.fixturePopupCount = 0;
      window.open = (...args) => {
        window.fixturePopupCount++;
        return open(...args);
      };
    });
    const page = await context.newPage();
    let liveFrames = 0;
    page.on("websocket", socket => {
      if (new URL(socket.url()).pathname === "/live") socket.on("framereceived", frame => {
        if (String(frame.payload).includes('action="tycho_state"')) liveFrames++;
      });
    });
    page.setDefaultTimeout(8000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const agentHash = "#agent/" + key;
    await signIn(page, vm, agentHash);
    await page.getByLabel("Show attachments", { exact: true }).waitFor();
    // The scoped viewer can also auto-open this link. Check the direct
    // address first so the initial open and its replay use the same document.
    if (!original && !directLinkOnly) {
      const group = page.locator("#task-conversation .task-event-group").first();
      for (const theme of ["light", "dark"]) {
        await page.evaluate(mode => localStorage.setItem("hq.remote.appearance", mode), theme);
        await page.reload();
        await page.locator('html[data-appearance="' + theme + '"]').waitFor();
        await page.locator("#task-editor-attachments summary").waitFor();
        const tools = page.locator("#task-upload, #task-editor-attachments, #task-skill-button");
        const positions = await tools.evaluateAll(nodes => nodes.map(node => node.getBoundingClientRect().left));
        assert.equal(positions.length, 3);
        assert.deepEqual(positions.slice(1).map((left, index) => left - positions[index]), [44, 44]);
        await group.locator(":scope > summary").waitFor();
        assert.equal(await group.locator("[data-event-count]").textContent(), "1 event");
        await group.locator(":scope > summary").press("Enter");
        const transcript = page.locator("#task-conversation");
        const message = transcript.locator('[data-message-role="assistant"] .task-message-content').first();
        assert.equal(await message.evaluate(node => getComputedStyle(node).fontSize), "14px");
        const projectMessages = transcript.locator('[data-message-role="system"]').filter({ hasText: /Project:.*Atlas/s });
        assert.equal(await projectMessages.count(), 1);
        const initialRequest = transcript.getByText("Collect the attachment examples.", { exact: true });
        assert.equal(await initialRequest.filter({ visible: true }).count(), 1);
        assert.equal(await group.getByText("Collect the attachment examples.", { exact: true }).count(), 1);
        await group.locator(":scope > summary").press("Enter");
        assert.equal(await initialRequest.isVisible(), false);
        await page.getByLabel("Show attachments", { exact: true }).press("Enter");
        const navigation = page.getByRole("navigation", { name: "Attachment navigation" });
        await navigation.waitFor();
        assert.equal(await navigation.getByRole("link").count(), 7);
        assert.equal(await navigation.locator("[data-remove-file]").count(), 7);
        assert.equal(await navigation.locator(".attachment-row").first().evaluate(node => getComputedStyle(node).gap), "0px");
        await page.getByLabel("Show attachments", { exact: true }).press("Enter");
      }
    }
    await checkDirectLink(context, page, key, items["Example reference"]);
    console.log(JSON.stringify({ width, height, chrome: browser.version(), directExternalLink: true }));
    if (directLinkOnly) return;

    await page.goto(vm.base + "/ui" + agentHash);
    const evidence = original ? await originalControls(page, vm, key, items) :
      await rebuiltControls(page, vm, key, items, width, () => liveFrames);
    vm.write("reports/notes.md", notes("Second draft"));
    assert((await vm.json(api)).attachment.content.includes("Second draft"));
    fs.unlinkSync(path.join(vm.workspace, "transient.txt"));
    if (!original) {
      await page.goto(vm.base + "/ui" + agentHash);
      await page.reload();
      await page.getByLabel("Choose summary attachment", { exact: true }).press("Enter");
      const menu = page.getByRole("region", { name: "Summary attachments", exact: true });
      const unavailable = menu.locator(".task-attachment").filter({ hasText: "Removed source (unavailable)" });
      await unavailable.waitFor();
      assert.equal(await unavailable.locator("a, button").count(), 0);
      assert.equal(await menu.getByRole("link", { name: "Removed source", exact: true }).count(), 0);
    }
    await page.goto(vm.base + "/ui#attachment/" + items["Field notes"].id);
    const missingResponse = await vm.request(missing);
    assert.equal(missingResponse.status, 404);
    assert.equal((await vm.request(missing + "/blob")).status, 404);
    await vm.stop();
    await vm.start();
    assert.equal((await vm.json(api)).attachment.id, items["Field notes"].id);
    await page.reload();
    if (original) await page.locator(".attachment-viewer").waitFor();
    else {
      await page.getByRole("heading", { name: "Second draft", exact: true }).waitFor();
      const other = await vm.create("Second attachment agent");
      const wrong = "#agent/" + other + "/attachment/" + items["Field notes"].id;
      await page.goto(vm.base + "/ui" + wrong);
      await page.getByText("Attachment belongs to another agent.", { exact: true }).waitFor();
      assert.equal((await vm.request("/ui/fragments/agents/" + key + "?attachment=" + items["Field notes"].id,
        { authenticated: false })).status, 401);
      const registeredImage = items["Sample image"].blob_path;
      assert.deepEqual(Buffer.from(await (await vm.request(registeredImage)).arrayBuffer()), png);
      await page.goto(vm.base + "/ui#attachment/" + items["Field notes"].id);
      const menu = page.getByLabel("Attachment actions", { exact: true });
      await menu.press("Enter");
      await page.getByRole("button", { name: "Delete attachment", exact: true }).click();
      const confirm = page.getByRole("dialog", { name: "Delete Field notes?" });
      await confirm.getByRole("button", { name: "Cancel", exact: true }).click();
      assert.equal((await vm.request(api)).status, 200);
      if (!await page.getByRole("button", { name: "Delete attachment", exact: true }).isVisible()) await menu.press("Enter");
      await page.getByRole("button", { name: "Delete attachment", exact: true }).click();
      await confirm.getByRole("button", { name: "Delete attachment", exact: true }).click();
      await page.waitForURL("**#agent/" + key);
      await page.getByRole("region", { name: "Conversation" }).getByLabel("Choose summary attachment", { exact: true }).press("Enter");
      await page.getByText("Field notes (unavailable)", { exact: true }).waitFor();
      assert.equal(errors.length, 0, errors.join("\n"));
    }
    if (original) await vm.json(api, 200, { method: "DELETE" });
    assert.equal((await vm.request(api)).status, 404);
    assert(fs.existsSync(path.join(vm.workspace, "reports/notes.md")));
    if (!original) {
      await vm.stop();
      // The archive workflow is built separately. Exercise the persisted
      // archived flag through public attachment routes.
      const saved = path.join(vm.root, "state", "agent-runs", key + ".json");
      const record = JSON.parse(readAgent(saved));
      record.archived = true;
      writeAgent(saved, JSON.stringify(record));
      await vm.start();
      assert.equal((await vm.request(api)).status, 404);
      const archive = "/attachments/" + items["HTML card"].id;
      assert.equal((await vm.request(archive, { method: "DELETE" })).status, 403);
      assert.equal((await vm.request(archive + "/blob")).status, 200);
      await page.goto(vm.base + "/ui#attachment/" + items["HTML card"].id);
      await page.getByText("HTML · Archived", { exact: true }).waitFor();
      await page.getByLabel("Attachment actions", { exact: true }).press("Enter");
      assert.equal(await page.getByRole("button", { name: "Delete attachment", exact: true }).count(), 0);
    }
    console.log(JSON.stringify({ width, height, chrome: browser.version(), ...evidence,
      directExternalLink: true, editorPreview: !original && width < 900, auth: 401, restart: true, missing: missingResponse.status, changed: true, delete: true, archivedFlag: !original }));
  } finally {
    await context.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
}

(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  });
  try {
    for (const [width, height] of [[1440, 900], [390, 844]]) await checkWidth(browser, width, height);
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
