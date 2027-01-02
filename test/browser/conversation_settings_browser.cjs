"use strict";

const assert = require("node:assert/strict");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/attachment_fixture.cjs");

async function checkGrid(grid, columns) {
  const layout = await grid.evaluate(node => {
    const style = getComputedStyle(node);
    return { tracks: style.gridTemplateColumns.split(" ").map(parseFloat), gap: style.gap,
      fits: node.scrollWidth <= node.clientWidth };
  });
  assert.equal(layout.tracks.length, columns);
  assert(Math.max(...layout.tracks) - Math.min(...layout.tracks) <= 1);
  assert.equal(layout.gap, "8px");
  assert(layout.fits, "long values fit within the grid");
}

(async () => {
  const host = await fixture(...process.argv.slice(2));
  let browser;
  try {
    host.write("hold-initial", "");
    await host.start();
    const key = await host.create("Web settings");
    browser = await chromium.launch({ executablePath: process.env.ENTRY_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
    const page = await browser.newPage({ permissions: ["clipboard-read", "clipboard-write"] });
    await page.addInitScript(token => localStorage.setItem("hq.remote.token", token), host.token);
    await page.goto(host.base + "/ui#agent/" + key);
    const region = page.getByRole("region", { name: "Conversation settings" });
    const grid = region.locator("dl");
    const close = region.getByRole("button", { name: "Close", exact: true });
    const dock = page.locator("#task-agent-dock");
    await dock.waitFor();
    const route = page.url();
    for (const width of [375, 1280]) {
      await page.setViewportSize({ width, height: 450 });
      await page.evaluate(() => document.fonts.ready.then(() => new Promise(resolve => requestAnimationFrame(resolve))));
      const dockBounds = await dock.boundingBox();
      await page.locator("#task-conversation-actions summary").click();
      await page.getByRole("menuitem", { name: "Conversation settings" }).press("Enter");
      await region.getByRole("img", { name: "Running" }).waitFor();
      assert(await close.isVisible());
      if (width === 375) {
        const last = region.locator("button:enabled").last();
        await page.keyboard.press("Shift+Tab");
        assert(await last.evaluate(button => button === document.activeElement));
        await page.setViewportSize({ width: 1280, height: 450 });
        assert(await page.locator("#task-conversation-actions summary").isVisible());
        await page.setViewportSize({ width, height: 450 });
        assert(await last.evaluate(button => button === document.activeElement));
        await page.keyboard.press("Tab");
        assert(await close.evaluate(button => button === document.activeElement));
        await page.keyboard.press("Shift+Tab");
        assert(await last.evaluate(button => button === document.activeElement));
      }
      assert.equal(await dock.boundingBox(), null);
      const bounds = await region.boundingBox();
      const expected = width === 375 ? { x: 0, y: 0, width, height: 450 } :
        await page.locator('[data-agent-pane="conversation"] [data-panel-payload]').boundingBox();
      assert.deepEqual(bounds, expected);
      if (width === 1280) assert.equal(bounds.y + bounds.height, dockBounds.y + dockBounds.height);
      await region.evaluate(node => { node.scrollTop = node.scrollHeight; });
      assert(await region.evaluate(node => node.scrollTop > 0));
      assert(await close.evaluate(node => {
        const rect = node.getBoundingClientRect();
        return document.elementFromPoint(rect.x + 5, rect.y + 5) === node;
      }));
      await close.click();
      assert.equal(page.url(), route);
      assert(await page.locator("#task-conversation-actions summary").evaluate(node => node === document.activeElement));
      assert(await page.locator("#task-conversation").isVisible());
      assert.deepEqual(await dock.boundingBox(), dockBounds);
    }
    await page.locator("#task-conversation-actions summary").click();
    await page.getByRole("menuitem", { name: "Conversation settings" }).click();
    const labels = await grid.locator("dt").allTextContents();
    assert.deepEqual(labels, labels.toSorted());
    assert(labels.includes("Run ID"));
    assert.equal(await region.getByRole("button", { name: "Copy Finished" }).isDisabled(), true);
    for (const width of [820, 381, 380, 375]) {
      await page.setViewportSize({ width, height: 800 });
      await checkGrid(grid, width <= 380 ? 1 : 2);
    }
    const copy = region.getByRole("button", { name: "Copy Workspace" });
    await copy.click();
    await page.locator("#action-announcement").filter({ hasText: "Copied to clipboard" }).waitFor();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), host.workspace);
    assert.equal(await page.locator("[data-conversation-feedback]").boundingBox(), null);
    assert.equal(await copy.getAttribute("data-copy-confirmed"), "");
    await page.locator("[data-copy-confirmed]").waitFor({ state: "detached" });
    assert(await region.evaluate(node => node.scrollTop > 0));
    await copy.press("Enter");
    host.write("release-initial", "");
    await host.completed(key);
    await region.locator('button[aria-label="Copy Finished"]:enabled').waitFor();
    assert.equal(await grid.locator("dt").count(), labels.length);
    assert(await copy.evaluate(node => document.activeElement === node));
    assert(await region.evaluate(node => node.scrollTop > 0));
    await close.click();
    assert(await page.locator("#task-conversation").isVisible());
    const unreadKey = await host.create("Unread settings");
    await host.completed(unreadKey);
    const response = await host.request("/ui/fragments/agents/" + unreadKey);
    assert(response.ok);
    const fragment = await response.text();
    const unreadSettings = await page.evaluate(html => {
      const settings = new DOMParser().parseFromString(html, "text/html").querySelector("#task-conversation-settings");
      const button = settings.querySelector('[aria-label="Copy Status"]');
      return [button.parentElement.querySelector('[role="img"]').getAttribute("aria-label"), button.dataset.copyText];
    }, fragment);
    assert.deepEqual(unreadSettings, ["Unread", "Unread"]);
    console.log("Conversation settings grid, copying and live completion passed");
  } finally {
    await browser?.close();
    await host.stop();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
