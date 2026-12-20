"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture } = require("../support/review_fixture.cjs");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && product, "Pass --ruby APP or --binary HOST");
const evidence = process.env.TNEXT_REVIEW_ASIDE_EVIDENCE;

async function trial(browser, scenario, kind) {
  const vm = await fixture(target, path.resolve(product));
  const result = { scenario, kind, host: vm.origin, appRequests: [] };
  let context, release, heldReply, releaseComments;
  try {
    await vm.start();
    vm.inline.push({ id: 91, body: "Amber fixture thread", path: "first.rb", line: 2, side: "RIGHT",
      user: { login: "fixture-author" } });
    const agent = await vm.create("Set aside fixture");
    const api = "/agents/" + agent + "/pull-requests";
    const hash = "#agent/" + agent + "/pr-diffs/";
    const attach = async url => {
      const { catalog_revision } = await vm.json(api);
      return (await vm.json(api, 201, { method: "POST", data: { url, catalog_revision } })).pull_request_id;
    };
    const amber = await attach(vm.pullUrl);
    const cobalt = await attach(vm.secondPullUrl);
    const postPath = api + "/" + amber + "/comments";
    const checkPath = postPath + "-confirmation";
    const reload = scenario === "pending-reload";
    const stale = scenario === "changed-after-switch";
    const rejected = scenario === "saved-summary-rejected";
    const confirming = scenario === "saved-summary-confirmed";
    const savedFocus = confirming || rejected || scenario === "saved-summary-posted";
    const theme = reload ? "dark" : "light";
    const width = stale || rejected || confirming ? 390 : 320;
    context = await browser.newContext({ viewport: { width, height: 844 }, colorScheme: theme,
      isMobile: true, hasTouch: true, serviceWorkers: "block" });
    // Keep the guard and the one-shot replies in the same scope. Retiring a page interceptor
    // can release a pending request while the context callback still owns it.
    await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
    await context.addInitScript(({ origin, token, theme }) => {
      if (location.origin !== origin) return;
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", theme);
    }, { origin: vm.origin, token: vm.token, theme });
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.on("request", request => {
      const pathname = new URL(request.url()).pathname;
      if (request.method() === "POST" && [postPath, checkPath].includes(pathname)) {
        result.appRequests.push({ pathname, data: request.postDataJSON() });
      }
    });

    const queue = page.locator("[data-review-queue]");
    const editor = queue.locator("[data-review-editor]");
    const field = editor.locator("textarea");
    const submit = editor.locator("[data-review-submit]");
    const aside = editor.locator("[data-review-set-aside]");
    const status = queue.locator("[data-review-post-status]");
    const saved = queue.getByRole("region", { name: "Unconfirmed submissions" });
    const manage = page.locator(".review-manage");
    const snapshot = page.locator(".review-snapshot");
    const recover = queue.getByRole("link", { name: /Open saved (draft|submission)/ });
    const focus = locator => locator.evaluate(node => document.activeElement === node);
    const tabTo = async locator => {
      for (let count = 0; count < 12 && !(await focus(locator)); count++) await page.keyboard.press("Tab");
      assert(await focus(locator), "The keyboard must reach " + await locator.textContent());
    };
    const visibleFocus = locator => locator.evaluate(node => {
      const { top, bottom, left, width } = node.getBoundingClientRect();
      const header = document.querySelector("#app > header").getBoundingClientRect().bottom;
      return node.matches(":focus-visible") && top >= header && bottom <= innerHeight &&
        node.contains(document.elementFromPoint(left + width / 2, (top + bottom) / 2));
    });
    const select = async pr => {
      if (await manage.getAttribute("open") === null) await manage.locator("summary").click();
      await manage.locator('a[href="' + hash + pr + '"]').click();
      await page.waitForURL(url => url.hash === hash + pr);
    };
    const revision = head => snapshot.filter({ hasText: head }).waitFor();
    const refresh = pr => page.locator('[data-review-action="' + pr + '/refresh"]').click();
    const compose = queue.locator('[data-review-compose="' + kind + '"]' + (kind === "reply" ? '[data-comment="91"]' : ""));
    const openEditor = async () => {
      if (kind === "discussion") await queue.locator('[data-review-tab="discussion"]').click();
      else await queue.locator('[data-review-line][data-new="2"]').click();
      await compose.click();
      await field.waitFor();
    };
    const response = pathname => {
      const listener = page.waitForResponse(item => new URL(item.url()).pathname === pathname && item.request().method() === "POST");
      listener.catch(() => {});
      return listener;
    };
    const capture = (name, locator) => evidence && locator.screenshot({ path: path.join(evidence, scenario + "-" + name + ".png") });
    const providerPosts = () => vm.requests.filter(item => item.method === "POST").length;

    await page.goto(vm.origin + "/ui" + hash + amber);
    await page.getByText("Diff not fetched", { exact: true }).waitFor();
    await refresh(amber);
    await revision(vm.headOne);
    await openEditor();
    const text = "Unconfirmed text for " + scenario + ".";
    await field.fill(text);
    const originalSnapshot = await queue.getAttribute("data-snapshot");

    if (!stale) vm.control.fail = "identity";
    if (stale) {
      vm.control.lost = true;
      vm.control.hidePostedInline = true;
    }
    let initial;
    if (reload) {
      release = Promise.withResolvers();
      heldReply = Promise.withResolvers();
      vm.control.pauseIdentity = release.promise;
      const startedAt = vm.requests.filter(item => item.route === "/user").length;
      await context.route(url => url.origin === vm.origin && url.pathname === postPath, async route => {
        const reply = await route.fetch();
        await heldReply.promise;
        await route.fulfill({ response: reply }).catch(() => {});
      }, { times: 1 });
      await submit.click();
      const deadline = Date.now() + 6000;
      while (vm.requests.filter(item => item.route === "/user").length <= startedAt) {
        assert(Date.now() < deadline, "The simulated identity request did not start");
        await delay(25);
      }
      const navigation = page.waitForRequest(request => request.isNavigationRequest());
      navigation.catch(() => {});
      const reloadDone = page.reload();
      reloadDone.catch(() => {});
      await navigation;
      release.resolve();
      await reloadDone;
      heldReply.resolve();
      await revision(vm.headOne);
    } else {
      initial = response(postPath);
      await submit.click();
      assert.equal((await initial).status(), 502);
    }
    const original = result.appRequests[0].data;
    vm.control.fail = "";
    if (stale) {
      await select(cobalt);
      await page.getByText("Diff not fetched", { exact: true }).waitFor();
      await select(amber);
      await revision(vm.headOne);
      vm.control.head = vm.headTwo;
      await refresh(amber);
      await revision(vm.headTwo);
      await recover.click();
      await revision(vm.headOne);
    }

    await submit.filter({ hasText: "Check delivery" }).waitFor();
    result.beforeCheck = { readOnly: await field.evaluate(node => node.readOnly),
      cancelDisabled: await editor.locator("[data-review-cancel]").isDisabled(),
      providerPosts: providerPosts(), snapshot: await queue.getAttribute("data-snapshot") };
    const keyboard = scenario === "current-inline" || savedFocus;
    const activate = async locator => {
      if (!keyboard) return locator.click();
      await tabTo(locator);
      await page.keyboard.press("Space");
    };
    if (keyboard) await field.focus();
    const firstCheck = response(checkPath);
    await activate(submit);
    result.checkStatus = (await firstCheck).status();
    assert.equal(result.checkStatus, stale ? 502 : 409);
    await submit.filter({ hasText: "Check delivery" }).waitFor();
    if (keyboard) assert(await visibleFocus(submit), "An inconclusive check must keep visible keyboard focus");
    await capture("unknown", editor);
    await field.press("Escape");
    assert.equal(await field.inputValue(), text);
    assert(await field.isVisible());
    result.asideAvailable = await aside.isVisible();
    assert(result.asideAvailable, "An unresolved submission needs a way to set it aside");
    assert.equal(result.appRequests.filter(row => row.pathname === checkPath).length, 1);

    const prompts = [];
    page.once("dialog", async dialog => { prompts.push(dialog.message()); await dialog.dismiss(); });
    await activate(aside);
    assert(await field.isVisible());
    assert.equal(await field.inputValue(), text);
    page.once("dialog", async dialog => { prompts.push(dialog.message()); await dialog.accept(); });
    await activate(aside);
    await field.waitFor({ state: "hidden" });
    result.prompts = prompts;
    await status.filter({ hasText: "Delivery is still unknown" }).waitFor();
    assert.equal(prompts.length, 2);
    assert.match(prompts[1], /Check GitHub before (sending|starting)/);
    const expectedFocus = stale ? queue.locator('[data-review-tab="code"]') : compose;
    assert(await focus(expectedFocus));
    if (keyboard) assert(await visibleFocus(expectedFocus), "Setting aside a submission must reveal the keyboard focus");
    const entry = saved.getByText(text, { exact: true });
    const detail = saved.locator("details").filter({ hasText: text });
    await detail.locator("summary").click();
    await entry.waitFor();
    await capture("saved", saved);
    const reopen = detail.locator("[data-review-resume]");

    if (savedFocus) {
      const summary = detail.locator("summary");
      const originalSummary = await summary.elementHandle();
      const nextText = "A separate draft posted while the saved summary has focus.";
      await openEditor();
      await field.fill(nextText);
      const endpoint = confirming ? checkPath : postPath;
      if (confirming) {
        await summary.click();
        assert.equal(await detail.evaluate(node => node.open), false);
        vm.control.lost = true;
        vm.control.hidePostedInline = true;
        const lost = response(postPath);
        await submit.click();
        assert.equal((await lost).status(), 502);
        await submit.filter({ hasText: "Check delivery" }).waitFor();
        vm.control.hidePostedInline = false;
        const delayed = Promise.withResolvers();
        releaseComments = delayed.resolve;
        for (let id = 96; id <= 99; id++) {
          vm.inline.push({ id, path: "first.rb", line: 2, side: "RIGHT", body: "Late summary thread " + id,
            user: { login: "fixture-author" } });
        }
        const comments = "/ui/fragments/agents/" + agent + "/review/comments";
        await context.route(url => url.origin === vm.origin && url.pathname === comments, async route => {
          const reply = await route.fetch();
          await delayed.promise;
          await route.fulfill({ response: reply }).catch(() => {});
        }, { times: 1 });
      }
      const posted = Promise.withResolvers();
      heldReply = Promise.withResolvers();
      vm.control.reject = rejected;
      await context.route(url => url.origin === vm.origin && url.pathname === endpoint, async route => {
        const reply = await route.fetch();
        posted.resolve(reply.status());
        await heldReply.promise;
        await route.fulfill({ response: reply }).catch(() => {});
      }, { times: 1 });
      await activate(submit);
      await submit.filter({ hasText: confirming ? "Checking delivery…" : "Posting…" }).waitFor();
      await tabTo(summary);
      assert(await visibleFocus(summary));
      assert(await reopen.isDisabled());
      const summaryState = () => summary.evaluate(node => ({
        focused: node === document.activeElement, open: node.parentElement.open,
        activeTag: document.activeElement.tagName, rect: node.getBoundingClientRect().toJSON(),
        viewport: [innerWidth, innerHeight], requestId: node.parentElement.querySelector("[data-review-resume]").dataset.reviewResume
      }));
      result.summaryPending = await summaryState();
      if (evidence) await page.screenshot({ path: path.join(evidence, scenario + "-summary-pending.png") });
      const appPost = response(endpoint);
      const timeout = delay(12000, null, { ref: false });
      const responseStatus = await Promise.race([posted.promise, timeout]);
      assert(responseStatus !== null, "The separate post must reach the fixture");
      heldReply.resolve();
      assert.equal((await appPost).status(), responseStatus);
      if (rejected) {
        assert.equal(responseStatus, 422);
        await submit.filter({ hasText: "Retry post" }).waitFor();
        assert.equal(await field.inputValue(), nextText);
        assert(await reopen.isDisabled());
      } else {
        assert.equal(responseStatus, confirming ? 200 : 201);
        await status.filter({ hasText: confirming ? "GitHub confirmed the previous comment" : "Comment posted to GitHub" }).waitFor();
        await field.waitFor({ state: "hidden" });
        assert(await reopen.isEnabled());
      }
      result.summarySettled = await summaryState();
      result.summaryNodePreserved = await summary.evaluate((node, before) => node === before, originalSummary);
      result.summaryVisibleFocus = await visibleFocus(summary);
      result.acceptedProviderPosts = vm.posts.length;
      if (evidence) await page.screenshot({ path: path.join(evidence, scenario + "-summary-settled.png") });
      assert(result.summarySettled.focused && result.summaryVisibleFocus, "Completion must keep the saved summary focused and visible");
      assert(result.summaryNodePreserved);
      assert.equal(result.summarySettled.open, !confirming);
      assert.equal(result.summarySettled.requestId, original.client_request_id);
      assert.equal(result.appRequests.filter(row => row.pathname === postPath).length, 2);
      assert.notEqual(result.appRequests.at(-1).data.client_request_id, original.client_request_id);
      assert.equal(providerPosts(), 1);
      assert.equal(vm.posts.length, rejected ? 0 : 1);
      assert.deepEqual(vm.posts.map(post => post.payload.body), rejected ? [] : [nextText]);
      if (confirming) {
        releaseComments();
        await queue.getByText("Late summary thread 99", { exact: true }).waitFor();
        result.summaryAfterLateThreads = await summaryState();
        assert(result.summaryAfterLateThreads.focused && await visibleFocus(summary),
          "Late threads must keep the saved summary focused and visible");
        assert.equal(result.summaryAfterLateThreads.requestId, original.client_request_id);
        assert.equal(result.summaryAfterLateThreads.open, false);
        await activate(summary);
        if (evidence) await page.screenshot({ path: path.join(evidence, scenario + "-summary-revealed.png") });
      }
      if (!rejected) {
        await activate(reopen);
        assert.equal(await field.inputValue(), text);
        assert(await focus(field));
        assert.equal(result.appRequests.filter(row => row.pathname === postPath).length, 2);
      }
      assert.deepEqual(vm.bad, []);
      assert.deepEqual(errors, []);
      return;
    }

    if (stale) {
      await page.getByRole("link", { name: "Back to Review", exact: true }).click();
      await revision(vm.headTwo);
      await page.reload();
      await revision(vm.headTwo);
      const delayed = Promise.withResolvers();
      releaseComments = delayed.resolve;
      for (let id = 92; id <= 96; id++) {
        vm.inline.push({ id, path: "first.rb", line: 2, side: "RIGHT", body: "Late fixture thread " + id,
          user: { login: "fixture-author" } });
      }
      const comments = "/ui/fragments/agents/" + agent + "/review/comments";
      await context.route(url => url.origin === vm.origin && url.pathname === comments &&
        new URLSearchParams(new URL(page.url()).hash.split("?")[1]).get("snapshot") === originalSnapshot,
      async route => {
        const reply = await route.fetch();
        await delayed.promise;
        await route.fulfill({ response: reply }).catch(() => {});
      }, { times: 1 });
      await recover.filter({ hasText: "submission" }).click();
      await revision(vm.headOne);
      assert(await focus(saved));
      if (!(await entry.isVisible())) await detail.locator("summary").click();
    }
    await entry.waitFor();
    await reopen.click();
    await field.waitFor();
    assert(await focus(field));
    assert.equal(await field.inputValue(), text);
    assert.equal(await queue.getAttribute("data-snapshot"), originalSnapshot);
    const nextCheck = response(checkPath);
    if (stale) {
      await tabTo(submit);
      await page.keyboard.press("Enter");
    } else await submit.click();
    assert.equal((await nextCheck).status(), result.checkStatus);
    await submit.filter({ hasText: "Check delivery" }).waitFor();
    if (stale) {
      assert(await visibleFocus(submit), "The check control must start visible before the comment refresh");
      releaseComments();
      await queue.getByText("Late fixture thread 96", { exact: true }).waitFor();
      assert(await visibleFocus(submit), "Late threads must keep keyboard focus in view");
      result.lateThreadsKeptVisibleFocus = true;
    }
    const repeated = result.appRequests.at(-1).data;
    for (const name of ["kind", "client_request_id", "body", "snapshot_id", "path", "line_index", "reply_to"]) {
      assert.equal(repeated[name], original[name], name);
    }
    page.once("dialog", dialog => dialog.accept());
    await aside.click();
    await field.waitFor({ state: "hidden" });

    if (stale) {
      await page.getByRole("link", { name: "Back to Review", exact: true }).click();
      await revision(vm.headTwo);
    }
    await openEditor();
    assert(await focus(field));
    assert.equal(await field.inputValue(), "");
    const nextId = await page.evaluate(({ agent, amber }) => {
      const snapshot = document.querySelector("[data-review-queue]").dataset.snapshot;
      return JSON.parse(sessionStorage.getItem("tycho-next.review:" + agent + "/" + amber + "/" + snapshot)).draft.client_request_id;
    }, { agent, amber });
    assert.notEqual(nextId, original.client_request_id);
    result.newRequestId = nextId;
    result.originalRequestId = original.client_request_id;
    assert.equal(result.appRequests.filter(row => row.pathname === postPath).length, 1);
    if (scenario === "current-inline") {
      const second = "A separate unconfirmed inline submission.";
      vm.control.fail = "identity";
      await field.fill(second);
      const secondPost = response(postPath);
      await submit.click();
      assert.equal((await secondPost).status(), 502);
      const secondCheck = response(checkPath);
      await submit.filter({ hasText: "Check delivery" }).click();
      assert.equal((await secondCheck).status(), 409);
      await aside.waitFor();
      page.once("dialog", dialog => dialog.accept());
      await aside.click();
      await field.waitFor({ state: "hidden" });
      await page.reload();
      await revision(vm.headOne);
      for (const body of [text, second]) {
        const record = saved.locator("details").filter({ hasText: body });
        await record.locator("summary").click();
        await record.getByText(body, { exact: true }).waitFor();
      }
      assert.equal(result.appRequests.filter(row => row.pathname === postPath).length, 2);
      assert.equal(result.appRequests.filter(row => row.pathname === postPath).at(-1).data.client_request_id, nextId);
      await select(cobalt);
      await page.getByText("Diff not fetched", { exact: true }).waitFor();
      assert.equal(await saved.isVisible(), false);
      await select(amber);
      await revision(vm.headOne);
      assert.equal(await saved.locator("details").count(), 2);
      result.twoStoredSubmissions = true;
    }
    assert.equal(providerPosts(), stale ? 1 : 0);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
    assert.deepEqual(errors, []);
  } catch (error) {
    result.failure = String(error.stack || error);
    throw error;
  } finally {
    release?.resolve();
    heldReply?.resolve();
    releaseComments?.();
    try { await context?.close(); } finally { await vm.dispose(); }
    result.providerPosts = vm.requests.filter(request => request.method === "POST").length;
    result.fixtureRemoved = !fs.existsSync(path.dirname(vm.state));
    if (evidence) fs.writeFileSync(path.join(evidence, scenario + ".json"), JSON.stringify(result, null, 2) + "\n");
    console.log(JSON.stringify({ scenario, kind, checkStatus: result.checkStatus, asideAvailable: result.asideAvailable,
      providerPosts: result.providerPosts, fixtureRemoved: result.fixtureRemoved, failure: result.failure }));
  }
}

(async () => {
  if (evidence) fs.mkdirSync(evidence, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    env: fixtureChromeEnvironment(process.env.HOME, process.env.PATH),
    args: ["--disable-background-networking", "--proxy-server=http://127.0.0.1:9"]
  });
  try {
    for (const [scenario, kind] of [["current-inline","inline"],["pending-reload","inline"],["changed-after-switch","inline"],
                                   ["current-reply","reply"],["current-discussion","discussion"],
                                   ["saved-summary-posted","inline"],["saved-summary-rejected","inline"],
                                   ["saved-summary-confirmed","inline"]]) {
      try {
        await trial(browser, scenario, kind);
      } catch (error) {
        console.error(scenario, error);
        process.exitCode = 1;
      }
    }
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
