"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/review_fixture.cjs");

const [target = "--ruby", product = "app/server.rb"] = process.argv.slice(2);
const evidence = process.env.TYCHO_REVIEW_PANEL_EVIDENCE;
const viewports = [[390, 844], [1440, 900]];
const expectedPanes = (width, source) => {
  if (width < 900) return ["review"];
  return [...new Set(["conversation", "review", source])].sort();
};

async function trial(browser, vm, agent, pr, width, height) {
  const context = await browser.newContext({
    viewport: { width, height }, deviceScaleFactor: 1, reducedMotion: "reduce",
    isMobile: width < 400, hasTouch: width < 400, serviceWorkers: "block"
  });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
  await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
  const page = await context.newPage();
  const errors = [];
  const results = [];
  page.on("pageerror", error => errors.push(error.message));
  const pane = kind => page.locator('[data-agent-pane="' + kind + '"]');
  const toggle = kind => page.locator('[data-panel-toggle="' + kind + '"]');
  const review = pane("review").locator("#agent-review");
  const root = vm.origin + "/ui#agent/" + agent;
  async function openReviewFromMenu(menu, name) {
    const trigger = menu.locator(":scope > summary").and(menu.getByLabel(name, { exact: true }));
    const action = menu.locator("[data-review-menu]").filter({ visible: true });
    await trigger.click();
    await action.waitFor();
    assert.equal(await action.getAttribute("href"), "#agent/" + agent + "/pr-diffs");
    await action.click();
    await review.getByRole("heading", { name: "Review fixture", exact: true }).waitFor();
  }

  async function assertReturned(source, origin, menu) {
    await pane(source).waitFor();
    assert.equal(page.url(), origin);
    assert.equal(await pane("review").isVisible(), false);
    assert.equal(await pane("review").count(), 1);
    assert.equal(await page.locator("#agent-review").count(), 1);
    assert.equal(await page.locator("#agent-review-parking > #agent-review").count(), 1);
    const focus = await toggle("review").evaluate(node => {
      const active = document.activeElement;
      return {
        restored: active === node, activeTag: active?.tagName,
        activeControl: active?.getAttribute("data-panel-toggle")
      };
    });
    if (menu) {
      assert.equal(await menu.getAttribute("open"), null, "The entry menu stayed open");
      assert.equal(await menu.locator("[data-review-menu]").filter({ visible: true }).count(), 0);
    }
    assert.equal(focus.restored, true, source + " close focus " + JSON.stringify(focus));
    return focus.activeControl;
  }

  try {
    await page.goto(root);
    await toggle("focus").waitFor();
    if (width >= 900) {
      await pane("focus").getByRole("button", { name: "Edit group: Review checkout" }).waitFor();
      await toggle("focus").click();
      await pane("focus").waitFor({ state: "hidden" });
    }
    await pane("conversation").waitFor();
    for (const source of ["conversation", "focus", "summary"]) {
      if (source === "focus") {
        await toggle("focus").click();
        await pane("focus").getByRole("button", { name: "Edit group: Review checkout" }).waitFor();
      } else if (source === "summary") {
        await toggle("summary").click();
        await pane("summary").getByText("Found a pull request.", { exact: true }).filter({ visible: true }).first().waitFor();
      }
      const origin = page.url();
      const entry = source === "conversation" ? "more" : "side-control";
      const agentMore = entry === "more" ? page.locator("#task-agent-resource-panel")
        .locator('details:has(> summary[aria-label="Agent More"])') : null;
      if (agentMore) {
        await page.getByRole("button", { name: "Agent resources", exact: true }).click();
        await openReviewFromMenu(agentMore, "Agent More");
      }
      else await toggle("review").click();
      await review.getByRole("heading", { name: "Review fixture", exact: true }).waitFor();
      assert.equal(page.url(), origin);
      assert.equal(await page.locator("#agent-review").count(), 1);
      assert.equal(await review.getByRole("heading", { name: "Review", exact: true }).count(), 1);
      assert.equal(await review.locator('[data-panel-layout="review"]').count(), 1);
      assert.match(await review.getByRole("heading", { name: "Review fixture", exact: true }).innerText(), /Review fixture/);
      const rows = review.locator("[data-review-queue][data-pr='" + pr + "'] [data-review-row]");
      await rows.first().waitFor();
      assert.match(await rows.allTextContents().then(parts => parts.join(" ")), /fixture_one/);
      const panes = await page.locator("[data-agent-pane]:visible").evaluateAll(nodes => nodes.map(node => node.dataset.agentPane).sort());
      assert.deepEqual(panes, expectedPanes(width, source));
      const bounds = await review.evaluate(node => {
        const port = node.closest("[data-panel-scroll]");
        return { width: node.getBoundingClientRect().width, port: port.clientWidth, overflow: document.documentElement.scrollWidth - innerWidth };
      });
      assert(bounds.width > 0 && bounds.width <= bounds.port + 1 && bounds.overflow <= 1, JSON.stringify(bounds));

      if (width >= 1440 && source === "summary") {
        const layout = review.locator('[data-panel-layout="review"]');
        await layout.locator("summary").click();
        await layout.getByRole("menuitemradio", { name: "Full view" }).click();
        assert.equal(await pane("conversation").isVisible(), false);
        await layout.locator("summary").click();
        await layout.getByRole("menuitemradio", { name: "Balanced" }).click();
        await pane("conversation").waitFor();
      }
      if (source === "focus") {
        await review.getByRole("combobox", { name: "Changed file" }).selectOption("large.txt");
        await review.getByRole("link", { name: "Open full diff" }).click();
        await review.getByRole("heading", { name: "Full diff", exact: true }).waitFor();
        await review.locator("[data-full=true] [data-review-row]").last().getByText("fixture line 420", { exact: false }).waitFor();
        assert.equal(await review.locator("[data-review-row]").count(), 421);
        assert.equal(page.url(), origin);
        await review.getByRole("link", { name: "Back to Review" }).click();
        await review.getByRole("link", { name: "Open full diff" }).waitFor();
        assert.equal(await review.getByRole("combobox", { name: "Changed file" }).inputValue(), "large.txt");
      }
      await review.getByRole("button", { name: "Close Review", exact: true }).click();
      const returnedFocus = await assertReturned(source, origin, agentMore);
      let headerReturnedFocus = null;
      let keyboardToggle = false;
      if (agentMore) {
        const headerMenu = page.locator("#task-conversation-actions");
        await openReviewFromMenu(headerMenu, "Conversation actions");
        assert.equal(page.url(), origin);
        assert.deepEqual(await page.locator("[data-agent-pane]:visible").evaluateAll(
          nodes => nodes.map(node => node.dataset.agentPane).sort()
        ), expectedPanes(width, source));
        await review.getByRole("button", { name: "Close Review", exact: true }).click();
        headerReturnedFocus = await assertReturned(source, origin, headerMenu);
        await toggle("review").press("Enter");
        await review.locator("[data-review-queue]").waitFor();
        assert.equal(await page.locator("#agent-review").count(), 1);
        await toggle("review").press("Enter");
        await assertReturned(source, origin);
        keyboardToggle = true;
      }
      results.push({ source, entry, panes, bounds, returned: true, returnedFocus, headerReturnedFocus, keyboardToggle });
    }
    await toggle("review").click();
    await review.locator("[data-review-queue]").waitFor();
    const picker = review.getByRole("combobox", { name: "Changed file" });
    if (await picker.inputValue() !== "first.rb") await picker.selectOption("first.rb");
    await review.locator(".review-code").getByText("fixture_one", { exact: false }).waitFor();
    const stage = page.waitForResponse(response => response.url().endsWith("/draft-context"));
    await review.getByRole("button", { name: "Add code to Tycho Conversation" }).click();
    assert.equal((await stage).status(), 200);
    await review.getByText("Code reference added to the Tycho draft.", { exact: true }).waitFor();
    await review.getByRole("link", { name: "Open draft" }).click();
    await page.locator("#task-review-context").getByText("Pull request context · first.rb:1", { exact: true }).waitFor();
    assert.equal(page.url(), root);
    assert.equal(await pane("review").isVisible(), false);

    await toggle("review").click();
    await review.locator("[data-review-queue]").waitFor();
    await page.goto(root + "/pr-diffs/" + pr);
    for (const reload of [false, true]) {
      if (reload) await page.reload();
      const direct = pane("review");
      await direct.locator("[data-review-queue]").waitFor();
      await direct.locator(".review-code").getByText("fixture_one", { exact: false }).waitFor();
      assert.equal(await pane("conversation").isVisible(), width >= 900);
      assert.equal(await page.getByRole("button", { name: "Close Review", exact: true }).isVisible(), true);
      assert.equal(page.url(), root + "/pr-diffs/" + pr);
    }
    await pane("review").getByRole("combobox", { name: "Changed file" }).selectOption("large.txt");
    const fullLink = pane("review").locator("[data-review-full-link]").first();
    await fullLink.click();
    await page.waitForURL(url => url.hash.includes("file="));
    await page.locator("#agent-review-parking").getByRole("link", { name: "Back to Review" }).waitFor();
    await page.goBack();
    await pane("review").locator("[data-review-queue]").waitFor();
    await pane("review").getByRole("button", { name: "Close Review" }).click();
    await page.waitForURL(root);
    await pane("conversation").waitFor();
    assert.equal(await pane("review").isVisible(), false);
    await page.goto(root + "/pr-diffs");
    await pane("review").locator(".review-manage").waitFor();
    assert.equal(await pane("conversation").isVisible(), width >= 900);
    assert.deepEqual(errors, []);
    return { width, height, browser: browser.version(), target, results, directRoute: true, privateContext: true };
  } catch (error) {
    console.error(width + "px review panel", await page.locator("#agent-review").innerText().catch(() => ""));
    throw error;
  } finally {
    await context.close();
  }
}

(async () => {
  const vm = await fixture(target, path.resolve(product));
  let browser;
  try {
    await vm.start();
    const agent = await vm.create("Panel review agent", true);
    const started = performance.now();
    const completed = await vm.completed(agent);
    const seed = { elapsedMs: Math.round(performance.now() - started), status: completed.status,
      attachments: completed.attachments.length };
    console.log(JSON.stringify({ target, seed }));
    const api = "/agents/" + agent;
    const list = await vm.json(api + "/pull-requests");
    const pr = list.pull_requests[0].id;
    await vm.json(api + "/pull-requests/" + pr + "/refresh", 200, { method: "POST", data: {} });
    await vm.json(api + "/focus", 200, { method: "PUT", data: {
      revision: 0, sections: [{ title: "Review checkout", items: [{ title: "Inspect first.rb" }] }]
    }});
    browser = await chromium.launch({ ...(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : { channel: "chrome" }), headless: true });
    const results = [];
    for (const [width, height] of viewports) {
      const result = await trial(browser, vm, agent, pr, width, height);
      results.push(result);
      console.log(JSON.stringify(result));
    }
    assert.deepEqual(vm.posts, []);
    assert.deepEqual(vm.bad, []);
    if (evidence) fs.writeFileSync(evidence, JSON.stringify({ seed, providerWrites: vm.posts.length, results }, null, 2) + "\n");
  } catch (error) {
    console.error(vm.diagnostics());
    throw error;
  } finally {
    if (browser) await browser.close();
    await vm.dispose();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
