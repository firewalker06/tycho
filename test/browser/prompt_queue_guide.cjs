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
      const text = disclosure.locator(".guide-queue-text");
      const checkTextEdge = async () => {
        const summaryBox = await disclosure.boundingBox();
        const textBox = await text.boundingBox();
        assert(textBox.x + textBox.width <= summaryBox.x + summaryBox.width - 44,
          "the prompt must end before the caret target");
      };
      await checkTextEdge();
      await activate(caret);
      await checkTextEdge();
      const edge = await text.evaluate(node => {
        const range = document.createRange();
        range.selectNodeContents(node);
        const line = [...range.getClientRects()].sort((a, b) => b.right - a.right)[0];
        const box = node.closest("summary").getBoundingClientRect();
        return { x: line.right - box.left - 2, y: line.top - box.top + line.height / 2 };
      });
      await activate(edge);
      assert(!await checks.first().isChecked());
      assert(await disclosure.evaluate(node => node.parentElement.open));
      await activate(edge);
      assert(await checks.first().isChecked());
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
