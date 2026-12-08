const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  const before = process.env.TYCHO_NATIVE_COST_BEFORE === "1";
  const copy = "This run used built-in subagents. The harness may include their usage in the total or omit it, so this cost is approximate.";
  const results = [];
  const errors = [];
  // One trial per fixed viewport/theme/case. All assertions are exact except
  // geometry, which permits one CSS pixel of rounding. Fixtures are synthetic.
  for (const width of [1440, 390]) for (const theme of before ? ["dark"] : ["dark", "light"]) {
    const context = await browser.newContext({ viewport: { width, height: 900 }, isMobile: width < 500, hasTouch: width < 500, deviceScaleFactor: 1 });
    const page = await context.newPage();
    page.on("pageerror", e => errors.push(e.message));
    await page.goto(`${baseUrl}/ui#settings`, { waitUntil: "networkidle" });
    await page.locator("[data-appearance-preference]").selectOption(theme);
    const cases = before ? [["native", "$1.25", false]] : [
      ["native", "~$1.25", true], ["ordinary", "$1.25", false], ["managed", "$1.25", false],
      ["native-missing", "Unavailable", false], ["native-zero", "~$0.0000", true], ["ordinary-missing", "Unavailable", false],
      ["legacy", "$458.58+", false]
    ];
    for (const [name, expected, native] of cases) {
      const id = name === "legacy" ? "legacy-native-cost" : `native-cost-${name}`;
      await page.goto(`${baseUrl}/ui#agent/${agentKey}/summary/${id}`, { waitUntil: "networkidle" });
      await page.evaluate(async key => ensureConversation(findAgent(key), true), agentKey);
      await page.waitForFunction(({ key, id }) => state.conversations[key]?.loaded && runSummaryBlocks(findAgent(key)).some(block => runSummaryId(block) === id), { key: agentKey, id });
      const summary = page.locator("[data-agent-summary-page]");
      await summary.waitFor({ state: "visible" });
      const cost = summary.locator(".summary-outcome-grid .kv").filter({ hasText: "Est. total cost" });
      const check = async () => {
        assert.equal((await cost.innerText()).trim(), `Est. total cost\n${expected}`, `${width}/${theme}/${name}`);
        assert.equal(await cost.locator(".ui-cost-hint").count(), native ? 1 : 0);
        assert.equal(await summary.locator(".summary-outcome-grid .kv").count(), 4);
        const layout = await page.evaluate(() => ({ width: innerWidth, scrollWidth: document.documentElement.scrollWidth }));
        assert(layout.scrollWidth <= layout.width + 1, JSON.stringify(layout));
      };
      await check();
      if (name === "native" && captureDir && theme === "dark") {
        fs.mkdirSync(captureDir, { recursive: true });
        await page.screenshot({ path: path.join(captureDir, `${before ? "before" : "after"}-${width}.png`) });
      }
      let tooltipGeometry = null;
      if (native) {
        const trigger = cost.locator(".ui-cost-hint > summary");
        const tooltip = cost.locator(".ui-cost-tooltip");
        assert((await trigger.getAttribute("title")).includes(copy), "existing hover tooltip pattern");
        assert.equal(await trigger.getAttribute("aria-describedby"), await tooltip.getAttribute("id"));
        if (width < 500) {
          const target = await trigger.boundingBox();
          assert(target.height >= 44, "touch target minimum height");
          await trigger.tap();
        } else {
          await trigger.focus();
          await page.keyboard.press("Shift+Tab");
          await page.keyboard.press("Tab");
          assert(await trigger.evaluate(el => el === document.activeElement), "control must be reachable by Tab");
          await page.keyboard.press("Enter");
        }
        await tooltip.waitFor({ state: "visible" });
        assert.equal(await tooltip.innerText(), copy);
        const geometry = await tooltip.evaluate(el => {
          const r = el.getBoundingClientRect();
          const hit = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
          return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: innerWidth, height: innerHeight, hit: !!hit && (el === hit || el.contains(hit)), transform: getComputedStyle(el).textTransform };
        });
        tooltipGeometry = geometry;
        assert(geometry.left >= -1 && geometry.right <= geometry.width + 1 && geometry.top >= -1 && geometry.bottom <= geometry.height + 1, JSON.stringify(geometry));
        assert(geometry.hit, "tooltip must not be clipped or covered");
        assert.equal(geometry.transform, "none");
        if (name === "native" && captureDir && theme === "dark") await page.screenshot({ path: path.join(captureDir, `tooltip-${width}.png`) });
        await page.evaluate(() => refresh({ force: true, forceConversation: true }));
        await tooltip.waitFor({ state: "visible" });
        await trigger.focus();
        await page.keyboard.press("Escape");
        assert(!(await tooltip.isVisible()), "Escape closes explanation");
        assert(await trigger.evaluate(el => el === document.activeElement), "Escape restores trigger focus");
        await page.keyboard.press("Space");
        await tooltip.waitFor({ state: "visible" });
        await trigger.click();
        assert(!(await tooltip.isVisible()), "second activation closes explanation");
      }
      await page.reload({ waitUntil: "networkidle" });
      await page.evaluate(async key => ensureConversation(findAgent(key), true), agentKey);
      await summary.waitFor({ state: "visible" });
      await check();
      await page.evaluate(() => refresh({ force: true, forceConversation: true }));
      await check();
      results.push({ width, theme, name, expected, native, tooltipGeometry, browser: browser.version(), passed: true });
    }
    if (!before && width === 1440) {
      await page.goto(`${baseUrl}/ui#agent/${agentKey}/summary/native-cost-native`, { waitUntil: "networkidle" });
      const group = page.locator("details.message-group").filter({ hasText: "Agent activity" }).first();
      await group.locator(":scope > summary").click();
      const hint = group.locator(".turn-completed-metric .ui-cost-hint").first();
      await hint.waitFor({ state: "visible" });
      assert((await hint.innerText()).includes("~$1.25"));
      assert((await hint.locator("summary").getAttribute("title")).startsWith("$1.2500 cost"), "retain exact cost hover detail");
      await hint.locator("summary").click();
      await hint.getByRole("tooltip").waitFor({ state: "visible" });
      assert.equal(await hint.getByRole("tooltip").innerText(), copy);
      assert.equal(await page.locator(".message-group .ui-cost-hint").count(), 2, "only native numeric usage costs are marked");
      assert.equal(await page.evaluate(() => agentUsageMetric("Cost", null, "currency")), null, "missing cost is not numeric zero");
      const visible = await hint.getByRole("tooltip").evaluate(el => {
        const r = el.getBoundingClientRect();
        const hit = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
        return !!hit && (hit === el || el.contains(hit));
      });
      assert(visible, "conversation tooltip is not clipped");
    }
    assert.deepEqual(errors, []);
    await context.close();
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, `${before ? "before" : "after"}-results.json`), JSON.stringify(results, null, 2));
  console.log("native_subagent_cost_smoke: ok (positive, ordinary, managed, missing, zero, history, keyboard, touch, reload, polling, desktop/mobile themes)");
};
