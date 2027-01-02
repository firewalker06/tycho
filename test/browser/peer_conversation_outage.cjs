"use strict";

const { readAgent, writeAgent } = require("../support/local_state.cjs");
const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { fixture } = require("./connected_servers_browser.cjs");
const { checkCatchUp } = require("./peer_conversation_catchup.cjs");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");
const { browserContext } = require("./original_access.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT ||
  require.resolve("playwright", { paths: [process.cwd()] }));

async function check(browser, mode, executable, root, width, height) {
  const host = await fixture(mode, executable, path.join(root, "host"), "Host Atlas", "host-conversation", false);
  const peer = await fixture(mode, executable, path.join(root, "peer"), "Peer Atlas", "peer-conversation", false);
  const context = await browserContext(browser, host.base, width, height, { colorScheme: "light", timezoneId: "Asia/Jakarta" });
  const token = randomUUID();
  const prompt = "Read the synthetic peer case";
  const reply = "The synthetic peer case is complete";
  const draft = "Keep this draft on the peer";
  const runId = randomUUID();
  const errors = [];
  const page = await context.newPage();
  await page.clock.setFixedTime(new Date("2026-01-02T03:00:00Z"));
  await page.addInitScript(theme => localStorage.setItem("hq.remote.appearance", theme), width === 390 ? "dark" : "light");
  page.setDefaultTimeout(12000);
  page.on("pageerror", error => errors.push(error.stack || error.message));
  const retry = page.getByRole("button", { name: "Retry", exact: true });
  const status = page.locator("#task-agent-status");
  const input = page.getByRole("textbox", { name: "Prompt", exact: true });
  const heading = name => page.getByRole("heading", { name, exact: true });
  const archive = page.getByRole("menuitem", { name: "Archive agent", exact: true });
  const actions = page.getByLabel("Conversation actions", { exact: true }).and(page.locator("summary"));
  let peerStarted, releaseFailure, interceptFailure, heldFailure;

  async function capture(name) {
    if (!process.env.PEER_RECOVERY_CAPTURES) return;
    assert.equal(await page.locator("html").getAttribute("data-appearance"), width === 390 ? "dark" : "light");
    await page.screenshot({ path: path.join(process.env.PEER_RECOVERY_CAPTURES, width + "-" + name + ".png") });
  }

  try {
    await host.start();
    const creation = await host.api("/agents", "POST",
      { project_key: "atlas", name: "Host Agent", prompt: "Local identity", start: false });
    assert.equal(creation.status, 201);
    const { agent } = await creation.json();
    const record = path.join("agent-runs", agent.key + ".json");
    const local = JSON.parse(readAgent(path.join(host.root, record)));
    const now = new Date().toISOString();
    fs.mkdirSync(path.join(peer.root, "agent-runs"), { mode: 0o700 });
    writeAgent(path.join(peer.root, record), JSON.stringify({
      ...local, name: "Peer Agent", workspace: peer.workspace, phase: "finished", prompt: "Set up the peer fixture",
      result: "no_action_needed", started_at: now, finished_at: now, current_run_id: runId,
      run_count: 1, last_exit_code: 0, summary: "Synthetic peer result",
      transcript: [{ kind: "message", role: "user", content: prompt, created_at: "2026-01-01T18:30:00Z" },
        { kind: "message", role: "assistant", content: reply }],
    }), { mode: 0o600 });
    await peer.start(token);
    const added = await host.api("/servers", "POST", { name: "Private peer", url: peer.base, token });
    assert.equal(added.status, 201);
    const { server } = await added.json();
    const localHash = "#agent/" + encodeURIComponent(agent.key);
    const peerKey = server.key + "/" + agent.key;
    const peerHash = "#agent/" + encodeURIComponent(peerKey);
    const projectHash = "#project/" + encodeURIComponent(server.key + "/atlas");
    const ownerBase = host.base + "/servers/" + server.key;
    const ownerRead = ownerBase + "/ui/fragments/agents/" + agent.key;
    const ownerDetail = ownerBase + "/agents/" + agent.key;
    const isOwnerRead = url => url.href === ownerRead || url.href === ownerDetail;
    const savedDraft = () => page.evaluate(key => JSON.parse(sessionStorage.getItem(window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key))), peerKey);
    const verifyPeer = async () => {
      await heading("Peer Agent").waitFor();
      const conversation = page.locator("#task-conversation");
      await conversation.getByText(reply, { exact: true }).waitFor();
      const stamp = conversation.locator('time[datetime="2026-01-01T18:30:00Z"]');
      assert.equal(await stamp.getAttribute("title"), "2026-01-02 01:30:00 Asia/Jakarta");
      assert.equal(await stamp.innerText(), "Today 01:30");
      const text = await conversation.innerText();
      assert.ok(text.includes(prompt) && text.indexOf(prompt) < text.indexOf(reply));
      assert.equal(await conversation.getByText(prompt, { exact: true }).count(), 1);
      assert.equal(await conversation.getByText(reply, { exact: true }).count(), 1);
      assert.equal(await page.locator("[data-agent-result]").getAttribute("data-run-id"), runId);
      assert.ok((await page.locator("[data-conversation-project]").getAttribute("href")).startsWith(projectHash));
      assert.equal(new URL(page.url()).hash, peerHash);
      assert.equal(await heading("Host Agent").count(), 0);
    };
    const reader = status.locator("svg");
    async function checkReader(name) {
      await reader.waitFor();
      assert.equal(await status.locator(".sr-only").textContent(), "Loading agent…");
      assert.equal(await reader.getAttribute("aria-hidden"), "true");
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
      await page.emulateMedia({ reducedMotion: "reduce" });
      await page.waitForFunction(() => !document.querySelector("#task-agent-status svg").getAnimations({ subtree: true }).length);
      await capture(name);
      await page.emulateMedia({ reducedMotion: "no-preference" });
      await page.waitForFunction(() => document.querySelector(".fred-reader-lines").getAnimations().length === 1);
    }

    const first = Promise.withResolvers();
    await page.route(isOwnerRead, async route => {
      await first.promise;
      await route.continue();
    });
    await page.goto(host.base + "/ui" + peerHash);
    try { await checkReader("first"); } finally { first.resolve(); }
    await page.unrouteAll({ behavior: "wait" });
    await verifyPeer();
    await capture("jakarta");
    await input.fill(draft);
    assert.equal((await savedDraft()).text, draft);
    await page.evaluate(() => { window.peerOutageFixtureDocument = true; });
    await page.route(isOwnerRead, async route => {
      // Let the Retry request wait for the real fixture peer to return.
      if (peerStarted) await peerStarted.promise;
      if (interceptFailure) {
        const response = await route.fetch();
        if (interceptFailure && response.status() === 502) {
          interceptFailure = false;
          heldFailure.resolve(response.url());
          await releaseFailure.promise;
        }
        await route.fulfill({ response });
      } else {
        await route.continue();
      }
    });

    const failed = page.waitForResponse(response => isOwnerRead(new URL(response.url())) && response.status() === 502);
    await peer.stop();
    await failed;
    await retry.waitFor({ timeout: 5000 }).catch(error => {
      throw Error("Expected visible Retry after peer HTTP 502. Status: " + errors.join("\n"), { cause: error });
    });
    assert.match(await status.innerText(), /unavailable|reach the peer/i);
    assert.equal(new URL(page.url()).hash, peerHash);
    assert.equal(await heading("Host Agent").count(), 0);
    assert.equal((await savedDraft()).text, draft);
    assert.equal(await input.isVisible(), false);
    assert.equal(await reader.count(), 0);
    await capture("outage");

    peerStarted = Promise.withResolvers();
    const recovered = page.waitForResponse(response => response.url() === ownerRead && response.ok());
    await retry.click();
    await checkReader("retry");
    try { await peer.start(token); } finally { peerStarted.resolve(); }
    await recovered;
    await verifyPeer();
    await retry.waitFor({ state: "hidden" });
    assert.equal(await status.textContent(), "");
    assert.equal(await input.inputValue(), draft);
    assert.ok(await page.getByRole("button", { name: "Send prompt" }).isEnabled());
    assert.equal(await page.evaluate(() => window.peerOutageFixtureDocument), true);
    await capture("recovered");

    await actions.click();
    await archive.click();
    await page.waitForURL(url => url.hash === peerHash + "/archive");
    await heading("Archive agent").waitFor();
    await page.goBack();
    await verifyPeer();
    assert.equal(await input.inputValue(), draft);

    // Deliver a real peer error after the same-key local Conversation is current.
    heldFailure = Promise.withResolvers();
    releaseFailure = Promise.withResolvers();
    interceptFailure = true;
    await peer.stop();
    const heldURL = await Promise.race([
      heldFailure.promise,
      delay(10000, null, { ref: false }).then(() => { throw Error("No peer HTTP 502 to hold"); }),
    ]);
    await page.evaluate(hash => { location.hash = hash; }, localHash);
    await heading("Host Agent").waitFor();
    const lateResponse = page.waitForResponse(response => response.url() === heldURL && response.status() === 502);
    releaseFailure.resolve();
    await lateResponse;
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    assert.equal(new URL(page.url()).hash, localHash);
    await heading("Host Agent").waitFor();
    assert.equal(await retry.isVisible(), false);
    assert.equal(await status.textContent(), "");
    assert.equal((await savedDraft()).text, draft);
    assert.deepEqual(errors, []);
    console.log(width + "x" + height + " passed: peer 502, visible status and Retry, same-document recovery, saved draft, Archive and back, late owner error");
  } finally {
    peerStarted?.resolve();
    releaseFailure?.resolve();
    await context.close();
    await Promise.all([host.stop(), peer.stop()]);
  }
}

async function run() {
  const [mode, executable] = process.argv.slice(2);
  assert.ok(["--ruby", "--binary"].includes(mode) && executable, "Use --ruby RUBY_PATH or --binary BINARY_PATH");
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-peer-conversation-")));
  let browser;
  try {
    browser = await chromium.launch({
      executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      env: fixtureChromeEnvironment(root, process.env.PATH),
    });
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      await check(browser, mode, path.resolve(executable), path.join(root, String(width)), width, height);
      for (const scenario of ["ordinary", "retry", "automatic", "owner-switch"]) {
        await checkCatchUp(browser, mode, path.resolve(executable), path.join(root, width + "-" + scenario),
          width, height, scenario);
      }
    }
  } finally {
    await browser?.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

run().catch(error => { console.error(error); process.exitCode = 1; });
