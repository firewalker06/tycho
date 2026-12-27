"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const { setTimeout: delay } = require("node:timers/promises");
const path = require("node:path");
const { fixture } = require("../support/review_fixture.cjs");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

async function tabTo(page, control) {
  for (let count = 0; count < 80; count++) {
    if (await control.evaluate(node => node === document.activeElement)) return;
    await page.keyboard.press("Tab");
  }
  assert.fail("The requested control was not reachable with Tab");
}

async function use(page, control, pointer) {
  if (pointer) return control.click();
  await tabTo(page, control);
  await page.keyboard.press("Enter");
}

async function focusState(page, control) {
  await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  return control.evaluate(node => {
    const active = document.activeElement;
    const bounds = node.getBoundingClientRect();
    const appHeader = document.querySelector("#app > header");
    const headerBottom = appHeader.contains(node) ? 0 : appHeader.getBoundingClientRect().bottom;
    const viewport = visualViewport;
    const pane = node.closest("[data-panel-scroll]");
    const clip = pane?.getBoundingClientRect();
    const y = (bounds.top + bounds.bottom) / 2;
    const hit = node.contains(document.elementFromPoint((bounds.left + bounds.right) / 2, y));
    return {
      focused: active === node, focusVisible: node.matches(":focus-visible"),
      visible: bounds.height > 0 && bounds.top >= Math.max(headerBottom, clip?.top ?? 0) - 1 &&
        bounds.bottom <= Math.min(viewport.height, clip?.bottom ?? viewport.height) + 1 && hit,
      active: { tag: active.tagName, action: active.dataset.reviewCompose, comment: active.dataset.comment,
        reload: active.hasAttribute("data-review-reload-comments"), tab: active.dataset.reviewTab,
        thread: active.dataset.reviewThread, id: active.id },
      rect: bounds.toJSON(), viewport: [viewport.width, viewport.height],
      scroll: (pane || document.scrollingElement).scrollTop,
      disclosure: node.closest("[data-review-thread]")?.querySelector("details")?.open,
    };
  });
}

async function within(promise, message) {
  const expiry = AbortSignal.timeout(9000);
  const abort = new Promise((_, reject) => expiry.addEventListener("abort", () => reject(Error(message)), {once:true}));
  return Promise.race([promise, abort]);
}

async function holdFragment(page, origin, pathname, results) {
  const arrived = Promise.withResolvers();
  const release = Promise.withResolvers();
  await page.route(url => url.origin === origin && url.pathname === pathname, async route => {
    try {
      const response = await route.fetch();
      arrived.resolve(response.status());
      await release.promise;
      await route.fulfill({ response }).catch(() => {});
    } catch (error) {
      arrived.reject(error);
    }
  }, { times: 1 });
  const response = within(arrived.promise, "The review comments response did not reach the fixture");
  response.catch(() => {});
  results.push(release.resolve);
  return { arrived: response, release: release.resolve };
}

async function run(browser, target, product, width, scenario, output) {
  const vm = await fixture(target, product);
  const held = [];
  const submissions = [];
  const record = {width, scenario, measurements: {}, submissions};
  let context, page;
  const tag = scenario + "-" + width;
  const postCount = () => vm.requests.filter(r => r.method === "POST").length;
  try {
    await vm.start();
    const agent = await vm.create("Review reply focus fixture");
    const catalog = "/agents/" + agent + "/pull-requests";
    const commentFragment = "/ui/fragments/agents/" + agent + "/review/comments";
    const pr = (await vm.json(catalog, 201, {method:"POST", data:{
      url:vm.pullUrl, catalog_revision:(await vm.json(catalog)).catalog_revision
    }})).pull_request_id;
    const api = catalog + "/" + pr;
    const hash = "#agent/" + agent + "/pr-diffs/" + pr;
    vm.inline.push(...[91,92].map(id => ({id, body:"Fixture thread " + id, path:"first.rb", line:2,
      side:"RIGHT", commit_id:vm.headOne, original_commit_id:vm.headOne, original_line:2, user:{login:"fixture-author"}})));
    await vm.json(api + "/refresh", 200, {method:"POST", data:{}});
    context = await browser.newContext({viewport:{width,height:844}, isMobile:width<400, hasTouch:width<400,
      colorScheme:"light", serviceWorkers:"block"});
    await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
    await context.addInitScript(({origin, token}) => {
      if (location.origin !== origin) return;
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", "light");
    }, {origin:vm.origin, token:vm.token});
    page = await context.newPage();
    page.setDefaultTimeout(9000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    let refreshRequests = 0;
    page.on("request", request => {
      const pathname = new URL(request.url()).pathname;
      if (pathname === commentFragment) refreshRequests++;
      if (request.method() === "POST" && [api + "/comments", api + "/comments-confirmation"].includes(pathname)) {
        submissions.push(request.postDataJSON());
      }
    });
    await page.goto(vm.origin + "/ui" + hash);
    const queue = page.locator("[data-review-queue]");
    const thread = id => queue.locator('[data-review-inline-threads] [data-review-thread="' + id + '"]');
    const reply = id => thread(id).getByRole("button", {name:"Reply on GitHub"});
    const details = id => thread(id).locator("details").first();
    const reload = queue.locator("[data-review-reload-comments]");
    const field = queue.locator("[data-review-editor] textarea");
    const submit = queue.locator("[data-review-submit]");
    const code = queue.locator('[data-review-tab="code"]');
    const marker = queue.getByText("Delayed fixture marker", {exact:true});
    const status = queue.locator("[data-review-post-status]");
    const capture = async (label, control) => {
      const metrics = await focusState(page, control);
      record.measurements[label] = metrics;
      return metrics;
    };
    await reply(92).waitFor();
    const pointer = width >= 400;

    if (scenario === "manual") {
      const expectedRequests = refreshRequests + 1;
      vm.inline.push({id:93, body:"Delayed fixture marker", path:"first.rb", line:2, user:{login:"fixture-author"}});
      const response = await holdFragment(page, vm.origin, commentFragment, held);
      await use(page, reload, pointer);
      assert.equal(await response.arrived, 200);
      const pending = await capture("reload-pending", reload);
      if (pending.focused) {
        await page.keyboard.press("Enter");
        await page.keyboard.press("Space");
      }
      assert.equal(refreshRequests, expectedRequests, "Repeated activation must not start a second pending reload");
      response.release();
      await marker.waitFor();
      const completed = await capture("reload-complete", reload);
      assert.equal(postCount(), 0);
      assert(pending.focused && pending.visible && completed.focused && completed.visible,
        "Manual Reload comments must keep visible focus while loading and after rendering");
      return;
    }

    const differentReply = ["other", "late-other"].includes(scenario);
    await use(page, details(differentReply ? 92 : 91).locator("summary"), pointer);
    await use(page, reply(91), pointer);
    const body = "Synthetic reply " + tag;
    await field.fill(body);
    if (scenario === "rejected") {
      vm.control.reject = true;
      await use(page, submit, pointer);
      await submit.filter({hasText:"Retry post"}).waitFor();
      assert.equal(await field.inputValue(), body);
      const retry = await capture("retry", submit);
      assert(retry.focused && retry.visible, "A normal rejection must leave Retry in view");
      assert.equal(postCount(), 1);
      assert.equal(vm.posts.length, 0);
    }

    if (scenario === "saved") {
      vm.control.lost = true;
      vm.control.hidePostedInline = true;
      await use(page, submit, pointer);
      await submit.filter({hasText:"Check delivery"}).waitFor();
      await use(page, submit, pointer);
      const aside = queue.getByRole("button", {name:"Set aside submission"});
      await aside.waitFor();
      page.once("dialog", dialog => dialog.accept());
      await use(page, aside, pointer);
      await field.waitFor({state:"hidden"});
      await page.reload();
      const saved = queue.getByRole("region", {name:"Unconfirmed submissions"});
      const summary = saved.locator("summary");
      await summary.waitFor();
      if (!await summary.evaluate(node => node.parentElement.open)) await use(page, summary, pointer);
      await use(page, saved.getByRole("button", {name:"Open saved submission",exact:true}), pointer);
      assert.equal(await field.inputValue(), body);
      vm.control.hidePostedInline = false;
    }

    let oldResponse;
    if (scenario === "stale") {
      vm.inline.push({id:94, body:"Stale fixture marker", path:"first.rb", line:2, user:{login:"fixture-author"}});
      oldResponse = await holdFragment(page, vm.origin, commentFragment, held);
      await use(page, reload, pointer);
      assert.equal(await oldResponse.arrived, 200);
      vm.inline.splice(vm.inline.findIndex(item => item.id === 94), 1);
    }
    const postReleased = Promise.withResolvers();
    vm.control.pausePost = postReleased.promise;
    held.push(postReleased.resolve);
    const endpoint = scenario === "saved" ? "/comments-confirmation" : "/comments";
    const sent = page.waitForRequest(request => request.method() === "POST" && new URL(request.url()).pathname === api + endpoint);
    sent.catch(() => {});
    await use(page, submit, pointer);
    await sent;
    if (scenario !== "saved") {
      for (let count = 0; count < 24 && vm.posts.length === 0; count++) await delay(75);
      assert.equal(vm.posts.length, 1, "The synthetic provider must receive the post before the thread changes");
    }
    if (scenario === "reply") {
      await page.keyboard.press("Space");
      await page.keyboard.press("Enter");
      assert.equal(submissions.length, 1, "Repeated activation must use the one pending reply");
    }
    if (scenario === "other") await tabTo(page, reply(92));
    if (["reload", "stale"].includes(scenario)) await tabTo(page, reload);
    if (scenario === "removed") vm.inline.splice(0, 1);
    vm.inline.push({id:93, body:"Delayed fixture marker", path:"first.rb", line:2, user:{login:"fixture-author"}});
    const response = await holdFragment(page, vm.origin, commentFragment, held);
    postReleased.resolve();
    assert.equal(await response.arrived, 200);
    const message = scenario === "saved" ? "GitHub confirmed the previous comment." : "Comment posted to GitHub.";
    await status.getByText(message, {exact:true}).waitFor();
    if (scenario === "route") {
      const picker = queue.locator("[data-review-picker]");
      if (await picker.isVisible()) {
        await tabTo(page, picker);
        await picker.selectOption("second.js");
      } else {
        const file = queue.locator('[data-review-file="second.js"]');
        await tabTo(page, file);
        await page.keyboard.press("Enter");
      }
      await page.locator('[data-review-queue][data-file="second.js"]').waitFor();
      await queue.getByText("No inline threads in this file.", {exact:true}).waitFor();
      const oldReply = page.waitForResponse(value => new URL(value.url()).pathname === commentFragment &&
        new URL(value.url()).searchParams.get("file") === "first.rb");
      response.release();
      await oldReply;
      const routed = await capture("other-file", picker);
      assert(routed.focused && routed.visible, "An old thread response must keep focus on the new file");
      assert.equal(await marker.count(), 0);
      assert.equal(vm.posts.length, 1);
      return;
    }
    if (scenario === "late-other") await tabTo(page, reply(92));
    if (scenario === "outside") await tabTo(page, page.locator("#agent-switcher-trigger"));
    const expected = differentReply ? reply(92) : ["reload", "stale"].includes(scenario) ? reload :
      scenario === "outside" ? page.locator("#agent-switcher-trigger") :
      scenario === "removed" ? code : reply(91);
    const waiting = await capture("post-accepted-refresh-pending", expected);
    response.release();
    await marker.waitFor();
    if (oldResponse) {
      const stale = page.waitForResponse(value => new URL(value.url()).pathname === commentFragment);
      oldResponse.release();
      await stale;
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      assert.equal(await queue.getByText("Stale fixture marker", {exact:true}).count(), 0);
      assert.equal(await marker.count(), 1);
    }
    const settled = await capture("refresh-settled", expected);
    assert.equal(postCount(), scenario === "rejected" ? 2 : 1);
    assert.equal(vm.posts.length, 1);
    assert.deepEqual(vm.posts[0].payload, {body});
    assert(vm.posts[0].route.endsWith("/91/replies"));
    assert(submissions.every(entry => entry.reply_to === 91 && entry.body === body &&
      entry.client_request_id === submissions[0].client_request_id));
    assert.deepEqual(vm.bad, []);
    assert.deepEqual(errors, []);
    const before = scenario === "removed" ? true : waiting.focused && waiting.visible;
    assert(before && settled.focused && settled.visible, "The expected control must keep visible focus through the automatic refresh");
    if (scenario === "reply" || differentReply) assert.equal(settled.disclosure, true);
  } catch (error) {
    record.failure = String(error.stack || error);
    throw error;
  } finally {
    for (const release of held) release();
    if (output && page) {
      await page.screenshot({path:path.join(output, tag + ".png"), animations:"disabled", timeout:2500}).catch(()=>{});
    }
    try {
      await context?.close();
    } finally {
      await vm.dispose();
    }
    record.providerPosts = vm.posts.length;
    record.providerAttempts = postCount();
    record.fixtureRemoved = !fs.existsSync(path.dirname(vm.state));
    if (output) fs.writeFileSync(path.join(output, tag + ".json"), JSON.stringify(record,null,2) + "\n");
    console.log(JSON.stringify(record));
  }
}

(async () => {
  const [target, product] = process.argv.slice(2);
  assert(["--ruby", "--binary"].includes(target) && product);
  const output = process.env.TYCHO_REVIEW_REPLY_EVIDENCE;
  const browser = await chromium.launch({
    executablePath:process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    env:fixtureChromeEnvironment(process.env.HOME, process.env.PATH),
    args:["--disable-background-networking", "--disable-sync", "--no-first-run", "--disable-component-update"]
  });
  try {
    for (const width of [390,1440]) {
      const cases = ["reply","other","reload","manual","removed","outside","rejected","saved","stale","route","late-other"];
      for (const scenario of width === 390 ? cases : cases.slice(0,4)) {
        try {
          await run(browser,target,path.resolve(product),width,scenario,output);
        } catch {
          process.exitCode = 1;
        }
      }
    }
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
