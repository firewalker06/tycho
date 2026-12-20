"use strict";

const { writeAgent } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/attachment_fixture.cjs");

const [target, product] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && product, "Pass --ruby SERVER or --binary EXECUTABLE");
const key = "atlas-agent-000000000000000000001042";
const run = "00000000-0000-4000-8000-000000001042";
const stamp = "2025-01-01T12:00:00Z";
const agentHash = "#agent/" + key;
const summaryHash = agentHash + "/summary/" + run;

function seed({ state, workspace, env }) {
  const transcript = Array.from({ length: 32 }, (_, index) => ({
    kind: "message", role: "assistant", content: "Reading marker " + (index + 1), created_at: stamp,
  }));
  const agent = { key, name: "Atlas reading fixture", project_key: "atlas", agent: "codex", workspace,
    phase: "finished", result: "success", summary: "Saved Atlas result", current_run_id: run, run_count: 1,
    prompt: "Review Atlas.", revision: 1, created_at: stamp, updated_at: stamp, started_at: stamp,
    finished_at: stamp, transcript };
  fs.mkdirSync(path.join(state, "agent-runs"), { mode: 0o700 });
  writeAgent(path.join(state, "agent-runs", key + ".json"), JSON.stringify(agent), { mode: 0o600 });
  Object.assign(env, { TNEXT_HOST: "127.0.0.1", TNEXT_CODEX: "/usr/bin/false", TNEXT_GH_BIN: "/usr/bin/false" });
}

async function rendered(page) {
  await page.evaluate(async () => {
    await document.fonts.ready;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  });
}

function position(scroll) {
  return scroll.evaluate(pane => {
    const viewport = pane.getBoundingClientRect();
    const marker = [...pane.querySelectorAll(".task-message-content p")].find(line => {
      const bounds = line.getBoundingClientRect();
      return bounds.top >= viewport.top && bounds.bottom <= viewport.bottom;
    });
    return { top: pane.scrollTop, max: pane.scrollHeight - pane.clientHeight,
      marker: marker?.textContent, offset: marker && marker.getBoundingClientRect().top - viewport.top };
  });
}

async function clickAtHit(page, link, label) {
  await link.scrollIntoViewIfNeeded();
  const hit = await link.evaluate(element => {
    const { left, right, top, bottom } = element.getBoundingClientRect();
    const x = (Math.max(0, left) + Math.min(innerWidth, right)) / 2;
    for (let y = Math.max(0, top) + 2; y < Math.min(innerHeight, bottom); y += 4) {
      if (element.contains(document.elementFromPoint(x, y))) return { x, y };
    }
    return null;
  });
  assert(hit, "No pointer hit reaches " + label);
  await link.evaluate(element => {
    window.historyLinkClicked = false;
    element.addEventListener("click", event => { window.historyLinkClicked = event.isTrusted && event.detail > 0; }, { once: true });
  });
  await page.mouse.click(hit.x, hit.y);
  assert(await page.evaluate(() => window.historyLinkClicked), label + " must receive the trusted click");
  console.log(JSON.stringify({ label, hit }));
}

async function check(browser, vm, width, height) {
  const phone = width === 390;
  const context = await browser.newContext({
    viewport: { width, height }, isMobile: phone, hasTouch: phone, colorScheme: "light", serviceWorkers: "block",
  });
  const outside = [];
  const errors = [];
  const release = Promise.withResolvers();
  let holdForward = false;
  try {
    await context.route("**/*", async route => {
      const url = new URL(route.request().url());
      if (url.origin !== vm.base) {
        outside.push(url.origin);
        await route.abort();
        return;
      }
      if (holdForward && url.pathname === "/ui/fragments/agents/" + key) await release.promise;
      await route.continue();
    });
    await context.routeWebSocket("**/*", socket => {
      if (socket.url() === vm.base.replace("http:", "ws:") + "/live") socket.connectToServer();
      else { outside.push(socket.url()); socket.close(); }
    });
    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    page.on("pageerror", error => errors.push(error.message));
    const view = kind => page.locator('#task-agent-view[data-agent-selected="' + kind + '"] [data-agent-pane="' + kind + '"]:not([hidden])');
    const scroll = view("conversation").locator(".task-conversation-scroll");
    const summaryResult = view("summary").getByText("Saved Atlas result", { exact: true });
    const conversationLink = page.getByRole("group", { name: "Side Conversations", exact: true })
      .getByRole("link", { name: "Conversation", exact: true });
    const selected = async (kind, hash) => {
      await page.waitForURL(url => url.hash === hash);
      await view(kind).waitFor();
    };
    await page.goto(vm.base + "/ui" + agentHash);
    await selected("conversation", agentHash);
    await rendered(page);
    const full = view("conversation").getByRole("link", { name: "Open full summary", exact: true });
    if (phone) await full.press("Enter");
    else await clickAtHit(page, full, "Open full summary");
    await selected("summary", summaryHash);
    await summaryResult.waitFor();
    if (phone) {
      for (let i = 0; i < 60 && !(await conversationLink.evaluate(link => link === document.activeElement)); i++) {
        await page.keyboard.press("Tab");
      }
      assert(await conversationLink.evaluate(link => link === document.activeElement), "Tab must reach Conversation");
      await page.keyboard.press("Enter");
    } else await clickAtHit(page, conversationLink, "Conversation");
    await selected("conversation", agentHash);
    await page.locator("#task-agent-status").waitFor({ state: "hidden" });
    await rendered(page);

    await scroll.hover();
    await page.mouse.wheel(0, -330);
    await page.waitForFunction(() => {
      const pane = document.querySelector(".task-conversation-scroll");
      return pane.scrollTop > 0 && pane.scrollHeight - pane.clientHeight - pane.scrollTop > 240;
    });
    await rendered(page);
    const before = await position(scroll);
    assert(before.marker && before.max - before.top > 240, JSON.stringify(before));
    await page.goBack();
    await selected("summary", summaryHash);
    await summaryResult.waitFor();
    await page.locator("#task-agent-status").waitFor({ state: "hidden" });
    if (phone) assert.equal(await page.locator(".task-conversation-scroll").count(), 0, "Back parks Conversation");

    holdForward = true;
    const fragment = page.waitForResponse(response => response.ok() && new URL(response.url()).pathname === "/ui/fragments/agents/" + key);
    await page.goForward();
    await selected("conversation", agentHash);
    const immediate = await position(scroll);
    release.resolve();
    assert.equal(await (await fragment).finished(), null);
    await page.locator("#task-agent-status").waitFor({ state: "hidden" });
    await rendered(page);
    const settled = await position(scroll);
    console.log(JSON.stringify({ width, height, before, immediate, settled }));
    for (const reading of [immediate, settled]) {
      assert.equal(reading.marker, before.marker, "Forward must keep the same reading marker");
      assert(Math.abs(reading.offset - before.offset) <= 1, "Forward must keep the marker at the same offset");
    }
    assert.equal(await conversationLink.getAttribute("aria-current"), "page");
    assert(await conversationLink.evaluate(link => link === document.activeElement), "Forward must keep Conversation focus");
    await scroll.hover();
    await page.mouse.wheel(0, 9000);
    await page.waitForFunction(() => {
      const pane = document.querySelector(".task-conversation-scroll");
      return pane.scrollHeight - pane.clientHeight - pane.scrollTop <= 1;
    });
    const bottom = await position(scroll);
    await page.setViewportSize({ width, height: height - 64 });
    await rendered(page);
    const resized = await position(scroll);
    console.log(JSON.stringify({ width, bottom, resized }));
    assert(resized.max > bottom.max && resized.max - resized.top <= 1, "Conversation at the bottom must follow a pane resize");
    assert.deepEqual(outside, []);
    assert.deepEqual(errors, []);
  } finally {
    release.resolve();
    await context.close();
  }
}

(async () => {
  const vm = await fixture(target, path.resolve(product), { configure: seed });
  let browser;
  try {
    await vm.start();
    browser = await chromium.launch({
      executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      args: ["--disable-background-networking", "--disable-sync", "--disable-component-update"],
    });
    for (const [width, height] of [[390, 844], [1440, 1000]]) await check(browser, vm, width, height);
  } finally {
    try { await browser?.close(); } finally {
      await vm.stop();
      fs.rmSync(vm.root, { recursive: true, force: true });
    }
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
