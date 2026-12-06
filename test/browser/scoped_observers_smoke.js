const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");

// The same fixture and timers run on the baseline and candidate. No production writes.
module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  const baseline = process.env.TYCHO_REMOTE_UI_OBSERVER_BASELINE === "1";
  const asset = process.env.TYCHO_REMOTE_UI_OBSERVER_ASSET || path.resolve(__dirname, "../../lib/hq/remote_ui/assets/app.js");
  const results = [];
  for (const [device, viewport] of [["desktop", { width: 1440, height: 900 }], ["mobile", { width: 390, height: 844 }]]) {
    const context = await browser.newContext({ viewport, deviceScaleFactor: 1, isMobile: device === "mobile", hasTouch: device === "mobile" });
    const page = await context.newPage();
    let generation = 0, scheduleGeneration = 0;
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    if (process.env.TYCHO_REMOTE_UI_OBSERVER_ASSET) await page.route("**/ui.js?*", async route => {
      const response = await route.fetch(), bundle = await response.text();
      const start = bundle.indexOf('void globalThis.TychoNotificationTrace?.record("app.started"');
      assert(start > 0);
      await route.fulfill({ response, body: bundle.slice(0, start) + fs.readFileSync(asset, "utf8") });
    });
    await page.route("**/setup{,/summary}", async route => {
      const response = await route.fetch(), data = await response.json();
      data.setup.refresh_intervals = { active_ms: 300, idle_ms: 300, hidden_ms: 300 };
      await route.fulfill({ response, json: data });
    });
    await page.route("**/schedules", async route => {
      if (route.request().method() !== "GET") return route.continue();
      const response = await route.fetch(), data = await response.json();
      const original = data.schedules[0];
      assert(original, "missing schedule fixture");
      data.schedules = Array.from({ length: 80 }, (_, i) => ({ ...original, key: `observer-schedule-${i}`,
        name: `Schedule ${i}${i === 0 ? ` change ${scheduleGeneration}` : ""}` }));
      await route.fulfill({ response, json: data });
    });
    await page.route(/\/servers\/(resources|activity)$/, async route => {
      const response = await route.fetch(), data = await response.json();
      for (const server of data.servers || []) {
        const original = server.agents?.find(a => a.key === agentKey);
        if (!original) continue;
        server.agents = [original, ...Array.from({ length: 100 }, (_, i) => ({ ...original,
          key: `observer-fixture-${i}`, name: `Reader ${String(i).padStart(3, "0")}${i === 0 ? ` change ${generation}` : ""}`,
          running: false, unread: false, awaiting_input: false, delegation: null,
        }))];
        if (generation) server.agents.push(...Array.from({ length: 6 }, (_, i) => ({ ...original,
          key: `observer-fixture-000-added-${i}`, name: `Reader 000 added ${i}`,
          running: false, unread: false, awaiting_input: false, delegation: null,
        })));
      }
      data.revision = `${data.revision}:observer-${generation}`;
      await route.fulfill({ response, json: data });
    });
    await page.addInitScript(() => {
      window.observerTicks = 0;
      const timer = window.setTimeout;
      window.setTimeout = (fn, ms, ...args) => timer(() => {
        if (fn.name === "refresh") window.observerTicks++;
        return fn(...args);
      }, fn.name === "pollAgentActivity" ? 300 : ms);
    });
    await page.goto(`${baseUrl}/ui#agents`);
    await page.waitForFunction(() => state.initialRouteLoaded && !state.refreshInFlight && document.querySelectorAll(".agent-row").length > 90);
    await page.evaluate(() => window.TychoAppearance.setPreference("dark"));
    await page.waitForFunction(() => state.agents.every(a => a.revision != null));
    const readyTick = await page.evaluate(() => window.observerTicks);
    await page.waitForFunction(tick => window.observerTicks >= tick + 3 && !state.refreshInFlight, readyTick);
    // Hold a real row's focus far below the toolbar. Selection must survive data updates.
    const row = page.locator('[data-open-agent="observer-fixture-60"]').first();
    await row.focus();
    await row.scrollIntoViewIfNeeded();
    await page.evaluate(() => {
      window.readerRow = document.querySelector('[data-open-agent="observer-fixture-60"]');
      window.readerRoot = document.querySelector('.ui-searchable-collection');
      window.readerScroll = window.scrollY;
      window.renderCount = 0;
      const original = render;
      render = (...args) => { window.renderCount++; return original(...args); };
    });
    const snap = () => page.evaluate(() => ({ scroll: window.scrollY, sameRow: window.readerRow.isConnected,
      sameRoot: window.readerRoot.isConnected, focus: document.activeElement === window.readerRow,
      rowTop: document.querySelector('[data-open-agent="observer-fixture-60"]')?.getBoundingClientRect().top,
      navHidden: state.navHidden, renders: window.renderCount, tick: window.observerTicks, hash: location.hash }));
    const before = await snap();
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `${device}-before.png`) });
    await page.waitForFunction(tick => window.observerTicks >= tick + 3 && !state.refreshInFlight, before.tick);
    const idle = await snap();
    generation++;
    await page.waitForFunction(() => document.querySelector('[data-open-agent="observer-fixture-0"]')?.textContent.includes('change 1'), null, { timeout: 10000 });
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    const changed = await snap();
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `${device}-after.png`) });
    await page.keyboard.press("Tab");
    const keyboard = await snap();
    results.push({ device, viewport, before, idle, changed, keyboard });
    if (captureDir) fs.writeFileSync(path.join(captureDir, "scoped-observers.json"), JSON.stringify({ baseline, browser: browser.version(), assetSha256: crypto.createHash("sha256").update(fs.readFileSync(asset)).digest("hex"), theme: "dark", deviceScaleFactor: 1, results }, null, 2));
    console.log(JSON.stringify(results.at(-1)));
    if (!baseline) {
      assert.equal(idle.renders, 0, "idle data rendered the route");
      for (const phase of [idle, changed]) {
        assert(phase.sameRow && phase.sameRoot, "unaffected list DOM was replaced");
        assert(phase.focus, "background data stole focus");
        assert(Math.abs(phase.rowTop - before.rowTop) <= 1, "background data moved the visible row");
        if (phase === idle) assert(Math.abs(phase.scroll - before.scroll) <= 1, "idle data moved scroll");
        assert.equal(phase.hash, before.hash);
        assert.equal(phase.navHidden, before.navHidden, "background data changed navigation visibility");
      }
    }
    // Background agent changes must not invalidate a different active surface.
    await page.goto(`${baseUrl}/ui#schedules`);
    await page.waitForFunction(() => state.initialRouteLoaded && !state.refreshInFlight && document.querySelectorAll(".schedule-row").length === 80);
    const scheduleRow = page.locator('[data-schedule-key="observer-schedule-60"]').first();
    await scheduleRow.focus();
    await scheduleRow.scrollIntoViewIfNeeded();
    await page.evaluate(() => {
      window.scheduleReader = document.querySelector('[data-schedule-key="observer-schedule-60"]');
      window.scheduleRoot = document.querySelector(".schedule-card");
      window.renderCount = 0;
      const original = render;
      render = (...args) => { window.renderCount++; return original(...args); };
    });
    const scheduleSnap = () => page.evaluate(() => ({ renders: window.renderCount, tick: window.observerTicks,
      sameRoot: window.scheduleRoot.isConnected, sameRow: window.scheduleReader.isConnected,
      focus: document.activeElement === window.scheduleReader, scroll: window.scrollY,
      rowTop: document.querySelector('[data-schedule-key="observer-schedule-60"]')?.getBoundingClientRect().top }));
    const scheduleBefore = await scheduleSnap();
    generation++;
    await page.waitForFunction(tick => window.observerTicks >= tick + 3 && !state.refreshInFlight, scheduleBefore.tick);
    const unrelated = await scheduleSnap();
    scheduleGeneration++;
    await page.waitForFunction(() => document.querySelector(".schedule-row")?.textContent.includes("change 1"), null, { timeout: 15000 });
    const scheduleChanged = await scheduleSnap();
    results.at(-1).schedules = { before: scheduleBefore, unrelated, changed: scheduleChanged };
    console.log(JSON.stringify({ device, schedules: results.at(-1).schedules }));
    if (!baseline) {
      assert.equal(unrelated.renders, 0, "agent activity rendered Schedules");
      for (const phase of [unrelated, scheduleChanged]) {
        assert(phase.sameRoot && phase.sameRow && phase.focus, "schedule update replaced unrelated DOM or focus");
        assert(Math.abs(phase.rowTop - scheduleBefore.rowTop) <= 1, "schedule reading position moved");
      }
    }
    if (captureDir) fs.writeFileSync(path.join(captureDir, "scoped-observers.json"), JSON.stringify({ baseline,
      browser: browser.version(), assetSha256: crypto.createHash("sha256").update(fs.readFileSync(asset)).digest("hex"),
      helpersSha256: crypto.createHash("sha256").update(fs.readFileSync(path.resolve(__dirname, "../../lib/hq/remote_ui/assets/app_helpers.js"))).digest("hex"),
      testSha256: crypto.createHash("sha256").update(fs.readFileSync(__filename)).digest("hex"),
      theme: "dark", deviceScaleFactor: 1, results }, null, 2));
    assert.deepEqual(errors, []);
    await page.unrouteAll({ behavior: "wait" });
    await context.close();
  }
};
