const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  const baseline = process.env.TYCHO_REMOTE_UI_CONVERSATION_CHECKS_BASELINE === "1";
  for (const [layout, width] of [["desktop", 1440], ["mobile", 390]]) {
    const context = await browser.newContext({
      viewport: { width, height: 900 },
      deviceScaleFactor: 1,
      isMobile: layout === "mobile",
      hasTouch: layout === "mobile",
      colorScheme: "dark",
    });
    try {
      const page = await context.newPage();
      const errors = [];
      page.on("pageerror", error => errors.push(error.message));
      if (baseline) await page.route("**/ui.js?*", async route => {
        const response = await route.fetch();
        const bundle = await response.text();
        const start = bundle.indexOf('void globalThis.TychoNotificationTrace?.record("app.started"');
        assert(start > 0, "missing app bundle boundary");
        const originalApp = fs.readFileSync(process.env.TYCHO_REMOTE_UI_CONVERSATION_CHECKS_BASELINE_ASSET, "utf8");
        await route.fulfill({ response, body: bundle.slice(0, start) + originalApp });
      });
      // Isolate the scoped timer from the shell and activity timers.
      await page.addInitScript(() => {
        const timeout = window.setTimeout;
        window.setTimeout = (callback, delay, ...args) =>
          timeout(callback, window.isolateConversationTimer && ["refresh", "pollAgentActivity", "connectLiveStream"].includes(callback.name) ? 120_000 : delay, ...args);
        const interval = window.setInterval;
        window.setInterval = (callback, delay, ...args) =>
          interval(callback, callback.name === "refreshLiveConversation" ? 250 : delay, ...args);
      });
      const reads = [];
      page.on("request", request => {
        const pathname = new URL(request.url()).pathname;
        if (pathname.includes("/conversation")) reads.push(pathname);
      });
      await page.goto(`${baseUrl}/ui#agent/${agentKey}`);
      await page.waitForFunction(() => state.initialRouteLoaded && !state.refreshInFlight && liveReady);
      const summary = page.locator("[data-agent-summary-page]");
      const summaryToggle = page.locator('.side-conversation-controls [data-side-conversation="summary"]');
      if (await summaryToggle.getAttribute("aria-pressed") !== "true") await summaryToggle.click();
      await summary.waitFor();
      await page.evaluate(key => navigate({ type: "agentSummary", key, summaryId: "mobile-top" }), agentKey);
      await page.waitForFunction(() => parseRoute().summaryId === "mobile-top");
      await page.waitForFunction(() => state.renderedRouteKey === routeStateKey(parseRoute()) && document.body.dataset.routeLoading !== "true");
      await page.evaluate(() => {
        window.TychoAppearance.setPreference("dark");
        window.isolateConversationTimer = true;
        clearTimeout(state.timer);
        clearTimeout(state.activityTimer);
        window.summaryReader = document.querySelector("[data-agent-summary-page]");
        window.summaryScroll = window.summaryReader.closest("[data-preserve-scroll]") || document.scrollingElement;
        window.summaryScroll.scrollTop = 120;
        window.summaryScrollTop = window.summaryScroll.scrollTop;
        window.summaryRoute = location.hash;
      });
      assert.equal(await page.evaluate(() => window.summaryScrollTop), 120);
      const editor = page.locator("#prompt-input");
      await editor.evaluate(input => {
        input.value = "Preserve this draft";
        input.dispatchEvent(new Event("input", { bubbles: true }));
        input.setSelectionRange(2, 6);
      });
      let mark = reads.length;
      const appendMessage = async prompt => {
        const response = await context.request.post(`${baseUrl}/agents/${agentKey}/messages`, { data: { prompt, start: false } });
        assert(response.ok(), await response.text());
      };
      // A live catalog change can replace the old Paused subtitle. Measure it at render.
      const subtitle = baseline
        ? await page.evaluate(() => {
          render();
          return document.querySelector("#screen-subtitle").innerText;
        })
        : await page.locator("#screen-subtitle").innerText();
      if (baseline && captureDir) await page.screenshot({ path: path.join(captureDir, `${layout}-summary.png`) });
      await appendMessage(`New while Summary is open on ${layout}`);
      if (baseline) {
        await page.waitForTimeout(800);
        assert.match(subtitle, /^Paused/);
        assert.equal(reads.length, mark);
      } else {
        assert.doesNotMatch(subtitle, /^Paused/);
        await summary.locator("[data-summary-freshness-region] [data-load-pending-conversation]").waitFor();
        assert(reads.slice(mark).some(url => url.endsWith("/conversation/metadata")));
        assert(reads.slice(mark).every(url => url.endsWith("/conversation/metadata")));
      }
      if (captureDir) {
        if (!baseline) await page.screenshot({ path: path.join(captureDir, `${layout}-summary.png`) });
        fs.writeFileSync(path.join(captureDir, `${layout}-summary.json`), JSON.stringify({
          layout, browser: browser.version(), viewport: page.viewportSize(), subtitle, requests: reads.slice(mark),
        }, null, 2));
      }
      if (baseline) continue;

      await page.evaluate(key => {
        document.hasFocus = () => false;
        state.fullScreenComposerKeys.add(key);
        liveSocket.close();
      }, agentKey);
      await page.waitForFunction(() => !liveReady && !liveSocket);
      mark = reads.length;
      await appendMessage(`New after disconnect on ${layout}`);
      await page.waitForFunction(key => pendingConversationUpdate(key)?.unseenCount === 2, agentKey, { timeout: 5000 });
      assert.equal(await page.locator("[data-conversation-catchup-overlay] [data-load-pending-conversation]").getAttribute("aria-label"), "Load 2 new messages");
      assert(reads.slice(mark).some(url => url.endsWith("/conversation/metadata")));
      assert.deepEqual(await page.evaluate(() => {
        const input = document.querySelector("#prompt-input");
        return {
          sameSummary: window.summaryReader === document.querySelector("[data-agent-summary-page]"),
          sameRoute: location.hash === window.summaryRoute,
          sameScroll: window.summaryScroll.scrollTop === window.summaryScrollTop,
          draft: input.value,
          selection: [input.selectionStart, input.selectionEnd],
        };
      }), { sameSummary: true, sameRoute: true, sameScroll: true, draft: "Preserve this draft", selection: [2, 6] });
      // Hold a metadata response while the user requests a full catch-up.
      let releaseMetadata;
      let heldMetadata;
      const metadataGate = new Promise(resolve => { releaseMetadata = resolve; });
      const metadataHeld = new Promise(resolve => { heldMetadata = resolve; });
      const metadataPattern = `**/agents/${agentKey}/conversation/metadata`;
      await page.route(metadataPattern, async route => {
        const response = await route.fetch();
        heldMetadata();
        await metadataGate;
        await route.fulfill({ response });
      }, { times: 1 });
      const timeout = AbortSignal.timeout(5000);
      await Promise.race([metadataHeld, new Promise((_, reject) => {
        timeout.addEventListener("abort", () => reject(new Error("No metadata request to hold")), { once: true });
      })]);
      const count = reads.length;
      await page.waitForTimeout(600);
      assert.equal(reads.length, count, "a metadata read is already in flight");
      await page.evaluate(key => state.fullScreenComposerKeys.delete(key), agentKey);
      await summary.locator("[data-summary-freshness-region] [data-load-pending-conversation]").click();
      await page.waitForFunction(({ key, text }) => !pendingConversationUpdate(key) &&
        state.conversations[key].blocks.some(block => block.content === text), { key: agentKey, text: `New after disconnect on ${layout}` });
      releaseMetadata();
      await page.waitForFunction(key => !state.loadingConversations[key], agentKey);
      assert.equal(await page.evaluate(key => pendingConversationUpdate(key), agentKey), null);
      assert.equal(await editor.inputValue(), "Preserve this draft");

      await summaryToggle.click();
      await page.locator('.side-conversation-controls [data-side-conversation="pull-requests"]').click();
      await page.locator('[data-side-kind="pull-requests"]').waitFor();
      await page.waitForFunction(() => parseRoute().type === "agentPullRequests" && document.body.dataset.routeLoading !== "true");
      mark = reads.length;
      await appendMessage(`New while Review is open on ${layout}`);
      await page.waitForFunction(key => pendingConversationUpdate(key)?.unseenCount === 1, agentKey);
      assert(reads.slice(mark).some(url => url.endsWith("/conversation/metadata")));
      assert.deepEqual(errors, []);
      console.log(`${layout}: Summary, disconnect, in-flight catch-up, and Review passed`);
    } finally {
      await context.close();
    }
  }
};
