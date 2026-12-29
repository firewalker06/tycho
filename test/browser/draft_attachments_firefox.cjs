"use strict";

const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture } = require("../support/attachment_fixture.cjs");

const [target, source] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && source);
const firefox = process.env.TASK_FIREFOX ||
  (process.platform === "darwin" ? "/Applications/Firefox.app/Contents/MacOS/firefox" : "firefox");
const bytes = [0, 128, 255, 3, 10, 13, 10];
const prompt = "Keep this draft in the original Firefox tab.";
const filename = "firefox-draft.bin";

async function withFirefox(operation) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), "tycho-firefox-"));
  const child = spawn(firefox, ["--headless", "--no-remote", "--profile", profile,
    "--remote-debugging-port", "0", "about:blank"], { env: { ...process.env, MOZ_REMOTE_ALLOW_SYSTEM_ACCESS: "1" } });
  const exited = once(child, "exit").catch(() => {});
  child.stdout.resume();
  let socket;
  try {
    const url = await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error("Firefox did not start")), 25000);
      let log = "";
      child.stderr.on("data", chunk => {
        log += chunk;
        const address = /WebDriver BiDi listening on (ws:\/\/[^\s]+)/.exec(log);
        if (address) {
          clearTimeout(timeout);
          resolve(address[1] + "/session");
        }
      });
      function failed(error) {
        clearTimeout(timeout);
        reject(error);
      }
      child.once("error", failed);
      child.once("exit", code => failed(new Error("Firefox exited with " + code + "\n" + log)));
    });
    socket = new WebSocket(url);
    await new Promise((resolve, reject) => {
      socket.addEventListener("open", resolve, { once: true });
      socket.addEventListener("error", reject, { once: true });
    });
    const pending = new Map();
    let sequence = 0;
    socket.addEventListener("message", event => {
      const reply = JSON.parse(event.data);
      pending.get(reply.id)?.(reply);
    });
    async function send(method, params) {
      const id = ++sequence;
      let timeout;
      try {
        return await new Promise((resolve, reject) => {
          timeout = setTimeout(() => reject(new Error("Firefox BiDi timed out at " + method)), 18000);
          pending.set(id, reply => {
            if (reply.type === "error") reject(new Error(method + ": " + reply.message));
            else resolve(reply.result);
          });
          socket.send(JSON.stringify({ id, method, params }));
        });
      } finally {
        clearTimeout(timeout);
        pending.delete(id);
      }
    }
    const session = await send("session.new", { capabilities: {} });
    return await operation(send, session.capabilities.browserVersion);
  } finally {
    socket?.close();
    if (child.exitCode === null && child.pid) {
      child.kill();
      await Promise.race([exited, delay(3000)]);
      if (child.exitCode === null && child.signalCode === null) {
        child.kill("SIGKILL");
        await exited;
      }
    }
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
  }
}

async function check(send, version, width, height) {
  const vm = await fixture(target, path.resolve(source));
  let foreign;
  try {
    await vm.start();
    const key = await vm.create("Firefox draft recovery", { start: false });
    const url = vm.base + "/ui#agent/" + key;
    const foreignPage = http.createServer((request, response) => {
      response.writeHead(200, { "Content-Type": "text/html" }).end("<title>Another origin</title>");
    });
    foreign = foreignPage;
    foreign.listen(0, "127.0.0.1");
    await once(foreign, "listening");
    const outside = "http://localhost:" + foreign.address().port + "/";
    const { context } = await send("browsingContext.create", { type: "tab" });
    async function size(target) {
      await send("browsingContext.setViewport", { context: target, viewport: { width, height }, devicePixelRatio: 1 });
    }
    async function activate(target, destination) {
      await send("browsingContext.navigate", { context: target, url: destination, wait: "complete" });
    }
    async function evaluate(target, expression) {
      const reply = await send("script.evaluate", { target: { context: target }, expression, awaitPromise: true,
        serializationOptions: { maxObjectDepth: 5 } });
      assert.equal(reply.type, "success", JSON.stringify(reply));
      if (reply.result.type === "string") return JSON.parse(reply.result.value);
      return reply.result.value;
    }
    async function observe(target) {
      return evaluate(target, `(() => {
        const loaded = document.readyState === "complete";
        if (!location.href.startsWith(${JSON.stringify(vm.base + "/")})) return JSON.stringify({ url: location.href, loaded });
        return JSON.stringify({
        url: location.href, loaded, size: [innerWidth, innerHeight], name: window.name,
        ready: Boolean(document.querySelector("#task-composer:not([hidden])") && document.querySelector("[data-agent-result]")),
        disabled: document.querySelector("#task-send-prompt")?.disabled,
        text: document.querySelector("#task-turn-prompt")?.value,
        files: [...document.querySelectorAll("#task-upload-list li span")].map(item => item.textContent),
        locations: [...document.querySelectorAll(".upload-location")].map(item => item.textContent),
        retry: !document.querySelector("#task-action-retry")?.hidden,
        waiting: Boolean(window.releaseUpload),
        id: window.reviewStart?.origin === location.origin ? sessionStorage.getItem("tycho-next.prompt-draft-tab") : null,
        initialName: window.reviewStart?.name,
        initialTab: window.reviewStart?.tab, initialDeparture: window.reviewStart?.departure, referrer: document.referrer,
        type: performance.getEntriesByType("navigation")[0]?.type,
        discarded: "wasDiscarded" in document ? document.wasDiscarded : null,
        activation: window.navigation?.activation?.navigationType,
        historyState: history.state, opener: Boolean(window.opener),
        });
      })()`);
    }
    async function waitFor(target, condition) {
      for (let count = 0; count < 250; count++) {
        const state = await observe(target);
        if (condition(state)) return state;
        await delay(30);
      }
      assert.fail("Firefox draft state did not settle: " + JSON.stringify(await observe(target)));
    }
    async function rawBytes(target, tab) {
      return evaluate(target, `(async () => {
        const db = await new Promise((resolve, reject) => {
          const open = indexedDB.open("tycho-next-draft-attachments");
          open.onsuccess = () => resolve(open.result);
          open.onerror = () => reject(open.error);
        });
        try {
          const row = await new Promise(resolve => {
            const get = db.transaction("drafts").objectStore("drafts").get(${JSON.stringify([tab, key])});
            get.onsuccess = () => resolve(get.result);
          });
          return JSON.stringify(await Promise.all((row?.files || []).map(async file => ({
            name: file.name, type: file.type, bytes: [...new Uint8Array(await file.arrayBuffer())]
          }))));
        } finally { db.close(); }
      })()`);
    }

    await send("script.addPreloadScript", { functionDeclaration: `() => {
      if (location.origin !== ${JSON.stringify(vm.base)}) return;
      window.reviewStart = { origin: location.origin, name: window.name, tab: sessionStorage.getItem("tycho-next.prompt-draft-tab"),
        departure: sessionStorage.getItem("tycho-next.prompt-draft-departure") };
      localStorage.setItem("hq.remote.token", ${JSON.stringify(vm.token)});
    }` });
    const expectedFile = { name: filename, type: "application/octet-stream", bytes };
    async function stage(target) {
      await size(target);
      await activate(target, url);
      const initial = await waitFor(target, state => state.ready && state.id && state.disabled === false);
      assert.deepEqual(initial.size, [width, height]);
      await evaluate(target, `(() => {
        const prompt = document.querySelector("#task-turn-prompt");
        prompt.value = ${JSON.stringify(prompt)};
        prompt.dispatchEvent(new Event("input", { bubbles: true }));
        const picker = document.querySelector("#task-composer input[type=file]");
        const selection = new DataTransfer();
        selection.items.add(new File([Uint8Array.from(${JSON.stringify(bytes)})], ${JSON.stringify(filename)}, {type:"application/octet-stream"}));
        picker.files = selection.files;
        picker.dispatchEvent(new Event("change", { bubbles: true }));
        return true;
      })()`);
      for (let index = 0; index < 150; index++) {
        if ((await rawBytes(target, initial.id)).length) break;
        await delay(25);
      }
      assert.deepEqual(await rawBytes(target, initial.id), [expectedFile]);
      return initial;
    }
    const initial = await stage(context);
    await send("browsingContext.reload", { context, wait: "complete" });
    const reloaded = await waitFor(context, state => state.ready && state.disabled === false);
    assert.equal(reloaded.text, prompt);
    assert.deepEqual(reloaded.files, [filename]);
    assert.deepEqual(reloaded.locations, ["Saved only in this browser"]);

    for (const method of ["link", "noreferrer", "address"]) {
      await evaluate(context, `setTimeout(() => location.assign(${JSON.stringify(outside)}), 0)`);
      await waitFor(context, state => state.url === outside);
      if (method === "address") await activate(context, url);
      else await evaluate(context, `setTimeout(() => {
        const link = document.createElement("a");
        link.href = ${JSON.stringify(url)};
        link.rel = ${JSON.stringify(method === "noreferrer" ? "noreferrer" : "")};
        document.body.append(link);
        link.click();
      }, 0)`);
      const returned = await waitFor(context, state => state.url === url && state.ready && state.disabled === false);
      assert.deepEqual(returned.size, [width, height]);
      assert.equal(returned.initialName, "");
      assert.equal(returned.initialTab, initial.id);
      if (method !== "link") assert.equal(returned.referrer, "");
      assert.equal(returned.text, prompt, JSON.stringify({ method, returned }));
      assert.equal(returned.id, initial.id);
      assert.deepEqual(returned.files, [filename]);
      assert.deepEqual(await rawBytes(context, initial.id), [expectedFile]);
    }

    const { context: fresh } = await send("browsingContext.create", { type: "tab" });
    await size(fresh);
    await activate(fresh, url);
    const isolated = await waitFor(fresh, state => state.ready && state.id && state.disabled === false);
    assert.notEqual(isolated.id, initial.id);
    assert.equal(isolated.text, "");
    assert.deepEqual(isolated.files, []);
    assert.deepEqual(await rawBytes(fresh, isolated.id), []);
    await send("browsingContext.close", { context: fresh });
    await evaluate(context, `setTimeout(() => location.assign(${JSON.stringify(outside)}), 0)`);
    await waitFor(context, state => state.url === outside);
    const { contexts } = await send("browsingContext.getTree", {});
    await evaluate(context, `Boolean(window.open(location.href))`);
    const { contexts: withPopup } = await send("browsingContext.getTree", {});
    const { context: popup } = withPopup.find(item => !contexts.some(before => before.context === item.context));
    await waitFor(popup, state => state.url === outside);
    await size(popup);
    await send("browsingContext.close", { context });
    await evaluate(popup, `setTimeout(() => {
      history.pushState({}, "", "#details");
      history.pushState({}, "", "#reopen");
      location.assign(${JSON.stringify(url)});
    }, 0)`);
    const copied = await waitFor(popup, state => state.url === url && state.ready && state.disabled === false);
    assert.equal(copied.initialTab, null);
    assert.notEqual(copied.id, initial.id);
    assert.equal(copied.text, "");
    assert.deepEqual(copied.files, []);
    assert.deepEqual(await rawBytes(popup, initial.id), [expectedFile]);
    await send("browsingContext.close", { context: popup });

    // Both native paths can restore a copy of the session namespace. The page
    // must leave ambiguous metadata intact and must not show its contents.
    const { contexts: chrome } = await send("browsingContext.getTree", { "moz:scope": "chrome" });
    const browser = chrome.find(item => item.url === "chrome://browser/content/browser.xhtml");
    assert(browser);
    const browserAction = expression => evaluate(browser.context, expression);
    const nativeResults = {};
    for (const action of ["discard", "duplicate", "duplicateFromForeign", "duplicateWithMarker"]) {
      const { context: source } = await send("browsingContext.create", { type: "tab" });
      const staged = await stage(source);
      const savedKey = await evaluate(source, `JSON.stringify(window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", ${JSON.stringify(key)}))`);
      await evaluate(source, `history.replaceState({ probe: "original history" }, "")`);
      await send("browsingContext.activate", { context: source });
      let returned = source;
      if (action === "discard") {
        await browserAction(`(globalThis.fixtureDraftTab = gBrowser.selectedTab, true)`);
        const { context: background } = await send("browsingContext.create", { type: "tab" });
        await send("browsingContext.activate", { context: background });
        assert(await browserAction(`gBrowser.discardBrowser(fixtureDraftTab) && fixtureDraftTab.hasAttribute("pending")`));
        await browserAction(`(gBrowser.selectedTab = fixtureDraftTab, delete globalThis.fixtureDraftTab, true)`);
        await send("browsingContext.close", { context: background });
      } else {
        if (action === "duplicateWithMarker") {
          await evaluate(source, `setTimeout(() => location.assign(${JSON.stringify(outside)}), 0)`);
          await waitFor(source, state => state.url === outside);
        } else if (action === "duplicateFromForeign") await activate(source, outside);
        // A duplicate opened on the app origin can copy its namespace even
        // when the preceding history entry is on another origin.
        const duplicateUrl = action === "duplicateFromForeign" ? outside : vm.base + "/fixture-no-app";
        if (duplicateUrl !== outside) await activate(source, duplicateUrl);
        await send("browsingContext.activate", { context: source });
        const { contexts: before } = await send("browsingContext.getTree", {});
        await browserAction(`(gBrowser.duplicateTab(gBrowser.selectedTab), true)`);
        const { contexts: after } = await send("browsingContext.getTree", {});
        returned = after.find(item => !before.some(tab => tab.context === item.context)).context;
        await send("browsingContext.activate", { context: returned });
        await waitFor(returned, state => state.url === duplicateUrl && state.loaded);
        await size(returned);
        await send("browsingContext.close", { context: source });
        await send("browsingContext.traverseHistory", { context: returned, delta: action === "duplicateWithMarker" ? -2 : -1 });
      }
      // Discard and Back can replace the browsing context before the document loads.
      for (let count = 0; count < 250; count++) {
        const { contexts } = await send("browsingContext.getTree", {});
        const loaded = contexts.find(item => item.url === url);
        if (loaded) {
          returned = loaded.context;
          break;
        }
        await delay(30);
      }
      const state = await waitFor(returned, state => state.url === url && state.ready && state.disabled === false);
      const savedDraft = await evaluate(returned, `JSON.stringify(sessionStorage.getItem(${JSON.stringify(savedKey)}))`);
      if (action === "discard" || action === "duplicate" || state.initialTab) {
        assert.equal(state.initialTab, staged.id, action);
        assert.equal(JSON.parse(savedDraft).text, prompt, action);
      }
      assert.notEqual(state.id, staged.id);
      assert.equal(state.text, "", JSON.stringify({ action, state }));
      assert.deepEqual(state.files, [], action);
      assert.deepEqual(await rawBytes(returned, staged.id), [expectedFile]);
      nativeResults[action] = { windowName: state.initialName, referrer: state.referrer, type: state.type,
        discarded: state.discarded, activation: state.activation, historyState: state.historyState,
        opener: state.opener, departure: state.initialDeparture, metadataPreserved: JSON.parse(savedDraft)?.text === prompt, originalBytes: true };
      await send("browsingContext.close", { context: returned });
    }
    assert.deepEqual(nativeResults.discard, nativeResults.duplicate);

    const { context: upload } = await send("browsingContext.create", { type: "tab" });
    await stage(upload);
    await evaluate(upload, `(() => {
      const prompt = document.querySelector("#task-turn-prompt");
      prompt.value = "Read these composer files.";
      prompt.dispatchEvent(new Event("input", { bubbles: true }));
      const fetch = window.fetch;
      window.fetch = (url, options) => url.endsWith("/messages") ?
        Promise.reject(new TypeError("Offline")) : fetch(url, options);
      document.querySelector("#task-send-prompt").click();
    })()`);
    await waitFor(upload, state => state.retry);
    await send("browsingContext.reload", { context: upload, wait: "complete" });
    const offline = await waitFor(upload, state => state.retry && state.locations.length);
    assert.deepEqual(offline.locations, ["Saved only in this browser"]);
    await evaluate(upload, `(() => {
      const fetch = window.fetch;
      window.fetch = async (url, options) => {
        if (url.includes("/message-receipts/")) return new Response("{}", { status: 404 });
        const response = await fetch(url, options);
        if (url.endsWith("/messages")) await new Promise(resolve => { window.releaseUpload = resolve; });
        return response;
      };
      document.querySelector("#task-action-retry").click();
    })()`);
    const waiting = await waitFor(upload, state => state.waiting);
    assert.deepEqual(waiting.locations, offline.locations);
    await evaluate(upload, "window.releaseUpload()");
    const confirmed = await waitFor(upload, state => !state.disabled && !state.files.length);
    assert.deepEqual(confirmed.locations, ["Saved on the host"]);
    await send("browsingContext.reload", { context: upload, wait: "complete" });
    const refreshed = await waitFor(upload, state => state.ready && !state.disabled);
    assert.deepEqual(refreshed.locations, confirmed.locations);
    const done = await vm.completed(key, 1, 0);
    assert.equal(done.run_count, 1);
    assert.equal(done.attachments.filter(item => item.title === filename).length, 1);
    await send("browsingContext.close", { context: upload });
    console.log(JSON.stringify({ firefox: version, width, height, originReturn: true, noReferrerReturn: true,
      addressReturn: true, exactStoredBytes: true, freshTab: true, foreignPopupIsolated: true, nativeResults }));
  } finally {
    if (foreign) await new Promise(resolve => foreign.close(resolve));
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true, maxRetries: 5 });
  }
}

(async () => {
  for (const [width, height] of [[1440, 900], [390, 844]]) {
    await withFirefox((send, version) => check(send, version, width, height));
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
