const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, captureDir }) => {
  const results = [];
  for (const width of [1440, 390]) {
    const context = await browser.newContext({ viewport: { width, height: 900 }, isMobile: width < 500, hasTouch: width < 500 });
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    await page.addInitScript(() => { document.hasFocus = () => true; });
    for (const scenario of ["newer-refresh", "archive-retirement"]) {
      const key = `manual-${scenario === "newer-refresh" ? "paused" : "stopped"}-${width}-dark`;
      await page.goto(`${baseUrl}/ui#agent/${key}`, { waitUntil: "networkidle" });
      await page.locator("[data-prompt-queue]").waitFor();
      await page.evaluate(() => {
        document.hasFocus = () => false;
        syncPollingWindow();
      });
      await page.waitForFunction(() => !state.refreshInFlight && !conversationQueueRefreshInFlight);

      let response;
      let release;
      let seenResolve;
      const seen = new Promise(resolve => { seenResolve = resolve; });
      const held = new Promise(resolve => { release = resolve; });
      let intercepted = false;
      await page.route(`${baseUrl}/agents/${key}`, async route => {
        if (intercepted) return route.continue();
        intercepted = true;
        response = await route.fetch();
        seenResolve();
        await held;
        await route.fulfill({ response });
      });
      await page.evaluate(() => { void refreshConversationQueue(); });
      await Promise.race([seen, page.waitForTimeout(12000).then(() => { throw new Error("queue detail read did not start"); })]);

      if (scenario === "newer-refresh") {
        const removed = await page.request.post(`${baseUrl}/agents/${key}/prompt-queue/remove`, { data: {
          entry_ids: ["first", "later"], expected_entry_ids: ["first", "later"], reason: "stale response regression",
        } });
        assert(removed.ok());
        await page.evaluate(async () => refresh({ force: true }));
        await page.waitForFunction(agentKey => state.agentDetails[agentKey]?.prompt_queue?.entries.length === 0, key);
        await page.locator("[data-prompt-queue]").waitFor({ state: "detached" });
      } else {
        await page.evaluate(agentKey => {
          retireArchivedAgent(agentKey);
          navigate({ type: "tab", tab: "agents" });
        }, key);
        await page.waitForFunction(() => location.hash === "#agents");
      }

      release();
      await page.waitForFunction(() => !conversationQueueRefreshInFlight);
      const after = await page.evaluate(agentKey => ({
        archived: state.agentDetails[agentKey]?.archived === true,
        marked: state.archivedAgentKeys.has(agentKey),
        entries: state.agentDetails[agentKey]?.prompt_queue?.entries.map(entry => entry.id) || [],
        queueNodes: document.querySelectorAll(`[data-prompt-queue][data-agent-key="${CSS.escape(agentKey)}"]`).length,
        activeCatalogAgent: state.agents.some(agent => agent.key === agentKey),
      }), key);
      if (scenario === "newer-refresh") {
        assert.deepEqual(after.entries, []);
        assert.equal(after.queueNodes, 0);
        assert.equal(after.archived, false);
      } else {
        assert.equal(after.archived, true);
        assert.equal(after.marked, true);
        assert.equal(after.activeCatalogAgent, false);
      }
      const result = { width, scenario, after, verdict: "PASS" };
      results.push(result);
      if (captureDir) {
        fs.mkdirSync(captureDir, { recursive: true });
        await page.screenshot({ path: path.join(captureDir, `queue-stale-${scenario}-${width}.png`), fullPage: true });
      }
      await page.unroute(`${baseUrl}/agents/${key}`);
    }
    await context.close();
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "queue-stale-response-results.json"), JSON.stringify(results, null, 2));
  console.log(`queue_stale_response_smoke: ${results.length} desktop/mobile held-response cases passed`);
};
