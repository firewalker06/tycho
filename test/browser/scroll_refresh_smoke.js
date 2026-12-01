const assert = require("node:assert/strict");

module.exports = async ({ browser, baseUrl, agentKey }) => {
  const page = await browser.newPage({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
  await page.goto(baseUrl + "/ui#agent/" + encodeURIComponent(agentKey));
  const stream = page.locator("[data-agent-conversation-scroll]");
  await stream.getByText(/Tail message/).first().waitFor();
  const draft = page.locator("#prompt-input");
  await draft.fill("Keep this draft");
  await draft.blur();
  await page.waitForFunction(() => !state.refreshInFlight);
  await page.evaluate(() => {
    window.forcedReads = 0;
    const original = refresh;
    refresh = options => {
      if (options?.force && options.refreshFocus) window.forcedReads++;
      return original(options);
    };
  });
  const context = page.context();
  const chrome = browser.browserType().name() === "chromium";
  const cdp = chrome && await context.newCDPSession(page);
  let navigations = 0;
  page.on("framenavigated", frame => { if (frame === page.mainFrame()) navigations++; });
  for (const start of [400, 0, 400]) {
    const before = await stream.evaluate((el, top) => (el.scrollTop = top, el.scrollTop), start);
    const box = await stream.boundingBox();
    const x = Math.round(box.x + box.width / 2);
    const y = Math.round(box.y + 20);
    if (chrome) {
      for (const offset of [0, 15, 35, 60, 85, 100]) {
        await cdp.send("Input.dispatchTouchEvent", { type: offset ? "touchMove" : "touchStart", touchPoints: [{ x, y: y + offset }] });
      }
      await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
    } else {
      // Playwright WebKit has no trusted swipe input. Exercise the listener
      // sequence and check the scroll container separately through its DOM API.
      await stream.evaluate((el, {x, y}) => {
        const target = document.elementFromPoint(x, y);
        for (const [type, offset] of [["touchstart", 0], ["touchmove", 100], ["touchend", 100]]) {
          const touches = type === "touchend" ? [] : [{ clientY: y + offset }];
          target.dispatchEvent(Object.assign(new Event(type, { bubbles: true }), { touches }));
        }
      }, {x, y});
      await stream.evaluate(el => el.scrollBy(0, -100));
    }
    if (before > 0) await page.waitForFunction(top => document.querySelector("[data-agent-conversation-scroll]").scrollTop < top, before);
    console.log(JSON.stringify({engine: browser.version(), before, after: await stream.evaluate(el => el.scrollTop), forcedReads: await page.evaluate(() => forcedReads), navigations}));
    assert.equal(await page.evaluate(() => forcedReads), 0);
    assert.equal(navigations, 0);
    assert.equal(await draft.inputValue(), "Keep this draft");
  }
  await page.locator("#header-more-button").click();
  const response = page.waitForResponse(r => new URL(r.url()).pathname.endsWith("/setup/summary") && r.ok());
  await page.locator("#header-more-panel [data-refresh]").click();
  await response;
  await page.waitForFunction(() => !state.refreshInFlight);
  assert.equal(await page.evaluate(() => forcedReads), 1);
  assert.equal(await draft.inputValue(), "Keep this draft");
  console.log(JSON.stringify({manualRefreshes: 1, draftRetained: true, setupResponse: (await response).status()}));
  await context.close();
};
