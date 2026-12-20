"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/review_fixture.cjs");

const [target, source] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && source);
const task = "Inspect the staged review and files.";
const nextDraft = "Keep this newer composer draft.";
const result = "Read the staged review context and both files.";
const files = {
  "review-note.txt": [...Buffer.from("Private review evidence.\n")],
  "review-packet.bin": [0, 17, 128, 255],
};
const marker = "fixture_one";

async function openBrowserContext(browser, vm, width) {
  const context = await browser.newContext({
    viewport: { width, height: 900 }, deviceScaleFactor: 1,
    isMobile: width < 400, hasTouch: width < 400, serviceWorkers: "block", reducedMotion: "reduce",
  });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
  await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
  return context;
}

function verifyConversation(conversation, expected, attachmentIDs) {
  const messages = conversation.conversation.filter(block => block.role === "user" && block.content.startsWith(task));
  assert.equal(messages.length, 1);
  const message = messages[0];
  assert.equal(message.content, expected);
  assert.deepEqual(Object.fromEntries(message.metadata.attachments.map(item => [item.title, item.id])), attachmentIDs);
}

async function trial(browser, width) {
  const vm = await fixture(target, path.resolve(source));
  const contexts = [];
  try {
    await vm.start();
    const key = await vm.create("Composer Review fixture", true);
    const api = "/agents/" + key;
    const address = vm.origin + "/ui#agent/" + key;
    await vm.completed(key);
    const pr = (await vm.json(api + "/pull-requests")).pull_requests[0].id;
    await vm.json(api + "/pull-requests/" + pr + "/refresh", 200, { method: "POST", data: {} });
    await vm.json(api + "/focus", 200, { method: "PUT", data: {
      revision: 0, sections: [{ title: "Private review", items: [{ title: "Check first.rb" }] }],
    }});

    const context = await openBrowserContext(browser, vm, width);
    contexts.push(context);
    const page = await context.newPage();
    page.setDefaultTimeout(16000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const button = name => page.getByRole("button", { name, exact: true });
    const pane = kind => page.locator('[data-agent-pane="' + kind + '"]');
    const toggle = kind => page.locator('[data-panel-toggle="' + kind + '"]');
    const desktop = width >= 900;
    const sourcePane = desktop ? "summary" : "focus";
    const review = pane("review").locator("#agent-review");
    const composer = page.locator("#task-composer");
    const input = composer.getByRole("textbox", { name: "Prompt", exact: true });
    await page.goto(address);
    await toggle(sourcePane).waitFor();
    if (!await pane(sourcePane).isVisible()) await toggle(sourcePane).click();
    await pane(sourcePane).waitFor();
    const origin = page.url();

    const writes = [];
    const isSubmission = request => request.method() === "POST" && new URL(request.url()).pathname === api + "/messages";
    page.on("request", request => { if (isSubmission(request)) writes.push(request.postDataJSON()); });

    const reviewRequestStart = vm.requests.length;
    await toggle("review").click();
    await review.locator("[data-review-queue]").waitFor();
    assert.equal(page.url(), origin);
    const change = review.locator("[data-review-row]").filter({ hasText: marker });
    await change.locator("[data-review-line]").click();
    const stage = page.waitForResponse(response => response.url().endsWith("/draft-context"));
    await review.getByRole("button", { name: "Add code to Tycho Conversation", exact: true }).click();
    const stageReply = await stage;
    assert.equal(stageReply.status(), 200);
    const staged = (await stageReply.json()).context;
    assert.equal(staged.label, "first.rb:2");
    const json = staged.text.split("\n")[1];
    const item = JSON.parse(json);
    assert.equal(item.identity.head_sha, vm.headOne);
    assert.equal(item.lines.length, 1);
    assert.equal(item.lines[0].content.trim(), marker);
    assert.equal(item.lines[0].new_number, 2);

    await review.getByRole("link", { name: "Open draft", exact: true }).click();
    const reference = composer.getByText("Pull request context · first.rb:2", { exact: true });
    await reference.waitFor();
    assert.equal(page.url(), address);
    assert.equal(await pane("review").isVisible(), false);
    await pane("conversation").waitFor();
    await page.waitForFunction(() => document.activeElement?.id === "task-turn-prompt");
    assert.equal(writes.length, 0);

    // The private context is a draft until the user sends it. Reload before adding files.
    await page.reload();
    await reference.waitFor();
    await reference.click();
    await composer.getByText(staged.text, { exact: false }).waitFor();
    await reference.click();

    const openEditor = button(desktop ? "Expand editor to panel height" : "Open full-screen editor");
    await openEditor.click();
    const expanded = desktop ? page.locator("#task-composer-slot[data-expanded]") :
      page.getByRole("dialog", { name: "Full-screen editor", exact: true });
    await expanded.waitFor();
    assert(await expanded.getByRole("textbox", { name: "Prompt", exact: true }).evaluate(field => {
      const box = field.getBoundingClientRect();
      const send = field.form.querySelector("button[type=submit]").getBoundingClientRect();
      return box.height > 200 && send.bottom <= window.innerHeight;
    }));
    await input.fill(task);

    const [chooser] = await Promise.all([page.waitForEvent("filechooser"), button("Upload file").click()]);
    await chooser.setFiles({ name: "review-note.txt", mimeType: "text/plain", buffer: Buffer.from(files["review-note.txt"]) });
    await composer.getByText("review-note.txt", { exact: true }).waitFor();
    const dropped = await input.evaluate((field, bytes) => {
      const transfer = new DataTransfer();
      transfer.items.add(new File([Uint8Array.from(bytes)], "review-packet.bin", { type: "application/octet-stream" }));
      return !field.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: transfer }));
    }, files["review-packet.bin"]);
    assert(dropped);
    await composer.getByText("review-packet.bin", { exact: true }).waitFor();

    const sent = page.waitForResponse(response => isSubmission(response.request()));
    const started = page.waitForRequest(isSubmission);
    let resume;
    const gate = new Promise(resolve => { resume = resolve; });
    await page.route("**" + api + "/messages", async route => { await gate; await route.continue(); });
    await button("Send prompt").click();
    try {
      await started;
      await expanded.waitFor({ state: "hidden" });
      await input.fill(nextDraft);
    } finally { resume(); }
    const reply = await sent;
    assert.equal(reply.status(), 200);
    const receipt = await reply.json();
    assert(receipt.accepted && receipt.run_id);
    const accepted = await vm.completed(key, 2);
    assert.equal(accepted.summary, result);
    assert.equal(accepted.run_count, 2);
    assert.equal(writes.length, 1);
    const expected = task + "\n\n" + staged.text;
    assert.equal(writes[0].prompt, expected);
    assert.deepEqual(writes[0].attachments.map(file => file.filename).sort(), Object.keys(files).sort());

    const worker = JSON.parse(fs.readFileSync(path.join(vm.workspace, "review-composer-input.json"), "utf8"));
    assert.equal(worker.context, json);
    assert.deepEqual(Object.keys(worker.files).sort(), Object.keys(files).sort());
    for (const [name, bytes] of Object.entries(files)) {
      const file = worker.files[name];
      assert(path.isAbsolute(file.path));
      assert(fs.realpathSync(file.path).startsWith(fs.realpathSync(vm.state) + path.sep));
      assert.deepEqual(file.bytes, bytes);
      await composer.getByText(name, { exact: true }).waitFor({ state: "hidden" });
    }
    await reference.waitFor({ state: "hidden" });
    assert.equal(await input.inputValue(), nextDraft);
    const ids = Object.fromEntries(receipt.attachments.map(item => [item.title, item.id]));
    assert.deepEqual(Object.keys(ids).sort(), Object.keys(files).sort());
    verifyConversation(await vm.json(api + "/conversation"), expected, ids);

    await context.close();
    await vm.stop();
    await vm.start();
    const reopened = await openBrowserContext(browser, vm, width);
    contexts.push(reopened);
    const after = await reopened.newPage();
    after.on("pageerror", error => errors.push(error.message));
    await after.goto(address);
    const userBlock = after.locator(".task-message").filter({ hasText: task });
    await userBlock.waitFor();
    assert.match(await userBlock.innerText(), /fixture_one/);
    for (const [name, bytes] of Object.entries(files)) {
      const file = userBlock.getByText(name, { exact: true });
      await file.waitFor();
      assert.equal(await file.count(), 1);
      const blob = await vm.request("/attachments/" + ids[name] + "/blob");
      assert.equal(blob.status, 200);
      assert.deepEqual([...new Uint8Array(await blob.arrayBuffer())], bytes);
    }
    verifyConversation(await vm.json(api + "/conversation"), expected, ids);
    const afterRun = (await vm.json(api)).agent;
    assert.equal(afterRun.current_run_id, receipt.run_id);
    assert.equal(afterRun.summary, result);
    assert.equal(afterRun.run_count, 2);
    const summary = after.locator('[data-agent-pane="summary"]');
    if (!await summary.isVisible()) await after.locator('[data-panel-toggle="summary"]').click();
    await summary.getByText(result, { exact: true }).filter({ visible: true }).first().waitFor();
    const afterReceipt = await vm.json(api + "/message-receipts/" + receipt.client_request_id);
    assert.equal(afterReceipt.run_id, receipt.run_id);
    assert.deepEqual(afterReceipt.attachments.map(item => item.id).sort(), Object.values(ids).sort());
    assert.deepEqual(vm.posts, []);
    assert(!vm.requests.slice(reviewRequestStart).some(request => request.method === "POST"));
    assert.deepEqual(vm.bad, []);
    assert.deepEqual(errors, []);
    return { target, width, reviewSource: sourcePane, reviewedLine: staged.label, reviewedContent: marker,
      sends: writes.length, runCount: afterRun.run_count, files, draftRestored: true,
      newerDraftPreserved: true, restarted: true, providerPosts: vm.posts.length };
  } catch (error) {
    console.error(vm.diagnostics());
    throw error;
  } finally {
    await Promise.all(contexts.map(context => context.close()));
    await vm.dispose();
  }
}

(async () => {
  const browser = await chromium.launch(process.env.CHROME_PATH ?
    { executablePath: process.env.CHROME_PATH } : { channel: "chrome" });
  try {
    for (const width of [1440, 390]) console.log(JSON.stringify(await trial(browser, width)));
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
