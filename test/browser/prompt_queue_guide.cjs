"use strict";

const assert = require("node:assert/strict");
const { pathToFileURL } = require("node:url");
const { chromium } = require(process.env.TASK_PLAYWRIGHT || "playwright");

(async () => {
  const browser = await chromium.launch({ channel: "chrome" });
  const results = [];
  try {
    for (const [width, height] of [[652, 900], [390, 844]]) {
      const page = await browser.newPage({ viewport: { width, height }, hasTouch: width === 390 });
      page.on("dialog", dialog => dialog.accept());
      await page.goto(pathToFileURL("docs/design-system/guide.html").href);
      const queue = page.locator("#guide-queue");
      const toggle = queue.locator("#guide-queue-tools");
      const checks = queue.getByRole("checkbox");
      await toggle.click();
      const row = queue.locator("li").first();
      const tint = () => row.evaluate(item => getComputedStyle(item).backgroundColor);
      const initial = await tint();
      if (width === 390) await row.locator(":scope > label").tap();
      else await checks.first().press("Space");
      assert.notEqual(await tint(), initial);
      assert.equal(await queue.locator("#guide-queue-bar small").textContent(), "1 selected");
      await queue.locator("#guide-queue-remove-selected").click();
      const label = await checks.evaluate(input => input.getAttribute("aria-label"));
      const capture = async state => {
        if (process.env.TASK_SCREENSHOTS) {
          await queue.screenshot({ path: process.env.TASK_SCREENSHOTS + "/guide-" + state + "-" + width + ".png" });
        }
      };
      await capture("remaining");
      await checks.check();
      await queue.locator("#guide-queue-process-selected").click();
      await capture("empty");
      results.push([width, label, await toggle.isVisible(), await toggle.getAttribute("aria-pressed")]);
      await page.reload();
      await queue.locator("#guide-queue-resume").click();
      results.push([width, await queue.locator("button:visible").count()]);
    }
    console.log(results);
    assert.deepEqual(results, [652, 390].flatMap(width => [[width, "Select entry 1", false, "false"], [width, 0]]));
  } finally {
    await browser.close();
  }
})();
