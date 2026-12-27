"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const { EventEmitter, once } = require("node:events");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/attachment_fixture.cjs");

(async () => {
  const [mode, product] = process.argv.slice(2);
  assert(["--ruby", "--binary"].includes(mode));
  const host = await fixture(mode, product);
  let browser;
  try {
    host.write("hold-initial", "");
    const split = process.env.TYCHO_SPLIT_CONTEXT === "1";
    if (split) host.write("split-context", "");
    await host.start();
    const key = await host.create("Atlas release report");
    for (let i = 0; i < 100 && !fs.existsSync(host.workspace + "/fixture-launch"); i++) await delay(80);
    assert(fs.existsSync(host.workspace + "/fixture-launch"));
    browser = await chromium.launch({ executablePath: process.env.ENTRY_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
    for (const width of [1440, 390]) {
      const context = await browser.newContext({ viewport: { width, height: width === 390 ? 844 : 900 },
        isMobile: width === 390, hasTouch: width === 390, reducedMotion: "reduce" });
      await context.addInitScript(() => {
        window.SpeechRecognition = class {
          start() { window.testRecognition = this; }
          stop() { this.onend?.(); }
          abort() { this.onend?.(); }
        };
      });
      const page = await context.newPage();
      const live = new EventEmitter();
      const nextStream = () => once(live, "connected", { signal: AbortSignal.timeout(15000) });
      await page.routeWebSocket("**/live", socket => {
        const upstream = socket.connectToServer();
        let ready = false;
        upstream.onMessage(data => {
          if (!ready && String(data).includes('action="tycho_state"')) {
            ready = true;
            live.emit("connected", socket);
          }
          socket.send(data);
        });
      });
      await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), host.token);
      const connected = nextStream();
      await page.goto(host.base + "/ui#agent/" + key);
      const [[stream]] = await Promise.all([connected]);
      await page.locator("[data-agent-panel-controls] > :not([hidden])").first().waitFor();
      const names = await page.locator("[data-agent-panel-controls] > :not([hidden])").allTextContents();
      assert.deepEqual(names.map(name => name.trim()).slice(0, 4), ["Conversation", "Summary", "Focus", "Review"]);
      const pane = page.locator("#task-conversation");
      const group = pane.locator(".task-event-group").first();
      await group.waitFor();
      if (split) {
        await pane.getByText("Page message 48", { exact: true }).waitFor();
        assert.equal(await group.locator("[data-event-count]").textContent(), "1 prompt");
        await group.locator(":scope > summary").click();
        await page.locator(".task-conversation-scroll").evaluate(node => { node.scrollTop = 0; });
        await pane.locator('#task-messages[data-first="0"]').waitFor();
        assert.equal(await pane.locator(".task-event-group").count(), 1);
        await group.getByText("Collect the attachment examples.", { exact: true }).waitFor();
        await group.locator(":scope > summary").click();
      }
      assert.match(await group.locator(":scope > summary").textContent(), /System context.*1 event \/ system/is);
      assert.equal(await pane.locator('.task-message-card[data-message-role="user"]:visible').count(), 0);
      assert.equal(await group.locator('[data-message-role="system"]').count(), 1);
      assert.equal(await group.locator('[data-message-role="user"]').count(), 1);
      await group.locator(":scope > summary").click();
      await group.getByText("Collect the attachment examples.", { exact: true }).waitFor();
      await group.locator(":scope > summary").click();
      assert.equal(await page.locator("#connection-text").textContent(), "Running / Host / Atlas / codex");
      const titleBounds = await page.locator("#title").boundingBox();
      const copyBounds = await page.locator("#task-copy-session").boundingBox();
      assert(copyBounds.x - (titleBounds.x + titleBounds.width) >= 8, "copy icon has space after the title");
      if (width === 1440) await page.locator("#primary-nav").getByText("Agents", { exact: true }).waitFor();
      await pane.getByText("Agent is working", { exact: true }).waitFor();
      const speech = page.locator("#task-speech");
      assert.equal(await speech.isEnabled(), true, "speech is available during a run");
      await speech.click();
      await page.evaluate(() => window.testRecognition.onresult({ results: [Object.assign([{ transcript: "Queued by speech" }], { isFinal: true })] }));
      await speech.click();
      assert.match(await page.locator("#task-turn-prompt").inputValue(), /Queued by speech/);
      const queued = page.waitForResponse(response => response.url().includes("/messages") && response.request().method() === "POST");
      await page.getByRole("button", { name: "Queue", exact: true }).click();
      assert((await queued).ok(), "the dictated prompt is queued during the run");
      await page.getByLabel("Agent running", { exact: true }).waitFor();
      const running = await page.getByLabel("Agent running", { exact: true }).boundingBox();
      const queue = await page.getByRole("button", { name: "Queue", exact: true }).boundingBox();
      assert(queue.x - (running.x + running.width) <= 10, "the running indicator sits beside Queue");
      const stop = page.getByRole("button", { name: "Stop", exact: true });
      await stop.waitFor();
      const stopBounds = await stop.boundingBox();
      const dockBounds = await page.locator("#task-agent-dock").boundingBox();
      assert(stopBounds.x + stopBounds.width > dockBounds.x + dockBounds.width - 20, "Stop is at the dock's right edge");
      if (width === 390) {
        const tabs = await page.locator("#task-agent-dock .task-side-controls").boundingBox();
        assert(stopBounds.y >= tabs.y && stopBounds.y + stopBounds.height <= tabs.y + tabs.height,
          "phone Stop is on the same row as the Conversation tabs");
        assert(stopBounds.x >= tabs.x + tabs.width, "phone Stop does not cover the tabs");
        const summary = await page.locator('#task-agent-dock [data-panel-toggle="summary"]').boundingBox();
        assert(summary.x + summary.width <= tabs.x + tabs.width + 1, `phone Summary is fully visible beside Stop: ${JSON.stringify({ summary, tabs, stopBounds })}`);
      }
      await context.setOffline(true);
      await stream.close();
      await Promise.all([nextStream(), context.setOffline(false)]);
      await page.getByText("Agent is working", { exact: true }).waitFor();
      assert.match(await pane.locator(".task-event-group > summary").first().textContent(), /System context.*1 event \/ system/is);
      assert.equal(await page.getByRole("button", { name: "Stop", exact: true }).count(), 1);
      assert.equal(await pane.locator('[data-conversation-marker="running"]').count(), 1);
      assert.equal(await page.getByLabel("Agent running", { exact: true }).count(), 1);
      assert.equal(await speech.isEnabled(), true, "speech remains available after reconnect");
      if (width === 390) {
        await stop.click();
        await page.locator('[data-agent-result][data-status="stopped"]').waitFor();
        await stop.waitFor({ state: "hidden" });
        await page.waitForFunction(() => document.querySelector("#connection-text").textContent.startsWith("Stopped /"));
        assert.equal(await page.getByLabel("Agent running", { exact: true }).isHidden(), true);
      }
      console.log(`${width}px active run and reconnect passed`);
      await context.close();
    }
  } finally {
    await browser?.close();
    await host.stop();
    fs.rmSync(host.root, { recursive: true, force: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
