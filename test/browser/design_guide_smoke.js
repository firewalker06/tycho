const assert = require("node:assert/strict");
const path = require("node:path");

module.exports = async function designGuideSmoke({ browser, baseUrl, agentKey, captureDir }) {
  const page = await browser.newPage();
  const agent = (await (await page.request.get(`${baseUrl}/agents/${agentKey}`)).json()).agent;
  const id = agent.attachments.find(item => item.title === "Design guide").id;
  for (const [device, width, height] of [["desktop", 1920, 1080], ["mobile", 390, 844]]) {
    await page.setViewportSize({ width, height });
    if (device === "desktop") {
      await page.goto(`${baseUrl}/ui#agent/${agentKey}/summary/preview-current`);
      await page.locator(`.agent-detail-pane [data-preview-summary-attachment="${id}"]`).first().click();
    } else {
      await page.goto(`${baseUrl}/ui#agent/${agentKey}/attachment/${id}`);
    }
    const guide = page.frameLocator('iframe[title="Design guide preview"]:visible');
    await guide.getByRole("heading", { name: "Tycho Design System" }).waitFor();
    for (const [theme, canvas] of [["dark", "rgb(40, 42, 54)"], ["light", "rgb(229, 233, 240)"]]) {
      await guide.getByLabel("Appearance").selectOption(theme);
      assert.equal(await guide.locator("body").evaluate(el => getComputedStyle(el).backgroundColor), canvas);
      assert.equal(await guide.locator(".ui-status").count(), 6);
      assert.equal(await guide.locator(".ui-alert").count(), 5);
      assert(await guide.locator("html").evaluate(el => el.scrollWidth <= el.clientWidth));
      assert(await guide.locator(".tycho-loading-logo").evaluate(el => el.complete && el.naturalWidth > 0));
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `design-guide-${device}-${theme}.png`) });
      console.log(`Design guide attachment: ${device}, ${theme}, ${canvas}`);
    }
  }
  await page.close();
};
