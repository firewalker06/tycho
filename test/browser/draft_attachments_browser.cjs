"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture, png } = require("../support/attachment_fixture.cjs");

const [target, source, screen] = process.argv.slice(2);
assert([4, 5].includes(process.argv.length), "Use --ruby RUBY_PATH or --binary BINARY_PATH, then optional desktop or phone");
const screens = { desktop: [1440, 900], phone: [390, 844] };
assert(screen === undefined || Object.hasOwn(screens, screen), "Unknown draft screen");
assert(["--ruby", "--binary"].includes(target) && source);
const database = "tycho-next-draft-attachments";
const bytes = Buffer.from([0, 128, 255, 3, 10, 13, 10]);
const upload = name => ({ name, mimeType: "application/octet-stream", buffer: bytes });
const composer = page => page.locator("#task-composer");
const box = page => composer(page).getByRole("textbox", { name: "Prompt", exact: true });
const file = (page, name) => page.locator("#task-upload-list").getByText(name, { exact: true });
const button = (page, name) => page.getByRole("button", { name, exact: true });
const warning = (page, count) => composer(page).getByText(new RegExp("Reload cleared " + count + " unsent"));
const list = page => composer(page).locator("#task-upload-list li span").allTextContents();
const draftUrl = (vm, key) => vm.base + "/ui#agent/" + key;

async function openDraft(vm, page, key) {
  await page.goto(draftUrl(vm, key));
  await page.locator("[data-agent-result]").waitFor();
  await box(page).waitFor();
}

async function select(page, ...names) {
  await composer(page).locator("input[type=file]").setInputFiles(names.map(upload));
  await file(page, names[0]).waitFor();
}

async function draftRecord(page, key, action = "read") {
  return page.evaluate(async ({ key, action, database }) => {
    const tab = sessionStorage.getItem("tycho-next.prompt-draft-tab");
    const draftKey = [tab, key];
    const db = await new Promise((resolve, reject) => {
      const request = indexedDB.open(database);
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });
    try {
      const record = await new Promise((resolve, reject) => {
        const tx = db.transaction("drafts", action === "evict" ? "readwrite" : "readonly");
        const store = tx.objectStore("drafts");
        const request = store.get(action === "manifest" ? [...draftKey, "manifest"] : draftKey);
        request.onsuccess = () => {
          if (action === "evict") store.delete(draftKey);
        };
        tx.oncomplete = () => resolve(request.result);
        tx.onabort = () => reject(tx.error);
      });
      if (action === "manifest") return record?.manifest || null;
      if (!record) return null;
      const files = await Promise.all(record.files.map(async file => file && {
        name: file.name, type: file.type, bytes: [...new Uint8Array(await file.arrayBuffer())],
      }));
      return { ...record, files };
    } finally { db.close(); }
  }, { key, action, database });
}

async function untilRecord(page, key, match) {
  for (let index = 0; index < 80; index++) {
    const record = await draftRecord(page, key);
    if (match(record)) return record;
    await delay(25);
  }
  assert.fail("Draft storage did not reach the expected state for " + key);
}

async function sendDraft(vm, page) {
  const key = await vm.create("Send a restored draft", { start: false });
  await openDraft(vm, page, key);
  await box(page).fill("Read these composer files.");
  await select(page, "draft.bin", "remove.bin");
  await page.reload();
  await file(page, "draft.bin").waitFor();
  assert.equal(await box(page).inputValue(), "Read these composer files.");
  assert.deepEqual(await list(page), ["draft.bin", "remove.bin"]);
  await button(page, "Remove remove.bin").click();
  await untilRecord(page, key, record => record?.files.length === 1);
  await page.reload();
  await file(page, "draft.bin").waitFor();
  assert.deepEqual(await list(page), ["draft.bin"]);
  const response = page.waitForResponse(reply => new URL(reply.url()).pathname === "/agents/" + key + "/messages");
  await button(page, "Send prompt").click();
  assert((await response).ok());
  const done = await vm.completed(key, 1, 0);
  assert.equal(done.run_count, 1);
  const received = JSON.parse(fs.readFileSync(path.join(vm.workspace, "fixture-composer-files.json"), "utf8"));
  assert.deepEqual(Object.keys(received), ["draft.bin"]);
  assert.deepEqual(received["draft.bin"].bytes, [...bytes]);
  await file(page, "draft.bin").waitFor({ state: "hidden" });
  assert.equal(await page.locator("#task-upload-status").boundingBox(), null);
  const attachment = done.attachments.find(item => item.title === "draft.bin");
  assert(attachment, "The sent file must be available from the result");
  const download = await vm.request(attachment.blob_path);
  assert(download.ok);
  assert.deepEqual(Buffer.from(await download.arrayBuffer()), bytes);
  await untilRecord(page, key, record => !record);
  await page.reload();
  await box(page).waitFor();
  assert.equal(await box(page).inputValue(), "");
  assert.deepEqual(await list(page), []);
}

async function sendImage(vm, page) {
  const key = await vm.create("Send one image", { start: false });
  await openDraft(vm, page, key);
  await box(page).fill("Read these composer files.");
  await composer(page).locator("input[type=file]").setInputFiles({ name: "image.png", mimeType: "image/png", buffer: png });
  await file(page, "image.png").waitFor();
  await button(page, "Send prompt").click();
  await file(page, "image.png").waitFor({ state: "hidden" });
  await vm.completed(key, 1, 0);
  for (const state of ["sent", "reloaded"]) {
    if (state === "reloaded") await page.reload();
    await box(page).waitFor();
    const message = page.locator("#task-conversation .task-message").filter({ hasText: "Read these composer files." });
    const image = message.getByText("image.png", { exact: true });
    await image.waitFor({ state: "attached" });
    const { conversation } = await vm.json("/agents/" + key + "/conversation");
    const sent = conversation.filter(block => block.role === "user" && block.content === "Read these composer files.");
    assert.equal(sent.length, 1);
    const attachments = sent[0].metadata.attachments;
    assert.deepEqual(attachments.map(item => item.title), ["image.png"]);
    assert.equal(await image.count(), 1);
    assert.equal(await image.getAttribute("data-preview-attachment"), attachments[0].id);
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
    assert.equal(await page.locator("#task-upload-status li").count(), 0);
    assert.equal(await page.locator("#task-upload-status").boundingBox(), null);
    if (process.env.COMPOSER_CAPTURES) {
      await page.screenshot({ path: path.join(process.env.COMPOSER_CAPTURES, page.viewportSize().width + "-image-" + state + ".png") });
    }
  }
}

async function isolation(vm, context, page) {
  const key = await vm.create("File-only draft", { start: false });
  await openDraft(vm, page, key);
  await select(page, "original.bin");
  await page.reload();
  await file(page, "original.bin").waitFor();
  assert.equal(await box(page).inputValue(), "");

  const second = await context.newPage();
  try {
    await openDraft(vm, second, key);
    assert.deepEqual(await list(second), []);
    await select(second, "second-tab.bin");
    await second.reload();
    await file(second, "second-tab.bin").waitFor();
    await page.reload();
    await file(page, "original.bin").waitFor();
    assert.deepEqual(await list(page), ["original.bin"]);
  } finally { await second.close(); }

  const copy = await Promise.all([page.waitForEvent("popup"),
    page.evaluate(() => { window.open(location.href); })]).then(([popup]) => popup);
  try {
    await box(copy).waitFor();
    assert.equal(await box(copy).inputValue(), "");
    assert.deepEqual(await list(copy), []);
    await select(copy, "copied-tab.bin");
    await copy.reload();
    await file(copy, "copied-tab.bin").waitFor();
    await page.reload();
    await file(page, "original.bin").waitFor();
    assert.deepEqual(await list(page), ["original.bin"]);
  } finally { await copy.close(); }

  assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);
  await button(page, "Remove original.bin").click();
  await untilRecord(page, key, record => !record);
  await page.reload();
  await box(page).waitFor();
  assert.deepEqual(await list(page), []);
}

async function retry(vm, page) {
  const key = await vm.create("File retry", { start: false });
  const agent = "/agents/" + key;
  const url = "**" + agent + "/messages";
  await openDraft(vm, page, key);
  await box(page).fill("Read these composer files.");
  await select(page, "retry.bin");
  await page.reload();
  await file(page, "retry.bin").waitFor();
  await page.route(url, route => route.fulfill({ status: 422, json: { error: "Fixture rejected the file." } }));
  await button(page, "Send prompt").click();
  await page.getByText("Fixture rejected the file.", { exact: true }).waitFor();
  await page.unroute(url);
  await page.reload();
  await file(page, "retry.bin").waitFor();

  const requests = [];
  await page.route("**" + agent + "/message-receipts/**", route => route.fulfill({ status: 404, json: {} }));
  await page.route(url, async route => {
    requests.push(route.request().postDataJSON());
    const response = await route.fetch();
    const body = await response.json();
    assert(response.ok() && body.accepted && body.replayed === (requests.length > 1), JSON.stringify(body));
    if (requests.length === 1) return route.abort("connectionreset");
    await route.fulfill({ response });
  });
  await button(page, "Send prompt").click();
  await button(page, "Retry action").waitFor();
  await box(page).fill("Keep this newer prompt.");
  // The outbox must retry with its own files even if draft storage is lost.
  await draftRecord(page, key, "evict");
  await page.reload();
  await warning(page, 1).waitFor();
  const uploadStatus = page.locator("#task-upload-status li").filter({ hasText: "retry.bin" });
  await uploadStatus.getByText("Saved only in this browser").waitFor();
  await button(page, "Retry action").click();
  await button(page, "Retry action").waitFor({ state: "hidden" });
  await uploadStatus.waitFor({ state: "detached" });
  await warning(page, 1).waitFor({ state: "hidden" });
  assert.equal(await box(page).inputValue(), "Keep this newer prompt.");
  assert.equal(requests.length, 2);
  assert.deepEqual(requests[1], requests[0]);
  assert.deepEqual(requests[1].attachments, [
    { filename: "retry.bin", mime_type: "application/octet-stream", content_base64: bytes.toString("base64") },
  ]);
  const done = await vm.completed(key, 1, 0);
  assert.equal(done.run_count, 1);
  assert.equal(done.attachments.filter(item => item.title === "retry.bin").length, 1);
  const received = JSON.parse(fs.readFileSync(path.join(vm.workspace, "fixture-composer-files.json"), "utf8"));
  assert.deepEqual(received["retry.bin"].bytes, [...bytes]);
  const { conversation } = await vm.json(agent + "/conversation");
  assert.equal(conversation.filter(block => block.role === "user" && block.content === "Read these composer files.").length, 1);
  await page.reload();
  await box(page).waitFor();
  assert.equal(await box(page).inputValue(), "Keep this newer prompt.");
  assert.deepEqual(await list(page), []);
  assert.equal(await warning(page, 1).count(), 0);
}

async function keepNewTextAfterAcceptedSend(vm, context) {
  const key = await vm.create("Keep new text after a send", { start: false });
  const route = "/agents/" + key + "/messages";
  const page = await context.newPage();
  const nextDraft = await context.newPage();
  const posts = [];
  let release;
  let confirm;
  const waitForReply = new Promise(resolve => { release = resolve; });
  const accepted = new Promise(resolve => { confirm = resolve; });
  try {
    await openDraft(vm, page, key);
    await box(page).fill("Please send this draft and attachment.");
    await select(page, "send-me.bin");
    await untilRecord(page, key, record => record?.files[0]?.name === "send-me.bin");
    const readSessionDraft = key => {
      const storageKey = window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key);
      return JSON.parse(sessionStorage.getItem(storageKey));
    };
    const revision = (await page.evaluate(readSessionDraft, key)).draft_files_revision;
    await page.route("**/agents/" + key + "/message-receipts/**", route => route.fulfill({ status: 404, json: {} }));
    await page.route("**" + route, async request => {
      posts.push(request.request().postDataJSON());
      const response = await request.fetch();
      confirm(await response.json());
      await waitForReply;
      await request.fulfill({ response });
    });
    await openDraft(vm, nextDraft, key);
    await select(nextDraft, "send-me.bin");
    await file(nextDraft, "send-me.bin").waitFor();
    await box(page).press("Control+Enter");
    assert((await accepted).accepted);
    const later = "Keep this next prompt in my composer.";
    await box(page).fill(later);
    release();
    await file(page, "send-me.bin").waitFor({ state: "hidden" });
    await untilRecord(page, key, record => !record);
    assert.equal(await page.locator("#task-upload-status").boundingBox(), null);
    await nextDraft.locator("#task-upload-list").getByText("Saved only in this browser").waitFor();
    assert.equal(await file(nextDraft, "send-me.bin").count(), 1);
    assert.equal(await nextDraft.locator("#task-upload-status").boundingBox(), null);
    assert.equal(await box(page).inputValue(), later);
    const saved = await page.evaluate(readSessionDraft, key);
    assert.equal(saved.file_count, 0);
    assert.equal(saved.draft_files_revision, revision);
    const edited = later + " This edit also stays.";
    await box(page).fill(edited);
    assert.equal((await page.evaluate(readSessionDraft, key)).draft_files_revision, revision);
    await page.reload();
    await box(page).waitFor();
    await page.waitForFunction(text => document.querySelector("#task-send-prompt")?.disabled === false &&
      document.querySelector("#task-turn-prompt")?.value === text, edited);
    assert.equal(await box(page).inputValue(), edited);
    assert.deepEqual(await list(page), []);
    assert.equal(await draftRecord(page, key, "manifest"), null);
    assert.equal(posts.length, 1);
    assert.equal(posts[0].attachments[0].content_base64, bytes.toString("base64"));
  } finally {
    release();
    await nextDraft.close();
    await page.close();
  }
}

async function queue(vm, page) {
  vm.write("hold-initial", "");
  const key = await vm.create("Queue a restored draft");
  try {
    await openDraft(vm, page, key);
    await button(page, "Queue").waitFor();
    await box(page).fill("Read these composer files.");
    await select(page, "queue.bin");
    await page.reload();
    await file(page, "queue.bin").waitFor();
    const response = page.waitForResponse(reply => new URL(reply.url()).pathname === "/agents/" + key + "/messages");
    await button(page, "Queue").click();
    const accepted = await response;
    assert.equal(accepted.status(), 202);
    assert.equal((await accepted.json()).queued, true);
    await file(page, "queue.bin").waitFor({ state: "hidden" });
    await page.locator("#task-upload-status").waitFor({ state: "hidden" });
    assert.equal(await page.locator("#task-upload-status li").count(), 0);
    const queued = (await vm.json("/agents/" + key + "/prompt-queue")).prompt_queue.entries;
    assert.deepEqual(queued[0].attachments.map(file => file.title), ["queue.bin"]);
    await untilRecord(page, key, record => !record);
    await page.reload();
    await box(page).waitFor();
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
  } finally { vm.write("release-initial", ""); }
  const done = await vm.completed(key, 2, 0);
  assert.equal(done.run_count, 2);
}

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH });
  try {
    for (const [width, height] of screen ? [screens[screen]] : Object.values(screens)) {
      const vm = await fixture(target, path.resolve(source));
      const context = await browser.newContext({ viewport: { width, height }, colorScheme: "dark",
        isMobile: width === 390, hasTouch: width === 390, serviceWorkers: "block" });
      try {
        await vm.start();
        await context.route("**/*", route => new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
        await context.addInitScript(token => {
          if (location.protocol === "http:") localStorage.setItem("hq.remote.token", token);
        }, vm.token);
        const page = await context.newPage();
        page.setDefaultTimeout(10000);
        const errors = [];
        page.on("pageerror", error => errors.push(error.message));
        await sendDraft(vm, page);
        await sendImage(vm, page);
        await isolation(vm, context, page);
        await keepNewTextAfterAcceptedSend(vm, context);
        await retry(vm, page);
        await queue(vm, page);
        assert.deepEqual(errors, []);
        console.log(JSON.stringify({ width, height, browser: "Chrome " + browser.version(),
          cases: ["sendDraft", "sendImage", "isolation", "keepNewTextAfterAcceptedSend", "retry", "queue"] }));
      } finally {
        await context.close();
        await vm.stop();
        await fs.promises.rm(vm.root, { recursive: true, force: true, maxRetries: 5 });
      }
    }
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
