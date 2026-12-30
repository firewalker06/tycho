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
      const capture = async state => {
        if (process.env.TASK_SCREENSHOTS) {
          await queue.screenshot({ path: process.env.TASK_SCREENSHOTS + "/guide-" + state + "-" + width + ".png" });
        }
      };
      // The caret discloses the row. Every line of the prompt selects it.
      const disclosure = row.locator("details").locator(":scope > summary");
      const activate = position => width === 390 ? disclosure.tap({ position }) : disclosure.click({ position });
      const caret = { x: (await disclosure.boundingBox()).width - 16, y: 20 };
      await activate(caret);
      const lowerLine = { x: 52, y: (await disclosure.boundingBox()).height - 16 };
      assert(lowerLine.y > 46, "fixture must wrap beyond the first line");
      await activate(lowerLine);
      assert.equal(await checks.first().isChecked(), false);
      assert(await row.locator("details").evaluate(node => node.open));
      await activate(lowerLine);
      assert(await checks.first().isChecked());
      assert(await row.locator("details").evaluate(node => node.open));
      await capture("wrapped");
      await activate(caret);
      assert(!await row.locator("details").evaluate(node => node.open));
      await queue.locator("#guide-queue-remove-selected").click();
      const label = await checks.evaluate(input => input.getAttribute("aria-label"));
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
