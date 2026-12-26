"use strict";

const { readAgent } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture, pull, issue } = require("../support/review_fixture.cjs");

const [target = "--ruby", product = "app/server.rb"] = process.argv.slice(2);
const evidence = process.env.TYCHO_REVIEW_KEYBOARD_EVIDENCE;
const savedSummary = "Saved History Review keyboard fixture.";
const attachmentTitle = "Saved route fixture";
const draft = "Keep the draft and selection.";
const selection = [9, 14, "backward"];

function seedSummary(vm, agent) {
  const file = path.join(vm.state, "agent-runs", agent + ".json");
  const record = JSON.parse(readAgent(file));
  const run = randomUUID();
  const now = new Date().toISOString();
  fs.writeFileSync(file + ".fixture", JSON.stringify({
    ...record, phase: "finished", result: "success", current_run_id: run, run_count: 1, revision: 1,
    started_at: now, finished_at: now, updated_at: now, summary: savedSummary, last_exit_code: 0,
    result_details: { attachments: [{ type: "file", title: attachmentTitle, path: "first.rb" }] },
    transcript: [{ kind: "message", role: "assistant", content: "Synthetic history entry.",
      metadata: { run_id: run }, created_at: now }]
  }), { mode: 0o600 });
  fs.renameSync(file + ".fixture", file);
  return run;
}

async function trial(browser, width, height) {
  const vm = await fixture(target, path.resolve(product));
  let context;
  try {
    await vm.start();
    const agent = await vm.create("Review keyboard fixture");
    const other = await vm.create("Different Review keyboard fixture");
    const run = seedSummary(vm, agent);
    const seeded = await vm.json("/agents/" + agent);
    const attachment = seeded.agent.attachments.find(item => item.title === attachmentTitle);
    assert(attachment, "The fixture must have a saved attachment");
    const reviewPath = "/agents/" + agent + "/pull-requests";
    const attached = await vm.json(reviewPath, 201, {
      method: "POST", data: { url: vm.pullUrl, catalog_revision: 0 }
    });
    await vm.json(reviewPath + "/" + attached.pull_request_id + "/refresh", 200, { method: "POST", data: {} });

    const root = "#agent/" + agent;
    const saved = root + "/summary/" + run;
    context = await browser.newContext({
      viewport: { width, height }, isMobile: width < 400, hasTouch: width < 400,
      reducedMotion: "reduce", colorScheme: "light", serviceWorkers: "block"
    });
    await context.route("**/*", async route => {
      const url = new URL(route.request().url());
      if (url.origin !== vm.origin) return route.abort();
      if (url.pathname !== "/ui") return route.continue();
      const response = await route.fetch({ maxRedirects: 0 });
      await route.fulfill({ response, headers: { ...response.headers(), "permissions-policy": "microphone=()" } });
    });
    await context.addInitScript(token => {
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", "light");
      // Defer the callbacks for one genuine browser hashchange. The navigation
      // and pointer input still go through the browser.
      const add = window.addEventListener;
      let pending;
      window.holdReviewNavigation = to => {
        pending = { from: location.hash, to, callbacks: [] };
      };
      window.reviewNavigationHeld = () => Boolean(pending?.callbacks.length);
      window.deliverReviewNavigation = () => {
        const { callbacks } = pending;
        pending = null;
        for (const notify of callbacks) notify();
      };
      window.addEventListener = function (type, listener, options) {
        if (type !== "hashchange") return add.call(this, type, listener, options);
        return add.call(this, type, function (event) {
          if (pending && new URL(event.oldURL).hash === pending.from && new URL(event.newURL).hash === pending.to) {
            pending.callbacks.push(() => listener.call(this, event));
          } else {
            listener.call(this, event);
          }
        }, options);
      };
    }, vm.token);

    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const pane = kind => page.locator('[data-agent-pane="' + kind + '"]');
    const toggle = kind => page.locator('[data-panel-toggle="' + kind + '"]');
    const prompt = page.locator("#task-turn-prompt");
    const menu = page.locator("#task-conversation-actions");
    const trigger = menu.locator(":scope > summary");
    const action = menu.locator("[data-review-menu]");
    const review = pane("review").locator("#agent-review");
    const menuState = () => action.evaluate(item => ({
      open: item.closest("details").open, focused: document.activeElement === item,
      activeTag: document.activeElement.tagName
    }));
    const assertDraft = async () => assert.deepEqual(await prompt.evaluate(node => [
      node.value, [node.selectionStart, node.selectionEnd, node.selectionDirection]
    ]), [draft, selection]);
    const capture = name => evidence && page.screenshot({ path: path.join(evidence, width + "-" + name + ".png") });
    const view = page.locator("#task-agent-view");
    const publicRoute = hash => page.evaluate(destination => { location.assign(destination); }, hash);
    const waitForView = kind => page.waitForFunction(value =>
      document.getElementById("task-agent-view").dataset.agentSelected === value, kind);
    const holdNavigation = async (hash, navigate) => {
      await page.evaluate(destination => window.holdReviewNavigation(destination), hash);
      await navigate();
      await page.waitForFunction(destination =>
        location.hash === destination && window.reviewNavigationHeld(), hash);
    };
    const focusReview = async () => {
      const steps = await action.evaluate(item => {
        const items = [...item.closest("details").querySelectorAll('[role="menuitem"]:not([hidden], [aria-disabled="true"])')]
          .filter(node => node.getClientRects().length);
        return items.indexOf(item) + 1;
      });
      assert(steps > 0);
      for (let step = 0; step < steps; step++) await page.keyboard.press("ArrowDown");
      return menuState();
    };

    await page.goto(vm.origin + "/ui" + root);
    await prompt.fill(draft);
    await prompt.evaluate((node, range) => {
      node.setSelectionRange(...range);
      node.dispatchEvent(new Event("select", { bubbles: true }));
    }, selection);
    const history = pane("conversation").getByRole("link", { name: "Open full summary", exact: true }).last();
    await history.click();
    await page.waitForURL("**/summary/" + run);
    await pane("summary").getByText(savedSummary, { exact: true }).waitFor();
    await holdNavigation(root, () => toggle("conversation").click());
    await trigger.click();
    assert.equal(await menu.evaluate(node => node.open), true);
    const before = await focusReview();
    assert.deepEqual(before, { open: true, focused: true, activeTag: "A" });
    assert.equal(await view.getAttribute("data-agent-selected"), "summary");
    await page.evaluate(() => window.deliverReviewNavigation());
    const after = await menuState();
    const selectedView = await view.getAttribute("data-agent-selected");
    console.log(JSON.stringify({ width, event: "delivered Conversation hashchange", before, after, view: selectedView, errors }));
    await capture("menu-after-route");
    assert.deepEqual(after, before, "The return hashchange must preserve the open menu and Review focus");
    assert.equal(selectedView, "conversation");
    await page.keyboard.press("Enter");
    await review.getByRole("heading", { name: "Review fixture", exact: true }).waitFor();
    await review.locator(".review-code").getByText("fixture_one", { exact: false }).waitFor();
    await capture("review");
    await review.getByRole("button", { name: "Close Review", exact: true }).press("Enter");
    await pane("review").waitFor({ state: "hidden" });
    assert.equal(await toggle("review").evaluate(node => document.activeElement === node), true);
    assert.equal(await menu.evaluate(node => node.open), false);
    await assertDraft();

    await trigger.click();
    await page.keyboard.press("ArrowDown");
    await page.keyboard.press("Escape");
    assert.equal(await menu.evaluate(node => node.open), false);
    assert.equal(await trigger.evaluate(node => document.activeElement === node), true);
    await trigger.click();
    await prompt.click();
    assert.equal(await menu.evaluate(node => node.open), false);
    // Restore the selection changed by the outside click before testing route persistence.
    await prompt.evaluate((node, range) => {
      node.setSelectionRange(...range);
      node.dispatchEvent(new Event("select", { bubbles: true }));
    }, selection);
    await trigger.click();
    await page.keyboard.press("ArrowDown");
    await page.evaluate(hash => { location.hash = hash; }, saved);
    await page.waitForFunction(() => document.getElementById("task-agent-view").dataset.agentSelected === "summary");
    assert.equal(await menu.evaluate(node => node.open), false, "The previous Conversation menu closed on the Summary route");
    await trigger.click();
    await page.evaluate(hash => { location.hash = hash; }, root);
    await page.waitForFunction(() => document.getElementById("task-agent-view").dataset.agentSelected === "conversation");
    assert.equal(await menu.evaluate(node => node.open), false, "A menu opened on Summary closed on return to Conversation");
    await assertDraft();
    await trigger.click();
    await page.evaluate(() => { location.hash = "#agents"; });
    await page.locator('#app[data-view="catalog"]').waitFor();
    assert.equal(await menu.evaluate(node => node.open), false);
    await page.evaluate(hash => { location.hash = hash; }, root);
    await prompt.waitFor();
    await assertDraft();

    await trigger.click();
    await page.evaluate(hash => { location.hash = hash; }, "#agent/" + other);
    await page.getByText("Different Review keyboard fixture", { exact: true }).first().waitFor();
    assert.equal(await menu.evaluate(node => node.open), false);
    await trigger.click();
    assert.equal(await action.getAttribute("href"), "#agent/" + other + "/pr-diffs");
    await page.keyboard.press("Escape");

    const keptMenus = [];
    const app = page.locator("#app");
    const returnedFrom = async () => {
      await publicRoute(root);
      await prompt.waitFor();
      await waitForView("conversation");
      await page.getByText("Review keyboard fixture", { exact: true }).first().waitFor();
      await assertDraft();
    };
    const expectDismissal = async (destination, hash, navigate, rendered) => {
      await holdNavigation(hash, navigate);
      assert.equal(await view.getAttribute("data-agent-selected"), "conversation");
      assert.equal(await app.getAttribute("data-agent-diff"), null);
      assert.equal(await menu.evaluate(node => node.open), false);
      await trigger.click();
      const before = await focusReview();
      assert.deepEqual(before, { open: true, focused: true, activeTag: "A" });
      await page.evaluate(() => {
        const events = [];
        const record = event => events.push({
          type: event.type, key: event.key, trusted: event.isTrusted,
          review: Boolean(event.target.closest("[data-review-menu]"))
        });
        window.addEventListener("keydown", record, true);
        window.addEventListener("click", record, true);
        window.readAfterDismissal = () => {
          window.removeEventListener("keydown", record, true);
          window.removeEventListener("click", record, true);
          return events;
        };
        window.deliverReviewNavigation();
      });
      const after = await menuState();
      if (!after.open) await page.keyboard.press("Enter");
      const events = await page.evaluate(() => window.readAfterDismissal());
      console.log(JSON.stringify({ width, event: "delivered destination hashchange", destination, before, after, events }));
      if (after.open) {
        keptMenus.push(destination);
      } else {
        assert(events.some(event => event.type === "keydown" && event.key === "Enter" && event.trusted));
        assert(!events.some(event => event.review), "Enter must not reach the hidden Review action");
        assert.equal(new URL(page.url()).hash, hash, "Enter must keep the destination");
        assert.equal(await pane("review").isVisible(), false, "Enter must not open a stale Review");
        assert.equal(await action.isVisible(), false);
      }
      await rendered();
      assert.equal(await menu.evaluate(node => node.open), after.open);
      if (destination === "Summary" || destination === "Project diff") {
        await capture("after-" + destination.toLowerCase().replace(" ", "-"));
      }
    };

    await returnedFrom();
    const summary = toggle("summary");
    if (await pane("summary").isVisible()) await summary.click();
    await pane("summary").waitFor({ state: "hidden" });
    const summaryHash = await summary.getAttribute("href");
    assert.match(summaryHash, /^#agent\/[^/]+\/summary(?:\/[^/]+)?$/);
    await expectDismissal("Summary", summaryHash, () => summary.click(), () => waitForView("summary"));
    await returnedFrom();

    await trigger.click();
    const diff = menu.locator("[data-conversation-diff]");
    const diffHash = await diff.getAttribute("href");
    assert.equal(new URLSearchParams(diffHash.split("?")[1]).get("back_to"), root.slice(1));
    await expectDismissal("Project diff", diffHash, () => diff.click(), async () => {
      assert.notEqual(await app.getAttribute("data-agent-diff"), null);
      assert.equal(await view.getAttribute("data-agent-selected"), "conversation");
    });
    await returnedFrom();

    const attachmentHash = root + "/attachment/" + encodeURIComponent(attachment.id);
    await expectDismissal("Attachment", attachmentHash, () => publicRoute(attachmentHash), async () => {
      assert.equal(await menu.isVisible(), false);
      await pane("attachment").getByRole("heading", { name: attachmentTitle, exact: true }).waitFor();
    });
    await returnedFrom();

    const otherHash = "#agent/" + other;
    await expectDismissal("Other agent", otherHash, () => publicRoute(otherHash), async () => {
      await page.getByText("Different Review keyboard fixture", { exact: true }).first().waitFor();
    });
    await trigger.click();
    assert.equal(await action.getAttribute("href"), otherHash + "/pr-diffs");
    assert.equal((await focusReview()).focused, true);
    const otherReview = page.waitForResponse(response =>
      new URL(response.url()).pathname === "/ui/fragments/agents/" + other + "/review");
    await page.keyboard.press("Enter");
    assert.equal((await otherReview).status(), 200);
    await review.getByText("No pull requests", { exact: true }).waitFor();
    assert.equal(await review.getByRole("heading", { name: "Review fixture", exact: true }).count(), 0);
    await capture("different-agent-review");
    await review.getByRole("button", { name: "Close Review", exact: true }).press("Enter");
    await pane("review").waitFor({ state: "hidden" });
    await returnedFrom();

    assert.deepEqual(vm.requests, [
      { method: "GET", route: pull, diff: false },
      { method: "GET", route: pull, diff: true },
      { method: "GET", route: pull, diff: false },
      { method: "GET", route: pull + "/comments", diff: false },
      { method: "GET", route: issue, diff: false }
    ]);
    assert.deepEqual(vm.posts, []);
    assert.deepEqual(vm.bad, []);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ width, event: "Review, owner and draft checks completed", reads: vm.requests, keptMenus }));
    return keptMenus;
  } finally {
    if (context) await context.close();
    await vm.dispose();
  }
}

(async () => {
  const browser = await chromium.launch({ channel: "chrome", headless: true });
  try {
    const staleMenus = [];
    for (const [width, height] of [[390, 844], [1440, 900]]) {
      for (const destination of await trial(browser, width, height)) staleMenus.push({ width, destination });
    }
    assert.deepEqual(staleMenus, [], "Route changes must dismiss a menu opened on the previous page");
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
