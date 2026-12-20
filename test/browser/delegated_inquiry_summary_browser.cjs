"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture } = require("../support/attachment_fixture.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
const reference = target === "--reference";
const viewports = [{ width: 1440, height: 900 }, { width: 390, height: 844 }];
const resultOne = "The field report is ready for review.";
const resultTwo = "The field report review is complete.";

async function waitFor(label, read) {
  const deadline = Date.now() + 12000;
  while (Date.now() < deadline) {
    const value = await read();
    if (value) return value;
    await delay(100);
  }
  assert.fail("Timed out waiting for " + label);
}

async function verify(browser, viewport, savedAnswer) {
  const vm = await fixture(target, product, {
    configure({ root }) {
      const worker = path.join(root, "codex");
      fs.copyFileSync(path.join(__dirname, "../fixtures/summary_worker.rb"), worker);
      fs.chmodSync(worker, 0o700);
    },
  });
  const context = await browser.newContext({
    viewport, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce",
    serviceWorkers: "block", isMobile: viewport.width === 390, hasTouch: viewport.width === 390,
  });
  try {
    await context.route("**/*", route =>
      new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
    vm.write("field-notes.md", "# Field notes\nWater level stayed constant.\n");
    await vm.start();

    const launched = key => waitFor(key + " run to launch",
      () => fs.existsSync(path.join(vm.workspace, "launched-" + key)));
    const post = (agent, action, data, status = 200) => vm.json("/agents/" + agent + "/" + action, status,
      { method: "POST", data: { client_request_id: randomUUID(), ...data } });
    const agent = async key => (await vm.json("/agents/" + key)).agent;
    const connect = (key, connected) => vm.json("/agents/" + key + "/delegation", 200, { method: "PATCH", data: { connected } });
    const summaries = async key => {
      const response = await vm.json("/agents/" + key + "/conversation");
      return response.run_summaries || response.conversation.filter(block => block.kind === "run_summary");
    };
    const parent = await vm.create("Field report", { prompt: "Plan the field report." });
    await launched("first");
    const child = await vm.create("Notes agent", { prompt: "Ask which notes to use.", start: false, parent_agent_key: parent });
    await post(child, "start", { parent_agent_key: parent });
    await launched("inquiry");
    // Pause callbacks while the child saves each result. The parent can then
    // finish exactly the two runs that this test starts.
    await connect(child, false);
    vm.write("release-inquiry", "");
    const inquiry = await waitFor("child inquiry", async () => (await agent(child)).latest_inquiry);
    const answer = "Use the field notes.";
    const inquiryRoute = "inquiries/" + inquiry.id;
    if (savedAnswer) {
      await post(child, inquiryRoute + "/answer", { answer, start: false });
      assert.equal((await agent(child)).run_count, 1);
      assert.equal((await agent(child)).running, false);
      if (!reference) {
        const other = await vm.create("Other agent", { start: false });
        await post(child, "start", { parent_agent_key: other }, 409);
        assert.equal((await agent(child)).run_count, 1);
        assert.equal((await agent(child)).delegation.parent.owner, "user");
      }
    } else {
      await post(child, inquiryRoute + "/dismiss", {});
      assert.equal((await agent(child)).suspended_inquiry.id, inquiry.id);
    }
    assert.equal((await agent(child)).prompt_queue.pending_count, 0);
    await connect(child, true);

    const action = { parent_agent_key: parent, client_request_id: randomUUID() };
    const endpoint = savedAnswer ? "start" : "messages";
    if (!savedAnswer) Object.assign(action, { prompt: answer, start: true, retire_inquiry_id: inquiry.id });
    const started = await post(child, endpoint, action);
    await launched("resumed");
    const activeChild = await agent(child);
    assert.equal(activeChild.run_count, 2);
    assert.equal(activeChild.suspended_inquiry, null);
    if (!reference) assert.equal(started.run_id, activeChild.current_run_id);
    if (savedAnswer) {
      const { conversation } = await vm.json("/agents/" + child + "/conversation");
      const answers = conversation.filter(block => block.role === "user" && block.content.includes(answer));
      assert.equal(answers.length, 1, "The user’s saved answer must appear once");
      const author = answers[0].metadata?.message_author;
      assert.equal(author?.type ?? "user", "user");
      assert.equal(author?.agent_key, undefined);
      if (!reference) assert.equal(answers[0].metadata.inquiry_id, inquiry.id);
    }
    await connect(child, false);
    vm.write("release-resumed", "");
    await vm.completed(child, 2, 0);
    vm.write("release-first", "");
    await vm.completed(parent, 1, 1);
    const first = (await summaries(parent))[0].metadata;

    await post(parent, "messages", { prompt: "Review the field report.", start: true });
    await launched("second");
    // Tycho's Start endpoint does not expose a Start receipt. Retry the
    // Tycho Next Start after the child is finished to check its original receipt.
    if (!savedAnswer || !reference) {
      const replay = await post(child, endpoint, action);
      if (!reference) assert.equal(replay.run_id, started.run_id);
    }
    assert.equal((await agent(child)).run_count, 2);
    vm.write("release-second", "");
    await vm.completed(parent, 2, 1);
    const second = (await summaries(parent))[1].metadata;

    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    const address = vm.base + "/ui#agent/" + parent + "/summary/";
    const summary = page.getByRole("region", { name: "Summary", exact: true });
    const actions = summary.getByRole("region", { name: "Delegated actions", exact: true });
    await page.goto(address + first.summary_id);
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await summary.getByText(resultOne, { exact: true }).waitFor();
    await actions.getByText("Started", { exact: true }).first().waitFor();
    await actions.scrollIntoViewIfNeeded();
    const scenario = savedAnswer ? "saved-inquiry-answer" : "dismissed-inquiry";
    if (process.env.TNEXT_SUMMARY_SCREENSHOTS) {
      const file = `${reference ? "tycho" : "tycho-next"}-${process.env.TNEXT_SUMMARY_REVISION}-${viewport.width}x${viewport.height}-${scenario}.png`;
      await page.screenshot({ path: path.join(process.env.TNEXT_SUMMARY_SCREENSHOTS, file), animations: "disabled" });
    }
    const checkActions = async () => {
      assert.equal(await actions.getByText("Started", { exact: true }).count(), 2, "Child runs 1 and 2 each need one Started row");
      assert.equal(await actions.getByText("Sent", { exact: true }).count(), savedAnswer ? 0 : 1);
      assert.equal(await actions.getByText("Notes agent", { exact: true }).count(), savedAnswer ? 2 : 3);
    };
    await checkActions();
    await page.reload();
    await actions.getByText("Started", { exact: true }).first().waitFor();
    await checkActions();
    await page.goto(address + second.summary_id);
    await summary.getByText(resultTwo, { exact: true }).waitFor();
    assert.equal(await actions.count(), 0, "The replay must not record delegated actions in parent run 2");
    console.log(`${savedAnswer ? "Saved inquiry answer Start" : "Dismissed inquiry send"} passed at ${viewport.width} × ${viewport.height}`);
  } finally {
    for (const name of ["first", "second", "inquiry", "resumed"]) vm.write("release-" + name, "");
    await context.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true, maxRetries: 5 });
  }
}

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || process.env.ENTRY_CHROME });
  const failures = [];
  try {
    for (const viewport of viewports) {
      for (const savedAnswer of [false, true]) {
        try {
          await verify(browser, viewport, savedAnswer);
        } catch (error) {
          const scenario = savedAnswer ? "saved inquiry answer Start" : "dismissed inquiry send";
          failures.push(new Error(`${scenario} at ${viewport.width} × ${viewport.height}`, { cause: error }));
        }
      }
    }
    if (failures.length) throw new AggregateError(failures, "Delegated inquiry summary failed");
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
