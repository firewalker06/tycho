const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, captureDir, metadataFixture }) => {
  const baseline = process.env.TYCHO_PANEL_BASELINE === "1";
  const results = [];
  const stored = JSON.parse(fs.readFileSync(path.join(metadataFixture.logsDir, "managed_agents.json"))).find(a => a.key === agentKey);
  fs.appendFileSync(stored.log_path.replace(/\.raw\.log$/, ".memory.jsonl"), JSON.stringify({ type: "run_summary", content: Array.from({ length: 60 }, (_, i) => `Panel navigation check ${i + 1}. Keep the reading position.`).join("\n\n"), status: "success", created_at: new Date().toISOString(), metadata: { summary_id: "panel-navigation", run_number: 1 } }) + "\n");
  const frames = page => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  for (const theme of ["dark", "light"]) {
    const context = await browser.newContext({ viewport: { width: 390, height: 900 }, hasTouch: true, deviceScaleFactor: 1 });
    const focus = (await (await context.request.get(`${baseUrl}/agents/${agentKey}/focus`)).json()).focus;
    const response = await context.request.put(`${baseUrl}/agents/${agentKey}/focus`, { data: { revision: focus.revision, sections: [{ title: "Navigation review", items: Array.from({ length: 40 }, (_, i) => ({ title: `Check panel ${i + 1}` })) }] } });
    assert(response.ok(), await response.text());
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", e => errors.push(e.message));
    await page.goto(`${baseUrl}/ui#settings`, { waitUntil: "networkidle" });
    await page.locator("[data-appearance-preference]").selectOption(theme);
    await page.goto(`${baseUrl}/ui#agent/${agentKey}/summary`, { waitUntil: "networkidle" });
    const button = kind => page.locator(`[data-side-conversation="${kind}"]`);
    const tap = async kind => {
      await button(kind).tap();
      await page.waitForFunction(kind => document.querySelector(`[data-side-conversation="${kind}"]`)?.getAttribute("aria-pressed") === "true", kind);
      await frames(page);
      assert(await page.evaluate(kind => {
        const b = document.querySelector(`[data-side-conversation="${kind}"]`);
        const r = b.getBoundingClientRect(), s = b.parentElement.getBoundingClientRect();
        return r.left >= s.left - 1 && r.right <= s.right + 1;
      }, kind), "the selected tab must stay in view");
    };
    for (const width of [320, 359, 360, 361, 390, 639, 640, 641, 768, 898, 899, 900, 901, 1439, 1440, 1441, 1874]) {
      await page.setViewportSize({ width, height: 900 });
      await frames(page);
      await page.locator(".side-conversation-controls").waitFor({ state: "visible" });
      const facts = await page.evaluate(() => {
        const strip = document.querySelector(".side-conversation-controls");
        return {
          viewport: innerWidth, pageWidth: document.documentElement.scrollWidth,
          width: strip.clientWidth, scrollWidth: strip.scrollWidth,
          overflowX: getComputedStyle(strip).overflowX,
          buttons: [...strip.querySelectorAll("button")].map(b => ({ name: b.textContent.trim(), parent: b.parentElement === strip, icons: b.querySelectorAll("svg").length, iconVisible: !!b.querySelector("svg")?.getClientRects().length, iconWidth: b.querySelector("svg")?.getBoundingClientRect().width, gap: getComputedStyle(b).gap, padding: getComputedStyle(b).padding, height: b.clientHeight })),
          menus: strip.querySelectorAll("details").length,
        };
      });
      results.push({ theme, width, ...facts });
      if (baseline) {
        if ([320, 390, 900, 1874].includes(width) && captureDir) {
          await page.screenshot({ path: path.join(captureDir, `before-${theme}-${width}.png`) });
          fs.writeFileSync(path.join(captureDir, `before-${theme}-${width}.html`), await page.locator(".side-conversation-controls").evaluate(e => e.outerHTML));
        }
        continue;
      }
      assert(facts.pageWidth <= width + 1, JSON.stringify(facts));
      assert.equal(facts.overflowX, "auto", JSON.stringify({theme, width, facts}));
      assert.equal(facts.menus, 0);
      assert.deepEqual(facts.buttons.map(b => b.name), ["Conversation", "Review", "Focus", "Summary"]);
      assert(facts.buttons.every(b => b.parent && b.icons === 1 && b.iconVisible && Math.abs(b.iconWidth - 16) < 0.01 && b.gap === "6px" && b.padding === "6px 10px" && b.height >= 44), JSON.stringify(facts));
      if (width === 320) assert(facts.scrollWidth > facts.width, "narrow tabs must scroll");
      if (width >= 640) assert(facts.scrollWidth <= facts.width + 1, "tabs must fit when space is available");
      // Tab focus must expose the complete target and keep its inset focus ring visible.
      await button("conversation").focus();
      for (const kind of ["pull-requests", "focus", "summary"]) {
        await page.keyboard.press("Tab");
        assert.equal(await page.evaluate(() => document.activeElement.dataset.sideConversation), kind);
        const focused = await page.evaluate(() => {
          const b = document.activeElement;
          const r = b.getBoundingClientRect(), s = b.parentElement.getBoundingClientRect();
          return { visible: b.matches(":focus-visible"), outline: getComputedStyle(b).outlineStyle, left: r.left - s.left, right: s.right - r.right };
        });
        assert(focused.visible && focused.outline !== "none" && focused.left >= -1 && focused.right >= -1, JSON.stringify(focused));
      }
      if ([320, 390, 900, 1874].includes(width) && captureDir) {
        await page.screenshot({ path: path.join(captureDir, `after-${theme}-${width}.png`) });
        fs.writeFileSync(path.join(captureDir, `after-${theme}-${width}.html`), await page.locator(".side-conversation-controls").evaluate(e => e.outerHTML));
      }
    }
    if (!baseline) {
      await page.setViewportSize({ width: 320, height: 900 });
      await frames(page);
      const strip = page.locator(".side-conversation-controls");
      await strip.evaluate(e => { e.scrollLeft = 0; });
      const box = await strip.boundingBox();
      const cdp = await context.newCDPSession(page);
      const y = box.y + box.height / 2;
      await cdp.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x: box.x + box.width - 20, y }] });
      for (let i = 1; i <= 6; i++) {
        await cdp.send("Input.dispatchTouchEvent", { type: "touchMove", touchPoints: [{ x: box.x + box.width - 20 - i * 30, y }] });
        await frames(page);
      }
      await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
      assert(await strip.evaluate(e => e.scrollLeft > 0), "touch swipe must scroll the strip");
      assert.equal(await page.evaluate(() => scrollX), 0);
      await cdp.detach();
      await tap("conversation");
      await page.locator("#prompt-input").fill("Keep the navigation draft");
      const chatScroll = page.locator("[data-agent-conversation-scroll]");
      const before = await chatScroll.evaluate(e => { e.scrollTop = 120; return e.scrollTop; });
      assert(before > 0, "conversation fixture must scroll");
      await tap("focus");
      await page.waitForFunction(() => document.querySelector('[data-side-conversation="focus"]')?.getAttribute("aria-pressed") === "true");
      assert.equal(await page.locator(".agent-focus-scroll:visible").evaluate(e => { e.scrollTop = 180; return e.scrollTop; }), 180);
      await frames(page);
      await tap("summary");
      const summaryScroll = page.locator('[data-side-kind="summary"] .side-conversation-body');
      assert.equal(await summaryScroll.evaluate(e => { e.scrollTop = 160; return e.scrollTop; }), 160);
      await frames(page);
      await tap("focus");
      assert.equal(await page.locator(".agent-focus-scroll:visible").evaluate(e => e.scrollTop), 180);
      await tap("conversation");
      assert(Math.abs(await chatScroll.evaluate(e => e.scrollTop) - before) <= 1, `Conversation scroll must return: ${JSON.stringify(await page.evaluate(key => ({actual: document.querySelector("[data-agent-conversation-scroll]").scrollTop, saved: [...(state.agentSidePanels.get(key).scrollPositions || [])]}), agentKey))}; before=${before}`);
      assert.equal(await page.locator("#prompt-input").inputValue(), "Keep the navigation draft");
      await tap("summary");
      assert.equal(await summaryScroll.evaluate(e => e.scrollTop), 160);
      assert.equal(await page.locator("[data-focused-view-menu]").count(), 0, "single detail action must not use a menu");
      const direct = page.locator('[data-set-agent-detail-view][data-view-mode="balanced"]');
      assert.equal(await direct.getAttribute("aria-label"), "Conversation and detail");
      await page.setViewportSize({ width: 1874, height: 900 });
      await direct.click();
      assert.equal(await page.locator(".agent-conversation-pane").isVisible(), true);
      // Responsive relocation and polling retain the focused tab.
      await button("focus").focus();
      await page.setViewportSize({ width: 390, height: 900 });
      await frames(page);
      assert.equal(await page.evaluate(() => document.activeElement.dataset.sideConversation), "focus");
      await page.evaluate(() => refresh({ force: true }));
      assert.equal(await page.evaluate(() => document.activeElement.dataset.sideConversation), "focus");
    }
    assert.deepEqual(errors, []);
    await context.close();
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, baseline ? "before.json" : "after.json"), JSON.stringify({ browser: browser.version(), baseline, results }, null, 2));
  console.log(`Panel navigation: ${baseline ? "baseline captured" : "layout, keyboard, touch, actions, focus and scroll checks passed"}`);
};
