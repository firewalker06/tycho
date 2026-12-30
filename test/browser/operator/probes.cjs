"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const { createHash, randomUUID } = require("node:crypto");
const { join } = require("node:path");

const digest = data => createHash("sha256").update(JSON.stringify(data)).digest("hex");
const agentPath = agent => "/agents/" + agent.key;
const agentHash = agent => "agent/" + agent.key;
const pane = (page, kind) => page.locator('[data-agent-pane="' + kind + '"]');
const response = (page, path, method, status) => page.waitForResponse(reply =>
  new URL(reply.url()).pathname === path && reply.request().method() === method &&
  (status === undefined || reply.status() === status));

async function focus({ check, api, create, page, open, button, until }) {
  const agent = await create("Focus fixture", true);
  const root = agentPath(agent);
  const board = pane(page, "focus");
  const empty = board.getByText("Nothing in the Focus board", { exact: true });
  const focusToggle = button(page.getByRole("group", { name: "Side Conversations" }), "Focus");
  await open(agentHash(agent));
  await pane(page, "conversation").waitFor();
  const before = await board.isVisible();
  await focusToggle.click();
  await empty.waitFor();
  check("empty-focus", [before, await empty.isVisible()], [false, true], [true, true]);

  const transcript = await until(async () => {
    const data = await api(root + "/conversation");
    return data.run_summaries.some(block => block.content === "Saved fixture result") && data;
  }, "saved run history before Focus change");
  const sections = [
    { title: "Checks", items: [{ title: "Count invoices" }, { title: "File totals" }] },
    { title: "Folded", items: [{ title: "Hold notes" }] },
  ];
  const { focus: initial } = await api(root + "/focus", "PUT", { revision: 0, sections });
  await page.reload();
  const fold = button(board, "Collapse group: Folded");
  await fold.click();
  const folded = button(board, "Expand group: Folded");
  await folded.waitFor();
  const refresh = response(page, "/ui/fragments" + root + "/focus", "GET", 200);
  await button(board, "Refresh Focus").click();
  await (await refresh).finished();
  check("refresh-disclosure", [await folded.getAttribute("aria-expanded"),
    await board.getByRole("checkbox", { name: "Complete item: Hold notes", exact: true }).isVisible()], ["false", false], ["true", true]);

  const box = board.getByRole("checkbox", { name: "Complete item: Count invoices", exact: true });
  const route = root + "/focus/operation";
  const write = response(page, route, "PUT", 200);
  await box.press("Space");
  const sent = (await write).request().postDataJSON();
  const { focus: saved } = await api(root + "/focus");
  check("focus-operation", [sent.revision, sent.operation.kind, sent.operation.value, sent.sections === undefined,
    saved.revision, saved.sections[0].items[0].completed],
  [initial.revision, "check", true, true, initial.revision + 1, true],
  [initial.revision - 1, "check", true, true, initial.revision + 1, true]);
  check("separate-focus", digest(await api(root + "/conversation")), digest(transcript), digest({ conversation: sections }));

  await page.route("**" + route, blocked => blocked.fulfill({ status: 503, json: { error: "Fixture write rejected" } }),
    { times: 1 });
  const failed = response(page, route, "PUT", 503);
  await box.press("Space");
  await failed;
  const retry = button(board, "Retry Focus save");
  await retry.waitFor();
  const restored = await box.isChecked();
  const afterFailure = (await api(root + "/focus")).focus.revision;
  const retried = response(page, route, "PUT", 200);
  await retry.click();
  await retried;
  await board.getByRole("checkbox", { name: "Complete item: Count invoices", checked: false }).waitFor();
  check("focus-rollback", [restored, afterFailure, await box.isChecked()],
    [true, saved.revision, false], [false, saved.revision + 1, false]);
}

async function history({ check, api, request, create, page, open, button, until, workspace, url, restart }) {
  const agent = await create("History fixture", true);
  const root = agentPath(agent);
  const hash = agentHash(agent);
  const endpoint = "/ui/fragments" + root;
  const done = await until(async () => {
    const { agent: now } = await api(root);
    return now.status === "succeeded" && now;
  }, "saved history");
  const run = done.current_run_id;
  await open(hash);
  const scroll = page.locator(".task-conversation-scroll");
  const messages = page.locator("#task-messages");
  await scroll.getByText("Audit line 114.", { exact: false }).waitFor();
  check("open-conversation", [new URL(page.url()).hash, await scroll.getByText("Audit line 114.", { exact: false }).locator("strong").textContent()],
    ["#" + hash, "history"], ["#now", "history"]);

  const trigger = page.locator('summary[aria-label="Conversation actions"]');
  check("header-trigger", await trigger.count(), 1, 2);
  await trigger.press("ArrowDown");
  const refresh = page.getByRole("menuitem", { name: "Refresh conversation", exact: true });
  check("header-keyboard", await refresh.evaluate(node => node === document.activeElement), true, false);
  await page.getByRole("menuitem", { name: "Conversation settings", exact: true }).press("Enter");
  const settings = page.getByRole("region", { name: "Conversation settings" });
  await settings.getByText(run, { exact: true }).waitFor();
  check("settings", [await settings.getByText(run, { exact: true }).isVisible(),
    await settings.getByText("operator-fixture-session", { exact: true }).isVisible()],
  [true, true], [true, false]);

  const first = Number(await messages.getAttribute("data-first"));
  const end = Number(await messages.getAttribute("data-end"));
  const version = await messages.getAttribute("data-first-version");
  assert(first > 0 && end - first === 50 && version);
  const olderResponse = () => page.waitForResponse(reply => {
    const requestUrl = new URL(reply.url());
    return requestUrl.pathname === endpoint && requestUrl.searchParams.has("before");
  });
  const byScroll = olderResponse();
  await scroll.evaluate(node => { node.scrollTop = 0; });
  const old = await byScroll;
  const query = new URL(old.url()).searchParams;
  await page.waitForFunction(value => Number(document.querySelector("#task-messages").dataset.first) === value, first - 50);
  const byButton = olderResponse();
  await button(page, "Load older messages").press("Enter");
  const earlier = await byButton;
  const before = new URL(earlier.url()).searchParams.get("before");
  await page.waitForFunction(() => document.querySelector("#task-messages").dataset.first === "0");
  check("scroll-older", [old.status(), Number(query.get("before")), query.get("version"),
    earlier.status(), Number(before), Number(await messages.getAttribute("data-first"))],
  [200, first, version, 200, first - 50, 0], [200, first, version, 200, first, first]);

  await scroll.locator(".task-event-group > summary").filter({ hasText: /Tool activity.*1 event/s }).press("Enter");
  const full = scroll.getByRole("button", { name: /Show full/ });
  const expectedIndex = Number(await full.evaluate(node => node.closest("[data-block]").dataset.block));
  const fullResponse = page.waitForResponse(reply => new URL(reply.url()).pathname.startsWith(root + "/conversation/blocks/"));
  await full.press("Enter");
  const fullReply = await fullResponse;
  const fullUrl = new URL(fullReply.url());
  const fullBody = await fullReply.json();
  await scroll.getByText(/OPERATOR FULL TAIL/).waitFor();
  const fullPath = fullUrl.pathname;
  const fullTail = fullBody.block.content.endsWith("OPERATOR FULL TAIL");
  check("combined-block", [Number(fullPath.split("/").at(-1)), fullReply.status(), fullTail],
    [expectedIndex, 200, true], [expectedIndex - first, 200, true]);

  const link = scroll.getByRole("link", { name: "Open full summary", exact: true });
  const summaryHash = "#" + hash + "/summary/" + run;
  const href = await link.getAttribute("href");
  const usage = scroll.locator('[data-usage-run="' + run + '"]').getByLabel("Agent usage metrics");
  await usage.getByText("Unpriced", { exact: true }).waitFor();
  check("unpriced-conversation", [await usage.getByText("8", { exact: true }).isVisible(),
    await usage.getByText("Unpriced", { exact: true }).isVisible()], [true, true], [false, false]);
  check("history-fingerprints", [(await request(fullPath + "?version=wrong-fingerprint")).status,
    (await request(endpoint + "?before=" + first + "&version=wrong-fingerprint")).status, href],
  [409, 409, summaryHash], [200, 200, summaryHash]);

  const initialTranscript = await api(root + "/conversation");
  await link.click();
  await page.waitForURL(url(summaryHash.slice(1)));
  const summary = pane(page, "summary");
  const result = summary.getByRole("heading", { name: "Operator history result", exact: true });
  await result.waitFor();
  check("summary-from-message", [href, new URL(page.url()).hash, await result.textContent()],
    [summaryHash, summaryHash, "Operator history result"], ["#" + hash + "/summary", "#" + hash, ""]);
  const snapshot = async () => [new URL(page.url()).hash,
    await summary.locator("[data-selected-run]").getAttribute("data-selected-run"),
    await result.textContent(), await summary.locator("tbody td").textContent()];
  const beforeRestart = await snapshot();
  await page.reload();
  await result.waitFor();
  assert.deepEqual(await snapshot(), beforeRestart);
  await restart();
  await page.reload();
  await result.waitFor();
  check("summary-restart", [await snapshot(), digest(await api(root + "/conversation"))],
    [beforeRestart, digest(initialTranscript)], [beforeRestart, digest({ conversation: [], run_summaries: [] })]);

  await page.getByRole("link", { name: "Conversation", exact: true }).click();
  await page.waitForURL(url(hash));
  await link.waitFor();
  const message = scroll.getByText("Audit line 114.", { exact: false }).first();
  const oldLink = await link.elementHandle();
  const oldLine = await message.elementHandle();
  const composer = page.getByRole("form", { name: "Send an instruction" });
  await composer.getByRole("textbox", { name: "Prompt" }).fill("Operator live follow-up");
  const incoming = page.waitForResponse(async reply => new URL(reply.url()).pathname === endpoint &&
    reply.ok() && (await reply.text().catch(() => "")).includes("Operator live result"), { timeout: 30000 });
  await button(composer, "Send prompt").click();
  await fs.writeFile(join(workspace, "release-history"), "");
  const delivery = await incoming;
  const recent = scroll.getByText("Operator live result", { exact: true });
  const catchUp = page.getByRole("button", { name: /Load \d+ new message/ });
  await Promise.race([recent.waitFor(), catchUp.waitFor()]);
  check("live-fragment", [delivery.request().method(), delivery.status()], ["GET", 200], ["POST", 200]);
  if (await catchUp.isVisible()) await catchUp.click();
  await recent.waitFor();
  check("live-nodes", [await oldLine.evaluate(node => node.isConnected), await oldLink.evaluate(node => node.isConnected)],
    [true, true], [false, false]);
  const resumed = await until(async () => {
    const { agent: now } = await api(root);
    return now.status === "succeeded" && now.current_run_id !== run && now;
  }, "completed browser Send");
  check("send-prompt", [resumed.run_count, await recent.textContent()], [done.run_count + 1, "Operator live result"],
    [done.run_count, "Operator live result"]);

  const nextRun = hash + "/summary/" + resumed.current_run_id;
  await page.goto(url(nextRun));
  const previous = summary.getByRole("link", { name: "Previous summary", exact: true });
  const previousHref = await previous.getAttribute("href");
  await previous.click();
  await result.waitFor();
  const displayedFirst = new URL(page.url()).hash;
  const next = summary.getByRole("link", { name: "Next summary", exact: true });
  const nextHref = await next.getAttribute("href");
  await next.click();
  await page.waitForURL(url(nextRun));
  check("summary-run-navigation", [previousHref, displayedFirst, nextHref, new URL(page.url()).hash],
    [summaryHash, summaryHash, "#" + nextRun, "#" + nextRun],
    ["#" + hash + "/summary", summaryHash, "#" + nextRun, "#" + nextRun]);
}


async function inquiry({ check, candidate, api, request, create, page, open, button, until, restart }) {
  const agent = await create("Inquiry fixture", true);
  const root = agentPath(agent);
  const detail = async () => (await api(root)).agent;
  const question = await until(async () => {
    const now = await detail();
    return now.latest_inquiry && now;
  }, "fixture question");
  const id = question.latest_inquiry.id;
  const server = question.inquiry_server_id;
  const endpoint = root + "/inquiries/" + id + "/answer";
  const values = { title: "Atlas answer", notes: "First note\nSecond note", ratio: 1.25, count: 0, allowed: false,
    city: "Jakarta", regions: ["Tokyo"], user_feedback: "Keep the selected region." };
  const intent = answer => ({ answer: JSON.stringify(answer), start: false, response_mode: "answer_receipt",
    client_request_id: randomUUID(), expected_server_id: server, intent_created_at: new Date().toISOString() });
  const binding = body => [agent.key, server, id, body.client_request_id];
  const fields = reply => [reply.agent_key, reply.server_id, reply.inquiry_id, reply.client_request_id];
  const invalid = intent({ ...values, count: 1.5 });
  const rejected = await api(endpoint, "POST", invalid);
  check("typed-rejection", [fields(rejected.answer_rejection), Object.keys(rejected.field_errors), (await detail()).latest_inquiry.id],
    [binding(invalid), ["count"], id], [binding(invalid), [], id]);
  const changed = await request(endpoint, "POST", { ...invalid, answer: JSON.stringify(values) });
  check("changed-answer-id", changed.status, 409, 200);

  await api(root + "/focus", "PUT", { revision: 0, sections: [
    { title: "Question checklist", items: [{ title: "Check question" }] },
  ] });
  await open(agentHash(agent));
  const inlineQuestion = page.getByText("Which settings should the next run use?", { exact: true }).filter({ visible: true }).first();
  await inlineQuestion.waitFor();
  const adjacentFocus = pane(page, "focus").getByRole("checkbox", { name: "Complete item: Check question" });
  await adjacentFocus.waitFor();
  check("question-next-to-focus", [await inlineQuestion.isVisible(), await adjacentFocus.isVisible()], [true, true], [true, false]);
  await page.setViewportSize({ width: 390, height: 844 });
  await page.reload();
  const disclosure = page.locator("#inquiry-disclosure");
  const form = page.locator("#inquiry-form");
  const title = form.getByRole("textbox", { name: /^Project title/ });
  const expand = button(page, "Open full-screen inquiry");
  const actions = page.getByTitle("Inquiry actions", { exact: true });
  const menu = label => page.getByRole("menuitem", { name: label, exact: true });
  const phone = await expand.evaluate(node => [innerWidth, innerHeight, devicePixelRatio,
    document.documentElement.scrollWidth, node.offsetWidth, node.offsetHeight]);
  check("inquiry-phone-layout", phone.slice(0, 4).concat(phone.slice(4).every(size => size >= 44)),
    [390, 844, 1, 390, true], [390, 844, 1, 410, true]);
  for (const width of [390, 320]) {
    await page.setViewportSize({ width, height: 844 });
    const [x, y, clearsDock, hitsDisclosure] = await disclosure.evaluate(node => {
      const rect = node.getBoundingClientRect();
      const dock = document.querySelector("#task-agent-dock").getBoundingClientRect();
      const x = rect.left + rect.width / 2;
      const y = rect.top + rect.height * 0.88;
      return [x, y, rect.bottom <= dock.top, node.contains(document.elementFromPoint(x, y))];
    });
    check("inquiry-disclosure-hit-" + width, [clearsDock, hitsDisclosure], [true, true], [false, false]);
    await page.mouse.click(x, y);
    await title.waitFor();
    await disclosure.click();
    await title.waitFor({ state: "hidden" });
  }
  await page.setViewportSize({ width: 390, height: 844 });
  await disclosure.press("Enter");
  await page.keyboard.press("Tab");
  const openerFocused = await expand.evaluate(node => node === document.activeElement);
  assert(openerFocused, "Tab should reach the full-screen opener");
  await page.keyboard.press("Enter");
  const modal = page.getByRole("dialog", { name: "Full-screen inquiry" });
  await modal.waitFor();
  const firstFocus = await page.evaluate(() => document.activeElement.id);
  const firstFieldId = await title.getAttribute("id");
  const dialogBounds = await modal.evaluate(node => {
    const { x, y, width, height } = node.getBoundingClientRect();
    return [x, y, width, height];
  });
  check("inquiry-full-screen-layout", dialogBounds, [0, 0, 390, 844], [0, 0, 390, 600]);
  await page.keyboard.press("Escape");
  await modal.waitFor({ state: "hidden" });
  const afterEscape = await page.evaluate(() => document.activeElement.id);
  const openerId = await expand.getAttribute("id");
  candidate("inquiry-editor-escape-focus", {
    fullScreenClosed: !await modal.isVisible(), focusOnOpenControl: await expand.evaluate(node => node === document.activeElement),
  }, { fullScreenClosed: true, focusOnOpenControl: true });
  check("inquiry-mobile-editor", [firstFocus, afterEscape, await modal.isVisible()],
    [firstFieldId, openerId, false], [firstFieldId, firstFieldId, false]);

  await page.keyboard.press("Enter");
  await modal.waitFor();
  await page.keyboard.press("Shift+Tab");
  const close = button(modal, "Close full-screen inquiry");
  assert(await close.evaluate(node => node === document.activeElement), "Shift+Tab should reach Close");
  await page.keyboard.press("Enter");
  await modal.waitFor({ state: "hidden" });
  check("inquiry-close-button-focus", await page.evaluate(() => document.activeElement.id), openerId, firstFieldId);

  for (const exit of ["Escape", "Close"]) {
    await expand.press("Enter");
    await modal.waitFor();
    await page.setViewportSize({ width: 844, height: 390 });
    if (exit === "Escape") await page.keyboard.press("Escape");
    else await close.click();
    await modal.waitFor({ state: "hidden" });
    const landscapeOpener = page.locator("#inquiry-expand-panel");
    check("inquiry-rotated-focus-" + exit.toLowerCase(), await landscapeOpener.evaluate(node => {
      const { left, right, top, bottom } = node.getBoundingClientRect();
      const hits = [0.1, 0.5, 0.9].every(x => [0.1, 0.5, 0.9].every(y =>
        node.contains(document.elementFromPoint(left + (right - left) * x, top + (bottom - top) * y))));
      return [node === document.activeElement, hits];
    }), [true, true], [false, true]);
    await page.setViewportSize({ width: 390, height: 844 });
  }

  const dismiss = response(page, endpoint.replace("/answer", "/dismiss"), "POST", 200);
  await actions.click();
  await menu("Dismiss inquiry").click();
  await dismiss;
  const dismissed = (await detail()).suspended_inquiry?.id;
  const dismissedIntent = intent(values);
  const denied = await api(endpoint, "POST", dismissedIntent);
  const replay = await api(endpoint, "POST", dismissedIntent);
  const staleId = randomUUID();
  const stalePath = endpoint.replace(id, staleId);
  const staleIntent = intent(values);
  const stale = (await api(stalePath, "POST", staleIntent)).answer_rejection;
  const staleReplay = (await api(stalePath, "POST", staleIntent)).answer_rejection;
  check("bound-dismissing", [fields(denied.answer_rejection), replay.answer_rejection, denied.error,
    fields(stale), staleReplay],
  [binding(dismissedIntent), denied.answer_rejection, "Inquiry has changed; refresh and try again",
    [agent.key, server, staleId, staleIntent.client_request_id], stale],
  [binding(dismissedIntent), null, denied.error, binding(staleIntent), null]);
  const legacy = await request(endpoint, "POST", { answer: "Legacy fixture reply", start: false });
  check("legacy-answer-error", [legacy.status, typeof legacy.body.error, "answer_rejection" in legacy.body],
    [409, "string", false], [200, "string", true]);
  await restart();
  const persisted = (await detail()).suspended_inquiry?.id;
  const afterRestart = await api(endpoint, "POST", dismissedIntent);
  assert.deepEqual(afterRestart.answer_rejection, denied.answer_rejection);
  await page.reload();
  await actions.click();
  const restore = response(page, endpoint.replace("/answer", "/restore"), "POST", 200);
  await menu("Restore inquiry").click();
  await restore;
  check("same-inquiry", [dismissed, persisted, (await detail()).latest_inquiry?.id], [id, id, id], [id, null, id]);
  if (!await title.isVisible()) await disclosure.click();

  async function fill() {
    await title.fill(values.title);
    await form.getByRole("textbox", { name: /^Extra notes/ }).fill(values.notes);
    await form.getByRole("spinbutton", { name: /^Ratio/ }).fill(String(values.ratio));
    await form.getByRole("spinbutton", { name: /^Item count/ }).fill("0");
    await form.getByRole("combobox", { name: /^Allowed/ }).selectOption({ label: "No" });
    await form.getByRole("combobox", { name: /^City/ }).selectOption({ label: "Jakarta" });
    await form.getByRole("checkbox", { name: "Tokyo", exact: true }).check();
    await form.getByRole("textbox", { name: /^Leave feedback/ }).fill(values.user_feedback);
  }

  const submit = button(form, "Send answer");
  const requiredBlocked = await submit.isDisabled();
  await fill();
  const canSubmit = await submit.isEnabled();
  check("inquiry-control-types", await form.locator("[data-answer-field]").evaluateAll(nodes =>
    nodes.map(node => node.querySelector("input, textarea, select")?.tagName + ":" +
      node.querySelector("input, textarea, select")?.type)),
  ["INPUT:text", "TEXTAREA:textarea", "INPUT:number", "INPUT:number", "SELECT:select-one", "SELECT:select-one", "INPUT:checkbox"],
  ["INPUT:text", "INPUT:text", "INPUT:number", "INPUT:number", "SELECT:select-one", "SELECT:select-one", "INPUT:checkbox"]);
  const filename = "inquiry-fixture.txt";
  const bytes = Buffer.from("Operator answer file.\n");
  await form.locator('input[type="file"]').setInputFiles({ name: filename, mimeType: "text/plain", buffer: bytes });
  await button(form, "Remove " + filename).waitFor();

  const stored = () => page.evaluate(key => JSON.parse(localStorage.getItem("tycho-next.inquiry:" + key)), agent.key);
  let first, savedBeforeSend, second;
  await page.route("**" + endpoint, async route => {
    first = route.request().postData();
    savedBeforeSend = (await stored())?.body;
    const body = route.request().postDataJSON();
    await route.fulfill({ json: { answer_receipt: { version: 1, accepted: true, agent_key: agent.key,
      server_id: server, client_request_id: body.client_request_id, inquiry_id: "wrong-inquiry" } } });
  }, { times: 1 });
  await submit.click();
  const retry = button(page.locator(".inquiry-recovery"), "Retry");
  await retry.waitFor();
  const sent = JSON.parse(first);
  const sentAnswer = JSON.parse(sent.answer);
  const uniqueId = /^[0-9a-f-]{36}$/.test(sent.client_request_id) &&
    ![invalid.client_request_id, dismissedIntent.client_request_id].includes(sent.client_request_id);
  check("answer-wire", [sent.start, sent.response_mode, sent.expected_server_id, uniqueId,
    sent.intent_created_at.endsWith("Z") && Math.abs(Date.now() - Date.parse(sent.intent_created_at)) < 10000,
    Object.keys(sentAnswer).sort()], [true, "answer_receipt", server, true, true, Object.keys(values).sort()],
  [false, "answer_receipt", server, true, true, Object.keys(values).sort()]);
  check("seven-inquiry-fields", [requiredBlocked, canSubmit, sentAnswer], [true, true, values],
    [true, false, { ...values, count: null, allowed: null }]);
  check("answer-feedback", [sent.feedback, sentAnswer.user_feedback], [values.user_feedback, values.user_feedback],
    [values.user_feedback, null]);
  check("presend-storage", savedBeforeSend, sent, { ...sent, answer: "{}" });
  check("wrong-receipt", [(await stored())?.body, await retry.isVisible()], [sent, true], [null, false]);

  let accepted;
  await page.route("**" + endpoint, async route => {
    second = route.request().postData();
    const reply = await route.fetch();
    accepted = { status: reply.status(), data: await reply.json() };
    await route.abort("connectionreset");
  }, { times: 1 });
  await retry.click();
  await until(() => accepted, "server accepted answer before the reply was dropped");
  check("exact-answer-retry", [second === first, JSON.parse(second).attachments[0].content_base64],
    [true, bytes.toString("base64")], [false, ""]);
  const next = await until(async () => {
    const now = await detail();
    return now.status === "succeeded" && now;
  }, "fixture answer resume");
  await page.reload();
  const canonical = page.locator("[data-answer-id]");
  await canonical.waitFor();
  await until(async () => (await stored()) === null, "browser to clear the answer from the bound canonical block");
  const conversation = await api(root + "/conversation");
  const answers = conversation.conversation.filter(block => block.metadata?.client_request_id === sent.client_request_id);
  const matched = answers[0]?.metadata;
  check("answer-reconciliation", [accepted.status, await canonical.count(), await stored(), fields(accepted.data.answer_receipt),
    matched?.inquiry_id, matched?.server_id, matched?.client_request_id],
  [200, 1, null, binding(sent), id, server, sent.client_request_id], [200, 2, null, binding(sent), id, server, sent.client_request_id]);
  const attachments = page.getByRole("list", { name: "Answer attachments" });
  const file = attachments.getByRole("link", { name: filename, exact: true });
  await file.waitFor();
  check("answer-file", [await file.textContent(), matched.attachments[0].title, matched.attachments[0].size_bytes,
    await api(matched.attachments[0].blob_path)], [filename, filename, bytes.length, bytes.toString()],
  [filename, filename, 0, ""]);
  check("answer-run-summary", [next.current_run_id !== question.current_run_id, accepted.data.answer_receipt.run_id,
    conversation.run_summaries.find(block => block.metadata.run_id === next.current_run_id)?.content],
  [true, next.current_run_id, "Saved resume"], [false, question.current_run_id, "Choose the next step"]);
}

async function queueOutbox({ check, api, create, page, context, open, url, button, until, workspace }) {
  const busy = await create("Queue busy fixture", true);
  const busyPath = agentPath(busy);
  const composer = page.getByRole("form", { name: "Send an instruction" });
  const draft = composer.getByRole("textbox", { name: "Prompt" });
  const send = button(composer, "Queue");
  await open(agentHash(busy));
  await send.waitFor();
  const other = await context.newPage();
  await other.goto(url(agentHash(busy)));
  const otherDraft = other.getByRole("textbox", { name: "Prompt", exact: true });
  await otherDraft.fill("Independent draft");
  await draft.fill("Accepted during the missing response");
  let accepted, release;
  const retries = [];
  const held = new Promise(resolve => { release = resolve; });
  await context.route("**" + busyPath + "/messages", async route => {
    const prompt = route.request().postDataJSON()?.prompt;
    if (prompt === "Newer draft") {
      retries.push(route.request().postData());
      return route.abort();
    }
    if (prompt !== "Accepted during the missing response") return route.fallback();
    const reply = await route.fetch();
    accepted = { status: reply.status(), data: await reply.json() };
    await held;
    await route.fulfill({ status: 503, json: { error: "Fixture delayed error" } }).catch(() => {});
  });
  let receipt;
  await context.route("**" + busyPath + "/message-receipts/*", async route => {
    const reply = await route.fetch();
    if (reply.status() === 200) receipt = await reply.json();
    await route.fulfill({ response: reply });
  });
  try {
    await send.click();
    await until(() => accepted, "accepted queue POST");
    await other.reload();
    await page.bringToFront();
    const confirmed = await until(() => receipt, "protected GET receipt while the POST is held");
    await until(async () => await send.isEnabled() && await draft.inputValue() === "", "protected message receipt");
    check("pending-message-receipt", [accepted.status, confirmed.queue_entry.id, await draft.inputValue()],
      [202, accepted.data.queue_entry.id, ""], [202, "unrelated-entry", "Accepted during the missing response"]);
    await draft.fill("Newer draft");
    await send.click();
    const retry = button(page, "Retry action");
    await retry.waitFor();
    const late = response(page, busyPath + "/messages", "POST", 503);
    release();
    await (await late).finished();
    await retry.waitFor();
    const remove = button(other, "Remove unconfirmed submission");
    other.on("dialog", dialog => void dialog.accept());
    await other.reload();
    const otherRetry = button(other, "Retry action");
    await otherRetry.click();
    await until(() => retries.length === 2, "other tab replayed exactly one pending request");
    await remove.click();
    await retry.waitFor({ state: "hidden" });
    await otherRetry.waitFor({ state: "hidden" });
    check("queue-cross-tab-recovery", [retries.length, retries[0] === retries[1], await retry.isVisible(),
      await otherRetry.isVisible()], [2, true, false, false], [2, false, true, true]);
    check("late-queue-post", [await draft.inputValue(), await otherDraft.inputValue(), (await api(busyPath + "/prompt-queue")).prompt_queue.pending_count],
      ["Newer draft", "Independent draft", 1], ["", "", 2]);
  } finally {
    release();
    await other.close();
    await fs.writeFile(join(workspace, "release-queue"), "");
  }
}

async function queueActions({ check, candidate, api, create, page, open, url, button, until, workspace, capture }) {
  const panel = page.getByLabel("Queued messages", { exact: true });
  const agent = await create("Queue selection fixture");
  const root = agentPath(agent);
  const queuePath = root + "/prompt-queue";
  const queueState = async () => (await api(queuePath)).prompt_queue;
  const seed = await api(root + "/messages", "POST", { prompt: "Initial queue entry", start: false }, 202);
  await open(agentHash(agent));
  await panel.click();
  const selected = page.getByRole("checkbox", { name: "Select entry 1", exact: true });
  await selected.check();
  const process = button(page, "Process selected");
  assert(await process.isEnabled());
  const revision = (await queueState()).revision;
  let added;
  await page.route("**" + queuePath + "/process", async route => {
    added = await api(root + "/messages", "POST", { prompt: "Future audit entry", delay: 3600, start: false }, 202);
    await route.fulfill({ response: await route.fetch() });
  }, { times: 1 });
  const stale = response(page, queuePath + "/process", "POST", 409);
  await process.click();
  const operation = (await stale).request().postDataJSON();
  check("queue-operation", [operation.expected_revision, /^[0-9a-f-]{36}$/.test(operation.client_request_id),
    operation.entry_ids, operation.expected_entry_ids],
  [revision, true, [seed.queue_entry.id], [seed.queue_entry.id]],
  [revision - 1, false, [seed.queue_entry.id], []]);
  const future = page.getByRole("checkbox", { name: "Select entry 2", exact: true });
  const queuePanel = page.locator("#task-queue-panel");
  const count = queuePanel.locator("[data-queue-count]");
  await future.waitFor();
  const selection = async () => [await selected.isChecked(), await future.isChecked(),
    await process.isDisabled(), await count.textContent()];
  const afterConflict = await selection();
  candidate("queue-selection-after-conflict",
    { selected: afterConflict[0], processDisabled: afterConflict[2] }, { selected: false, processDisabled: true });
  check("reject-stale-queue-operation", [(await queueState()).entries.map(entry => entry.id), (await stale).status()],
    [[seed.queue_entry.id, added.queue_entry.id], 409], [[seed.queue_entry.id], 200]);
  await capture?.("01-stale-selection", queuePanel);
  await page.reload();
  await future.waitFor();
  const afterReload = await selection();
  await future.check();
  const afterReselect = await selection();
  await capture?.("02-current-selection", queuePanel);
  const cleared = [false, false, true, "0 selected"];
  check("stale-queue-selection", { afterConflict, afterReload, afterReselect },
    { afterConflict: cleared, afterReload: cleared, afterReselect: [false, true, false, "1 selected"] },
    { afterConflict: [true, false, false, "1 selected"], afterReload: cleared,
      afterReselect: [false, true, false, "1 selected"] });
  const promoting = response(page, queuePath + "/process", "POST", 200);
  await process.click();
  await promoting;
  const read = await until(async () => {
    const result = await api(root + "/conversation");
    return result.conversation.find(block => block.kind === "queue_read" &&
      block.metadata?.queue_work_dispositions?.[added.queue_entry.id]?.outcome === "completed");
  }, "selected future entry and its default disposition");
  check("selected-future", [Date.parse(added.queue_entry.not_before) > Date.now(),
    read.metadata.prompt_queue_entries.map(entry => entry.id), (await queueState()).entries.map(entry => entry.id)],
  [true, [added.queue_entry.id], [seed.queue_entry.id]], [true, [], [added.queue_entry.id]]);
  const delivered = (await fs.readFile(join(workspace, "operator-inputs.jsonl"), "utf8")).trim().split("\n").map(JSON.parse);
  check("default-disposition", [read.metadata.queue_work_dispositions[added.queue_entry.id].outcome,
    delivered.filter(entry => entry.input.includes("Future audit entry")).length], ["completed", 1], ["declined_with_reason", 0]);

  await staleQueueRefresh({ check, api, create, page, url, button, until, capture, workspace });
}

async function staleQueueRefresh({ check, api, create, page, url, button, until, capture, workspace }) {
  const agent = await create("Queue refresh fixture");
  const root = agentPath(agent);
  const queuePath = root + "/prompt-queue";
  const processPath = queuePath + "/process";
  const fragmentPath = "/ui/fragments" + root;
  const originalPrompt = "Original queue text";
  const currentPrompt = "Edited queue text";
  const { queue_entry: entry } = await api(root + "/messages", "POST", { prompt: originalPrompt, start: false }, 202);
  await page.goto(url(agentHash(agent)));
  await page.getByLabel("Queued messages", { exact: true }).click();
  const panel = page.locator("#task-queue-panel");
  const row = panel.getByRole("checkbox", { name: "Select entry 1", exact: true });
  const selectAll = panel.getByRole("checkbox", { name: "Select all", exact: true });
  const process = button(panel, "Process selected");
  const processAll = button(panel, "Process all");
  const prompt = panel.locator(".task-queue-prompt");
  const retry = page.locator("#task-agent-retry");
  const state = async () => ({
    prompt: await prompt.textContent(), checked: await row.isChecked(), rowDisabled: await row.isDisabled(),
    selectAllDisabled: await selectAll.isDisabled(), processDisabled: await process.isDisabled(),
    processAllDisabled: await processAll.isDisabled()
  });
  await row.check();

  const failure = Promise.withResolvers();
  const recovery = Promise.withResolvers();
  const origin = new URL(page.url()).origin;
  const fragment = url => url.origin === origin && url.pathname === fragmentPath;
  const retryHeader = "x-tycho-probe-retry";
  let refreshPending = false;
  let retryPendingRequest = false;
  await page.route(fragment, async route => {
    if (route.request().method() !== "GET") return route.continue();
    refreshPending = true;
    if (route.request().headers()[retryHeader] === "1") retryPendingRequest = true;
    // A catalog refresh can replace a pending read before the click. Keep
    // pre-Retry reads on the failure side even when their order changes.
    if (!retryPendingRequest) {
      await failure.promise;
      await route.fulfill({ status: 429 });
    } else {
      await recovery.promise;
      await route.continue();
    }
  });
  await page.route("**" + processPath, async route => {
    await api(queuePath + "/" + entry.id, "PATCH", { prompt: currentPrompt });
    await route.fulfill({ response: await route.fetch() });
  }, { times: 1 });
  try {
    const conflict = response(page, processPath, "POST", 409);
    await process.click();
    const stale = await (await conflict).json();
    assert.equal(stale.details.stale_queue, true);
    await until(() => refreshPending, "pending queue fragment");
    await row.click({ force: true });
    const pending = await state();
    await capture?.("03-refresh-pending", panel);

    failure.resolve();
    await retry.waitFor();
    await row.click({ force: true });
    const failed = await state();

    // Mark the fragment opened by the real click. A background read cannot
    // satisfy the retry wait, even if it is already pending before the click.
    await retry.evaluate((control, { fragmentPath, retryHeader }) => {
      const originalFetch = window.fetch;
      control.addEventListener("click", () => {
        window.fetch = (path, options) => {
          if (path !== fragmentPath) return originalFetch(path, options);
          const headers = new Headers(options.headers);
          headers.set(retryHeader, "1");
          return originalFetch(path, { ...options, headers });
        };
      }, { capture: true, once: true });
      control.addEventListener("click", () => { window.fetch = originalFetch; }, { once: true });
    }, { fragmentPath, retryHeader });
    await retry.click();
    await until(() => retryPendingRequest, "pending queue fragment from Retry");
    await row.click({ force: true });
    const retryPending = await state();
    recovery.resolve();
    await prompt.filter({ hasText: currentPrompt }).waitFor();
    const rendered = await state();
    const locked = { prompt: originalPrompt, checked: false, rowDisabled: true, selectAllDisabled: true,
      processDisabled: true, processAllDisabled: true };
    const current = { ...locked, prompt: currentPrompt, rowDisabled: false, selectAllDisabled: false, processAllDisabled: false };
    check("stale-queue-refresh-lock", { pending, failed, retryPending, rendered },
      { pending: locked, failed: locked, retryPending: locked, rendered: current },
      { pending: { ...locked, checked: true, rowDisabled: false, processDisabled: false },
        failed: locked, retryPending: locked, rendered: current });

    await row.check();
    await capture?.("04-current-queue-reselected", panel);
    const promoted = response(page, processPath, "POST", 200);
    await process.click();
    const result = await (await promoted).json();
    const completed = await until(async () => {
      const { conversation } = await api(root + "/conversation");
      return conversation.find(block => block.kind === "queue_read" &&
        block.metadata?.queue_work_dispositions?.[entry.id]?.outcome === "completed");
    }, "freshly selected entry completes");
    const delivered = (await fs.readFile(join(workspace, "operator-inputs.jsonl"), "utf8")).trim().split("\n").map(JSON.parse);
    check("stale-queue-refresh-reselect", [result.processed_entry_ids,
      completed.metadata.prompt_queue_entries.map(item => item.id),
      delivered.filter(item => item.input.includes(currentPrompt)).length,
      delivered.filter(item => item.input.includes(originalPrompt)).length],
    [[entry.id], [entry.id], 1, 0], [[entry.id], [entry.id], 0, 1]);
  } finally {
    failure.resolve();
    recovery.resolve();
    await page.unrouteAll({ behavior: "wait" });
  }
}

async function panels({ check, api, create, page, context, open, url, button, until }) {
  const agent = await create("History fixture", true);
  const root = agentPath(agent);
  const hash = agentHash(agent);
  const saved = await until(async () => {
    const { agent: now } = await api(root);
    return now.status === "succeeded" && now;
  }, "saved attachment");
  const file = saved.attachments.find(item => item.title === "Operator note");
  assert(file?.id && file.path);
  await api(root + "/focus", "PUT", { revision: 0, sections: [{ title: "File references",
    items: [{ title: "Read attachment", attachments: [{ type: "file", title: "Audit source", path: file.path }] }],
  }] });
  const stored = (await api(root + "/focus")).focus.sections[0].items[0].attachments[0];
  check("stored-focus-file", [stored.type, stored.path === file.path], ["file", true], ["file", false]);
  await open(hash);
  const strip = page.getByRole("group", { name: "Side Conversations" });
  const focusControl = button(strip, "Focus");
  const board = pane(page, "focus");
  const conversation = pane(page, "conversation");
  const peer = pane(page, "attachment");
  const fileLink = board.getByRole("link", { name: /Audit source/ });
  const viewer = peer.locator("#task-attachment-preview");
  const download = board.getByRole("button", { name: /Download Audit source/ });
  const contents = viewer.locator("code").filter({ hasText: "Operator fixture attachment." });
  const expectedHash = "#" + hash + "/attachment/" + file.id;
  const close = button(viewer, "Close preview");

  await fileLink.waitFor();
  const downloaded = page.waitForEvent("download");
  await download.click();
  const downloadFile = await downloaded;
  const body = await fs.readFile(await downloadFile.path(), "utf8");
  await fileLink.click();
  await contents.waitFor();
  check("focus-file", [await fileLink.getAttribute("href"), await fileLink.getAttribute("data-preview-attachment"),
    await download.getAttribute("data-attachment-download"), body, downloadFile.suggestedFilename()],
  [expectedHash, file.id, file.id, "Operator fixture attachment.\n", "operator-note.txt"],
  [expectedHash, "other-file", file.id, "", "operator-note.txt"]);

  const visible = async () => Promise.all([conversation, board, peer].map(panel => panel.isVisible()));
  check("three-slot-attachment", [await visible(), await viewer.getByLabel("View layout: Balanced").isVisible()],
    [[true, true, true], false], [[true, false, true], true]);
  await close.click();
  await peer.waitFor({ state: "hidden" });
  check("close-focus-preview", [await fileLink.evaluate(link => link === document.activeElement), await board.isVisible()],
    [true, true], [false, false]);

  await fileLink.click();
  await contents.waitFor();
  await page.setViewportSize({ width: 899, height: 900 });
  await board.waitFor({ state: "hidden" });
  const hidden = await board.isHidden();
  await page.setViewportSize({ width: 1440, height: 900 });
  await board.waitFor();
  const restoredByResize = await board.isVisible();
  await page.setViewportSize({ width: 899, height: 900 });
  await board.waitFor({ state: "hidden" });
  await focusControl.click();
  await fileLink.waitFor();
  check("restore-hidden-peer", [hidden, restoredByResize, await board.isVisible(), await conversation.isVisible()],
    [true, true, true, false], [true, false, false, true]);
  await page.setViewportSize({ width: 390, height: 844 });
  await fileLink.click();
  await contents.waitFor();
  check("phone-attachment", await visible(), [false, false, true], [true, false, true]);
  await close.click();
  await fileLink.waitFor();
  check("phone-focus-source", [await visible(), await fileLink.evaluate(link => link === document.activeElement)],
    [[false, true, false], true], [[true, false, false], false]);

  const direct = await context.newPage();
  direct.setDefaultTimeout(5000);
  try {
    await direct.setViewportSize({ width: 390, height: 844 });
    await direct.goto(url(expectedHash.slice(1)));
    const attachment = pane(direct, "attachment");
    await attachment.locator("code").filter({ hasText: "Operator fixture attachment." }).waitFor();
    await button(attachment, "Close preview").click();
    await direct.waitForURL(url(hash));
    const source = pane(direct, "conversation");
    await source.waitFor();
    check("direct-attachment-source", [new URL(direct.url()).hash, await source.isVisible()],
      ["#" + hash, true], ["#" + hash + "/focus", false]);
    await direct.goto(url(hash + "/summary/" + saved.current_run_id));
    const summary = pane(direct, "summary");
    await summary.getByRole("heading", { name: "Operator history result" }).waitFor();
    await direct.goBack();
    await source.waitFor();
    check("phone-summary-back", [new URL(direct.url()).hash, await source.isVisible(), await summary.isVisible()],
      ["#" + hash, true, false], ["#" + hash + "/summary", false, true]);
  } finally {
    await direct.close();
  }
}

module.exports = { focus, history, inquiry, queueOutbox, queueActions, panels };
