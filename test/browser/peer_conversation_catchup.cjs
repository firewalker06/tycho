"use strict";

const { readAgent } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");
const fs = require("node:fs");
const path = require("node:path");
const { fixture } = require("./connected_servers_browser.cjs");
const { browserContext } = require("./original_access.cjs");

const peerDraft = "Keep the draft on the peer";
const localDraft = "Keep a separate draft on the local owner";
const pause = 125;

function writeRecord(file, record) {
  fs.writeFileSync(file + ".next", JSON.stringify(record), { mode: 0o600 });
  fs.renameSync(file + ".next", file);
}

function finished(seed, workspace, name, label, revision, count, history = [], result = "success") {
  const run = randomUUID();
  const now = new Date().toISOString();
  return {
    ...seed, workspace, name, history, phase: "finished", result, current_run_id: run,
    run_count: revision, revision, started_at: now, finished_at: now, updated_at: now,
    run_prompt: label + " prompt", summary: label + " summary", last_exit_code: 0,
    transcript: Array.from({ length: count }, (_, index) => ({
      kind: "message", role: "assistant", content: label + " reply " + (index + 1),
      metadata: { run_id: run },
    })),
  };
}

function expectedReplies(...runs) {
  return runs.flatMap(run => run.transcript.map(row => [row.content, row.metadata.run_id]));
}

async function waitFor(label, predicate, timeout = 15000) {
  const deadline = Date.now() + timeout;
  do {
    if (await predicate()) return;
    await delay(75);
  } while (Date.now() < deadline);
  throw Error("Timed out: " + label);
}

function listState() {
  const pane = document.querySelector(".task-conversation-scroll");
  const list = pane?.querySelector("#task-messages");
  const button = pane?.closest("#task-conversation").querySelector("[data-catch-up]");
  return {
    first: Number(list?.dataset.first), end: Number(list?.dataset.end),
    distance: pane && pane.scrollHeight - pane.clientHeight - pane.scrollTop,
    catchUp: button && !button.hidden ? button.textContent.trim() : null,
    blocks: Array.from(list?.children || [], node => ({
      index: Number(node.dataset.block), end: Number(node.dataset.blockEnd),
      text: node.querySelector(".task-message-content")?.textContent.trim(),
      run: node.dataset.runId,
    })),
  };
}

function replies(view) {
  return view.blocks.filter(row => /^(Pending|Fresh) reply /.test(row.text)).map(row => [row.text, row.run]);
}

function assertOrder(view) {
  assert.ok(view.blocks.every((row, index) => index === 0 || view.blocks[index - 1].end <= row.index));
}

async function olderPosition(page) {
  const set = () => page.locator(".task-conversation-scroll").evaluate(pane => {
    const outer = pane.closest("[data-panel-scroll]");
    if (outer) outer.scrollTop = 140;
    pane.scrollTop = pane.scrollHeight - pane.clientHeight - 191;
  });
  await waitFor("stable 191 px older reading position", async () => {
    await set();
    await delay(pause);
    await set();
    await delay(pause);
    const a = await page.evaluate(listState);
    await delay(pause);
    const b = await page.evaluate(listState);
    return a.distance === 191 && b.distance === 191 && b.catchUp === "Go to recent";
  }, 6000);
}

async function checkCatchUp(browser, mode, executable, root, width, height, scenario) {
  const host = await fixture(mode, executable, path.join(root, "host"), "Local Atlas", "host-catchup", false);
  const peer = await fixture(mode, executable, path.join(root, "peer"), "Peer Atlas", "peer-catchup", false);
  const context = await browserContext(browser, host.base, width, height, { colorScheme: "light" });
  const page = await context.newPage();
  const token = randomUUID();
  const errors = [];
  const reads = [];
  const retry = page.getByRole("button", { name: "Retry", exact: true });
  const status = page.locator("#task-agent-status");
  const older = page.getByRole("button", { name: "Load older messages", exact: true });
  const catchUp = page.locator("#task-conversation [data-catch-up]");
  const prompt = page.locator("#task-turn-prompt");
  const heading = name => page.getByRole("heading", { name, exact: true });
  const readList = () => page.evaluate(listState);
  const action = locator => width < 400 ? locator.tap() : locator.click();
  let olderResponse, retryGate;
  await page.addInitScript(() => localStorage.setItem("hq.remote.appearance", "light"));
  page.on("pageerror", error => errors.push(error.stack || error.message));

  async function capture(name) {
    const output = process.env.PEER_RECOVERY_CAPTURES;
    if (scenario !== "retry" || !output) return;
    assert.equal(await page.locator("html").getAttribute("data-appearance"), "light");
    await page.screenshot({ path: path.join(output, width + "-catchup-" + name + ".png") });
  }

  try {
    await host.start();
    const creation = await host.api("/agents", "POST",
      { project_key: "atlas", name: "Local Reader", prompt: "Create the synthetic record", start: false });
    assert.equal(creation.status, 201);
    const { agent } = await creation.json();
    const localFile = path.join(host.root, "agent-runs", agent.key + ".json");
    const peerFile = path.join(peer.root, "agent-runs", agent.key + ".json");
    const seed = JSON.parse(readAgent(localFile, "utf8"));
    const initial = finished(seed, peer.workspace, "Peer Reader", "Initial", 1, 57);
    const pending = finished(seed, peer.workspace, "Peer Reader", "Pending", 2, 3, [initial]);
    const fresh = finished(seed, peer.workspace, "Peer Reader", "Fresh", 3, 5, [initial, pending]);
    const local = finished(seed, host.workspace, "Local Reader", "Local", 1, 2, [], "no_action_needed");
    writeRecord(localFile, local);
    fs.mkdirSync(path.dirname(peerFile), { mode: 0o700 });
    writeRecord(peerFile, initial);
    await peer.start(token);
    const registration = await host.api("/servers", "POST", { name: "Private peer", url: peer.base, token });
    assert.equal(registration.status, 201);
    const { server } = await registration.json();
    const peerKey = server.key + "/" + agent.key;
    const peerHash = "#agent/" + encodeURIComponent(peerKey);
    const localHash = "#agent/" + encodeURIComponent(agent.key);
    const detail = "/servers/" + server.key + "/agents/" + agent.key;
    const fragment = "/servers/" + server.key + "/ui/fragments/agents/" + agent.key;
    const reading = detail + "/reading";
    const isPeerRead = url => url.origin === host.base && [detail, fragment].includes(url.pathname);
    const readPeer = async () => {
      const response = await peer.api("/agents/" + agent.key);
      assert.equal(response.status, 200);
      return (await response.json()).agent;
    };
    const expectAck = (run, messages) => {
      const request = reads.find(item => item.run === run.current_run_id);
      assert.ok(request, "Expected a reading request for " + run.run_prompt);
      assert.equal(request.path, reading);
      assert.equal(request.hash, peerHash);
      assert.deepEqual(request.replies, messages);
    };
    const verifyDraft = async () => {
      assert.equal(await prompt.inputValue(), peerDraft);
      assert.deepEqual(await prompt.evaluate(input => [input.selectionStart, input.selectionEnd]), [2, 7]);
      assert.equal(await page.evaluate(key => JSON.parse(sessionStorage.getItem(window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key))).text,
        peerKey), peerDraft);
    };
    await page.route(url => /^\/(?:servers\/[^/]+\/)?agents\/[^/]+\/reading$/.test(url.pathname), async route => {
      const view = await readList();
      const url = new URL(route.request().url());
      reads.push({ path: url.pathname, origin: url.origin, hash: new URL(page.url()).hash,
        run: route.request().postDataJSON()?.run_id, replies: replies(view) });
      await route.continue();
    });
    await page.route(isPeerRead, async route => {
      const url = new URL(route.request().url());
      if (olderResponse && url.searchParams.has("before") && !olderResponse.captured) {
        const hold = olderResponse;
        hold.captured = true;
        const response = await route.fetch();
        hold.ready.resolve(response.status());
        await hold.release.promise;
        try { await route.fulfill({ response }); }
        finally { hold.delivered.resolve(); }
      } else {
        if (retryGate) await retryGate.promise;
        await route.continue().catch(error => {
          if (!/interception|closed|cancel|abort/i.test(error.message)) errors.push(error.message);
        });
      }
    });
    await page.goto(host.base + "/ui" + peerHash);
    await heading("Peer Reader").waitFor();
    await page.getByText("Initial reply 57", { exact: true }).waitFor();
    await page.bringToFront();
    await page.evaluate(() => { window.peerCatchupOriginalDocument = true; });
    await waitFor("initial peer run read", async () => !(await readPeer()).unread);
    await prompt.fill(peerDraft);
    await prompt.evaluate(input => {
      input.setSelectionRange(2, 7);
      input.dispatchEvent(new Event("select", { bubbles: true }));
    });
    await olderPosition(page);
    const oldList = await readList();
    writeRecord(peerFile, pending);
    await waitFor("unseen pending update", async () => /^Load \d+ new messages$/.test((await readList()).catchUp));
    const staged = await readList();
    assert.equal(staged.distance, 191);
    assert.deepEqual(staged.blocks, oldList.blocks);
    assert.equal((await readPeer()).unread, true);

    if (scenario === "ordinary") {
      await action(catchUp);
      const caught = await readList();
      assert.deepEqual(replies(caught), expectedReplies(pending));
      assertOrder(caught);
      assert.equal(caught.distance, 0);
      await waitFor("ordinary pending run read", async () => !(await readPeer()).unread);
      expectAck(initial, []);
      expectAck(pending, expectedReplies(pending));
      await verifyDraft();
      assert.ok(await older.isEnabled());
      await older.evaluate(button => button.click());
      await waitFor("ordinary older page loaded", async () => (await readList()).first === 0);
      assert.deepEqual(replies(await readList()), expectedReplies(pending));
      assert.deepEqual(errors, []);
      console.log(width + " px ordinary peer catch-up and older read passed");
      return;
    }

    if (scenario !== "automatic") {
      olderResponse = { ready: Promise.withResolvers(), release: Promise.withResolvers(), delivered: Promise.withResolvers() };
      // Activate the real button without moving the inner pane to the start of the list.
      await older.evaluate(button => button.click());
      const heldStatus = await Promise.race([olderResponse.ready.promise, delay(10000, null, { ref: false })]);
      assert.equal(heldStatus, 200);
    }
    const failed = page.waitForResponse(response => isPeerRead(new URL(response.url())) && response.status() === 502);
    await peer.stop();
    await failed;
    await retry.waitFor();
    assert.match(await status.textContent(), /private peer is unavailable/i);
    assert.equal(new URL(page.url()).hash, peerHash);
    assert.equal(await page.locator("#task-messages").count(), 0);
    assert.equal(await prompt.isVisible(), false);
    assert.equal(await prompt.inputValue(), peerDraft);
    await capture("outage");

    if (scenario === "owner-switch") {
      await page.evaluate(hash => { location.hash = hash; }, localHash);
      await heading("Local Reader").waitFor();
      await page.getByText("Local reply 2", { exact: true }).waitFor();
      await prompt.fill(localDraft);
      const localList = await readList();
      olderResponse.release.resolve();
      await olderResponse.delivered.promise;
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      assert.equal(new URL(page.url()).hash, localHash);
      assert.deepEqual(await readList(), localList);
      assert.equal(await prompt.inputValue(), localDraft);
      assert.deepEqual(reads.map(request => request.run), [initial.current_run_id]);
    }

    if (scenario === "retry") retryGate = Promise.withResolvers();
    writeRecord(peerFile, fresh);
    await peer.start(token);
    if (scenario === "retry") {
      await action(retry);
      assert.equal(await status.textContent(), "Loading agent…");
      retryGate.resolve();
    } else if (scenario === "owner-switch") {
      await page.evaluate(hash => { location.hash = hash; }, peerHash);
    }
    await heading("Peer Reader").waitFor();
    await page.getByText("Fresh reply 5", { exact: true }).waitFor();
    await retry.waitFor({ state: "hidden" });
    assert.equal(new URL(page.url()).hash, peerHash);
    assert.ok(await page.evaluate(() => window.peerCatchupOriginalDocument));
    await verifyDraft();
    const recovered = await readList();
    const expected = expectedReplies(pending, fresh);
    assert.deepEqual(replies(recovered), expected);
    assertOrder(recovered);
    assert.equal(recovered.catchUp, null, "Recovered Conversation must not offer the discarded update");
    assert.ok(await older.isEnabled(), "A detached older request must not disable the new pane");
    await capture("recovered");

    if (scenario === "retry") {
      olderResponse.release.resolve();
      await olderResponse.delivered.promise;
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      assert.deepEqual((await readList()).blocks, recovered.blocks);
      assert.equal((await readList()).catchUp, null);
    }
    await waitFor("fresh run read with recovered replies in place", async () => !(await readPeer()).unread);
    assert.deepEqual(reads.map(request => request.run), [initial.current_run_id, fresh.current_run_id]);
    assert.ok(reads.every(request => request.origin === host.base));
    expectAck(initial, []);
    expectAck(fresh, expected);
    await older.evaluate(button => button.click());
    await waitFor("recovered older page loaded", async () => (await readList()).first === 0);
    const paged = await readList();
    assert.deepEqual(replies(paged), expected);
    assertOrder(paged);
    await verifyDraft();
    assert.deepEqual(errors, []);
    console.log(width + " px " + scenario + " peer catch-up passed");
  } finally {
    retryGate?.resolve();
    olderResponse?.release.resolve();
    await context.close();
    await Promise.all([host.stop(), peer.stop()]);
  }
}

module.exports = { checkCatchUp };
