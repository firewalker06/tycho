"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const { createHash, randomUUID } = require("node:crypto");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { deleteDocument } = require("../support/local_state.cjs");
const { fixture, pull, refreshDiff } = require("../support/review_fixture.cjs");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && product, "Pass --ruby APP or --binary HOST");
const output = process.env.TYCHO_REVIEW_CONFIRMATION_EVIDENCE;

function submission(input) {
  const { body, client_request_id, kind, snapshot_id, path, hunk_index, line_index } = input;
  return { body, client_request_id, kind, snapshot_id, path, hunk_index, line_index };
}

function responseFor(page, route) {
  const result = page.waitForResponse(value =>
    new URL(value.url()).pathname === route && value.request().method() === "POST");
  result.catch(() => {});
  return result;
}

async function trial(browser, scenario, width = 320) {
  const vm = await fixture(target, path.resolve(product));
  let context, hold, heldBrowserReply;
  const attemptLog = [];
  const result = { scenario, width, appRequests: attemptLog, host: vm.origin };
  try {
    await vm.start();
    const agent = await vm.create("Inline confirmation fixture");
    const api = "/agents/" + agent + "/pull-requests";
    const route = "#agent/" + agent + "/pr-diffs/";
    const attach = async url => {
      const { catalog_revision } = await vm.json(api);
      return (await vm.json(api, 201, { method: "POST", data: { url, catalog_revision } })).pull_request_id;
    };
    const amber = await attach(vm.pullUrl);
    const cobalt = await attach(vm.secondPullUrl);
    const commentPath = api + "/" + amber + "/comments";
    const confirmationPath = commentPath + "-confirmation";
    const theme = scenario === "reload" ? "dark" : "light";
    context = await browser.newContext({ viewport: { width, height: width === 1440 ? 900 : 844 }, colorScheme: theme,
      isMobile: width < 400, hasTouch: width < 400, serviceWorkers: "block" });
    let interruptRestore = scenario === "interrupted";
    await context.route("**/*", item => {
      const url = new URL(item.request().url());
      if (interruptRestore && url.pathname === commentPath + "-restore") {
        interruptRestore = false;
        return item.abort();
      }
      return url.origin === vm.origin ? item.continue() : item.abort();
    });
    await context.addInitScript(({ origin, token, theme }) => {
      if (location.origin !== origin) return;
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", theme);
    }, { origin: vm.origin, token: vm.token, theme });
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.setDefaultTimeout(12000);
    page.on("request", item => {
      const pathname = new URL(item.url()).pathname;
      if (item.method() === "POST" && pathname.startsWith(api + "/" + amber + "/comments")) {
        attemptLog.push({ pathname, data: item.postDataJSON() });
      }
    });
    const manage = page.locator(".review-manage");
    const snapshot = page.locator(".review-snapshot");
    const queue = page.locator("[data-review-queue]");
    const editor = queue.locator("[data-review-editor]");
    const button = editor.locator("[data-review-submit]");
    const field = editor.locator("textarea");
    const error = editor.locator("[data-review-post-error]");
    const posted = queue.locator("[data-review-post-status]");
    const capture = name => output && editor.screenshot({ path: path.join(output, scenario + "-" + width + "-" + name + ".png") });
    const providerPosts = () => vm.requests.filter(item => item.method === "POST").length;
    const showRevision = head => snapshot.filter({ hasText: head }).waitFor({ state: "attached" });
    const select = async id => {
      const summary = manage.locator("summary");
      await summary.waitFor();
      if (await manage.getAttribute("open") === null) await summary.click();
      await manage.locator('a[href="' + route + id + '"]').click();
      await page.waitForURL(url => url.hash === route + id);
    };
    const refresh = id => refreshDiff(page, id);
    const snapshotState = async () => ({
      revision: await snapshot.textContent(), snapshot: await queue.getAttribute("data-snapshot"),
      destination: await editor.locator("[data-review-destination]").textContent(),
      body: await field.inputValue(), readOnly: await field.evaluate(node => node.readOnly),
      button: await button.textContent(), disabled: await button.isDisabled(),
      error: await error.textContent(),
      staleCopyHint: await editor.locator("[data-review-stale-draft]").isVisible()
    });

    await page.goto(vm.origin + "/ui" + route + amber);
    await page.getByText("Diff not fetched", { exact: true }).waitFor();
    await refresh(amber);
    await showRevision(vm.headOne);
    const oldId = await queue.getAttribute("data-snapshot");
    const inlineButton = queue.locator('[data-review-compose="inline"]');
    await queue.locator('[data-review-line][data-new="2"]').click();
    await inlineButton.click();
    const text = "Synthetic " + scenario + " on Amber's original line.";
    await field.fill(text);

    const capturePage = async state => {
      await queue.locator("[data-review-reload-comments]:not([aria-disabled])").waitFor();
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
      if (output) await page.screenshot({ path: path.join(output, state + "-" + width + ".png") });
    };
    if (scenario === "interrupted" || scenario === "oversized") {
      const key = "tycho-next.review:" + agent + "/" + amber + "/" + oldId;
      const saved = () => page.evaluate(key => JSON.parse(sessionStorage.getItem(key)).draft, key);
      const id = (await saved()).client_request_id;
      if (scenario === "oversized") await field.fill("a".repeat(65537));
      await page.reload();
      await showRevision(vm.headOne);
      await button.filter({ hasNotText: "Checking delivery" }).waitFor();
      assert.equal(Boolean((await saved()).ambiguous), false);
      if (scenario === "interrupted") {
        assert.equal(await button.textContent(), "Retry restore");
        assert(await field.evaluate(node => node.readOnly));
        await editor.evaluate(node => node.scrollIntoView({ block: "center" }));
        await capturePage("interrupted");
        await button.click();
        await button.filter({ hasText: "Post to GitHub" }).waitFor();
        assert.equal(await field.inputValue(), text);
      } else {
        assert.equal((await field.inputValue()).length, 65537);
        assert.equal(await field.evaluate(node => node.readOnly), false);
        await error.filter({ hasText: "65,536 bytes" }).waitFor();
        await field.fill(text);
      }
      await page.reload();
      await button.filter({ hasText: "Post to GitHub" }).waitFor();
      assert.equal(await field.inputValue(), text);
      assert.equal(await field.evaluate(node => node.readOnly), false);
      assert.equal(await editor.locator("[data-review-cancel]").isDisabled(), false);
      assert.equal(attemptLog.length, scenario === "interrupted" ? 3 : 2);
      assert(attemptLog.every(item => item.pathname === commentPath + "-restore" && item.data.client_request_id === id));
      assert.equal(providerPosts(), 0);
      assert.deepEqual(errors, []);
      return;
    }

    if (scenario === "restored") {
      const moved = vm.workspace + "-moved";
      const warning = page.locator("[data-review-workspace-error]");
      const reload = async () => {
        await page.reload();
        await showRevision(vm.headOne);
        await queue.waitFor();
      };
      fs.renameSync(vm.workspace, moved);
      try {
        await reload();
        await warning.waitFor();
        await button.filter({ hasText: "Workspace unavailable" }).waitFor();
        assert(await button.isDisabled());
        assert.equal(await field.inputValue(), text);
        await capturePage("unavailable");
      } finally {
        fs.renameSync(moved, vm.workspace);
      }
      await warning.getByRole("button", { name: "Check workspace" }).click();
      await warning.waitFor({ state: "hidden" });
      const mode = fs.statSync(vm.workspace).mode;
      try {
        fs.chmodSync(vm.workspace, 0);
        await reload();
        await warning.waitFor();
        await button.filter({ hasText: "Workspace unavailable" }).waitFor();
        assert(await button.isDisabled());
        assert.equal(providerPosts(), 0);
        await capturePage("denied");
      } finally {
        fs.chmodSync(vm.workspace, mode);
      }
      await warning.getByRole("button", { name: "Check workspace" }).click();
      await button.filter({ hasText: "Post to GitHub" }).waitFor();
      vm.control.lost = true;
      vm.control.hidePostedInline = true;
      await button.click();
      await button.filter({ hasText: "Check delivery" }).waitFor();
      const key = "tycho-next.review:" + agent + "/" + amber + "/" + oldId;
      // A restored browser copy can predate the response from the previous post.
      await page.evaluate(key => {
        const saved = JSON.parse(sessionStorage.getItem(key));
        delete saved.draft.ambiguous;
        delete saved.draft.error;
        sessionStorage.setItem(key, JSON.stringify(saved));
      }, key);
      await reload();
      await button.filter({ hasText: "Check delivery" }).waitFor();
      assert(await field.evaluate(node => node.readOnly));
      assert.equal(await field.inputValue(), text);
      await error.filter({ hasText: "did not confirm the comment" }).waitFor();
      await button.click();
      await button.filter({ hasText: "Check delivery" }).waitFor();
      await editor.evaluate(node => node.scrollIntoView({ block: "center" }));
      await capturePage("unresolved");
      vm.control.hidePostedInline = false;
      await reload();
      await posted.filter({ hasText: "GitHub confirmed the previous comment." }).waitFor();
      await field.waitFor({ state: "hidden" });
      await queue.locator("[data-review-thread]").waitFor();
      await posted.evaluate(node => node.scrollIntoView({ block: "center" }));
      await capturePage("restored");
      await reload();
      await posted.filter({ hasText: "GitHub confirmed the previous comment." }).waitFor();
      assert.equal(await field.isVisible(), false);
      assert.equal(providerPosts(), 1);
      assert.equal(attemptLog.filter(item => item.pathname === commentPath).length, 1);
      assert.deepEqual(errors, []);
      return;
    }

    if (scenario === "current") {
      const selection = await queue.locator('[data-review-line][aria-pressed="true"]').getAttribute("data-review-line");
      const [hunk_index, line_index] = selection.split(":").map(Number);
      const fresh = { kind: "inline", body: text, snapshot_id: oldId, path: "first.rb", hunk_index,
        line_index, client_request_id: randomUUID() };
      await vm.json(confirmationPath, 409, { method: "POST", data: fresh });
      assert.equal(providerPosts(), 0, "Confirmation without a receipt must never create a comment on the current diff");
      const currentResponse = responseFor(page, commentPath);
      await button.click();
      const original = await currentResponse;
      assert.equal(original.status(), 201);
      result.originalStatus = original.status();
      const { comment } = await original.json();
      await field.waitFor({ state: "hidden" });
      const request = submission(attemptLog[0].data);
      const saved = await vm.json(confirmationPath, 200, { method: "POST", data: request });
      assert.equal(saved.comment.id, comment.id);
      assert.equal(providerPosts(), 1);
      result.finalCheck = 200;
      return;
    }

    if (scenario !== "unsent") {
      hold = Promise.withResolvers();
      vm.control.lost = true;
      vm.control.pausePost = hold.promise;
      vm.control.hidePostedInline = true;
      const originalResult = scenario === "reload" ? null : responseFor(page, commentPath);
      let appReply;
      if (scenario === "reload") {
        heldBrowserReply = Promise.withResolvers();
        appReply = Promise.withResolvers();
        await page.route(url => url.pathname === commentPath, async call => {
          const response = await call.fetch();
          appReply.resolve(response.status());
          await heldBrowserReply.promise;
          await call.fulfill({ response }).catch(() => {});
        }, { times: 1 });
      }
      await button.click();
      const deadline = Date.now() + 6000;
      while (vm.posts.length < 1) {
        assert(Date.now() < deadline, "The fixture did not receive the original inline post");
        await delay(25);
      }
      if (scenario === "denied-read") vm.control.inlineReadStatus = 403;
      if (scenario === "reload") {
        const pending = await page.evaluate(({ agent, amber, oldId }) =>
          JSON.parse(sessionStorage.getItem("tycho-next.review:" + agent + "/" + amber + "/" + oldId)).draft,
        { agent, amber, oldId });
        assert.equal(pending.ambiguous, true);
        assert.equal(pending.error, "");
        assert.deepEqual(submission(pending), submission(attemptLog[0].data));
        result.savedBeforeAcknowledgement = true;
        const navigation = page.waitForRequest(request => request.isNavigationRequest());
        navigation.catch(() => {});
        const reloading = page.reload();
        reloading.catch(() => {});
        await navigation;
        hold.resolve();
        await reloading;
        assert.equal(await appReply.promise, 502);
        await showRevision(vm.headOne);
        await button.filter({ hasText: "Check delivery" }).waitFor();
        heldBrowserReply.resolve();
        await select(cobalt);
      } else {
        await select(cobalt);
        hold.resolve();
        const original = await originalResult;
        assert.equal(original.status(), 502);
        result.originalStatus = original.status();
      }
      await page.getByText("Diff not fetched", { exact: true }).waitFor();
      await select(amber);
      await showRevision(vm.headOne);
      result.beforeRevision = await snapshotState();
      assert.deepEqual(vm.posts[0], { route: pull + "/comments", payload: {
        body: text, path: "first.rb", side: "RIGHT", line: 2, commit_id: vm.headOne
      } });
      assert.equal(await field.inputValue(), text);
      if (scenario === "absent") {
        const key = attemptLog[0].data.client_request_id;
        const agentKey = createHash("sha256").update(agent).digest("hex");
        deleteDocument(vm.state, "review", agentKey + "-" + amber + "-post-" + key);
      }
    }

    vm.control.head = vm.headTwo;
    await refresh(amber);
    await showRevision(vm.headTwo);
    assert.notEqual(await queue.getAttribute("data-snapshot"), oldId);
    await queue.getByRole("link", { name: /Open saved draft.*first\.rb:2/ }).click();
    await showRevision(vm.headOne);
    await field.waitFor();
    assert.equal(await queue.getAttribute("data-snapshot"), oldId);
    assert.equal(await field.inputValue(), text);
    result.olderEditor = await snapshotState();
    await capture("older-editor");
    assert.equal(await field.evaluate(node => node.readOnly), true);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);

    if (scenario === "unsent") {
      assert.equal(await button.isDisabled(), true);
      assert.equal(result.olderEditor.staleCopyHint, true);
      assert.deepEqual(attemptLog, []);
      assert.deepEqual(vm.posts, []);
    } else {
      assert.equal(await button.textContent(), "Check delivery");
      assert.equal(await button.isDisabled(), false);
      assert.equal(result.olderEditor.staleCopyHint, false);
      assert.equal(await editor.locator("[data-review-cancel]").isDisabled(), true);
      const attempt = submission(attemptLog[0].data);
      if (scenario !== "absent") {
        await vm.json(confirmationPath, 409, { method: "POST", data: { ...attempt, line_index: 0 } });
        await vm.json(confirmationPath, 409, { method: "POST", data: { ...attempt, body: "Different unsent text" } });
      }
      await vm.json(commentPath, 409, { method: "POST", data: { ...attempt, client_request_id: randomUUID() } });
      assert.equal(providerPosts(), 1);

      const check = async (status, message) => {
        const count = attemptLog.length;
        const confirmed = responseFor(page, confirmationPath);
        await button.click();
        const response = await confirmed;
        assert.equal(response.status(), status);
        assert.equal(attemptLog.length, count + 1);
        assert.deepEqual(submission(attemptLog.at(-1).data), attempt);
        assert.equal(providerPosts(), 1, "A delivery check must never send a second provider POST");
        if (status === 200) {
          assert.equal((await response.json()).comment.id, 1001);
          await field.waitFor({ state: "hidden" });
          await posted.filter({ hasText: "GitHub confirmed the previous comment." }).waitFor();
        } else {
          await error.filter({ hasText: message }).waitFor();
          assert.equal(await field.inputValue(), text);
          assert.equal(await button.textContent(), "Check delivery");
          assert.equal(await button.isDisabled(), false);
        }
        return status;
      };
      if (scenario === "unresolved" || scenario === "absent" || scenario === "denied-read") {
        const absent = scenario === "absent";
        result.firstCheck = await check(absent ? 409 : 502, absent ? /original submission record is unavailable/ :
          /did not confirm the comment/);
        await capture("still-unknown");
        await page.reload();
        await showRevision(vm.headOne);
        await button.filter({ hasText: "Check delivery" }).waitFor();
        assert.equal(await field.inputValue(), text);
        assert.equal(await editor.locator("[data-review-stale-draft]").isVisible(), false);
        if (absent) {
          vm.control.hidePostedInline = false;
          result.finalCheck = await check(409, /original submission record is unavailable/);
        }
      }
      if (scenario !== "absent") {
        vm.control.hidePostedInline = false;
        vm.control.inlineReadStatus = null;
        result.finalCheck = await check(200);
        await page.getByRole("link", { name: "Back to Review", exact: true }).click();
        await showRevision(vm.headTwo);
        assert.equal(await queue.getByRole("link", { name: /Open saved draft/ }).count(), 0);
      }
    }
    assert.deepEqual(errors, []);
  } catch (error) {
    result.failure = String(error.stack || error);
    throw error;
  } finally {
    hold?.resolve();
    heldBrowserReply?.resolve();
    try { await context?.close(); } finally { await vm.dispose(); }
    result.providerPosts = vm.posts;
    result.providerRequests = vm.requests;
    result.originalHead = vm.headOne;
    result.currentHead = vm.headTwo;
    result.fixtureRemoved = !fs.existsSync(path.dirname(vm.state));
    if (output) fs.writeFileSync(path.join(output, scenario + "-" + width + ".json"), JSON.stringify(result, null, 2) + "\n");
    console.log(JSON.stringify({ scenario, width, failure: result.failure, fixtureRemoved: result.fixtureRemoved,
      providerPosts: result.providerRequests.filter(item => item.method === "POST").length,
      firstCheck: result.firstCheck, finalCheck: result.finalCheck }));
  }
}

(async () => {
  if (output) fs.mkdirSync(output, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    env: fixtureChromeEnvironment(process.env.HOME, process.env.PATH),
    args: ["--disable-background-networking", "--proxy-server=http://127.0.0.1:9"]
  });
  try {
    const trials = ["oversized", "switch", "reload", "unresolved", "absent", "unsent", "current"].map(scenario => [scenario, 320]);
    trials.push(["interrupted", 1440], ["interrupted", 390]);
    trials.push(["denied-read", 1440], ["denied-read", 390], ["restored", 1440], ["restored", 390]);
    for (const [scenario, width] of trials) {
      try {
        await trial(browser, scenario, width);
      } catch (error) {
        console.error(scenario, width, error);
        process.exitCode = 1;
      }
    }
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
