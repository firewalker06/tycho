"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { fixture, pull, issue } = require("../support/review_fixture.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target = "--ruby", product = "app/server.rb"] = process.argv.slice(2);
const original = target === "--reference";
const evidence = process.env.TYCHO_REVIEW_EVIDENCE;
const viewports = [[1440, 900], [390, 844]];
const selector = (oldValue, newValue) => original ? oldValue : newValue;
const observe = [];
const label = (page, pattern) => page.getByRole("button", { name: pattern });
const primary = page => page.locator(selector(".rq:not([data-rq-full-diff])", "[data-review-queue][data-full=false]")).first();
const waitText = (view, value) => view.getByText(value, { exact: true }).first().waitFor();
const action = (view, name, modern) => view.locator(selector('[data-rq="' + name + '"]', "[data-review-" + modern + "]")).first();
const textField = root => root.getByRole("textbox", { name: "GitHub comment", exact: true });

async function geometry(page) {
  return page.evaluate(() => ({ document: document.documentElement.scrollWidth, viewport: innerWidth }));
}

async function addPR(page, vm) {
  const textbox = page.locator(selector("[data-add-pr-diff-form] input[name=url]", "[data-review-add] input[name=url]"));
  await textbox.fill(vm.pullUrl);
  await label(page, /^Attach PR$/).click();
  await page.getByRole("link", { name: "Open pull request" }).first().waitFor();
  const link = page.getByRole("link", { name: "Open pull request" }).first();
  assert.equal(await link.getAttribute("href"), vm.pullUrl);
  await page.context().route(vm.pullUrl, route => route.fulfill({ contentType: "text/plain", body: "Synthetic provider page" }));
  const popupEvent = page.waitForEvent("popup");
  await link.click();
  const popup = await popupEvent;
  await popup.waitForURL(vm.pullUrl);
  assert.equal(popup.url(), vm.pullUrl);
  await popup.close();
}

async function pickFile(view, file, index) {
  const picker = view.locator(selector("[data-rq-select]", "[data-review-picker]"));
  await view.waitFor();
  if (await picker.isVisible()) await picker.selectOption(original ? String(index) : file);
  else await view.locator(selector('[data-rq="file"][data-index="' + index + '"]', "[data-review-file]"))
    .filter(original ? {} : { hasText: file }).click();
}

async function checkDeferredJumps(page, view, pr, snapshot, head) {
  const full = page.locator('[data-review-queue][data-full=true][data-file="large.txt"]');
  const thread = (root, id) => root.locator('[data-review-inline-threads] [data-review-thread="' + id + '"]');
  const jump = (id, line) => thread(view, id).getByRole("link", { name: "Jump to line " + line, exact: true });
  async function tabTo(control, reverse = false) {
    for (let count = 0; count < 30; count++) {
      if (await control.evaluate(el => el === document.activeElement)) return;
      await page.keyboard.press(reverse ? "Shift+Tab" : "Tab");
    }
    assert.fail("Keyboard could not reach " + await control.textContent());
  }
  const target = (column, line) => full.locator('[data-review-line][data-' + column + '="' + line + '"][aria-pressed=true]:focus');
  const back = page.getByRole("link", { name: "Back to Review", exact: true }).first();
  await jump(93, 200).waitFor();
  assert.equal(await view.locator("[data-review-line]").count(), 0);
  for (const id of [95, 96, 97]) {
    await thread(view, id).getByText("Line unavailable in this diff.", { exact: true }).waitFor();
    assert.equal(await thread(view, id).getByText(/^Jump to line/).filter({ visible: true }).count(), 0);
  }
  await view.getByRole("link", { name: "Open full diff", exact: true }).focus();
  await tabTo(jump(93, 200));
  await page.keyboard.press("Enter");
  await target("new", 200).waitFor();
  const destination = page.url();
  assert.deepEqual(Object.fromEntries(new URLSearchParams(destination.split("?")[1])),
    { file: "large.txt", snapshot, side: "RIGHT", line: "200" });
  assert.equal(await full.getAttribute("data-head"), head);
  assert.match(await target("new", 200).locator("xpath=../..").textContent(), /fixture line 200/);
  await full.locator("[data-review-jump='93']").waitFor();
  await page.keyboard.press("ArrowRight");
  assert.equal(await full.locator("[data-review-jump='93']:focus").count(), 1);
  await page.keyboard.press("Enter");
  const next = full.getByRole("button", { name: /^Next thread/ });
  assert.equal(await thread(full, 93).evaluate(el => el === document.activeElement), true);
  await tabTo(next, true);
  await page.keyboard.press("Enter");
  assert.equal(await thread(full, 94).evaluate(el => el === document.activeElement), true);
  await back.click();
  await jump(93, 200).click();
  await target("new", 200).waitFor();
  assert.equal(page.url(), destination);
  await back.click();
  await jump(94, 1).click();
  await target("old", 1).waitFor();
  assert.match(await target("old", 1).locator("xpath=../..").textContent(), /old large value/);
  assert.match(page.url(), /side=LEFT&line=1$/);
  await page.reload();
  await target("old", 1).waitFor();
  await page.goto(destination.replace(/line=200$/, "line=800"));
  const unavailable = page.locator(".review-empty:focus");
  await unavailable.waitFor();
  assert.match(await unavailable.textContent(), /Line unavailable in this diff/);
  assert.equal(await page.locator("[data-review-line][aria-pressed=true]").count(), 0);
  const plainDiff = page.getByRole("link", { name: "Open full diff", exact: true });
  await plainDiff.click();
  await full.waitFor();
  assert.equal(page.url(), pr + "?file=large.txt&snapshot=" + snapshot);
  await back.click();
  await view.getByRole("link", { name: "Open full diff", exact: true }).waitFor();
  await pickFile(view, "new name.txt", 2);
  await thread(view, 98).getByText("Line unavailable in this diff.").waitFor();
  assert.equal(await view.locator("[data-review-line],[data-review-full-jump]").count(), 0);
  await pickFile(view, "large.txt", 1);
  await jump(93, 200).waitFor();
  return destination;
}

async function checkPrivateDraft(page, snapshot) {
  const contexts = page.locator("#task-review-context details");
  await contexts.nth(1).waitFor();
  assert.equal(await contexts.count(), 2);
  assert.match(await contexts.nth(0).locator("pre").textContent(), new RegExp(snapshot));
  assert.match(await contexts.nth(1).locator("pre").textContent(), /discussion_r91/);
}

async function returnFileWithManagementOpen(page, view, agent) {
  await view.getByText("Open full diff", { exact: true }).waitFor();
  const previous = await view.elementHandle();
  const management = page.locator(".review-manage");
  const summary = management.locator("summary");
  const fileFragment = url => url.pathname === "/ui/fragments/agents/" + agent + "/review" &&
    url.searchParams.get("review_file") === "first.rb" && !url.searchParams.has("file");
  let release;
  const held = new Promise(resolve => { release = resolve; });
  await page.route(fileFragment, async route => {
    await held;
    await route.continue();
  }, { times: 1 });
  try {
    await pickFile(view, "first.rb", 0);
    await summary.click();
    assert.equal(await management.getAttribute("open"), "");
    release();
    await page.waitForFunction(root => !root.isConnected, previous);
    assert.equal(await management.getAttribute("open"), "", "File load closed Manage pull requests");
    assert.equal(await view.getAttribute("data-file"), "first.rb");
  } finally {
    release();
    await previous.dispose();
  }
}

async function removePR(page, view) {
  const remove = page.getByRole("button", { name: "Remove pull request diff" }).first();
  if (original && !await remove.isVisible()) await page.locator('details[data-state-key^="pr-details:"] > summary').first().click();
  if (!original) {
    if (!await remove.isVisible()) await page.locator("[data-review-details] > summary").click();
    page.once("dialog", dialog => dialog.dismiss());
    await remove.click();
    await view.waitFor();
    page.once("dialog", dialog => dialog.accept());
    await remove.click();
  } else {
    page.once("dialog", dialog => dialog.accept());
    await remove.click();
    const confirm = page.locator("[data-confirmation-accept]");
    if (await confirm.isVisible()) await confirm.click();
  }
  await waitText(page, "No pull requests");
}

async function trial(browser, width, height) {
  const phone = width < 400;
  const vm = await fixture(target, path.resolve(product));
  const context = await browser.newContext({
    viewport: { width, height }, deviceScaleFactor: 1, isMobile: phone, hasTouch: phone,
    colorScheme: "dark", reducedMotion: "reduce", serviceWorkers: "block"
  });
  await context.route("**/*", route => {
    const url = new URL(route.request().url());
    const assets = (url.hostname === "cdn.jsdelivr.net" || url.hostname === "unpkg.com") && original && route.request().method() === "GET";
    return url.origin === vm.origin || assets ? route.continue() : route.abort();
  });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(14000);
  await context.addInitScript(({ origin, token }) => {
    if (location.origin === origin) localStorage.setItem("hq.remote.token", token);
  }, { origin: vm.origin, token: vm.token });
  const checks = [];
  try {
    await vm.start();
    const agent = await vm.create("PR review fixture");
    const root = vm.origin + "/ui#agent/" + agent;
    const review = root + "/pr-diffs";
    const api = "/agents/" + agent + "/pull-requests";
    await page.goto(root);
    const more = page.locator(selector('[aria-label="Conversation actions"]', "#task-conversation-actions > summary"))
      .filter({ visible: true }).first();
    const menuReview = page.locator(selector("[data-open-agent-pr-diffs]", "[data-review-menu]"));
    await more.click();
    await menuReview.filter({ visible: true }).first().click();
    await waitText(page, "No pull requests");
    checks.push("conversation-more", "empty");
    await addPR(page, vm);
    await waitText(page, "Diff not fetched");
    const id = (await vm.json(api)).pull_requests[0].id;
    const pr = review + "/" + id;
    if (!original) {
      const manager = page.locator(".review-manage");
      await manager.locator("summary").click();
      const selectedRow = manager.locator('nav a[aria-current="page"]');
      const colors = await selectedRow.evaluate(row => {
        const root = document.documentElement;
        const appearance = root.dataset.appearance;
        const luminance = color => color.match(/\d+/g).slice(0, 3).map((value, channel) => {
          const level = Number(value) / 255;
          const linear = level <= 0.04045 ? level / 12.92 : ((level + 0.055) / 1.055) ** 2.4;
          return linear * [0.2126, 0.7152, 0.0722][channel];
        }).reduce((sum, value) => sum + value, 0);
        const contrast = (ink, fill) => {
          const a = luminance(ink), b = luminance(fill);
          return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
        };
        try {
          return ["light", "dark"].map(theme => {
            root.dataset.appearance = theme;
            const fill = getComputedStyle(row).backgroundColor;
            return Array.from(row.children, text => contrast(getComputedStyle(text).color, fill));
          });
        } finally {
          root.dataset.appearance = appearance;
        }
      });
      assert(colors.flat().every(ratio => ratio >= 4.5), "Selected review row text must be readable in both themes");
      await manager.locator("summary").click();
      checks.push("selected-row-contrast");
    }
    const fixtureInline = [
      { id: 91, user: { login: "fixture-author" }, body: "First fixture thread", path: "first.rb", line: 2, side: "RIGHT", commit_id: vm.headOne },
      { id: 92, user: { login: "fixture-reviewer" }, body: "Second fixture thread", path: "first.rb", line: 1, side: "RIGHT", commit_id: vm.headOne }
    ];
    vm.inline.push(...fixtureInline);
    if (!original) {
      const large = { user: { login: "fixture-reviewer" }, body: "Deferred fixture thread", path: "large.txt",
        side: "RIGHT", line: 200, commit_id: vm.headOne };
      vm.inline.push(
        { ...large, id: 93, original_line: 201 },
        { ...large, id: 94, side: "LEFT", line: 1 },
        { ...large, id: 95, line: 800 },
        { ...large, id: 96, commit_id: vm.headTwo },
        { ...large, id: 97, commit_id: null },
        { ...large, id: 98, path: "new name.txt", line: 1 }
      );
    }
    vm.discussion.push({ id: 93, body: "Existing fixture discussion", user: { login: "fixture-author" } });
    let release;
    vm.control.pausePatch = new Promise(resolve => { release = resolve; });
    await label(page, /^Fetch diff$/).click();
    await waitText(page, "Loading PR diff");
    release();
    vm.control.pausePatch = null;
    const view = primary(page);
    await view.waitFor();
    await waitText(view, "First fixture thread");
    if (!original) {
      const details = page.locator("[data-review-details]");
      assert.equal(await details.getAttribute("open"), null);
      const narrow = (await view.boundingBox()).width <= 720;
      assert.equal(await view.locator(".review-files").isVisible(), !narrow);
      assert.equal(await view.locator("[data-review-picker]").isVisible(), narrow);
      assert.equal(await view.locator(".review-file-title strong").innerText(), "01");
      assert.equal((await view.locator("[data-review-thread-count]").innerText()).trim(), "· 2 threads");
      await details.locator("summary").press("Enter");
      await details.getByText(vm.headOne, { exact: false }).waitFor();
      await details.locator("summary").press("Enter");
    }
    const patchRes = (await vm.json(api + "/" + id + "/diff")).diff;
    assert.equal(patchRes.head_sha, vm.headOne);
    const actualFirst = vm.git("show", vm.headOne + ":first.rb").trim().split("\n")[1].trim();
    const firstLines = patchRes.files.find(file => file.path === "first.rb").hunks.flatMap(hunk => hunk.lines);
    assert.equal(firstLines.find(line => line.new_number === 2).content.trim(), actualFirst);
    if (!original) {
      const code = view.locator(".review-code");
      const keyword = code.getByText("class", { exact: true });
      await keyword.waitFor();
      assert.equal(await keyword.getAttribute("class"), "token keyword");
      for (const [kind, sign] of [["added", "+"], ["removed", "-"]]) {
        const row = code.locator(".review-line." + kind);
        const line = firstLines.find(item => item.kind === kind);
        assert.equal(await row.locator("code").textContent(), sign + " " + line.content);
        assert.notEqual(await row.evaluate(node => getComputedStyle(node).backgroundColor), "rgba(0, 0, 0, 0)");
      }
      const themeColors = await keyword.evaluate(node => {
        const root = document.documentElement;
        const previous = root.dataset.appearance;
        try {
          return ["dark", "light"].map(theme => {
            root.dataset.appearance = theme;
            return [getComputedStyle(node).color, getComputedStyle(node.closest("code")).color];
          });
        } finally {
          root.dataset.appearance = previous;
        }
      });
      assert(themeColors.every(([highlight, plain]) => highlight !== plain));
      checks.push("syntax-colors-and-diff-signs");
    }
    assert(patchRes.files.some(file => file.old_path === "renamed name.txt" && file.path === "new name.txt"));
    const initialProgress = view.getByText("0/4 files reviewed", { exact: true });
    await initialProgress.waitFor();
    const firstLine = action(view, "line", "line");
    await firstLine.focus();
    await page.keyboard.press("ArrowDown");
    await page.keyboard.press("Enter");
    const selected = page.locator(selector('[data-rq="line"][aria-pressed=true]', "[data-review-line][aria-pressed=true]"));
    assert.equal(await selected.count(), 1);
    await action(view, "thread-prev", 'thread-step="-1"').focus();
    await page.keyboard.press("Enter");
    assert.match(await page.evaluate(() => document.activeElement.id), /92$/);
    const marker = view.locator(selector(':is([data-rq="thread"], [data-rq="thread-line"])[data-id="91"]:visible', '[data-review-marker="91"]')).first();
    await marker.click();
    assert.match(await page.evaluate(() => document.activeElement.id), /91$/);
    await action(view, "thread-next", 'thread-step="1"').click();
    assert.match(await page.evaluate(() => document.activeElement.id), /92$/);
    if (!original) {
      await view.locator('[data-review-line-jump="92"]').click();
      assert.equal(await selected.getAttribute("data-new"), "1");
    }
    const beforeDraft = vm.requests.length;
    await action(view, "code-ref", 'private="code"').click();
    if (original) await waitText(view, "Code reference added to the Tycho draft.");
    else await page.locator("#action-announcement").filter({ hasText: "Code reference added to the Tycho draft." }).waitFor();
    await view.locator(selector('[data-rq="thread-ref"][data-id="91"]', '[data-review-private="inline"][data-comment="91"]')).click();
    if (original) await waitText(view, "Reference added to the Tycho draft.");
    else await page.locator("#action-announcement").filter({ hasText: /^Reference added to the Tycho draft\.$/ }).waitFor();
    assert.equal(vm.posts.length, 0);
    if (!original) assert.equal(vm.requests.length, beforeDraft);
    await view.getByText("Open draft", { exact: true }).click();
    const draft = page.locator(selector("#prompt-input", "#task-composer textarea"));
    await draft.waitFor();
    if (original) {
      await page.waitForFunction(() => document.querySelector("#prompt-input")?.value.includes("GitHub thread reference"));
      const attached = page.locator("[data-pending-pr-context]").first();
      await attached.waitFor({ state: "attached" });
      assert.match(await attached.textContent(), /example\/fixture#12 · first.rb/);
    } else {
      await checkPrivateDraft(page, patchRes.snapshot_id);
    }
    checks.push("authenticated-patch", "keyboard-line", "thread-navigation", "private-draft");
    await page.goto(pr);
    await view.waitFor();
    await waitText(view, "First fixture thread");
    if (!original) await waitText(view.locator(".review-code .token.keyword"), "class");

    await action(view, "reply", 'compose="reply"').click();
    await textField(view).fill("Canceled fixture draft");
    await label(view, /^Cancel$/).click();
    await textField(view).waitFor({ state: "hidden" });
    assert.equal(vm.posts.length, 0);

    await action(view, "inline", 'compose="inline"').click();
    const inlineBody = 'Review the "fixture" line.\nSecond line.';
    await textField(view).fill(inlineBody);
    await waitText(view, original ? /^GitHub comment · first\.rb:\d+$/ : /^GitHub inline · first\.rb:\d+$/);
    assert.equal(vm.posts.length, 0);
    vm.control.reject = true;
    await label(view, /^Post to GitHub$/).click();
    await label(view, /^Retry post$/).waitFor();
    assert.equal(await textField(view).inputValue(), inlineBody);
    await label(view, /^Retry post$/).dblclick();
    await textField(view).waitFor({ state: "hidden" });
    assert.equal(vm.control.rejected, 1);
    assert.equal(vm.posts.length, 1);
    assert.equal(vm.posts[0].route, pull + "/comments");
    assert.equal(vm.posts[0].payload.body, inlineBody);
    assert.equal(vm.posts[0].payload.commit_id, vm.headOne);
    assert.equal(vm.posts[0].payload.path, "first.rb");

    await action(view, "reply", 'compose="reply"').click();
    await textField(view).fill("Fixture reply");
    await waitText(view, original ? "GitHub comment · Reply to thread 91" : "GitHub reply · thread 91");
    assert.equal(vm.posts.length, 1);
    await label(view, /^Post to GitHub$/).click();
    await textField(view).waitFor({ state: "hidden" });
    assert.equal(vm.posts.length, 2);
    assert.deepEqual(vm.posts[1], { route: pull + "/comments/91/replies", payload: { body: "Fixture reply" } });
    await label(view, /^PR discussion/).click();
    await waitText(view, "Existing fixture discussion");
    await label(view, /^New GitHub comment$/).click();
    await textField(view).fill("Fixture discussion");
    const discussionDraft = view.locator(selector(".rq-compose", "[data-review-post]"));
    await waitText(discussionDraft, original ? "GitHub comment · PR discussion" : "GitHub PR discussion");
    assert.equal(vm.posts.length, 2);
    if (!original) vm.control.lost = true;
    await label(view, /^Post to GitHub$/).click();
    await waitText(view, "Fixture discussion");
    await textField(view).waitFor({ state: "hidden" });
    assert.deepEqual(vm.posts[2], { route: issue, payload: { body: "Fixture discussion" } });
    assert.equal(vm.posts.length, 3);
    assert.deepEqual(vm.bad, []);
    checks.push("cancel", "explicit-post-confirmation", "provider-rejection-retry", "one-inline-post", "one-reply", "one-discussion-post");
    if (!original) checks.push("lost-provider-reply-reconciled");

    await label(view, /^Code & threads/).click();
    const mark = label(view, /^Mark reviewed & advance$/);
    await mark.dblclick();
    await waitText(view, "1/4 files reviewed");
    await pickFile(view, "first.rb", 0);
    await label(view, /^Mark unreviewed$/).click();
    await initialProgress.waitFor();
    await mark.click();
    await waitText(view, "1/4 files reviewed");
    await pickFile(view, "large.txt", 1);
    const full = view.getByText("Open full diff", { exact: true });
    await full.waitFor();
    assert.equal(await view.locator(selector(".rq-line", "[data-review-line]")).count(), 0);
    const jumpRoute = !original && await checkDeferredJumps(page, view, pr, patchRes.snapshot_id, vm.headOne);
    if (jumpRoute) checks.push("deferred-jump-inputs", "deferred-next-thread", "left-and-moved-coordinates",
      "invalid-and-empty-anchors", "targeted-reload");
    await full.click();
    const fullPage = page.locator(selector("[data-rq-full-diff]", '[data-review-queue][data-full=true]'));
    await fullPage.waitFor();
    const direct = page.url();
    assert.match(direct, /snapshot=/);
    const source = fullPage.locator(selector(".rq-line", "[data-review-row]"));
    assert(await source.count() >= 420);
    assert((await source.last().textContent()).includes("fixture line 420"));
    if (!original) assert.equal(await fullPage.locator("[data-code-language]").count(), 0);
    await page.reload();
    await fullPage.waitFor();
    assert(await source.count() >= 420);
    const bounds = await geometry(page);
    assert(bounds.document <= bounds.viewport + 1, JSON.stringify(bounds));
    if (evidence) await page.screenshot({ path: path.join(evidence, target.slice(2) + "-" + width + "-full.png") });
    await page.getByText("Back to Review", { exact: true }).first().click();
    await view.waitFor();
    if (original) {
      await pickFile(view, "large.txt", 1);
      await view.getByText("Open full diff", { exact: true }).waitFor();
    } else {
      await waitText(view, "1/4 files reviewed");
      await returnFileWithManagementOpen(page, view, agent);
      checks.push("management-survives-file-load");
    }
    checks.push("review-and-undo", "deferred-full-diff", "full-direct-reload", "review-back", "layout");

    vm.control.head = vm.headTwo;
    const refreshMetadata = label(page, /^Refresh metadata$/).first();
    if (original && !await refreshMetadata.isVisible()) {
      await page.getByText("Manage pull requests (1)", { exact: true }).first().click();
    }
    const [metadataReceived] = await Promise.all([
      page.waitForResponse(response =>
        new URL(response.url()).pathname === api + "/metadata/refresh" && response.request().method() === "POST"),
      refreshMetadata.click()
    ]);
    assert.equal(metadataReceived.status(), 200);
    assert.deepEqual((await metadataReceived.json()).failed, []);
    const stale = page.getByText("Stale", { exact: false }).filter({ visible: true }).first();
    await stale.waitFor();
    checks.push("metadata-refresh-after-full-diff");
    if (jumpRoute) {
      await page.goto(jumpRoute);
      await page.locator(".review-empty:focus").getByText("Line unavailable in this diff.", { exact: true }).waitFor();
      assert.equal(await page.locator("[data-review-line][aria-pressed=true]").count(), 0);
      await page.getByRole("link", { name: "Back to Review", exact: true }).first().click();
      await view.waitFor();
      await pickFile(view, "large.txt", 1);
      await view.locator('[data-review-inline-threads] [data-review-thread="93"]').getByText("Line unavailable in this diff.").waitFor();
      assert.equal(await view.locator("[data-review-full-jump]").count(), 0);
      await view.getByRole("link", { name: "Open full diff", exact: true }).waitFor();
      await pickFile(view, "first.rb", 0);
      checks.push("stale-deferred-jump-rejected");
    }
    const stalePost = { kind: "inline", body: "Stale must never post", snapshot_id: patchRes.snapshot_id,
      path: "first.rb", hunk_index: 0, line_index: 1 };
    await vm.json(api + "/" + id + "/comments", 409, { method: "POST", data: stalePost });
    assert.equal(vm.posts.length, 3);
    if (original) await page.locator('details[data-state-key^="pr-details:"] > summary').first().click();
    else {
      await page.waitForFunction(() => document.querySelector('[data-review-compose="inline"]')?.disabled === true);
      await page.locator("[data-review-details] > summary").press("Enter");
      checks.push("stale-inline-control-disabled");
    }
    vm.control.fail = "patch";
    const [failedRefresh] = await Promise.all([
      page.waitForResponse(response => new URL(response.url()).pathname === api + "/" + id + "/refresh" &&
        response.request().method() === "POST"),
      label(page, /^Refresh$/).filter({ visible: true }).first().click()
    ]);
    assert.equal(failedRefresh.status(), 502);
    const retry = original ? page.locator("[data-retry-review-diff]").first() : label(page, /^Retry$/);
    await retry.waitFor();
    if (!original) {
      await page.evaluate(hash => { location.hash = hash; }, new URL(root).hash);
      await view.waitFor({ state: "hidden" });
      await page.evaluate(hash => { location.hash = hash; }, new URL(pr).hash);
      await retry.waitFor();
      checks.push("selected-refresh-error-survives-navigation");
    }
    vm.control.fail = "";
    await retry.click();
    if (original) {
      await view.waitFor();
      const refresh = label(page, /^Refresh$/).first();
      if (!await refresh.isVisible()) await page.locator('details[data-state-key^="pr-details:"] > summary').first().click();
      await refresh.click();
    }
    const deadline = Date.now() + 12000;
    for (;;) {
      const loaded = (await vm.json(api + "/" + id + "/diff")).diff;
      if (loaded.head_sha === vm.headTwo) break;
      assert(Date.now() < deadline, "Diff refresh did not reach the new head");
      await new Promise(resolve => setTimeout(resolve, 80));
    }
    // Leave the live page before stopping its host. The snapshot must load from a cold start.
    await page.goto("about:blank");
    await vm.stop();
    await vm.start();
    await page.goto(direct);
    if (!original) await fullPage.waitFor();
    await page.reload();
    if (original) await waitText(page, "Diff revision unavailable");
    else {
      await fullPage.waitFor();
      assert((await page.locator(".review-snapshot").first().textContent()).includes(vm.headOne));
    }
    await page.goto(pr);
    await view.waitFor();
    const revision = original ? page.getByText(vm.headTwo.slice(0, 8), { exact: true }).first() :
      page.locator(".review-snapshot").filter({ hasText: vm.headTwo }).first();
    if (original && !await revision.isVisible()) {
      await page.locator('details[data-state-key^="pr-details:"] > summary').first().click();
    }
    if (!original) await page.locator("[data-review-details] > summary").click();
    await revision.waitFor();
    checks.push("refreshed-head-after-restart");
    if (original) {
      await removePR(page, view);
    } else {
      await view.getByRole("link", { name: "Open draft", exact: true }).click();
      await checkPrivateDraft(page, patchRes.snapshot_id);
      checks.push("private-draft-restored-after-restart");
    }
    await page.goto(root + "/archive");
    await label(page, /^Archive selected$/).click();
    const archiveConfirm = page.locator(selector("[data-confirmation-accept]", "#agent-archive-confirmation [type=submit]"));
    const [archived] = await Promise.all([
      page.waitForResponse(response => {
        const route = new URL(response.url()).pathname;
        const accepted = original ? ["/agents/archive", "/agents/" + agent + "/archive"] :
          ["/ui/fragments/agents/archive-review/confirm"];
        return accepted.includes(route) && response.request().method() === "POST";
      }),
      archiveConfirm.click()
    ]);
    assert.equal(archived.status(), 200);
    assert.equal((await vm.json("/agents/" + agent)).agent.archived, true);
    await page.goto(root);
    if (original) {
      await waitText(page, "Archived agent");
      await more.click();
    } else {
      await page.locator('[data-agent-result][data-archived="true"]').waitFor();
      await page.locator("#task-conversation-actions > summary").click();
    }
    assert.equal(await menuReview.filter({ visible: true }).count(), 0);
    checks.push("archived-conversation-hides-review");
    if (!original) {
      await page.goto(pr);
      await view.waitFor();
      await pickFile(view, "first.rb", 0);
      await waitText(view, "First fixture thread");
      assert.equal(await view.locator("[data-review-private], [data-review-open-draft]").count(), 0);
      await removePR(page, view);
      checks.push("archived-review-private-actions-hidden");
    }
    assert.equal(vm.posts.length, 3);
    checks.push("stale-rejected", "snapshot-restart", "remove");
    const active = await vm.create("Review disabled fixture");
    await vm.stop();
    vm.auth(false);
    await vm.start();
    const setup = (await vm.json("/setup/summary")).setup;
    assert.equal(setup.github.enabled, false);
    await page.goto(vm.origin + "/ui#agent/" + active);
    const [setupRead] = await Promise.all([
      page.waitForResponse(response => response.url().endsWith("/setup/summary") && response.ok()),
      page.reload()
    ]);
    assert.equal((await setupRead.json()).setup.github.enabled, false);
    await more.click();
    assert.equal(await menuReview.filter({ visible: true }).count(), 0);
    if (!original) {
      await page.goto(vm.origin + "/ui#agent/" + active + "/pr-diffs");
      await waitText(page, "GitHub review unavailable");
    }
    checks.push("menu-follows-host-github-availability");
    const browserErrors = errors.filter(message => !/ResizeObserver loop/.test(message));
    assert.deepEqual(browserErrors, []);
    return { target, width, height, checks, bounds, browser: browser.version(), providerPosts: vm.posts.length };
  } catch (error) {
    console.error(vm.diagnostics());
    console.error("URL", page.url(), "Rendered", (await page.locator("body").innerText().catch(() => "")).slice(0, 1600));
    if (evidence) await page.screenshot({ path: path.join(evidence, target.slice(2) + "-" + width + "-failure.png") }).catch(() => {});
    throw error;
  } finally {
    await context.close();
    await vm.dispose();
  }
}

// Review shows up to 300 selectable rows inline. Both files belong to one snapshot in one session.
async function rowLimit(browser, width, height) {
  const sizes = [300, 301];
  const name = count => "rows-" + count + ".txt";
  const row = (count, number) => "limit " + count + " row " + number;
  const after = Object.fromEntries(sizes.map(count =>
    [name(count), Array.from({ length: count }, (_, index) => row(count, index + 1) + "\n").join("")]));
  const vm = await fixture(target, path.resolve(product), { after });
  const context = await browser.newContext({ viewport: { width, height }, reducedMotion: "reduce", serviceWorkers: "block" });
  try {
    await vm.start();
    const agent = await vm.create("Review row limit fixture");
    const api = "/agents/" + agent + "/pull-requests";
    const { catalog_revision } = await vm.json(api);
    const { pull_request_id: id } = await vm.json(api, 201, { method: "POST", data: { url: vm.pullUrl, catalog_revision } });
    const { diff } = await vm.json(api + "/" + id + "/refresh", 200, { method: "POST", data: {} });
    const patchRows = sizes.map(count => {
      const lines = diff.files.find(file => file.path === name(count)).hunks.flatMap(hunk => hunk.lines);
      return lines.filter(line => ["added", "removed", "context"].includes(line.kind)).length;
    });
    assert.deepEqual(patchRows, sizes);

    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
    const page = await context.newPage();
    page.setDefaultTimeout(14000);
    await page.goto(vm.origin + "/ui#agent/" + agent + "/pr-diffs/" + id);
    const view = primary(page);
    const inline = view.locator("[data-review-row]");
    const open = page.getByRole("link", { name: "Open full diff", exact: true });
    const [last, over] = sizes;
    await pickFile(view, name(last));
    await inline.filter({ hasText: row(last, last) }).waitFor();
    const atLimit = { inline: await inline.count(), selectable: await view.locator("[data-review-line]").count(), open: await open.count() };
    assert.deepEqual(atLimit, { inline: 300, selectable: 300, open: 0 });

    await pickFile(view, name(over));
    await open.waitFor();
    const overLimit = { inline: await inline.count(), selectable: await view.locator("[data-review-line]").count(), open: await open.count() };
    assert.deepEqual(overLimit, { inline: 0, selectable: 0, open: 1 });
    await open.click();
    const full = page.locator("[data-review-queue][data-full=true] [data-review-row]");
    await full.first().waitFor();
    assert.equal(await full.count(), 301);
    assert.equal((await full.last().locator("code").textContent()).trim(), "+ " + row(over, over));
    return { target, width, check: "row-limit", patchRows, atLimit, overLimit, full: await full.count() };
  } catch (error) {
    console.error(vm.diagnostics());
    throw error;
  } finally {
    await context.close();
    await vm.dispose();
  }
}

(async () => {
  if (evidence) fs.mkdirSync(evidence, { recursive: true });
  const browser = await chromium.launch(process.env.CHROME_PATH ?
    { executablePath: process.env.CHROME_PATH } : { channel: "chrome" });
  try {
    for (const [width, height] of viewports) {
      const result = await trial(browser, width, height);
      observe.push(result);
      console.log(JSON.stringify(result));
      if (!original) console.log(JSON.stringify(await rowLimit(browser, width, height)));
    }
    if (evidence) fs.writeFileSync(path.join(evidence, target.slice(2) + ".json"), JSON.stringify(observe, null, 2) + "\n");
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
