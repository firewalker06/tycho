"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/review_fixture.cjs");

const [target = "--ruby", product = "app/server.rb"] = process.argv.slice(2);
const evidence = process.env.TYCHO_REVIEW_PHONE_EVIDENCE;
const viewports = [[320, 844], [390, 844], [320, 568], [1440, 900]];

function bounds(element) {
  const style = getComputedStyle(element);
  const rect = element.getBoundingClientRect();
  const viewport = window.visualViewport;
  let left = viewport.offsetLeft, right = left + viewport.width;
  let top = viewport.offsetTop, bottom = top + viewport.height;
  const scroll = [];
  for (let parent = element.parentElement; parent; parent = parent.parentElement) {
    const css = getComputedStyle(parent);
    const box = parent.getBoundingClientRect();
    const x = box.left + parent.clientLeft;
    const y = box.top + parent.clientTop;
    if (css.overflowX !== "visible") {
      left = Math.max(left, x);
      right = Math.min(right, x + parent.clientWidth);
    }
    if (css.overflowY !== "visible") {
      top = Math.max(top, y);
      bottom = Math.min(bottom, y + parent.clientHeight);
    }
    if (parent.scrollHeight > parent.clientHeight && ["auto", "scroll"].includes(css.overflowY)) {
      scroll.push({ node: parent.id || parent.className, top: parent.scrollTop, max: parent.scrollHeight - parent.clientHeight });
    }
  }
  const focus = element === document.activeElement;
  const focusVisible = element.matches(":focus-visible");
  const ring = style.outlineStyle === "none" ? 0 : Math.max(0, parseFloat(style.outlineWidth) + parseFloat(style.outlineOffset));
  const fullyVisible = inset => rect.width > 0 && rect.height > 0 &&
    rect.left - inset >= left && rect.right + inset <= right &&
    rect.top - inset >= top && rect.bottom + inset <= bottom;
  const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2);
  return {
    rect: rect.toJSON(), clip: { left, right, top, bottom }, scroll,
    visibleHeight: Math.max(0, Math.min(bottom, rect.bottom) - Math.max(top, rect.top)),
    full: fullyVisible(0), focus, focusVisible, ring, fullRing: ring > 0 && fullyVisible(ring),
    hit: element.contains(hit),
    thread: document.activeElement?.closest("[data-review-thread]")?.dataset.reviewThread,
  };
}

function lineContrast(element) {
  const style = getComputedStyle(element);
  const luminance = color => color.match(/\d+/g).slice(0, 3).map(value => {
    const channel = Number(value) / 255;
    return channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4;
  }).reduce((sum, value, index) => sum + value * [0.2126, 0.7152, 0.0722][index], 0);
  const ink = luminance(style.color);
  const fill = luminance(style.backgroundColor);
  return (Math.max(ink, fill) + 0.05) / (Math.min(ink, fill) + 0.05);
}

function fileTextBounds(element) {
  const range = document.createRange();
  range.selectNodeContents(element);
  const glyphs = Array.from(range.getClientRects(), rect => {
    const { left, right, top, bottom } = rect;
    const hit = [[left + 1, top + 1], [right - 1, top + 1], [left + 1, bottom - 1], [right - 1, bottom - 1]]
      .every(([x, y]) => element.contains(document.elementFromPoint(x, y)));
    return { bounds: rect.toJSON(), hit };
  });
  return { file: element.textContent, placement: element.hasAttribute("data-review-line-path") ? "inline" : "heading",
    glyphs, visible: glyphs.length > 0 && glyphs.every(rect => rect.hit),
    pan: [scrollX, visualViewport.offsetLeft] };
}

async function trial(browser, vm, key, secondId, width, height, theme) {
  const context = await browser.newContext({
    viewport: { width, height }, colorScheme: theme, deviceScaleFactor: 1,
    isMobile: width < 400, hasTouch: width < 400, serviceWorkers: "block", reducedMotion: "reduce",
  });
  const blockedWrites = [];
  try {
    await context.route("**/*", route => {
      const request = route.request();
      const url = new URL(request.url());
      if (url.origin !== vm.origin) return route.abort();
      const fixturePost = request.method() === "POST" &&
        (/^\/agents\/[^/]+\/pull-requests\/[^/]+\/draft-context$/.test(url.pathname) || url.pathname === "/live/ticket");
      if (request.method() !== "GET" && !fixturePost) {
        blockedWrites.push(url.pathname.split("/").pop());
        return route.abort();
      }
      return route.continue();
    });
    await context.addInitScript(({ origin, token, theme }) => {
      if (location.origin !== origin || window !== window.top) return;
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", theme);
    }, { origin: vm.origin, token: vm.token, theme });
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.setDefaultTimeout(10000);
    const pane = name => page.locator('[data-agent-pane="' + name + '"]');
    const toggleReview = page.locator('[data-panel-toggle="review"]');
    const review = pane("review").locator("[data-review-queue]");
    const thread = review.locator('[data-review-thread="91"]');
    const reply = thread.getByRole("button", { name: "Reply on GitHub", exact: true });
    const field = review.getByRole("textbox", { name: "GitHub comment", exact: true });
    const screen = async name => {
      if (evidence) await page.screenshot({ path: path.join(evidence, `${width}x${height}-${theme}-${name}.png`) });
    };

    await page.goto(vm.origin + "/ui#agent/" + key);
    await toggleReview.click();
    await reply.waitFor();
    assert.equal(await page.locator("html").getAttribute("data-appearance"), theme);
    assert.deepEqual(await page.evaluate(() => [innerWidth, innerHeight]), [width, height]);
    if (width === 390 || width === 1440) {
      assert.equal(await review.locator(".review-files").isVisible(), false);
      for (const selector of ["[data-review-line]", '[data-review-private="code"]', '[data-review-compose="inline"]']) {
        const action = await review.locator(selector).first().evaluate(bounds);
        assert(action.full && action.hit, JSON.stringify(action));
      }
    }
    await review.locator('[data-review-marker="91"]').press("Enter");
    await review.locator('[data-review-thread-step="1"]').press("Enter");
    await review.locator('[data-review-thread-step="-1"]').press("Enter");
    const jump = thread.getByRole("button", { name: "Jump to line 2", exact: true });
    await page.keyboard.press("Tab");
    await page.keyboard.press("Tab");
    assert(await jump.evaluate(node => node === document.activeElement));
    await page.keyboard.press("Enter");
    const selected = review.locator('[data-review-line][data-new="2"][aria-pressed="true"]');
    const fileNames = review.locator("[data-review-file-heading], [data-review-line-path]");
    const measureFile = async () => {
      const measured = await Promise.all((await fileNames.all()).map(name => name.evaluate(fileTextBounds)));
      const file = measured.find(entry => entry.visible);
      assert(file, JSON.stringify(measured));
      assert.equal(file.file, "first.rb");
      assert.deepEqual(file.pan, [0, 0]);
      return file;
    };
    const destination = await selected.evaluate(bounds);
    assert(destination.focus && destination.focusVisible && destination.full && destination.hit, JSON.stringify(destination));
    destination.contrast = await selected.evaluate(lineContrast);
    assert(destination.contrast >= 4.5, `Selected line number contrast was ${destination.contrast}`);
    await screen("03-keyboard-jump");
    destination.file = await measureFile();
    await page.keyboard.press("ArrowRight");
    await page.keyboard.press("Enter");
    assert(await thread.evaluate(node => node === document.activeElement));
    await jump.click();
    const pointerDestination = await selected.evaluate(bounds);
    assert(pointerDestination.focus && pointerDestination.full && pointerDestination.hit, JSON.stringify(pointerDestination));
    await screen("03-pointer-jump");
    pointerDestination.file = await measureFile();
    const earlier = review.locator('[data-review-thread="93"]');
    await earlier.getByText("Line unavailable in this diff.", { exact: true }).waitFor();
    assert.equal(await earlier.getByRole("button", { name: /^Jump to line/ }).count(), 0);
    const restored = {};
    for (const method of ["Cancel", "Escape"]) {
      await reply.focus();
      await page.keyboard.press("Enter");
      await field.waitFor();
      await field.fill("Unsent fixture reply");
      if (method === "Cancel") await review.getByRole("button", { name: "Cancel", exact: true }).press("Enter");
      else await field.press("Escape");
      await field.waitFor({ state: "hidden" });
      restored[method] = await reply.evaluate(bounds);
      assert.equal(await reply.getAttribute("data-comment"), "91");
      await screen("04-" + method.toLowerCase());
    }

    const code = review.locator("[data-review-row]").filter({ hasText: "fixture_one" });
    await code.locator("[data-review-line]").click();
    await review.locator('[data-review-private="code"]').click();
    await page.locator("#action-announcement").filter({ hasText: "Code reference added to the Tycho draft." }).waitFor();
    const stageThread = thread.locator('[data-review-private="inline"]');
    await stageThread.click();
    await page.locator("#action-announcement").filter({ hasText: /^Reference added to the Tycho draft\.$/ }).waitFor();
    assert.equal(await review.locator("[data-review-private-status]").boundingBox(), null);
    const openDraft = review.getByRole("link", { name: "Open draft", exact: true });
    await openDraft.press("Enter");

    const prompt = page.locator("#task-turn-prompt");
    const refs = page.locator("#task-review-context details");
    const send = page.getByRole("button", { name: "Send prompt", exact: true });
    await page.waitForFunction(() => document.activeElement?.id === "task-turn-prompt");
    assert.equal(await refs.count(), 2);
    const draft = await refs.locator("pre").allTextContents();
    assert.match(draft[0], /fixture_one/);
    assert.match(draft[1], /discussion_r91/);
    const controls = page.locator("#task-composer [aria-label='Prompt actions'] button:visible");
    const measureControls = async () => Object.fromEntries(await Promise.all((await controls.all()).map(async control =>
      [await control.getAttribute("id"), await control.evaluate(bounds)])));
    const composer = { initial: await measureControls() };
    await screen("07-open-draft");
    const dock = page.locator("#task-agent-dock");
    const scroll = await dock.evaluate(node => ({ top: node.scrollTop, max: node.scrollHeight - node.clientHeight }));
    if (scroll.top < scroll.max) {
      await dock.hover({ position: { x: 3, y: 20 } });
      await page.mouse.wheel(0, scroll.max);
      await page.waitForFunction(() => {
        const dock = document.querySelector("#task-agent-dock");
        return dock.scrollTop >= dock.scrollHeight - dock.clientHeight - 1;
      });
    }
    composer.afterScroll = await measureControls();
    const previous = page.locator("#task-skill-button").last();
    await previous.evaluate(button => {
      button.closest("#task-agent-dock").scrollTop = 0;
      button.focus({ preventScroll: true });
    });
    await page.keyboard.press("Tab");
    composer.afterTab = await send.evaluate(bounds);
    await prompt.fill("Keep this private review draft.");
    await toggleReview.click();
    await openDraft.press("Enter");
    await page.waitForFunction(() => document.activeElement?.id === "task-turn-prompt");
    assert.equal(await prompt.inputValue(), "Keep this private review draft.");
    assert.deepEqual(await refs.locator("pre").allTextContents(), draft);
    composer.preserved = true;
    await send.click({ trial: true });

    await toggleReview.click();
    await review.locator("[data-review-open-draft]").waitFor();
    await pane("review").getByText("Manage pull requests (2)", { exact: true }).click();
    await pane("review").locator('nav[aria-label="Pull requests"] a[href$="/' + secondId + '"]').click();
    const second = pane("review").locator('[data-review-queue][data-pr="' + secondId + '"]');
    const secondThread = second.locator('[data-review-thread="134"]');
    await secondThread.waitFor();
    await second.locator("[data-review-row]").filter({ hasText: "const fixture = 1;" }).locator("[data-review-line]").click();
    await second.locator('[data-review-private="code"]').click();
    await page.locator("#action-announcement").filter({ hasText: "Code reference added to the Tycho draft." }).waitFor();
    await secondThread.locator('[data-review-private="inline"]').click();
    await page.locator("#action-announcement").filter({ hasText: /^Reference added to the Tycho draft\.$/ }).waitFor();
    await second.getByRole("link", { name: "Open draft", exact: true }).press("Enter");
    await page.waitForFunction(() => document.activeElement?.id === "task-turn-prompt");
    assert.equal(await refs.count(), 4);
    assert.equal(await prompt.inputValue(), "Keep this private review draft.");
    const twoPullRequests = await refs.locator("pre").allTextContents();
    assert.deepEqual(twoPullRequests.slice(0, 2), draft);
    assert.match(twoPullRequests[2], /const fixture = 1;/);
    assert.match(twoPullRequests[3], /discussion_r134/);
    composer.twoPullRequests = await measureControls();
    await screen("08-open-two-pr-drafts");
    await send.click({ trial: true });
    await refs.last().locator("summary").click();
    await refs.last().getByRole("button", { name: "Remove context" }).click({ trial: true });

    assert.deepEqual(errors, []);
    assert.deepEqual(blockedWrites, []);
    return { width, height, theme, destination, pointerDestination, restored, composer,
      blockedWrites: blockedWrites.length, pageErrors: errors.length };
  } finally {
    await context.close();
  }
}

(async () => {
  const vm = await fixture(target, path.resolve(product));
  let browser;
  try {
    await vm.start();
    const key = await vm.create("Review phone fixture");
    const api = "/agents/" + key + "/pull-requests";
    const { catalog_revision } = await vm.json(api);
    const { pull_request_id } = await vm.json(api, 201, {
      method: "POST", data: { catalog_revision, url: vm.pullUrl },
    });
    vm.inline.push(
      { id: 91, user: { login: "fixture-author" }, body: "First fixture thread", path: "first.rb", line: 2, side: "RIGHT", commit_id: vm.headOne },
      { id: 92, user: { login: "fixture-reviewer" }, body: "Second fixture thread", path: "first.rb", line: 1, side: "RIGHT", commit_id: vm.headOne },
      { id: 93, user: { login: "fixture-reviewer" }, body: "Earlier fixture thread", path: "first.rb", line: 3, side: "RIGHT", commit_id: vm.headTwo },
    );
    await vm.json(api + "/" + pull_request_id + "/refresh", 200, { method: "POST", data: {} });
    const current = await vm.json(api);
    const { pull_request_id: secondId } = await vm.json(api, 201, {
      method: "POST", data: { catalog_revision: current.catalog_revision, url: vm.secondPullUrl },
    });
    await vm.json(api + "/" + secondId + "/refresh", 200, { method: "POST", data: {} });
    const home = path.join(vm.state, "..", "home");
    browser = await chromium.launch({
      ...(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : { channel: "chrome" }), headless: true,
      env: { HOME: home, CFFIXED_USER_HOME: home, TMPDIR: path.dirname(vm.state), PATH: "/usr/bin:/bin" },
      args: ["--disable-background-networking"],
    });
    console.error(JSON.stringify({ target, browser: browser.version(), node: process.version }));
    const results = [];
    for (const [width, height] of viewports) {
      for (const theme of ["light", "dark"]) {
        const result = await trial(browser, vm, key, secondId, width, height, theme);
        results.push(result);
        console.log(JSON.stringify(result));
      }
    }
    assert.deepEqual(vm.posts, []);
    assert.deepEqual(vm.bad, []);
    assert(!vm.requests.some(request => request.method === "POST"));
    console.error(JSON.stringify({ providerPosts: vm.posts.length, providerRequests: vm.requests.length,
      providerErrors: vm.bad.length, workerStarted: false }));
    for (const { width, theme, restored, composer } of results) {
      for (const [method, reply] of Object.entries(restored)) {
        assert(reply.thread === "91" && reply.focus && reply.focusVisible && reply.full && reply.fullRing && reply.hit,
          width + " " + theme + " " + method + " did not reveal the focused Reply button");
      }
      assert(Object.values(composer.initial).every(control => control.full && control.hit),
        width + " " + theme + " clipped a composer action on Open draft");
      assert(Object.values(composer.afterScroll).every(control => control.full && control.hit));
      assert(composer.afterTab.focus && composer.afterTab.full && composer.afterTab.hit);
      assert(Object.values(composer.twoPullRequests).every(control => control.full && control.hit),
        width + " " + theme + " clipped a composer action when opening a draft with two pull requests");
    }
  } finally {
    try { await browser?.close(); } finally { await vm.dispose(); }
    const fixtureRemoved = !fs.existsSync(path.dirname(vm.state));
    assert(fixtureRemoved);
    assert(!browser?.isConnected());
    console.error(JSON.stringify({ fixtureRemoved, browserClosed: !browser?.isConnected() }));
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
