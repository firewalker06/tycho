const assert = require("node:assert/strict");

const path = require("node:path");

module.exports = async ({browser, baseUrl, captureDir, waitForInquiryRuns}) => {
  for (const [index, [width, height]] of [[1024, 768], [1440, 900], [390, 844]].entries()) {
    const context = await browser.newContext({viewport: {width, height}});
    try {
      const page = await context.newPage();
      await page.goto(baseUrl + "/ui#project/web");
      await page.locator("#view [data-create-agent=web]").first().click();
      await page.locator(".agent-options > summary").click();
      await page.locator(".agent-advanced-config > summary").click();
      const geometry = await page.locator("#agent-form").evaluate(form => {
        const rect = selector => form.querySelector(selector).getBoundingClientRect();
        const style = rect("#agent-response-style");
        const harness = rect("#agent-harness");
        return {
          controlOffset: harness.top - style.top,
          labelOffset: rect("label[for=agent-harness]").top - rect("label[for=agent-response-style]").top,
          stacked: harness.top >= style.bottom && harness.left === style.left,
          controlHeight: harness.height
        };
      });
      if (captureDir) await page.locator(".agent-advanced-config").screenshot({path: path.join(captureDir, `advanced-${width}.png`)});
      await page.goto(baseUrl + "/ui#schedule/smoke/edit");
      const key = page.locator("#schedule-key");
      assert(await key.evaluate(input => input.readOnly));
      for (const [first, second] of [["key", "name"], ["cron", "timezone"]]) {
        const a = await page.locator("#schedule-" + first).boundingBox();
        const b = await page.locator("#schedule-" + second).boundingBox();
        if (width >= 760) assert(Math.abs(a.y - b.y) <= 1);
        else assert(b.y >= a.y + a.height);
      }
      const agent = `web-inquiry-recovery-${index}`;
      await page.goto(baseUrl + "/ui#agent/" + agent);
      const form = page.locator("#inquiry-form");
      await form.waitFor({state: "attached"});
      if (!await form.isVisible()) await page.locator(".mobile-inquiry > summary").click();
      const invalid = form.locator("[data-inquiry-field].invalid");
      const status = form.locator("[data-inquiry-validation]");
      const error = invalid.locator("[data-inquiry-field-error]");
      await error.waitFor();
      const gap = await invalid.evaluate(field => parseFloat(getComputedStyle(field).rowGap));
      const statusHeight = (await status.boundingBox()).height;
      console.log(JSON.stringify({width, height, ...geometry, gap, statusHeight}));
      if (width > 640) {
        assert(Math.abs(geometry.controlOffset) <= 1 && Math.abs(geometry.labelOffset) <= 1);
      } else assert(geometry.stacked);
      assert(geometry.controlHeight >= 44);
      assert(gap <= 4);
      assert(statusHeight <= 1);
      assert.match(await status.textContent(), /required/i);
      const control = invalid.locator("[data-inquiry-control]");
      assert.equal(await control.getAttribute("aria-errormessage"), await error.getAttribute("id"));
      if (captureDir) await form.screenshot({path: path.join(captureDir, `inquiry-${width}.png`)});
      await control.fill("Synthetic answer");
      const choice = form.locator(".inquiry-choice").first();
      assert((await choice.boundingBox()).height >= 44);
      await choice.click();
      await form.locator('[name="response"]').fill("Roll out");
      await form.locator('[name="count"]').fill("3");
      await form.locator('[name="city"]').selectOption("Tokyo");
      await form.locator('[name="allowed"]').selectOption("No");
      await form.locator('[name="ratio"]').fill("2");
      assert(await form.locator("button[type=submit]").isEnabled());
      assert.equal(await status.textContent(), "Ready to send.");
      const receipt = page.waitForResponse(response => response.request().method() === "POST" && response.url().endsWith("/answer"));
      await form.locator("button[type=submit]").click();
      assert((await receipt).ok());
      waitForInquiryRuns();
    } finally {
      await context.close();
    }
  }
};
