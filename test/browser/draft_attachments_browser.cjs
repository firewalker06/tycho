"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/attachment_fixture.cjs");

const [target, source, screen] = process.argv.slice(2);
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

async function draftRecord(page, key, action = "read", owner) {
  return page.evaluate(async ({ key, action, database, owner }) => {
    const tab = owner || sessionStorage.getItem("tycho-next.prompt-draft-tab");
    const draftKey = [tab, key];
    const db = await new Promise((resolve, reject) => {
      const request = indexedDB.open(database);
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });
    try {
      const record = await new Promise((resolve, reject) => {
        const tx = db.transaction("drafts", ["read", "manifest"].includes(action) ? "readonly" : "readwrite");
        const store = tx.objectStore("drafts");
        const request = store.get(action === "manifest" ? [...draftKey, "manifest"] : draftKey);
        request.onsuccess = () => {
          const record = request.result;
          if (action === "expire") store.put({ ...record, expiresAt: Date.now() }, draftKey);
          if (action === "partial") store.put({ ...record, files: [null, record.files[1]] }, draftKey);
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
  }, { key, action, database, owner });
}

async function untilRecord(page, key, match) {
  for (let index = 0; index < 80; index++) {
    const record = await draftRecord(page, key);
    if (match(record)) return record;
    await delay(25);
  }
  assert.fail("Draft storage did not reach the expected state for " + key);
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

async function delayedRestore(vm, page) {
  const key = await vm.create("Delayed file read", { start: false });
  const other = await vm.create("Separate agent draft", { start: false });
  await openDraft(vm, page, key);
  await box(page).fill("Original text.");
  await select(page, "slow.bin");
  const initial = await untilRecord(page, key, record => record?.files.length === 1);
  await openDraft(vm, page, other);
  const hour = 60 * 60 * 1000;
  await page.clock.setFixedTime(initial.expiresAt - 24 * hour + 1000);
  await box(page).fill("Other agent text.");
  await select(page, "other.bin");

  await page.addInitScript(database => {
    if (location.protocol !== "http:" || !sessionStorage.getItem("hold-draft-read")) return;
    const original = IDBDatabase.prototype.transaction;
    const get = IDBObjectStore.prototype.get;
    const fileReads = new WeakSet();
    IDBObjectStore.prototype.get = function (key) {
      if (this.transaction.db.name === database && key?.length === 2) fileReads.add(this.transaction);
      return get.call(this, key);
    };
    const complete = Object.getOwnPropertyDescriptor(IDBTransaction.prototype, "oncomplete").set;
    let release;
    const hold = new Promise(resolve => { release = resolve; });
    window.releaseDraftRead = release;
    IDBDatabase.prototype.transaction = function (...args) {
      const transaction = original.apply(this, args);
      if (this.name === database && args[1] === "readonly") {
        Object.defineProperty(transaction, "oncomplete", { set(callback) {
          complete.call(transaction, event => {
            if (!fileReads.has(transaction)) return callback.call(transaction, event);
            window.draftReadHeld = true;
            void hold.then(() => callback.call(transaction, event));
          });
        } });
      }
      return transaction;
    };
  }, database);

  await openDraft(vm, page, key);
  await page.evaluate(() => sessionStorage.setItem("hold-draft-read", "1"));
  const editedAt = initial.expiresAt - 250;
  await page.clock.setFixedTime(editedAt);
  await page.reload();
  await page.waitForFunction(() => window.draftReadHeld);
  await box(page).fill("Edited while the file was loading.");
  await page.evaluate(hash => { location.hash = hash; }, "#agent/" + other);
  await page.locator('[data-agent-result][data-title="Separate agent draft"]').waitFor();
  await page.clock.setFixedTime(initial.expiresAt + 250);
  await page.evaluate(() => {
    window.releaseDraftRead();
    sessionStorage.removeItem("hold-draft-read");
  });
  await file(page, "other.bin").waitFor();
  assert.deepEqual(await list(page), ["other.bin"]);
  assert.equal(await box(page).inputValue(), "Other agent text.");
  const revisedExpiry = editedAt + 24 * hour;
  const touched = await untilRecord(page, key, record => record?.expiresAt === revisedExpiry);
  assert.deepEqual(touched.files, initial.files);
  const saved = await page.evaluate(key => JSON.parse(sessionStorage.getItem(
    window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key)
  )), key);
  assert.equal(saved.draft_files_expiry, revisedExpiry);
  // Older clients can leave the original deadline in the session manifest.
  await page.evaluate(({ key, expiry }) => {
    const metadataKey = window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key);
    const metadata = JSON.parse(sessionStorage.getItem(metadataKey));
    sessionStorage.setItem(metadataKey, JSON.stringify({ ...metadata, draft_files_expiry: expiry }));
  }, { key, expiry: initial.expiresAt });
  await page.clock.setFixedTime(initial.expiresAt + hour);
  await page.reload();
  await openDraft(vm, page, key);
  await file(page, "slow.bin").waitFor();
  assert.deepEqual(await list(page), ["slow.bin"]);
  assert.equal(await box(page).inputValue(), "Edited while the file was loading.");

  await page.evaluate(() => sessionStorage.setItem("hold-draft-read", "1"));
  await page.reload();
  await page.waitForFunction(() => window.draftReadHeld);
  await button(page, "Discard draft").click();
  const confirmation = page.getByRole("dialog", { name: "Discard draft?" });
  await confirmation.getByRole("button", { name: "Cancel" }).click();
  await button(page, "Discard draft").click();
  await confirmation.getByRole("button", { name: "Discard draft" }).click();
  await page.evaluate(() => {
    window.releaseDraftRead();
    sessionStorage.removeItem("hold-draft-read");
  });
  await untilRecord(page, key, record => !record);
  assert.equal(await box(page).inputValue(), "");
  assert.deepEqual(await list(page), []);
  await page.reload();
  await box(page).waitFor();
  assert.equal(await box(page).inputValue(), "");
  assert.deepEqual(await list(page), []);

  await select(page, "expired-before-edit.bin");
  const expiring = await untilRecord(page, key, record => record?.files.length === 1);
  await page.evaluate(() => sessionStorage.setItem("hold-draft-read", "1"));
  await page.clock.setFixedTime(expiring.expiresAt - 250);
  await page.reload();
  await page.waitForFunction(() => window.draftReadHeld);
  await page.clock.setFixedTime(expiring.expiresAt + 250);
  await box(page).fill("This edit happened after expiry.");
  await page.evaluate(() => {
    window.releaseDraftRead();
    sessionStorage.removeItem("hold-draft-read");
  });
  await warning(page, 1).waitFor();
  assert.deepEqual(await list(page), []);
  await page.reload();
  await warning(page, 1).waitFor();
  assert.equal(await box(page).inputValue(), "This edit happened after expiry.");
  assert.equal(await draftRecord(page, key), null);
  await page.clock.setFixedTime(Date.now());
}

async function storageFailures(vm, page) {
  const key = await vm.create("Storage failures", { start: false });
  await openDraft(vm, page, key);
  await box(page).fill("Text kept through storage failures.");
  const beforeStaging = await page.evaluate(() => Date.now());
  await select(page, "absent.bin", "available.bin");
  const initial = await untilRecord(page, key, record => record?.files.length === 2);
  const lifetime = 24 * 60 * 60 * 1000;
  assert(initial.expiresAt >= beforeStaging + lifetime && initial.expiresAt <= await page.evaluate(() => Date.now()) + lifetime);
  await page.reload();
  await file(page, "available.bin").waitFor();
  const removers = composer(page).getByRole("button", { name: /^Remove .*\.bin$/ });
  assert.equal(await removers.count(), 2);
  assert(await removers.evaluateAll(controls => controls.every(control => {
    const bounds = control.getBoundingClientRect();
    const dock = control.closest("#task-agent-dock").getBoundingClientRect();
    return bounds.top >= dock.top - 1 && bounds.bottom <= Math.min(dock.bottom, innerHeight) + 1;
  })), "Both restored file controls must fit in the dock and viewport");
  await page.clock.setFixedTime(Date.now() + 60 * 60 * 1000);
  await box(page).fill("Activity extends expiry.");
  await untilRecord(page, key, record => record?.expiresAt > initial.expiresAt + 59 * 60 * 1000);

  await draftRecord(page, key, "partial");
  await page.reload();
  await warning(page, 1).waitFor();
  assert.deepEqual(await list(page), ["available.bin"]);
  assert.equal(await box(page).inputValue(), "Activity extends expiry.");
  await select(page, "replacement.bin");
  await warning(page, 1).waitFor({ state: "hidden" });
  await untilRecord(page, key, record => record?.files[0]?.name === "replacement.bin");
  await draftRecord(page, key, "evict");
  await page.reload();
  await warning(page, 2).waitFor();
  assert.deepEqual(await list(page), []);
  assert.equal(await box(page).inputValue(), "Activity extends expiry.");

  await select(page, "expiry.bin");
  await untilRecord(page, key, record => record?.files[0]?.name === "expiry.bin");
  await draftRecord(page, key, "expire");
  await page.goto(vm.base + "/ui#projects");
  await page.reload();
  await untilRecord(page, key, record => !record);
  await openDraft(vm, page, key);
  await warning(page, 2).waitFor();
  assert.deepEqual(await list(page), []);
  assert.equal(await box(page).inputValue(), "Activity extends expiry.");

  await page.addInitScript(database => {
    const fault = location.protocol === "http:" && sessionStorage.getItem("draft-storage-fault");
    if (fault === "quota") {
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (...args) {
        if (this.transaction.db.name === database) throw new DOMException("Full", "QuotaExceededError");
        return put.apply(this, args);
      };
    }
    if (fault === "denied") {
      const open = IDBFactory.prototype.open;
      IDBFactory.prototype.open = function (...args) {
        if (args[0] === database) throw new DOMException("Unavailable", "SecurityError");
        return open.apply(this, args);
      };
    }
  }, database);

  for (const [fault, name] of [["quota", "quota.bin"], ["denied", "denied.bin"]]) {
    await page.evaluate(fault => sessionStorage.setItem("draft-storage-fault", fault), fault);
    await page.reload();
    await warning(page, 2).waitFor();
    await select(page, name);
    await composer(page).getByText("The browser could not save all files for reload. Keep this page open to send them.").waitFor();
    assert.deepEqual(await list(page), [name]);
    await page.reload();
    await warning(page, 2).waitFor();
    assert.deepEqual(await list(page), []);
    assert.equal(await box(page).inputValue(), "Activity extends expiry.");
  }
  await page.evaluate(() => sessionStorage.removeItem("draft-storage-fault"));
  await page.reload();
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
  await uploadStatus.getByText("Saved on the host").waitFor();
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

async function uploadStorage(vm, page, width, height) {
  const key = await vm.create("Upload storage", { start: false });
  const url = "**/agents/" + key + "/messages";
  const filenames = ["report.bin", "notes.bin"];
  const browserOnly = page.getByText("Saved only in this browser", { exact: true });
  const onHost = page.getByText("Saved on the host", { exact: true });
  const capture = async state => {
    if (process.env.UPLOAD_SCREENSHOTS) {
      await page.screenshot({ path: path.join(process.env.UPLOAD_SCREENSHOTS, width + "x" + height + "-" + state + ".png") });
    }
  };
  await openDraft(vm, page, key);
  await box(page).fill("Read these composer files.");
  await select(page, ...filenames);
  await page.route(url, route => route.abort("internetdisconnected"));
  await button(page, "Send prompt").click();
  await button(page, "Retry action").waitFor();
  await page.reload();
  await button(page, "Retry action").waitFor();
  await browserOnly.nth(1).waitFor();
  assert.equal(await browserOnly.count(), 2);
  assert.equal(await onHost.count(), 0);
  await capture("offline");
  await page.unroute(url);
  const gate = Promise.withResolvers();
  const responseReady = Promise.withResolvers();
  await page.route("**/agents/" + key + "/message-receipts/**", route => route.fulfill({ status: 404, json: {} }));
  await page.route(url, async route => {
    const response = await route.fetch().catch(error => {
      responseReady.reject(error);
      throw error;
    });
    responseReady.resolve(response);
    await gate.promise;
    await route.fulfill({ response });
  });
  await button(page, "Retry action").click();
  try {
    assert((await responseReady.promise).ok());
    assert.equal(await browserOnly.count(), 2);
    assert.equal(await onHost.count(), 0);
    await capture("awaiting");
  } finally {
    gate.resolve();
  }
  await onHost.nth(1).waitFor();
  await browserOnly.first().waitFor({ state: "hidden" });
  await capture("confirmed");
  await page.reload();
  await onHost.nth(1).waitFor();
  assert.equal(await onHost.count(), 2);
  const done = await vm.completed(key, 1, 0);
  assert.equal(done.run_count, 1);
  for (const name of filenames) assert.equal(done.attachments.filter(item => item.title === name).length, 1);
}

async function quotaReplacement(vm, page) {
  const key = await vm.create("Quota during replacement", { start: false });
  await openDraft(vm, page, key);
  await box(page).fill("Keep the available files.");
  await select(page, "first.bin", "second.bin");
  await untilRecord(page, key, record => record?.files.length === 2);
  await page.evaluate(database => {
    const put = IDBObjectStore.prototype.put;
    IDBObjectStore.prototype.put = function (record, ...args) {
      if (this.transaction.db.name === database && record.files?.length === 3) {
        window.quotaRejected = true;
        throw new DOMException("Full", "QuotaExceededError");
      }
      return put.call(this, record, ...args);
    };
  }, database);
  await select(page, "third.bin");
  await page.waitForFunction(() => window.quotaRejected);
  await page.reload();
  await warning(page, 1).waitFor();
  assert.equal(await box(page).inputValue(), "Keep the available files.");
  assert.deepEqual(await list(page), ["first.bin", "second.bin"]);

  // Even if the write for a removal fails, its ID is gone from the manifest.
  await page.evaluate(database => {
    const put = IDBObjectStore.prototype.put;
    IDBObjectStore.prototype.put = function (...args) {
      if (this.transaction.db.name === database) throw new DOMException("Full", "QuotaExceededError");
      return put.apply(this, args);
    };
  }, database);
  await button(page, "Remove first.bin").click();
  await page.reload();
  await warning(page, 1).waitFor();
  assert.deepEqual(await list(page), ["second.bin"]);
}

async function quotaDeadline(vm, page) {
  const key = await vm.create("Quota activity deadline", { start: false });
  const hours = 60 * 60 * 1000;
  const now = Date.now();
  await page.clock.setFixedTime(now);
  await openDraft(vm, page, key);
  await box(page).fill("Keep the original file through the new deadline.");
  await select(page, "retained.bin");
  await untilRecord(page, key, record => record?.expiresAt === now + 24 * hours);
  await page.clock.setFixedTime(now + 23 * hours);
  await injectQuota(page);
  await select(page, "quota.bin");
  await page.waitForFunction(() => window.quotaRejections === 1);
  const retained = await untilRecord(page, key, record => record?.expiresAt === now + 47 * hours);
  assert.deepEqual(retained.files, [{ name: "retained.bin", type: "application/octet-stream", bytes: [...bytes] }]);
  await page.clock.setFixedTime(now + 25 * hours);
  await page.reload();
  await warning(page, 1).waitFor();
  assert.equal(await box(page).inputValue(), "Keep the original file through the new deadline.");
  assert.deepEqual(await list(page), ["retained.bin"]);
  assert.deepEqual((await draftRecord(page, key)).files, retained.files);
  await page.clock.setFixedTime(Date.now());
}

async function injectQuota(page) {
  await page.evaluate(database => {
    const put = IDBObjectStore.prototype.put;
    IDBObjectStore.prototype.put = function (record, ...args) {
      if (this.transaction.db.name === database && record.files?.some(file => file.name === "quota.bin")) {
        window.quotaRejections = (window.quotaRejections || 0) + 1;
        throw new DOMException("Full", "QuotaExceededError");
      }
      return put.call(this, record, ...args);
    };
  }, database);
}

async function quotaRemoval(vm, page) {
  const key = await vm.create("Quota removal from saved files", { start: false });
  await openDraft(vm, page, key);
  await select(page, "remove.bin", "retain.bin");
  await untilRecord(page, key, record => record?.files.length === 2);
  await injectQuota(page);
  await select(page, "quota.bin");
  await page.waitForFunction(() => window.quotaRejections === 1);
  await button(page, "Remove remove.bin").click();
  await page.waitForFunction(() => window.quotaRejections === 2);
  const saved = await untilRecord(page, key, record => record?.files.length === 1);
  assert.deepEqual(saved.files, [{ name: "retain.bin", type: "application/octet-stream", bytes: [...bytes] }]);
  await page.reload();
  await warning(page, 1).waitFor();
  assert.deepEqual(await list(page), ["retain.bin"]);
  assert.deepEqual((await draftRecord(page, key)).files, saved.files);
}

async function previewExpiry(vm, page) {
  const key = await vm.create("Saved attachment and an unsent draft");
  const done = await vm.completed(key);
  const other = await vm.create("Another agent", { start: false });
  const prompt = "Keep this text after expiry in a saved attachment.";
  await openDraft(vm, page, key);
  await box(page).fill(prompt);
  await select(page, "expiring.bin");
  const original = await untilRecord(page, key, record => record?.files.length === 1);
  await openDraft(vm, page, other);
  await page.clock.setFixedTime(original.expiresAt + 60 * 60 * 1000);
  await page.goto(draftUrl(vm, key) + "/attachment/" + done.attachments[0].id);
  await untilRecord(page, key, record => !record);
  const saved = await page.evaluate(key => JSON.parse(sessionStorage.getItem(window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key))), key);
  assert.equal(saved.text, prompt);
  assert.deepEqual(saved.draft_file_ids, []);
  await openDraft(vm, page, key);
  await warning(page, 1).waitFor();
  assert.equal(await box(page).inputValue(), prompt);
  await page.clock.setFixedTime(Date.now());
}

async function holdOutboxReads(page) {
  await page.evaluate(() => sessionStorage.setItem("fixture-hold-outbox", "1"));
  await page.addInitScript(() => {
    if (location.protocol !== "http:" || !sessionStorage.getItem("fixture-hold-outbox")) return;
    const transaction = IDBDatabase.prototype.transaction;
    const complete = Object.getOwnPropertyDescriptor(IDBTransaction.prototype, "oncomplete").set;
    const hold = new Promise(resolve => { window.releaseHeldOutbox = resolve; });
    IDBDatabase.prototype.transaction = function (...args) {
      const tx = transaction.apply(this, args);
      if (this.name === "tycho-next-attachment-outbox" && args[1] === "readonly") {
        Object.defineProperty(tx, "oncomplete", { set(callback) {
          complete.call(tx, event => {
            window.outboxReadHeld = true;
            void hold.then(() => callback.call(tx, event));
          });
        } });
      }
      return tx;
    };
  });
}

async function stalledOutbox(vm, page) {
  const key = await vm.create("Stalled outbox read", { start: false });
  const route = "**/agents/" + key + "/messages";
  const send = button(page, "Send prompt");
  const retryButton = button(page, "Retry action");
  const picker = button(page, "Upload file");
  await openDraft(vm, page, key);
  await box(page).fill("Read these composer files.");
  await holdOutboxReads(page);
  await page.reload();
  await page.waitForFunction(() => window.outboxReadHeld);
  await page.waitForFunction(() => !document.querySelector("#task-send-prompt").disabled, undefined, { timeout: 3000 });
  assert(!(await picker.isDisabled()));
  assert.equal(await box(page).inputValue(), "Read these composer files.");

  let first;
  await page.route(route, request => {
    assert.equal(first, undefined);
    first = request.request().postDataJSON();
    return request.abort("connectionreset");
  });
  await send.click();
  await retryButton.waitFor();
  assert(first?.client_request_id);
  await page.reload();
  await page.waitForFunction(() => window.outboxReadHeld);
  await delay(2500);
  assert(await send.isDisabled() && await picker.isDisabled());
  assert(await retryButton.isVisible());
  await page.evaluate(() => document.querySelector("#task-composer").requestSubmit());
  await page.unroute(route);
  await page.evaluate(() => window.releaseHeldOutbox());
  const accepted = page.waitForResponse(response => response.url().endsWith("/agents/" + key + "/messages"));
  await retryButton.click();
  const result = await accepted;
  assert.equal(result.status(), 200);
  assert.deepEqual(result.request().postDataJSON(), first);
  const done = await vm.completed(key, 1, 0);
  assert.equal(done.run_count, 1);
}

async function restoreUnsentWithOutboxFault(vm, context, fault) {
  const key = await vm.create("Recover an unsent attachment", { start: false });
  const page = await context.newPage();
  const prompt = "Keep this unsent draft and file.";
  let posts = 0;
  page.on("request", request => {
    if (request.method() === "POST" && new URL(request.url()).pathname === "/agents/" + key + "/messages") posts++;
  });
  try {
    await openDraft(vm, page, key);
    if (fault === "full-session") await fillWebStorage(page, ["sessionStorage"]);
    await box(page).fill(prompt);
    await select(page, "unsent.bin");
    const original = await untilRecord(page, key, record => record?.files.length === 1);
    const delayLookup = fault === "stalled-lookup";
    if (delayLookup) {
      // A draft from before the durable record was introduced needs a receipt check.
      await page.evaluate(async ({ key, setId }) => {
        const drafts = window.TnextDraftAttachments;
        await drafts.takeUnsubmitted(key, await drafts.tab(), setId);
      }, { key, setId: original.setId });
    }
    await page.addInitScript(delayLookup => {
      if (location.protocol !== "http:") return;
      const outbox = "tycho-next-attachment-outbox";
      if (!delayLookup) {
        const open = IDBFactory.prototype.open;
        IDBFactory.prototype.open = function (name, ...args) {
          if (name === outbox) throw new DOMException("Outbox unavailable", "SecurityError");
          return open.call(this, name, ...args);
        };
        return;
      }

      const openCursor = IDBObjectStore.prototype.openCursor;
      const complete = Object.getOwnPropertyDescriptor(IDBTransaction.prototype, "oncomplete").set;
      IDBObjectStore.prototype.openCursor = function (...args) {
        const tx = this.transaction;
        if (tx.db.name === outbox) Object.defineProperty(tx, "oncomplete", { set(callback) {
          complete.call(tx, event => { window.releaseDraftLookup = () => callback.call(tx, event); });
        } });
        return openCursor.apply(this, args);
      };
    }, delayLookup);
    if (fault === "unsaved-send") {
      await page.reload();
      await page.locator("#task-upload-list").getByText("unsent.bin", { exact: true }).waitFor();
      await fillWebStorage(page, ["localStorage"]);
      await button(page, "Send prompt").click();
      await page.locator("#task-action-error").getByText("The browser could not save the submission.", { exact: false }).waitFor();
      assert(!(await button(page, "Retry action").isVisible()));
    }
    await page.reload();
    if (delayLookup) {
      await warning(page, 1).waitFor();
      await page.waitForFunction(() => window.releaseDraftLookup);
      assert.deepEqual(await list(page), []);
      await page.evaluate(() => window.releaseDraftLookup());
    }
    await page.locator("#task-upload-list").getByText("unsent.bin", { exact: true }).waitFor();
    assert.equal(await box(page).inputValue(), prompt);
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
    assert.deepEqual((await draftRecord(page, key)).files, original.files);
    assert.equal(posts, 0);
    assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);
  } finally {
    if (fault === "unsaved-send") await page.evaluate(() => localStorage.removeItem("fixture-actual-quota"));
    await page.close();
  }
}

async function sendWithUnreadableSession(vm, context) {
  const key = await vm.create("Send while session storage is unreadable", { start: false });
  const page = await context.newPage();
  try {
    await openDraft(vm, page, key);
    const prompt = "Read these composer files.";
    await box(page).fill(prompt);
    await select(page, "session-denied.bin");
    await untilRecord(page, key, record => record?.files.length === 1);
    await page.evaluate(() => {
      Object.defineProperty(window, "sessionStorage", {
        configurable: true,
        get() { throw new DOMException("Session store unavailable", "SecurityError"); },
      });
    });
    const reply = page.waitForResponse(response =>
      response.url().endsWith("/agents/" + key + "/messages") && response.request().method() === "POST");
    await button(page, "Send prompt").click();
    const accepted = await reply;
    assert((await accepted.json()).accepted);
    const body = accepted.request().postDataJSON();
    assert.equal(body.prompt, prompt);
    assert.equal(body.attachments[0].content_base64, Buffer.from(bytes).toString("base64"));
    assert.equal((await vm.completed(key, 1, 0)).run_count, 1);
  } finally { await page.close(); }
}

async function delayedCopy(vm, context, page, sourceCloses = false) {
  const source = sourceCloses ? await context.newPage() : page;
  const key = await vm.create(sourceCloses ? "Copied tab starts after source closes" : "Copied tab starts after source leaves", { start: false });
  const document = vm.base + "/projects";
  const outside = route => route.request().isNavigationRequest()
    ? route.fulfill({ contentType: "text/html", body: "<p>Projects outside the app</p>" }) : route.fallback();
  await context.route(document, outside);
  await openDraft(vm, source, key);
  await select(source, "opener-only.bin");
  await untilRecord(source, key, record => record?.files.length === 1);
  const tabKey = "tycho-next.prompt-draft-tab";
  const owner = await source.evaluate(key => sessionStorage.getItem(key), tabKey);
  const [copy] = await Promise.all([source.waitForEvent("popup"), source.evaluate(() => { window.open("/projects"); })]);
  try {
    await copy.waitForLoadState("domcontentloaded");
    assert.equal(await copy.evaluate(key => sessionStorage.getItem(key), tabKey), owner);
    if (sourceCloses) {
      await source.close();
      await copy.waitForFunction(() => window.opener === null);
    } else await source.goto(document);
    await openDraft(vm, copy, key);
    assert.equal(await box(copy).inputValue(), "");
    assert.deepEqual(await list(copy), []);
    assert.notEqual(await copy.evaluate(key => sessionStorage.getItem(key), tabKey), owner);
    await select(copy, "copy-only.bin");
    await copy.reload();
    await file(copy, "copy-only.bin").waitFor();
    await button(copy, "Remove copy-only.bin").click();
    await untilRecord(copy, key, record => !record);
    if (!sourceCloses) {
      await openDraft(vm, source, key);
      await file(source, "opener-only.bin").waitFor();
      assert.deepEqual(await list(source), ["opener-only.bin"]);
    }
  } finally {
    await copy.close();
    await context.unroute(document, outside);
  }
}

async function foreignCopy(vm, context) {
  const key = await vm.create("Copied draft after origin change", { start: false });
  const url = draftUrl(vm, key);
  const foreign = new URL("/outside", vm.base);
  foreign.hostname = "localhost";
  const outside = route => route.fulfill({ contentType: "text/html", body: "<title>Another origin</title>" });
  await context.route(foreign.href, outside);
  const source = await context.newPage();
  let copy;
  try {
    await openDraft(vm, source, key);
    await box(source).fill("Keep this in the original tab.");
    await select(source, "source-only.bin");
    const record = await untilRecord(source, key, record => record?.files.length === 1);
    const storedKey = await source.evaluate(key => window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key), key);
    const owner = await source.evaluate(foreign => {
      const id = sessionStorage.getItem("tycho-next.prompt-draft-tab");
      // A tab that left on the previous revision can carry its old departure marker.
      sessionStorage.setItem("tycho-next.prompt-draft-departure", JSON.stringify({ id, origin: new URL(foreign).origin, depth: history.length }));
      return id;
    }, foreign.href);
    await source.goto(foreign.href);
    [copy] = await Promise.all([source.waitForEvent("popup"), source.evaluate(() => { window.open(location.href); })]);
    await copy.waitForLoadState("domcontentloaded");
    await source.close();
    await copy.waitForFunction(() => !window.opener);
    await copy.addInitScript(storedKey => {
      window.copiedDraft = JSON.parse(sessionStorage.getItem(storedKey));
      window.copiedDeparture = JSON.parse(sessionStorage.getItem("tycho-next.prompt-draft-departure"));
    }, storedKey);
    await copy.evaluate(url => {
      history.pushState({}, "", "#details");
      history.pushState({}, "", "#reopen");
      setTimeout(() => location.assign(url), 0);
    }, url);
    await copy.waitForURL(url);
    await box(copy).waitFor();
    assert.equal(await copy.evaluate(() => window.copiedDraft?.text), "Keep this in the original tab.");
    assert(await copy.evaluate(() => window.copiedDeparture?.id && history.length > window.copiedDeparture.depth));
    assert.equal(new URL(await copy.evaluate(() => document.referrer)).origin, foreign.origin);
    assert.equal(await box(copy).inputValue(), "");
    assert.deepEqual(await list(copy), []);
    assert(!(await button(copy, "Remove source-only.bin").isVisible()));
    assert.notEqual(await copy.evaluate(() => sessionStorage.getItem("tycho-next.prompt-draft-tab")), owner);
    await select(copy, "copy-only.bin");
    await untilRecord(copy, key, stored => stored?.files.length === 1);
    await button(copy, "Remove copy-only.bin").click();
    await untilRecord(copy, key, stored => !stored);
    assert.deepEqual(await draftRecord(copy, key, "read", owner), record);
  } finally {
    await copy?.close();
    if (!source.isClosed()) await source.close();
    await context.unroute(foreign.href, outside);
  }
}

async function lateCopiedMetadata(vm, context, source) {
  const key = await vm.create("Late copied session metadata", { start: false });
  const original = "Only the source tab should open this draft.";
  await openDraft(vm, source, key);
  await box(source).fill(original);
  await select(source, "late-copy-source.bin");
  const record = await untilRecord(source, key, record => record?.files.length === 1);
  const metadata = await source.evaluate(key => {
    const name = window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key);
    return { owner: window.TnextDraftAttachments.currentTab(), draft: sessionStorage.getItem(name) };
  }, key);
  const copy = await context.newPage();
  try {
    let injected = false;
    await copy.route("**/ui-feature/agent-*.js", async route => {
      await copy.evaluate(async ({ key, draft }) => {
        await window.TnextDraftAttachments.tab();
        // A legacy snapshot can arrive after the new tab has claimed its own ID.
        sessionStorage.setItem("tycho-next.prompt-draft:" + key, draft);
      }, { key, draft: metadata.draft });
      injected = true;
      await route.continue();
    });
    await openDraft(vm, copy, key);
    assert(injected);
    assert.equal(await box(copy).inputValue(), "");
    assert.deepEqual(await list(copy), []);
    assert.deepEqual(await draftRecord(copy, key, "read", metadata.owner), record);
  } finally { await copy.close(); }
}

async function cachedExpiry(vm, context, page) {
  const key = await vm.create("Inactive attachment cache", { start: false });
  const other = await vm.create("Work in another agent", { start: false });
  await openDraft(vm, page, key);
  await box(page).fill("Keep this draft text.");
  await select(page, "expired.bin");
  const record = await untilRecord(page, key, record => record?.files.length === 1);
  await openDraft(vm, page, other);

  const afterDeadline = record.expiresAt + 60 * 60 * 1000;
  const sweeper = await context.newPage();
  try {
    await page.clock.setFixedTime(afterDeadline);
    await sweeper.clock.setFixedTime(afterDeadline);
    await sweeper.goto(vm.base + "/ui#projects");
    await sweeper.waitForFunction(() => window.TnextDraftAttachments);
    await untilRecord(page, key, record => !record);
    await openDraft(vm, page, key);
    await warning(page, 1).waitFor();
    assert.equal(await box(page).inputValue(), "Keep this draft text.");
    assert.deepEqual(await list(page), []);
    await select(page, "fresh.bin");
    await untilRecord(page, key, record => record?.files[0]?.name === "fresh.bin");
    await page.reload();
    await file(page, "fresh.bin").waitFor();
    assert.deepEqual(await list(page), ["fresh.bin"]);
  } finally {
    await sweeper.close();
    await page.clock.setFixedTime(Date.now());
  }
}

async function crossTabReceipt(vm, context, page, { markerQuota = false, receiptQuota = false }) {
  const key = await vm.create("Cross-tab Retry", { start: false });
  const agent = "/agents/" + key;
  const url = "**" + agent + "/messages";
  const receipts = "**" + agent + "/message-receipts/**";
  const denyReceipt = route => route.fulfill({ status: 404, json: {} });
  const nextPrompt = "Collect the later attachment.";
  const originalPrompt = "Read these composer files.";
  const requests = [];
  const other = await context.newPage();
  if (receiptQuota) await other.addInitScript(() => {
    const setItem = Storage.prototype.setItem;
    Storage.prototype.setItem = function (key, value) {
      if (key.startsWith("tycho-next.draft-settlement:")) throw new DOMException("Full", "QuotaExceededError");
      return setItem.call(this, key, value);
    };
  });
  try {
    await context.route(receipts, denyReceipt);
    await openDraft(vm, page, key);
    await box(page).fill(originalPrompt);
    await select(page, "cross-tab.bin");
    await untilRecord(page, key, record => record?.files.length === 1);
    const marker = await page.evaluate(key => window.TnextDraftAttachments.metadataKey("tycho-next.draft-submission:", key), key);
    if (markerQuota) await page.evaluate(marker => {
      const setItem = Storage.prototype.setItem;
      Storage.prototype.setItem = function (key, value) {
        if (this === sessionStorage && key === marker) {
          window.submissionMarkerBlocked = true;
          throw new DOMException("Full", "QuotaExceededError");
        }
        if (window.blockSubmissionFallback && this === localStorage && key.startsWith("tycho-next.message-outbox:")) {
          throw new DOMException("Full", "QuotaExceededError");
        }
        return setItem.call(this, key, value);
      };
    }, marker);
    await page.route(url, async route => {
      requests.push(route.request().postDataJSON());
      const response = await route.fetch();
      const body = await response.json();
      assert(response.ok() && body.accepted && !body.replayed);
      await route.abort("connectionreset");
    });
    if (markerQuota && !receiptQuota) {
      await page.evaluate(() => {
        window.blockSubmissionFallback = true;
        const put = IDBObjectStore.prototype.put;
        IDBObjectStore.prototype.put = function (value, key) {
          if (window.blockSubmissionFallback && this.transaction.db.name === "tycho-next-attachment-outbox" && key?.[0] === "active") {
            throw new DOMException("Full", "QuotaExceededError");
          }
          return put.call(this, value, key);
        };
      });
      await button(page, "Send prompt").click();
      await page.getByText("The browser could not save the submission. Try again when browser storage is available.").waitFor();
      assert.deepEqual(requests, []);
      assert.deepEqual((await draftRecord(page, key)).files[0].bytes, [...bytes]);
      await page.evaluate(() => { window.blockSubmissionFallback = false; });
    }
    await button(page, "Send prompt").click();
    await button(page, "Retry action").waitFor();
    if (markerQuota) assert(await page.evaluate(marker => window.submissionMarkerBlocked && !sessionStorage.getItem(marker), marker));
    await holdOutboxReads(page);
    await page.goto("about:blank");
    await openDraft(vm, other, key);
    await other.route(url, async route => {
      requests.push(route.request().postDataJSON());
      const response = await route.fetch();
      const body = await response.json();
      assert(response.ok() && body.accepted && body.replayed === (requests.length === 2));
      await route.fulfill({ response });
    });
    await button(other, "Retry action").click();
    await button(other, "Retry action").waitFor({ state: "hidden" });
    await vm.completed(key, 1, 0);
    await box(other).fill(nextPrompt);
    await button(other, "Send prompt").click();
    const done = await vm.completed(key, 2, 0);
    assert.deepEqual(requests[1], requests[0]);
    assert.equal(requests[2].prompt, nextPrompt);
    await other.waitForFunction(({key, id}) =>
      JSON.parse(localStorage.getItem("tycho-next.message-outbox:" + key))?.id === id,
    { key, id: requests[2].client_request_id });
    assert.equal(done.attachments.filter(item => item.title === "cross-tab.bin").length, 1);

    await page.unroute(url);
    await openDraft(vm, page, key);
    await page.waitForFunction(() => window.outboxReadHeld);
    await page.waitForFunction(() => !document.querySelector("#task-send-prompt")?.disabled);
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
    await untilRecord(page, key, record => !record);
    assert(!(await button(page, "Retry action").isVisible()));
    await page.evaluate(() => {
      sessionStorage.removeItem("fixture-hold-outbox");
      window.releaseHeldOutbox();
    });
    await page.waitForFunction(() => document.querySelector("#task-send-prompt")?.disabled === false);
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
    await untilRecord(page, key, record => !record);
    await page.reload();
    await box(page).waitFor();
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
    const received = JSON.parse(fs.readFileSync(path.join(vm.workspace, "fixture-composer-files.json"), "utf8"));
    assert.deepEqual(received["cross-tab.bin"].bytes, [...bytes]);
    const { conversation } = await vm.json(agent + "/conversation");
    assert.equal(conversation.filter(block => block.role === "user" && block.content === originalPrompt).length, 1);
  } finally {
    await context.unroute(receipts, denyReceipt);
    await other.close();
  }
}

async function crossTabRejection(vm, context, page) {
  const key = await vm.create("Cross-tab rejection followed by another prompt", { start: false });
  const agent = "/agents/" + key;
  const url = "**" + agent + "/messages";
  const prompt = "Keep these rejected draft files.";
  const requests = [];
  const other = await context.newPage();
  try {
    await openDraft(vm, page, key);
    await box(page).fill(prompt);
    await select(page, "rejected.bin");
    const original = await untilRecord(page, key, record => record?.files.length === 1);
    await holdOutboxReads(page);
    await page.route(url, route => {
      requests.push(route.request().postDataJSON());
      return route.abort("connectionreset");
    });
    await button(page, "Send prompt").click();
    await button(page, "Retry action").waitFor();
    await page.goto("about:blank");
    await openDraft(vm, other, key);
    const reject = route => {
      requests.push(route.request().postDataJSON());
      return route.fulfill({ status: 422, json: { error: "Fixture rejection" } });
    };
    await other.route(url, reject);
    const rejection = other.waitForResponse(response => response.url().endsWith(agent + "/messages"));
    await button(other, "Retry action").click();
    assert.equal((await rejection).status(), 422);
    await other.waitForFunction(key => JSON.parse(localStorage.getItem("tycho-next.message-outbox:" + key))?.outcome === "rejected", key);
    await button(other, "Retry action").waitFor({ state: "hidden" });
    assert.deepEqual(requests[1], requests[0]);
    assert.equal((await vm.request(agent + "/message-receipts/" + requests[0].client_request_id)).status, 404);
    await other.unroute(url, reject);
    await box(other).fill("Send a later prompt.");
    const post = other.waitForRequest(request => request.url().endsWith(agent + "/messages"));
    await button(other, "Send prompt").click();
    const later = (await post).postDataJSON();
    await vm.completed(key, 1, 0);
    await other.waitForFunction(({ key, id }) =>
      JSON.parse(localStorage.getItem("tycho-next.message-outbox:" + key))?.id === id,
    { key, id: later.client_request_id });
    await page.unroute(url);
    await openDraft(vm, page, key);
    await page.waitForFunction(() => window.outboxReadHeld);
    await file(page, "rejected.bin").waitFor();
    await page.waitForFunction(() => !document.querySelector("#task-send-prompt")?.disabled);
    assert.equal(await box(page).inputValue(), prompt);
    assert.deepEqual(await draftRecord(page, key), original);
    assert(!(await button(page, "Upload file").isDisabled()));
    assert(!(await button(page, "Retry action").isVisible()));
    assert(!(await button(page, "Remove unconfirmed submission").isVisible()));

    const next = page.waitForResponse(response => response.url().endsWith(agent + "/messages"));
    await button(page, "Send prompt").click();
    const submitted = await next;
    assert(submitted.ok());
    const newBody = submitted.request().postDataJSON();
    assert.notEqual(newBody.client_request_id, requests[0].client_request_id);
    assert.deepEqual(newBody.attachments, requests[0].attachments);
    const done = await vm.completed(key, 2, 0);
    assert.equal(done.attachments.filter(item => item.title === "rejected.bin").length, 1);
    const { conversation } = await vm.json(agent + "/conversation");
    assert.equal(conversation.filter(block => block.role === "user" && block.content === prompt).length, 1);
    await untilRecord(page, key, record => !record);
  } finally { await other.close(); }
}

async function interruptedPreparation(vm, page) {
  const key = await vm.create("Reload during local Send preparation", { start: false });
  const agent = "/agents/" + key;
  const prompt = "Read these composer files. Keep them until the browser can send them.";
  const posts = [];
  await page.route("**" + agent + "/messages", route => {
    posts.push(route.request().postDataJSON());
    return route.continue();
  });
  await openDraft(vm, page, key);
  await box(page).fill(prompt);
  await select(page, "preparation.bin");
  const original = await untilRecord(page, key, record => record?.files.length === 1);
  await page.evaluate(() => {
    const put = IDBObjectStore.prototype.put;
    const complete = Object.getOwnPropertyDescriptor(IDBTransaction.prototype, "oncomplete").set;
    IDBObjectStore.prototype.put = function (value, key) {
      if (this.transaction.db.name === "tycho-next-attachment-outbox" && key?.[0] === "active") {
        const tx = this.transaction;
        Object.defineProperty(tx, "oncomplete", { set() {
          complete.call(tx, () => { window.preparationCommitted = value.body.client_request_id; });
        } });
      }
      return put.call(this, value, key);
    };
  });
  await button(page, "Send prompt").click();
  await page.waitForFunction(() => window.preparationCommitted);
  const expectedId = await page.evaluate(key => {
    if (sessionStorage.getItem(window.TnextDraftAttachments.metadataKey("tycho-next.draft-submission:", key))) throw new Error("The guard mirror was written before commit returned");
    return window.preparationCommitted;
  }, key);
  assert.deepEqual(posts, []);
  await page.reload();
  await file(page, "preparation.bin").waitFor();
  assert.equal(await box(page).inputValue(), prompt);
  assert.deepEqual(await draftRecord(page, key), original);
  const accepted = page.waitForResponse(response => response.url().endsWith(agent + "/messages"));
  await button(page, "Retry action").click();
  assert((await accepted).ok());
  const done = await vm.completed(key, 1, 0);
  assert.equal(posts.length, 1);
  assert.equal(posts[0].client_request_id, expectedId);
  assert.deepEqual([...Buffer.from(posts[0].attachments[0].content_base64, "base64")], [...bytes]);
  assert.equal(done.attachments.filter(item => item.title === "preparation.bin").length, 1);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(vm.workspace, "fixture-composer-files.json")))["preparation.bin"].bytes, [...bytes]);
  await untilRecord(page, key, record => !record);
}

async function fillWebStorage(page, areas) {
  await page.evaluate(areas => {
    for (const area of areas) {
      const store = window[area];
      let low = 0, high = 12_000_000;
      while (low + 1 < high) {
        const size = Math.floor((low + high) / 2);
        try { store.setItem("fixture-actual-quota", "q".repeat(size)); low = size; }
        catch (error) {
          if (error.name !== "QuotaExceededError") throw error;
          high = size;
        }
      }
      try { store.setItem("fixture-actual-quota", "q".repeat(high)); }
      catch (error) { if (error.name === "QuotaExceededError") continue; throw error; }
      throw new Error("Web Storage must be full for this fixture");
    }
  }, areas);
}

async function reloadWithFullSession(vm, context, page) {
  const key = await vm.create("Reload while session storage is full", { start: false });
  const route = "/agents/" + key + "/messages";
  const prompt = "Keep this draft when the session store is full.";
  const filename = "retained-draft.bin";
  const posts = [];
  const track = request => {
    if (request.method() === "POST" && new URL(request.url()).pathname === route) posts.push(request);
  };
  page.on("request", track);
  try {
    await openDraft(vm, page, key);
    await page.waitForFunction(() => !document.querySelector("#task-turn-prompt").readOnly);
    await box(page).fill("Old text.");
    await fillWebStorage(page, ["sessionStorage"]);
    await box(page).fill(prompt);
    await select(page, filename);
    await page.waitForFunction(async ({ key, prompt }) => {
      const saved = await window.TnextDraftAttachments.readMetadata(key);
      return saved?.file_count === 1 && saved.text === prompt;
    }, { key, prompt });
    const expected = await draftRecord(page, key);
    await page.reload();
    await file(page, filename).waitFor();
    assert.equal(await box(page).inputValue(), prompt);
    assert.deepEqual((await draftRecord(page, key)).files, expected.files);
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
    const fresh = await context.newPage();
    try {
      await openDraft(vm, fresh, key);
      await fresh.waitForFunction(() => !document.querySelector("#task-turn-prompt").readOnly);
      assert.equal(await box(fresh).inputValue(), "");
      assert.deepEqual(await list(fresh), []);
    } finally { await fresh.close(); }
    assert.equal(posts.length, 0);

    const accepted = page.waitForResponse(response => new URL(response.url()).pathname === route);
    await button(page, "Send prompt").click();
    assert((await accepted).ok());
    await untilRecord(page, key, record => !record);
    await page.waitForFunction(async key => !(await window.TnextDraftAttachments.readMetadata(key)), key);
    await page.reload();
    await box(page).waitFor();
    await page.waitForFunction(() => !document.querySelector("#task-turn-prompt").readOnly);
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
    assert.equal(posts.length, 1);
  } finally {
    page.off("request", track);
    await page.evaluate(() => sessionStorage.removeItem("fixture-actual-quota"));
  }
}

async function fullSessionAtStartup(vm, context) {
  const key = await vm.create("Session store full on first visit", { start: false });
  const other = await vm.create("Leave the file draft inactive", { start: false });
  const fileName = "first-visit.bin";
  const prompt = "Keep the prompt after the file expires.";
  const page = await context.newPage();
  try {
    await page.goto(vm.base + "/fixture-no-app");
    await fillWebStorage(page, ["sessionStorage"]);
    await openDraft(vm, page, key);
    const owner = await page.evaluate(() => window.TnextDraftAttachments.tab());
    assert(owner);
    assert.equal(await page.evaluate(() => sessionStorage.getItem("tycho-next.prompt-draft-tab")), null);
    await box(page).fill(prompt);
    await select(page, fileName);
    await page.waitForFunction(async ({ key, prompt }) => {
      const saved = await window.TnextDraftAttachments.readMetadata(key);
      return saved?.file_count === 1 && saved.text === prompt;
    }, { key, prompt });
    const original = await draftRecord(page, key, "read", owner);
    assert(original);

    await page.reload();
    await box(page).waitFor();
    assert.equal(await page.evaluate(() => window.TnextDraftAttachments.tab()), owner);
    await file(page, fileName).waitFor();
    assert.equal(await box(page).inputValue(), prompt);
    assert.deepEqual((await draftRecord(page, key, "read", owner)).files, original.files);

    const copied = await context.newPage();
    try {
      await copied.goto(vm.base + "/fixture-no-app");
      await fillWebStorage(copied, ["sessionStorage"]);
      // A direct navigation cannot claim a copied fallback marker.
      const marker = await page.evaluate(() => window.name);
      await copied.evaluate(marker => { window.name = marker; }, marker);
      await openDraft(vm, copied, key);
      assert.notEqual(await copied.evaluate(() => window.TnextDraftAttachments.tab()), owner);
      assert.equal(await box(copied).inputValue(), "");
      assert.deepEqual(await list(copied), []);
    } finally {
      await copied.close();
    }

    await openDraft(vm, page, other);
    await page.addInitScript(time => { Date.now = () => time; }, original.expiresAt + 60 * 60 * 1000);
    await page.reload();
    await openDraft(vm, page, key);
    await warning(page, 1).waitFor();
    assert.equal(await box(page).inputValue(), prompt);
    assert.deepEqual(await list(page), []);
    assert.equal(await draftRecord(page, key, "read", owner), null);
    assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);

    await button(page, "Discard draft").click();
    await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).click();
    await page.waitForFunction(async key => !(await window.TnextDraftAttachments.readMetadata(key)), key);
    await page.reload();
    await box(page).waitFor();
    await page.waitForFunction(() => !document.querySelector("#task-turn-prompt").readOnly);
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
  } finally {
    await page.close();
  }
}

async function rejectedDraftMetadata(vm, context) {
  const key = await vm.create("File saved without the full draft", { start: false });
  const other = await vm.create("File saved with earlier prompt text", { start: false });
  const page = await context.newPage();
  const posts = [];
  page.on("request", request => {
    if (request.method() === "POST" && new URL(request.url()).pathname.endsWith("/messages")) posts.push(request);
  });
  try {
    await openDraft(vm, page, other);
    await box(page).fill("Earlier saved text.");
    await fillWebStorage(page, ["sessionStorage"]);
    await page.addInitScript(database => {
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (value, key) {
        if (this.transaction.db.name === database && key?.[2] === "metadata") {
          throw new DOMException("The full draft exceeds the available space", "QuotaExceededError");
        }
        return put.call(this, value, key);
      };
    }, database);
    await page.reload();
    for (const [agent, priorText] of [[other, "Earlier saved text."], [key, ""]]) {
      await openDraft(vm, page, agent);
      await box(page).fill("Text that the browser cannot save.");
      await select(page, "saved-bytes.bin");
      await composer(page).getByText("The browser could not save the full draft for reload.", { exact: false }).waitFor();
      const fileRecord = await untilRecord(page, agent, record => record?.files.length === 1);
      await page.reload();
      await file(page, "saved-bytes.bin").waitFor();
      assert.deepEqual((await draftRecord(page, agent)).files, fileRecord.files);
      assert.equal(await box(page).inputValue(), priorText);
      assert.equal(await page.locator("#task-missing-files").textContent(), "");
    }
    assert.equal(posts.length, 0);
    await button(page, "Remove saved-bytes.bin").press("Enter");
    await untilRecord(page, key, record => !record);
    await page.reload();
    await page.waitForFunction(() => !document.querySelector("#task-turn-prompt")?.readOnly);
    assert.deepEqual(await list(page), []);
    assert.equal(await box(page).inputValue(), "");
    assert.equal(posts.length, 0);
  } finally {
    await page.close();
  }
}

async function denyDraftDeletes(page, throughReload = false) {
  const deny = database => {
    const remove = IDBObjectStore.prototype.delete;
    IDBObjectStore.prototype.delete = function (id) {
      if (this.transaction.db.name === database && sessionStorage.getItem("fixture-deny-draft-delete")) {
        window.fixtureDeleteFailed = true;
        throw new DOMException("Temporary delete failure", "UnknownError");
      }
      return remove.call(this, id);
    };
  };
  await page.evaluate(() => sessionStorage.setItem("fixture-deny-draft-delete", "1"));
  await page.evaluate(deny, database);
  if (throughReload) await page.addInitScript(deny, database);
}

async function denyDraftWrites(page) {
  await page.evaluate(database => {
    window.fixtureDraftWritesDenied = true;
    const transaction = IDBDatabase.prototype.transaction;
    IDBDatabase.prototype.transaction = function (names, mode, ...options) {
      if (window.fixtureDraftWritesDenied && this.name === database && mode === "readwrite") {
        window.fixtureDeleteFailed = true;
        throw new DOMException("Temporary write failure", "UnknownError");
      }
      return transaction.call(this, names, mode, ...options);
    };
  }, database);
}

async function discardAfterFailedDelete(vm, context, throughReload = false) {
  const key = await vm.create("Discard during a temporary storage failure", { start: false });
  const page = await context.newPage();
  try {
    await openDraft(vm, page, key);
    await denyDraftDeletes(page, throughReload);
    if (throughReload) await fillWebStorage(page, ["sessionStorage"]);
    await box(page).fill("Discard this draft and file.");
    await select(page, "discarded.bin");
    const before = await untilRecord(page, key, record => record?.files.length === 1);
    await button(page, "Discard draft").press("Enter");
    await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).press("Enter");
    await page.waitForFunction(() => window.fixtureDeleteFailed && !document.querySelector("#task-turn-prompt").value);
    assert.deepEqual(await list(page), []);
    assert.deepEqual((await draftRecord(page, key)).files, before.files);

    await page.reload();
    await box(page).waitFor();
    await page.waitForFunction(() => !document.querySelector("#task-turn-prompt").readOnly &&
      !document.querySelector("#task-send-prompt").disabled);
    if (throughReload) {
      await page.waitForFunction(() => window.fixtureDeleteFailed);
      assert.deepEqual((await draftRecord(page, key)).files, before.files);
      await page.evaluate(() => sessionStorage.removeItem("fixture-actual-quota"));
    } else await untilRecord(page, key, record => !record);
    assert.deepEqual(await list(page), []);
    assert.equal(await box(page).inputValue(), "");
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
    const prompt = "Keep this new prompt and file.";
    await box(page).fill(prompt);
    await select(page, "new-draft.bin");
    const replacement = await untilRecord(page, key, record => record?.files[0]?.name === "new-draft.bin");
    await page.evaluate(() => sessionStorage.removeItem("fixture-deny-draft-delete"));
    await page.reload();
    await file(page, "new-draft.bin").waitFor();
    assert.deepEqual(await list(page), ["new-draft.bin"]);
    assert.equal(await box(page).inputValue(), prompt);
    assert.deepEqual((await draftRecord(page, key)).files, replacement.files);
    assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);
  } finally {
    await page.close();
  }
}

async function keepNewTextAfterAcceptedSend(vm, context, cleanup = "normal") {
  const key = await vm.create("Keep new text after a send with a discard record", { start: false });
  const route = "/agents/" + key + "/messages";
  const page = await context.newPage();
  const posts = [];
  const sharedFile = cleanup === "shared-file";
  const removalRecord = cleanup === "removal-record";
  const writeFailure = cleanup === "write-failure" || sharedFile || removalRecord;
  let release;
  let confirm;
  const waitForReply = new Promise(resolve => { release = resolve; });
  const accepted = new Promise(resolve => { confirm = resolve; });
  try {
    await openDraft(vm, page, key);
    await box(page).fill("Discard this draft and file.");
    await select(page, "discarded.bin");
    await untilRecord(page, key, record => record?.files.length === 1);
    await denyDraftDeletes(page);
    await button(page, "Discard draft").press("Enter");
    await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).press("Enter");
    await page.waitForFunction(() => window.fixtureDeleteFailed && !document.querySelector("#task-turn-prompt").value);
    await page.evaluate(() => sessionStorage.removeItem("fixture-deny-draft-delete"));

    await box(page).fill("Please send this draft and attachment.");
    await select(page, ...(sharedFile ? ["send-me.bin", "also-sent.bin"] : ["send-me.bin"]));
    const submitted = await untilRecord(page, key, record => record?.files.length === (sharedFile ? 2 : 1) &&
      record.files[0].name === "send-me.bin");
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
    await box(page).press("Control+Enter");
    assert((await accepted).accepted);
    const later = "Keep this next prompt in my composer.";
    await box(page).fill(later);
    if (cleanup !== "normal") await page.evaluate(() => { window.fixtureDeleteFailed = false; });
    if (writeFailure) {
      await denyDraftWrites(page);
    } else if (cleanup !== "normal") {
      await denyDraftDeletes(page, true);
    }
    release();
    await page.locator("#task-upload-list").getByText("send-me.bin", { exact: true }).waitFor({ state: "hidden" });
    if (cleanup === "normal") await untilRecord(page, key, record => !record);
    else {
      await page.waitForFunction(() => window.fixtureDeleteFailed);
      const retained = await draftRecord(page, key);
      assert.equal(retained.setId, submitted.setId);
      assert.deepEqual(retained.files, submitted.files);
    }
    assert.equal(await box(page).inputValue(), later);
    const saved = await page.evaluate(readSessionDraft, key);
    assert.equal(saved.file_count, 0);
    assert.equal(saved.draft_files_revision, revision);
    const edited = later + " This edit also stays.";
    await box(page).fill(edited);
    assert.equal((await page.evaluate(readSessionDraft, key)).draft_files_revision, revision);

    let replacement;
    let replacementSet;
    let removalRevision;
    if (writeFailure) {
      await page.waitForFunction(() => !document.querySelector("#task-send-prompt").disabled);
      await select(page, "replacement.bin");
      await page.locator("#task-upload-error").getByText("could not save all files", { exact: false }).waitFor();
      replacementSet = (await page.evaluate(readSessionDraft, key)).draft_files_id;
      assert.notEqual(replacementSet, submitted.setId);
      assert.equal((await draftRecord(page, key, "manifest")).draft_files_id, submitted.setId);
      if (removalRecord) {
        await page.evaluate(() => { window.fixtureDraftWritesDenied = false; });
        await page.evaluate(database => {
          const remove = IDBObjectStore.prototype.delete;
          IDBObjectStore.prototype.delete = function (id) {
            if (this.transaction.db.name === database && id.length === 2) {
              window.fixtureRemovalDeleteFailed = true;
              throw new DOMException("Temporary byte delete failure", "UnknownError");
            }
            return remove.call(this, id);
          };
        }, database);
        await button(page, "Remove replacement.bin").press("Enter");
        await page.waitForFunction(() => window.fixtureRemovalDeleteFailed);
        removalRevision = revision + 2;
        for (let attempt = 0; attempt < 80; attempt++) {
          if ((await draftRecord(page, key, "manifest"))?.draft_files_revision === removalRevision) break;
          await delay(25);
        }
        const removal = await draftRecord(page, key, "manifest");
        assert.equal(removal.draft_files_revision, removalRevision);
        assert.equal(removal.draft_files_id, null);
        assert.equal((await draftRecord(page, key)).setId, submitted.setId);
        await page.evaluate(() => { window.fixtureDraftWritesDenied = true; });
        await select(page, "second-replacement.bin");
        await page.locator("#task-upload-error").getByText("could not save all files", { exact: false }).waitFor();
      }
      if (sharedFile) await page.addInitScript(({ key, id, setId }) => {
        // Model an interrupted replacement that selected one file from the old snapshot.
        const owner = sessionStorage.getItem("tycho-next.prompt-draft-tab");
        const storageKey = "tycho-next.prompt-draft:" + (owner?.startsWith("isolated:") ? owner + ":" : "") + key;
        const saved = JSON.parse(sessionStorage.getItem(storageKey));
        if (saved?.draft_files_id === setId && !saved.draft_file_ids.includes(id)) {
          saved.draft_file_ids.unshift(id);
          saved.file_count += 1;
          sessionStorage.setItem(storageKey, JSON.stringify(saved));
        }
      }, { key, id: submitted.fileIds[0], setId: replacementSet });
    } else if (cleanup !== "normal") {
      await page.reload();
      await page.waitForFunction(() => window.fixtureDeleteFailed && !document.querySelector("#task-send-prompt").disabled);
      assert.deepEqual(await list(page), []);
      assert.equal(await box(page).inputValue(), edited);
      assert.deepEqual((await draftRecord(page, key)).files, submitted.files);
      if (cleanup === "replace") {
        await select(page, "replacement.bin");
        replacement = await untilRecord(page, key, record => record?.files[0]?.name === "replacement.bin");
        assert.notEqual(replacement.setId, submitted.setId);
      }
      await page.evaluate(() => sessionStorage.removeItem("fixture-deny-draft-delete"));
    }
    await page.reload();
    await box(page).waitFor();
    await page.waitForFunction(text => document.querySelector("#task-send-prompt")?.disabled === false &&
      document.querySelector("#task-turn-prompt")?.value === text, edited);
    assert.equal(await box(page).inputValue(), edited);
    if (replacement) {
      await file(page, "replacement.bin").waitFor();
      assert.deepEqual(await list(page), ["replacement.bin"]);
      assert.deepEqual((await draftRecord(page, key)).files, replacement.files);
      assert.equal((await draftRecord(page, key, "manifest")).draft_files_id, replacement.setId);
    } else if (sharedFile) {
      await warning(page, 1).waitFor();
      const retained = await untilRecord(page, key, record => record?.setId === replacementSet);
      assert.deepEqual(retained.files, [submitted.files[0]]);
      assert.deepEqual(await list(page), ["send-me.bin"]);
      assert.equal((await draftRecord(page, key, "manifest")).draft_files_id, replacementSet);
    } else {
      await untilRecord(page, key, record => !record);
      assert.deepEqual(await list(page), []);
      const manifest = await draftRecord(page, key, "manifest");
      if (removalRecord) {
        assert.equal(manifest.draft_files_revision, removalRevision);
        assert.equal(manifest.draft_files_id, null);
        assert.equal((await page.evaluate(readSessionDraft, key)).draft_files_revision, removalRevision + 1);
      } else assert.equal(manifest, null);
      if (writeFailure) await warning(page, 1).waitFor();
    }
    assert.equal(posts.length, 1);
    assert.equal(posts[0].attachments[0].content_base64, bytes.toString("base64"));
  } finally {
    release();
    await page.close();
  }
}

async function sendWhileDraftCleanupPending(vm, context, fault = "draft-only") {
  const key = await vm.create("Send during a draft storage outage", { start: false });
  const page = await context.newPage();
  const posts = [];
  page.on("request", request => {
    if (request.method() === "POST" && new URL(request.url()).pathname === "/agents/" + key + "/messages") {
      posts.push(request.postDataJSON());
    }
  });
  const denyOutboxWrites = () => page.evaluate(() => {
    const transaction = IDBDatabase.prototype.transaction;
    IDBDatabase.prototype.transaction = function (names, mode, ...options) {
      if (this.name === "tycho-next-attachment-outbox" && mode === "readwrite") {
        throw new DOMException("Temporary outbox write failure", "UnknownError");
      }
      return transaction.call(this, names, mode, ...options);
    };
  });
  try {
    await openDraft(vm, page, key);
    await box(page).fill("Read these composer files.");
    await select(page, "first.bin");
    const original = await untilRecord(page, key, record => record?.files.length === 1);
    const unsubmittedSet = () => page.evaluate(async ({ key, setId }) => {
      const drafts = window.TnextDraftAttachments;
      return drafts.isUnsubmitted(key, await drafts.tab(), setId);
    }, { key, setId: original.setId });
    assert(await unsubmittedSet());
    await denyDraftWrites(page);
    if (fault === "outbox-first") await denyOutboxWrites();
    await button(page, "Send prompt").click();
    assert.equal((await vm.completed(key, 1, 0)).last_exit_code, 0);
    await page.waitForFunction(() => document.querySelector("#task-turn-prompt").value === "" &&
      !document.querySelector("#task-send-prompt").disabled);
    assert(!(await unsubmittedSet()));

    const next = { name: "next.bin", mimeType: "application/octet-stream", buffer: Buffer.from([1, 7, 3, 5]) };
    await box(page).fill("Read these composer files. Send the next draft.");
    await composer(page).locator("input[type=file]").setInputFiles(next);
    await page.locator("#task-upload-error").getByText("could not save all files", { exact: false }).waitFor();
    if (fault === "outbox-second") await denyOutboxWrites();
    await button(page, "Send prompt").click();
    assert.equal((await vm.completed(key, 2, 0)).last_exit_code, 0);
    assert.equal(posts.length, 2);
    assert.notEqual(posts[0].client_request_id, posts[1].client_request_id);
    assert.equal(posts[1].attachments[0].content_base64, next.buffer.toString("base64"));
    assert.equal((await draftRecord(page, key)).setId, original.setId);
    await page.waitForFunction(async ({ key, id }) => {
      const tab = await window.TnextDraftAttachments.tab();
      return (await window.TnextPromptOutbox.draftCleanups(key, tab)).some(receipt => receipt.id === id);
    }, { key, id: posts[0].client_request_id });

    const stall = fault === "stalled-read";
    if (stall || fault === "outbox-first") await page.addInitScript(({ key, stall }) => {
      const tab = sessionStorage.getItem("tycho-next.prompt-draft-tab");
      const scoped = tab?.startsWith("isolated:") ? tab + ":" : "";
      sessionStorage.removeItem("tycho-next.prompt-draft:" + scoped + key);
      if (!stall) return;
      const getAll = IDBObjectStore.prototype.getAll;
      const complete = Object.getOwnPropertyDescriptor(IDBTransaction.prototype, "oncomplete").set;
      const hold = new Promise(resolve => { window.releaseCleanupList = resolve; });
      IDBObjectStore.prototype.getAll = function (...args) {
        const transaction = this.transaction;
        if (transaction.db.name === "tycho-next-attachment-outbox") {
          Object.defineProperty(transaction, "oncomplete", { set(callback) {
            complete.call(transaction, event => {
              window.cleanupListHeld = true;
              void hold.then(() => callback.call(transaction, event));
            });
          } });
        }
        return getAll.apply(this, args);
      };
    }, { key, stall });
    await page.reload();
    await page.locator("#task-send-prompt:enabled").waitFor();
    await untilRecord(page, key, record => !record);
    assert.equal(await draftRecord(page, key, "manifest"), null);
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
    await box(page).press("Control+Enter");
    assert.equal(posts.length, 2);
    if (stall) {
      await page.waitForFunction(() => window.cleanupListHeld);
      await box(page).fill("Read these composer files. Send a distinct draft during cleanup.");
      await select(page, "third.bin");
      await button(page, "Send prompt").click();
      assert.equal((await vm.completed(key, 3, 0)).last_exit_code, 0);
      assert.equal(posts[2].attachments[0].filename, "third.bin");
      assert.equal(posts[2].attachments[0].content_base64, bytes.toString("base64"));
      await page.evaluate(() => window.releaseCleanupList());
    }
    await page.waitForFunction(async key => {
      if (!window.TnextPromptOutbox || !window.TnextDraftAttachments) return false;
      const tab = await window.TnextDraftAttachments.tab();
      return tab && !(await window.TnextPromptOutbox.draftCleanups(key, tab)).length;
    }, key);
    assert.equal(posts.length, stall ? 3 : 2);
  } finally {
    await page.close();
  }
}

async function discardWithPendingCleanup(vm, context, { timeout = false, expiry = false, full = true } = {}) {
  const key = await vm.create("Discard a draft while storage is busy", { start: false });
  const page = await context.newPage();
  try {
    await openDraft(vm, page, key);
    if (full) await fillWebStorage(page, ["sessionStorage"]);
    await box(page).fill("Discard this prompt and file.");
    await select(page, "discarded.bin");
    const stored = await untilRecord(page, key, record => record?.files.length === 1);
    if (full) await page.waitForFunction(async key => {
      const draft = await window.TnextDraftAttachments.readMetadata(key);
      return draft?.text === "Discard this prompt and file." && draft.file_count === 1;
    }, key);
    await page.evaluate(async ({ database, timeout }) => {
      const db = await new Promise((resolve, reject) => {
        const request = indexedDB.open(database);
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      });
      const tx = db.transaction("drafts", "readwrite");
      const store = tx.objectStore("drafts");
      const deadline = performance.now() + (timeout ? 4000 : 1000);
      const keepBusy = () => {
        if (performance.now() < deadline) store.get("spare").onsuccess = keepBusy;
      };
      tx.oncomplete = () => { window.storageReady = true; };
      keepBusy();
      db.close();
    }, { database, timeout });
    await button(page, "Discard draft").press("Enter");
    if (expiry) await page.clock.setFixedTime(stored.expiresAt - 450);
    await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).press("Enter");
    await page.locator("#task-send-prompt:disabled").waitFor();
    if (expiry) await page.clock.setFixedTime(stored.expiresAt + 1);
    assert.equal(await box(page).inputValue(), "Discard this prompt and file.");
    assert.deepEqual(await list(page), ["discarded.bin"]);
    assert.equal(await button(page, "Send prompt").isDisabled(), true);
    if (timeout) {
      await page.locator("#task-send-prompt:enabled").waitFor();
      await page.locator("#task-upload-error").getByText("The browser could not discard this draft. Try again.").waitFor();
      assert.equal(await box(page).inputValue(), "Discard this prompt and file.");
      await page.waitForFunction(() => window.storageReady);
      if (expiry) {
        await warning(page, 1).waitFor();
        assert.deepEqual(await list(page), []);
      } else {
        assert.deepEqual(await list(page), ["discarded.bin"]);
        assert.equal((await draftRecord(page, key)).files[0].name, "discarded.bin");
        assert.equal((await page.evaluate(key => window.TnextDraftAttachments.readMetadata(key), key)).text,
          "Discard this prompt and file.");
      }
      await button(page, "Discard draft").click();
      await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).click();
    }
    await page.waitForFunction(() => !document.querySelector("#task-turn-prompt").value);
    assert.equal(await button(page, "Send prompt").isEnabled(), true);
    assert.deepEqual(await list(page), []);
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
    await page.reload();
    await page.locator("#task-send-prompt:enabled").waitFor();
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), []);
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
  } finally {
    await page.close();
  }
}

async function discardWithFullLegacySession(vm, context) {
  const key = await vm.create("Discard an older draft with full session storage", { start: false });
  const page = await context.newPage();
  try {
    await openDraft(vm, page, key);
    await box(page).fill("Hi");
    await select(page, "legacy.bin");
    await untilRecord(page, key, record => record?.files.length === 1);
    await page.evaluate(async ({ key, database }) => {
      const owner = await window.TnextDraftAttachments.tab();
      const storageKey = window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key);
      sessionStorage.setItem(storageKey, JSON.stringify({ text: "Hi", start: 2, end: 2, direction: "none",
        open: false, stamp: crypto.randomUUID(), file_count: 1, skills: null, review_context: [], focus: "" }));
      const db = await new Promise((resolve, reject) => {
        const open = indexedDB.open(database);
        open.onsuccess = () => resolve(open.result);
        open.onerror = () => reject(open.error);
      });
      try {
        await new Promise((resolve, reject) => {
          const transaction = db.transaction("drafts", "readwrite");
          const store = transaction.objectStore("drafts");
          store.delete([owner, key]);
          store.delete([owner, key, "manifest"]);
          transaction.oncomplete = resolve;
          transaction.onabort = () => reject(transaction.error);
        });
      } finally { db.close(); }
    }, { key, database });
    await fillWebStorage(page, ["sessionStorage"]);
    await page.reload();
    await warning(page, 1).waitFor();
    assert.equal(await box(page).inputValue(), "Hi");
    await button(page, "Discard draft").press("Enter");
    await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).press("Enter");
    await page.waitForFunction(() => !document.querySelector("#task-turn-prompt").value);
    await page.reload();
    await button(page, "Send prompt").waitFor();
    await page.waitForFunction(() => document.querySelector("#task-send-prompt")?.disabled === false);
    assert.equal(await box(page).inputValue(), "");
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
    assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);
  } finally {
    await page.close();
  }
}

async function discardWithRejectedSession(vm, context) {
  for (const rejectRemove of [false, true]) {
    const key = await vm.create("Discard when the session write fails", { start: false });
    const page = await context.newPage();
    try {
      await openDraft(vm, page, key);
      await box(page).fill("Discard this prompt and file.");
      await select(page, "discarded.bin");
      await untilRecord(page, key, record => record?.files.length === 1);
      await page.evaluate(({ key, rejectRemove }) => {
        const storageKey = window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key);
        const set = Storage.prototype.setItem;
        const remove = Storage.prototype.removeItem;
        Storage.prototype.setItem = function (name, value) {
          if (name === storageKey) throw new DOMException("Temporary session write failure", "QuotaExceededError");
          return set.call(this, name, value);
        };
        Storage.prototype.removeItem = function (name) {
          if (rejectRemove && name === storageKey) throw new DOMException("Temporary session delete failure", "SecurityError");
          return remove.call(this, name);
        };
      }, { key, rejectRemove });
      await button(page, "Discard draft").press("Enter");
      await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).press("Enter");
      await untilRecord(page, key, record => !record);
      if (rejectRemove) {
        await page.addInitScript(() => {
          if (!sessionStorage.getItem("fixture-unreadable-draft")) return;
          const get = Storage.prototype.getItem;
          Storage.prototype.getItem = function (key) {
            if (this === sessionStorage && key.startsWith("tycho-next.prompt-draft:")) {
              throw new DOMException("Temporary session read failure", "SecurityError");
            }
            return get.call(this, key);
          };
        });
        await page.evaluate(() => sessionStorage.setItem("fixture-unreadable-draft", "1"));
        await page.reload();
        await button(page, "Send prompt").waitFor();
        await page.waitForFunction(() => document.querySelector("#task-send-prompt")?.disabled === false);
        assert.equal(await box(page).inputValue(), "");
        assert.equal(await page.locator("#task-missing-files").textContent(), "");
        await page.evaluate(() => sessionStorage.removeItem("fixture-unreadable-draft"));
      }
      await page.reload();
      await button(page, "Send prompt").waitFor();
      await page.waitForFunction(() => document.querySelector("#task-send-prompt")?.disabled === false);
      assert.equal(await box(page).inputValue(), "");
      assert.deepEqual(await list(page), []);
      assert.equal(await page.locator("#task-missing-files").textContent(), "");
      await page.waitForFunction(async key => !(await window.TnextDraftAttachments.readMetadata(key)), key);
      const cleared = await page.evaluate(key => JSON.parse(sessionStorage.getItem(
        window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key)
      )), key);
      assert.equal(cleared?.text ?? "", "");
      assert.equal(cleared?.file_count ?? 0, 0);
      await select(page, "new-draft.bin");
      await untilRecord(page, key, record => record?.files[0]?.name === "new-draft.bin");
      await page.reload();
      await file(page, "new-draft.bin").waitFor();
      assert.deepEqual(await list(page), ["new-draft.bin"]);
      assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);
    } finally {
      await page.close();
    }
  }
}

async function replaceAfterFailedDiscard(vm, context) {
  const key = await vm.create("Replace a discarded draft under quota", { start: false });
  const page = await context.newPage();
  try {
    await openDraft(vm, page, key);
    await fillWebStorage(page, ["sessionStorage"]);
    await box(page).fill("This old prompt is discarded.");
    await select(page, "discarded.bin");
    await page.waitForFunction(async key => {
      const draft = await window.TnextDraftAttachments.readMetadata(key);
      return draft?.file_count === 1 && draft.text === "This old prompt is discarded.";
    }, key);
    await page.evaluate(database => {
      const remove = IDBObjectStore.prototype.delete;
      IDBObjectStore.prototype.delete = function (id) {
        if (this.transaction.db.name === database) throw new DOMException("Temporary delete failure", "UnknownError");
        return remove.call(this, id);
      };
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (value, id) {
        if (this.transaction.db.name === database && value.draft?.text?.length >= 120 * 1024) {
          throw new DOMException("The new prompt exceeds the available space", "QuotaExceededError");
        }
        return put.call(this, value, id);
      };
    }, database);
    await button(page, "Discard draft").press("Enter");
    await page.getByRole("dialog", { name: "Discard draft?" }).getByRole("button", { name: "Discard draft" }).press("Enter");
    await page.waitForFunction(async key => (await window.TnextDraftAttachments.readMetadata(key))?.file_count === 0, key);
    await box(page).fill("x".repeat(120 * 1024));
    await select(page, "replacement.bin");
    await composer(page).getByText("The browser could not save the full draft for reload.", { exact: false }).waitFor();
    const replacement = await untilRecord(page, key, record => record?.files[0]?.name === "replacement.bin");
    await page.reload();
    await file(page, "replacement.bin").waitFor();
    assert.equal(await box(page).inputValue(), "");
    assert.deepEqual(await list(page), ["replacement.bin"]);
    assert.deepEqual((await draftRecord(page, key)).files, replacement.files);
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
    assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);
  } finally {
    await page.close();
  }
}

async function removeLastVisibleWithFullMetadata(vm, context) {
  const key = await vm.create("Remove the last recoverable file under quota", { start: false });
  const page = await context.newPage();
  try {
    await page.addInitScript(database => {
      const put = IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put = function (value, id) {
        if (this.transaction.db.name === database &&
          (value.files?.some(file => file.name === "missing.bin") || value.draft?.text?.length >= 120 * 1024)) {
          throw new DOMException("The file or full draft exceeds the available space", "QuotaExceededError");
        }
        return put.call(this, value, id);
      };
    }, database);
    await openDraft(vm, page, key);
    await fillWebStorage(page, ["sessionStorage"]);
    await select(page, "available.bin");
    await untilRecord(page, key, record => record?.files.length === 1);
    await select(page, "missing.bin");
    await page.waitForFunction(async key => (await window.TnextDraftAttachments.readMetadata(key))?.file_count === 2, key);
    await page.reload();
    await file(page, "available.bin").waitFor();
    await warning(page, 1).waitFor();
    await box(page).fill("x".repeat(120 * 1024));
    await composer(page).getByText("The browser could not save the full draft for reload.", { exact: false }).waitFor();

    await button(page, "Remove available.bin").press("Enter");
    await file(page, "available.bin").waitFor({ state: "hidden" });
    await untilRecord(page, key, record => !record);
    await warning(page, 1).waitFor();
    await page.reload();
    await warning(page, 1).waitFor();
    assert.deepEqual(await list(page), []);
    assert.equal(await draftRecord(page, key), null);
    assert.equal((await vm.json("/agents/" + key)).agent.run_count, 0);
    await box(page).fill("Send without the missing file.");
    const accepted = page.waitForResponse(response => new URL(response.url()).pathname === "/agents/" + key + "/messages");
    await box(page).press("Control+Enter");
    assert((await (await accepted).json()).accepted);
    await page.waitForFunction(async key => !(await window.TnextDraftAttachments.readMetadata(key)), key);
    await page.reload();
    await page.waitForFunction(() => !document.querySelector("#task-send-prompt")?.disabled);
    assert.equal(await page.locator("#task-missing-files").textContent(), "");
  } finally {
    await page.close();
  }
}

async function fullWebStorage(vm, page) {
  const key = await vm.create("Send while Web Storage is full", { start: false });
  const agent = "/agents/" + key;
  const url = "**" + agent + "/messages";
  const name = "quota-available.bin";
  const prompt = "Read these composer files. Web Storage is full.";
  const requests = [];
  await openDraft(vm, page, key);
  await box(page).fill(prompt);
  await select(page, name);
  const original = await untilRecord(page, key, record => record?.files.length === 1);
  await fillWebStorage(page, ["sessionStorage", "localStorage"]);
  await page.route("**" + agent + "/message-receipts/**", route => route.fulfill({ status: 404, json: {} }));
  await page.route(url, async route => {
    requests.push(route.request().postDataJSON());
    const response = await route.fetch();
    const body = await response.json();
    assert(response.ok() && body.accepted);
    if (requests.length === 1) {
      assert(!body.replayed);
      await route.abort("connectionreset");
    } else {
      assert(body.replayed);
      await route.fulfill({ response });
    }
  });
  await button(page, "Send prompt").click();
  await button(page, "Retry action").waitFor();
  assert.equal(requests.length, 1);
  assert(await page.evaluate(key => {
    const tab = sessionStorage.getItem("tycho-next.prompt-draft-tab");
    return !sessionStorage.getItem(window.TnextDraftAttachments.metadataKey("tycho-next.draft-submission:", key)) &&
      !localStorage.getItem("tycho-next.draft-submission-fallback:" + JSON.stringify([tab, key])) &&
      !localStorage.getItem("tycho-next.message-outbox:" + key);
  }, key));
  await page.reload();
  await composer(page).locator("#task-upload-list").getByText(name, { exact: true }).waitFor();
  assert.equal(await box(page).inputValue(), prompt);
  assert.deepEqual(await draftRecord(page, key), original);
  const replay = page.waitForResponse(response => response.url().endsWith(agent + "/messages"));
  await button(page, "Retry action").click();
  assert((await replay).ok());
  const done = await vm.completed(key, 1, 0);
  assert.deepEqual(requests[1], requests[0]);
  assert.equal(done.attachments.filter(item => item.title === name).length, 1);
  await untilRecord(page, key, record => !record);
  await page.reload();
  await box(page).waitFor();
  assert.equal(await box(page).inputValue(), "");
  assert.deepEqual(await list(page), []);
  assert(!(await button(page, "Retry action").isVisible()));
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(vm.workspace, "fixture-composer-files.json")))[name].bytes, [...bytes]);
  await page.evaluate(() => {
    localStorage.removeItem("fixture-actual-quota");
    sessionStorage.removeItem("fixture-actual-quota");
  });
}

async function fallbackOutbox(vm, page, denyOpen) {
  const key = await vm.create("Send with unavailable outbox storage", { start: false });
  const agent = "/agents/" + key;
  const requests = [];
  const first = "Send with working Web Storage.";
  const rejected = "Keep this rejected prompt.";
  const last = "Send this prompt once after interruption.";
  await page.addInitScript(denyOpen => {
    if (location.protocol !== "http:") return;
    const outbox = "tycho-next-attachment-outbox";
    const open = IDBFactory.prototype.open;
    IDBFactory.prototype.open = function (name, ...args) {
      if (denyOpen && name === outbox) throw new DOMException("Outbox IndexedDB blocked by fixture", "SecurityError");
      return open.call(this, name, ...args);
    };
    const put = IDBObjectStore.prototype.put;
    IDBObjectStore.prototype.put = function (...args) {
      if (this.transaction.db.name === outbox && sessionStorage.getItem("fixture-deny-outbox-writes")) {
        throw new DOMException("Outbox IndexedDB write blocked by fixture", "QuotaExceededError");
      }
      return put.apply(this, args);
    };
  }, denyOpen);
  await page.route("**" + agent + "/message-receipts/**", route => route.fulfill({ status: 404, json: {} }));
  await page.route("**" + agent + "/messages", async route => {
    const body = route.request().postDataJSON();
    requests.push(body);
    if (body.prompt === rejected) return route.fulfill({ status: 422, json: { error: "Fixture rejection" } });
    const reply = await route.fetch();
    const receipt = await reply.json();
    assert(receipt.accepted);
    if (body.prompt === first) await page.evaluate(() => sessionStorage.setItem("fixture-deny-outbox-writes", "1"));
    if (body.prompt === last && !receipt.replayed) return route.abort("connectionreset");
    await route.fulfill({ response: reply });
  });

  const send = button(page, "Send prompt");
  const retry = button(page, "Retry action");
  const response = () => page.waitForResponse(reply => new URL(reply.url()).pathname === agent + "/messages");
  await openDraft(vm, page, key);
  assert.equal(await box(page).inputValue(), "");
  await box(page).fill(first);
  const accepted = response();
  await send.click();
  assert((await accepted).ok());
  await vm.completed(key, 1, 0);
  await page.waitForFunction(() => document.querySelector("#task-turn-prompt").value === "");
  await box(page).fill(rejected);
  const declined = response();
  await send.click();
  assert.equal((await declined).status(), 422);
  await page.waitForFunction(key => JSON.parse(localStorage.getItem("tycho-next.message-outbox:" + key))?.outcome === "rejected", key);
  assert.equal(await box(page).inputValue(), rejected);
  await box(page).fill(last);
  await send.click();
  await retry.waitFor();
  assert.deepEqual(requests.map(body => body.prompt), [first, rejected, last]);
  await page.reload();
  await retry.waitFor();
  assert.equal(await box(page).inputValue(), last);
  assert(await send.isDisabled());
  await page.evaluate(() => document.querySelector("#task-composer").requestSubmit());
  assert.equal(requests.length, 3);
  const replay = response();
  await retry.click();
  assert((await (await replay).json()).replayed);
  assert.deepEqual(requests[2], requests[3]);
  await vm.completed(key, 2, 0);
  const { conversation } = await vm.json(agent + "/conversation");
  const delivered = conversation.filter(block => block.role === "user").map(block => block.content);
  assert.deepEqual(delivered.filter(prompt => [first, last, rejected].includes(prompt)), [first, last]);
  await page.reload();
  await box(page).waitFor();
  assert.equal(await box(page).inputValue(), "");
  assert(!(await retry.isVisible()));
}

async function sendWithDeniedSendState(vm, context, scope) {
  const key = await vm.create("Send when the send-state database cannot write", { start: false });
  const page = await context.newPage();
  const prompt = "Read these composer files. The send-state database is unavailable.";
  const posts = [];
  page.on("request", request => {
    if (request.method() === "POST" && new URL(request.url()).pathname === "/agents/" + key + "/messages") posts.push(request.postDataJSON());
  });
  try {
    await openDraft(vm, page, key);
    await box(page).fill(prompt);
    await select(page, "state-denied.bin");
    const original = await untilRecord(page, key, record => record?.files.length === 1);
    const unsubmittedSet = () => page.evaluate(async ({ key, setId }) => {
      const drafts = window.TnextDraftAttachments;
      return drafts.isUnsubmitted(key, await drafts.tab(), setId);
    }, { key, setId: original.setId });
    assert(await unsubmittedSet());
    // Deny the never-submitted record's own database (and, for "all", the outbox
    // database too) without touching the draft database that stores the bytes.
    await page.evaluate(scope => {
      const transaction = IDBDatabase.prototype.transaction;
      IDBDatabase.prototype.transaction = function (names, mode, ...options) {
        const blocked = mode === "readwrite" &&
          (this.name === "tycho-next-draft-send-state" || (scope === "all" && this.name === "tycho-next-attachment-outbox"));
        if (blocked) throw new DOMException("Send-state database write blocked by fixture", "UnknownError");
        return transaction.call(this, names, mode, ...options);
      };
    }, scope);
    await button(page, "Send prompt").click();
    assert.equal((await vm.completed(key, 1, 0)).last_exit_code, 0);
    assert.equal(posts.length, 1);
    assert.equal(posts[0].attachments[0].content_base64, bytes.toString("base64"));
    assert.equal(await page.locator("#task-action-error").textContent(), "");
    await page.waitForFunction(() => document.querySelector("#task-turn-prompt").value === "" &&
      !document.querySelector("#task-send-prompt").disabled);
  } finally {
    await page.close();
  }
}

async function repeatedSendWithFullSession(vm, page) {
  const key = await vm.create("Full session storage before the first draft", { start: false });
  const agent = "/agents/" + key;
  const prompts = ["First prompt with full storage.", "Second prompt with full storage."];
  const requests = [];
  await page.route("**" + agent + "/messages", route => {
    requests.push(route.request().postDataJSON());
    return route.continue();
  });
  await openDraft(vm, page, key);
  await fillWebStorage(page, ["sessionStorage"]);
  assert.equal(await page.evaluate(key => sessionStorage.getItem(window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key)), key), null);
  await page.evaluate(() => {
    const remove = IDBObjectStore.prototype.delete;
    IDBObjectStore.prototype.delete = function (key) {
      if (this.transaction.db.name === "tycho-next-attachment-outbox" && key?.[0] === "draft-submission") {
        this.transaction.abort();
        return;
      }
      return remove.call(this, key);
    };
  });
  for (const [index, prompt] of prompts.entries()) {
    await box(page).fill(prompt);
    const accepted = page.waitForResponse(reply => new URL(reply.url()).pathname === agent + "/messages");
    await button(page, "Send prompt").click();
    assert((await (await accepted).json()).accepted);
    await vm.completed(key, index + 1, 0);
    await page.waitForFunction(() => document.querySelector("#task-turn-prompt").value === "");
  }
  assert.deepEqual(requests.map(body => body.prompt), prompts);
  assert.notEqual(requests[0].client_request_id, requests[1].client_request_id);
  const { conversation } = await vm.json(agent + "/conversation");
  assert.deepEqual(conversation.filter(block => block.role === "user" && prompts.includes(block.content)).map(block => block.content), prompts);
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
    await page.locator("#task-upload-status li").filter({ hasText: "queue.bin" }).getByText("Saved on the host").waitFor();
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
        await uploadStorage(vm, page, width, height);
        await isolation(vm, context, page);
        // Use the browser's real navigation timing before the shared clock is installed.
        await fullSessionAtStartup(vm, context);
        await rejectedDraftMetadata(vm, context);
        await discardAfterFailedDelete(vm, context);
        await discardAfterFailedDelete(vm, context, true);
        await keepNewTextAfterAcceptedSend(vm, context);
        await keepNewTextAfterAcceptedSend(vm, context, "retry");
        await keepNewTextAfterAcceptedSend(vm, context, "replace");
        await keepNewTextAfterAcceptedSend(vm, context, "write-failure");
        await keepNewTextAfterAcceptedSend(vm, context, "shared-file");
        await keepNewTextAfterAcceptedSend(vm, context, "removal-record");
        await sendWhileDraftCleanupPending(vm, context);
        await sendWhileDraftCleanupPending(vm, context, "outbox-second");
        await sendWhileDraftCleanupPending(vm, context, "outbox-first");
        await sendWhileDraftCleanupPending(vm, context, "stalled-read");
        await discardWithPendingCleanup(vm, context);
        await discardWithPendingCleanup(vm, context, { timeout: true });
        await discardWithPendingCleanup(vm, context, { expiry: true });
        await discardWithPendingCleanup(vm, context, { expiry: true, full: false });
        await discardWithPendingCleanup(vm, context, { expiry: true, timeout: true });
        await discardWithFullLegacySession(vm, context);
        await discardWithRejectedSession(vm, context);
        await replaceAfterFailedDiscard(vm, context);
        await removeLastVisibleWithFullMetadata(vm, context);
        await delayedRestore(vm, page);
        await storageFailures(vm, page);
        await retry(vm, page);
        await quotaReplacement(vm, page);
        await quotaDeadline(vm, page);
        await quotaRemoval(vm, page);
        await previewExpiry(vm, page);
        const stalledPage = await context.newPage();
        try { await stalledOutbox(vm, stalledPage); } finally { await stalledPage.close(); }
        for (const fault of ["full-session", "unsaved-send", "stalled-lookup"]) {
          await restoreUnsentWithOutboxFault(vm, context, fault);
        }
        await sendWithUnreadableSession(vm, context);
        await delayedCopy(vm, context, page);
        await delayedCopy(vm, context, page, true);
        await foreignCopy(vm, context);
        await lateCopiedMetadata(vm, context, page);
        await cachedExpiry(vm, context, page);
        for (const faults of [{ receiptQuota: true }, { markerQuota: true }, { markerQuota: true, receiptQuota: true }]) {
          const source = await context.newPage();
          try { await crossTabReceipt(vm, context, source, faults); } finally { await source.close(); }
        }
        const rejected = await context.newPage();
        try { await crossTabRejection(vm, context, rejected); } finally { await rejected.close(); }
        await interruptedPreparation(vm, page);
        await reloadWithFullSession(vm, context, page);
        await fullWebStorage(vm, page);
        for (const denyOpen of [true, false]) {
          const fallback = await context.newPage();
          try { await fallbackOutbox(vm, fallback, denyOpen); } finally { await fallback.close(); }
        }
        const fullSession = await context.newPage();
        try { await repeatedSendWithFullSession(vm, fullSession); } finally { await fullSession.close(); }
        for (const scope of ["send-state", "all"]) {
          await sendWithDeniedSendState(vm, context, scope);
        }
        await queue(vm, page);
        assert.deepEqual(errors, []);
        console.log(JSON.stringify({ width, height, browser: "Chrome " + browser.version(),
          fileOnly: true, isolation: true, lateRestore: true, discard: true, expiry: true,
          partial: true, evicted: true, quota: true, denied: true, rejection: true,
          retryRequests: 2, acceptedRuns: 1, queueCleanup: true,
          quotaReplacement: true, delayedCopy: true, closedOpener: true, cachedExpiry: true, crossTabReceipt: true,
          quotaDeadline: true, quotaRemoval: true, previewExpiry: true, stalledOutbox: true, foreignCopy: true,
          markerQuota: true, crossTabRejection: true, interruptedPreparation: true, fullWebStorage: true,
          fallbackOutbox: true, repeatedSendWithFullSession: true, lateCopiedMetadata: true, reloadWithFullSession: true,
          sendWithDeniedSendState: true }));
      } finally {
        await context.close();
        await vm.stop();
        await fs.promises.rm(vm.root, { recursive: true, force: true, maxRetries: 5 });
      }
    }
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
