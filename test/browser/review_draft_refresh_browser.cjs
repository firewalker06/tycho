"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture, pull, refreshDiff } = require("../support/review_fixture.cjs");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && product, "Pass --ruby APP or --binary HOST");
const evidence = process.env.TYCHO_REVIEW_DRAFT_EVIDENCE;

async function trial(browser, kind, changed, theme) {
  const name = [changed ? "changed" : "unchanged", kind, theme].join("-");
  const vm = await fixture(target, path.resolve(product));
  let context, page, held;
  try {
    await vm.start();
    vm.inline.push({ id: 91, user: { login: "fixture-author" }, body: "Amber thread",
      path: "first.rb", line: 2, side: "RIGHT" });
    const agent = await vm.create("Unsent Review draft fixture");
    const api = "/agents/" + agent + "/pull-requests";
    const hash = "#agent/" + agent + "/pr-diffs/";
    const attach = async url => {
      const { catalog_revision } = await vm.json(api);
      return (await vm.json(api, 201, { method: "POST", data: { url, catalog_revision } })).pull_request_id;
    };
    const amber = await attach(vm.pullUrl);
    const cobalt = await attach(vm.secondPullUrl);

    context = await browser.newContext({ viewport: { width: 320, height: 844 }, colorScheme: theme,
      isMobile: true, hasTouch: true, serviceWorkers: "block" });
    await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
    await context.addInitScript(({ origin, token, theme }) => {
      if (location.origin !== origin) return;
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", theme);
    }, { origin: vm.origin, token: vm.token, theme });
    page = await context.newPage();
    page.setDefaultTimeout(10000);
    const errors = [];
    const deliveries = [];
    page.on("pageerror", error => errors.push(error.message));
    page.on("request", request => {
      if (request.method() === "POST" && /\/(comments|messages)$/.test(new URL(request.url()).pathname)) deliveries.push(request.url());
    });

    const snapshot = page.locator(".review-snapshot");
    const queue = page.locator("[data-review-queue]");
    const editor = queue.locator("[data-review-editor]");
    const field = editor.locator("textarea");
    const recovery = queue.getByRole("region", { name: "Unsent Review drafts" });
    const manage = page.locator(".review-manage");
    const selectedLine = queue.locator("[data-review-line][aria-pressed=true]");
    const selectLine = line => queue.locator('[data-review-line][data-new="' + line + '"]').click();
    const shown = head => snapshot.filter({ hasText: head }).waitFor({ state: "attached" });
    const refresh = id => refreshDiff(page, id);
    const choose = async (id, file) => {
      if (await manage.getAttribute("open") === null) await manage.locator("summary").click();
      await manage.locator('a[href="' + hash + id + '"]').click();
      await page.locator('[data-review-queue][data-pr="' + id + '"][data-file="' + file + '"]').waitFor();
    };
    const openEditor = async (type, thread) => {
      if (type === "discussion") await queue.locator('[data-review-tab="discussion"]').click();
      const item = type === "reply" ? '[data-comment="' + thread + '"]' : "";
      await queue.locator('[data-review-compose="' + type + '"]' + item).click();
      await field.waitFor();
    };
    const fits = async () => assert.deepEqual(await page.evaluate(() => [
      document.documentElement.scrollWidth, window.innerWidth
    ]), [320, 320]);
    const capture = (label, region = page) => evidence && region.screenshot({ path: path.join(evidence, name + "-" + label + ".png") });

    await page.goto(vm.origin + "/ui" + hash + cobalt);
    await page.getByText("Diff not fetched", { exact: true }).waitFor();
    await refresh(cobalt);
    await shown(vm.headOne);
    await selectLine(1);
    await openEditor("reply", 134);
    await field.fill("Cobalt draft for thread 134");
    if (await manage.getAttribute("open") === null) await manage.locator("summary").click();
    await manage.locator('a[href="' + hash + amber + '"]').click();
    await page.getByText("Diff not fetched", { exact: true }).waitFor();
    await refresh(amber);
    await shown(vm.headOne);
    const oldSnapshot = await queue.getAttribute("data-snapshot");
    const patchCount = () => vm.requests.filter(item => item.route === pull && item.diff).length;
    const count = patchCount();
    vm.control.head = changed ? vm.headTwo : vm.headOne;
    held = Promise.withResolvers();
    vm.control.pausePatch = held.promise;
    const response = page.waitForResponse(result => new URL(result.url()).pathname === api + "/" + amber + "/refresh" &&
      result.request().method() === "POST");
    response.catch(() => {});
    await refresh(amber);
    const deadline = Date.now() + 6000;
    while (patchCount() === count) {
      assert(Date.now() < deadline, "Amber did not reach the held provider read");
      await delay(25);
    }

    await choose(cobalt, "second.js");
    assert.equal(await field.inputValue(), "Cobalt draft for thread 134");
    assert.equal(await selectedLine.getAttribute("data-new"), "1");
    await choose(amber, "first.rb");
    await shown(vm.headOne);
    await selectLine(2);
    const stagedContext = changed && kind === "discussion" && theme === "light";
    if (stagedContext) {
      await queue.getByRole("button", { name: "Add code to Tycho Conversation", exact: true }).click();
      await page.locator("#action-announcement").filter({ hasText: "Code reference added to the Tycho draft." }).waitFor();
    }
    await openEditor(kind, 91);
    const draft = "Amber unsent " + kind + " stays with its original target.";
    await field.fill(draft);
    await field.selectText();
    const destination = await editor.locator("[data-review-destination]").textContent();
    if (!changed && kind === "discussion") await page.locator("#agent-switcher-trigger").focus();
    else assert(await field.evaluate(node => node === document.activeElement));
    const oldQueue = await queue.elementHandle();
    held.resolve();
    const reply = await response;
    assert.equal(reply.status(), 200);
    assert.equal((await reply.json()).diff.head_sha, vm.control.head);
    await page.waitForFunction(old => !old.isConnected, oldQueue);
    await shown(vm.control.head);
    await fits();
    assert.equal(await page.locator("html").getAttribute("data-appearance"), theme);
    assert.equal(await queue.getAttribute("data-file"), "first.rb");

    if (changed) {
      assert.equal(await field.isVisible(), false);
      assert.equal(await field.inputValue(), "");
      const link = recovery.getByRole("link", { name: new RegExp(destination.replace(".", "\\.")) });
      await link.waitFor();
      assert(await link.evaluate(node => node === document.activeElement));
      const bounds = await link.boundingBox();
      assert(bounds.x >= 0 && bounds.x + bounds.width <= 320);
      await capture("recovery-link", recovery);

      await choose(cobalt, "second.js");
      assert.equal(await recovery.isVisible(), false);
      assert.equal(await field.inputValue(), "Cobalt draft for thread 134");
      assert.equal(await selectedLine.getAttribute("data-new"), "1");
      await choose(amber, "first.rb");
      await link.waitFor();
      await page.reload();
      await shown(vm.headTwo);
      await link.waitFor();
      await openEditor(kind, 91);
      assert.equal(await field.inputValue(), "", "The new editor must start with its own draft");
      await editor.locator("[data-review-cancel]").click();
      await queue.locator("[data-review-picker]").selectOption("second.js");
      await page.locator('[data-review-queue][data-file="second.js"]').waitFor();
      await link.press("Enter");
      await page.locator('[data-review-queue][data-full=true]').waitFor();
      await shown(vm.headOne);
      assert.equal(await queue.getAttribute("data-snapshot"), oldSnapshot);
      assert.equal(await queue.getAttribute("data-file"), "first.rb");
      assert.equal(await selectedLine.getAttribute("data-new"), "2");
      assert.match(await selectedLine.locator("xpath=../..").textContent(), /fixture_one/);
      assert(await field.evaluate(node => node === document.activeElement));
      assert.equal(await field.inputValue(), draft);
      assert.equal(await editor.locator("[data-review-destination]").textContent(), destination);
      if (kind === "inline") {
        assert(await editor.locator("[data-review-submit]").isDisabled());
        assert(await editor.getByText(/Copy the text and select a line/).isVisible());
      }
      await capture("restored-editor", editor);
      await fits();
      await page.getByRole("link", { name: "Back to Review", exact: true }).click();
      await shown(vm.headTwo);
      assert.equal(await queue.getAttribute("data-file"), "second.js");
      await link.waitFor();
      if (stagedContext) {
        await queue.getByRole("link", { name: "Open draft", exact: true }).click();
        const composer = page.locator("#task-composer");
        await composer.getByText("Pull request context · first.rb:2", { exact: true }).waitFor();
        assert.equal(await composer.locator("textarea").inputValue(), "");
      }
    } else {
      assert.equal(await queue.getAttribute("data-snapshot"), oldSnapshot);
      assert.equal(await field.inputValue(), draft);
      assert.equal(await editor.locator("[data-review-destination]").textContent(), destination);
      assert.equal(await selectedLine.getAttribute("data-new"), "2");
      assert.equal(await recovery.isVisible(), false);
      if (kind === "discussion") {
        assert(await page.locator("#agent-switcher-trigger").evaluate(node => node === document.activeElement));
      } else {
        assert.deepEqual(await field.evaluate(node => [
          node === document.activeElement, node.selectionStart, node.selectionEnd
        ]), [true, 0, draft.length]);
      }
      await capture("same-editor", editor);
      await choose(cobalt, "second.js");
      assert.equal(await recovery.isVisible(), false);
      assert.equal(await field.inputValue(), "Cobalt draft for thread 134");
      await choose(amber, "first.rb");
      assert.equal(await field.inputValue(), draft);
      await page.reload();
      await field.waitFor();
      assert.equal(await field.inputValue(), draft);
    }

    assert.deepEqual(deliveries, []);
    assert.deepEqual(vm.posts, []);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ name, revision: vm.control.head, originalSnapshot: oldSnapshot,
      destination, providerWrites: vm.posts.length }));
  } finally {
    held?.resolve();
    try { await context?.close(); } finally { await vm.dispose(); }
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
    for (const theme of ["light", "dark"]) {
      for (const changed of [false, true]) {
        for (const kind of ["reply", "inline", "discussion"]) await trial(browser, kind, changed, theme);
      }
    }
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
