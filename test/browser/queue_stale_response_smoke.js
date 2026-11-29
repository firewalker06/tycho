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

    if (width === 1440) {
      const historyContext = await browser.newContext({ viewport: { width, height: 900 } });
      const historyPage = await historyContext.newPage();
      historyPage.setDefaultTimeout(12000);
      await historyPage.addInitScript(() => { document.hasFocus = () => true; });
      await verifyArchivedHistory({ page: historyPage, baseUrl, width, captureDir, results });
      await historyContext.close();
    }
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "queue-stale-response-results.json"), JSON.stringify(results, null, 2));
  console.log(`queue_stale_response_smoke: ${results.length} desktop/mobile stale-response and archive-history cases passed`);
};

async function verifyArchivedHistory({ page, baseUrl, width, captureDir, results }) {
  const created = await page.request.post(`${baseUrl}/agents`, { data: {
    project_key: "web", template_key: "custom", agent: "codex", name: "Cold archive history", prompt: "Saved archive prompt",
  } });
  assert(created.ok(), "archive history agent must be created");
  const key = (await created.json()).agent.key;
  const focusUrl = `${baseUrl}/agents/${key}/focus`;
  const focusRevision = (await (await page.request.get(focusUrl)).json()).focus.revision;
  const focus = { revision: focusRevision, sections: [{ title: "Retained archive evidence", items: [{ title: "Read saved Focus" }] }] };
  const saved = await page.request.put(focusUrl, { data: focus });
  assert(saved.ok(), "saved Focus must be stored");

  let detailReads = 0;
  page.on("request", request => {
    if (request.url() === `${baseUrl}/agents/${key}` && request.method() === "GET") detailReads++;
  });
  await page.goto(`${baseUrl}/ui#agents`, { waitUntil: "networkidle" });
  await page.waitForFunction(agentKey => state.agents.some(agent => agent.key === agentKey), key);
  const before = await page.evaluate(agentKey => ({
    hasDetail: Boolean(state.agentDetails[agentKey]),
    inCatalog: state.agents.some(agent => agent.key === agentKey),
  }), key);
  assert.equal(before.hasDetail, false, "archive history case must start from a cold detail cache");
  assert.equal(before.inCatalog, true, "archive history agent must appear in Agents");
  await page.locator("[data-toggle-bulk-archive]").first().click();
  await page.locator(`input[data-select-agent='${key}']`).check();
  await page.locator("[data-run-bulk-archive]:visible").first().click();
  const archivedResponse = page.waitForResponse(response =>
    response.url() === `${baseUrl}/agents/archive` && response.request().method() === "POST");
  await page.locator("[data-confirmation-accept]").click();
  assert((await archivedResponse).ok(), "bulk archive request must succeed");
  await page.waitForFunction(agentKey => state.agentDetails[agentKey]?.archived === true, key);

  await page.evaluate(agentKey => navigate({ type: "agent", key: agentKey }), key);
  await page.waitForFunction(agentKey => parseRoute().type === "agent" && parseRoute().key === agentKey &&
    state.agentDetails[agentKey]?.prompt === "Saved archive prompt" &&
    state.agentDetails[agentKey]?.focus?.sections?.[0]?.title === "Retained archive evidence", key);
  const after = await page.evaluate(agentKey => ({
    archived: state.agentDetails[agentKey]?.archived,
    focus: state.agentDetails[agentKey]?.focus || null,
    prompt: state.agentDetails[agentKey]?.prompt || null,
    focusVisible: document.body.innerText.includes("Retained archive evidence"),
    hash: location.hash,
  }), key);
  assert(detailReads >= 1, "reopening the archived Conversation must load detail from the server");
  assert.equal(after.archived, true);
  assert.equal(after.prompt, "Saved archive prompt");
  assert.equal(after.focus.sections[0].title, "Retained archive evidence");
  assert.equal(after.focusVisible, true);
  const result = { width, scenario: "bulk-archive-reopen-history", before, detailReads, after, verdict: "PASS" };
  results.push(result);
  if (captureDir) {
    await page.screenshot({ path: path.join(captureDir, `archive-history-${width}.png`), fullPage: true });
  }
}
