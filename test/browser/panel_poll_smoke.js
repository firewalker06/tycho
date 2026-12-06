const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const clickFocusAction = require("./focus_menu_actions");

// Real production setTimeout -> refresh, with configured 300 ms intervals.
// No direct refresh(), render(), pollAgentActivity(), or synthetic clock ticks.
module.exports = async ({ browser, baseUrl, agentKey, captureDir, metadataFixture }) => {
  const baseline = process.env.TYCHO_REMOTE_UI_PANEL_POLL_BASELINE === "1";
  const assetPath = process.env.TYCHO_REMOTE_UI_PANEL_POLL_BASELINE_ASSET || path.resolve(__dirname,"../../lib/hq/remote_ui/assets/app.js");
  const build = { assetSha256: crypto.createHash("sha256").update(fs.readFileSync(assetPath)).digest("hex"), testSha256: crypto.createHash("sha256").update(fs.readFileSync(__filename)).digest("hex"), theme:"dark", deviceScaleFactor:1, intervalMs:300 };
  const api = await browser.newContext();
  const focusUrl = `${baseUrl}/agents/${agentKey}/focus`;
  const saveFocus = async label => {
    const { focus } = await (await api.request.get(focusUrl)).json();
    const r = await api.request.put(focusUrl, { data: { revision: focus.revision, sections: [
      { title: label.slice(0, 35), items: Array.from({ length: 25 }, (_, i) => ({ title: `${label.slice(0, 22)} item ${i}` })) },
      { title: "Keep collapsed", items: [{ title: "User disclosure state" }] },
    ] } });
    assert(r.ok(), await r.text());
  };
  await saveFocus("Original Focus");
  const upload = await api.request.post(`${baseUrl}/agents/${agentKey}/messages`, { data: { prompt: "Audit attachment", start: false,
    attachments: [{ filename: "audit.html", title: "Audit preview", content_type: "text/html", content_base64: Buffer.from('<input value="Original preview"><p>Stable frame</p>').toString("base64") }] } });
  assert(upload.ok(), await upload.text());
  const agent = (await (await api.request.get(`${baseUrl}/agents/${agentKey}`)).json()).agent;
  const file = agent.attachments.find(a => a.title === "Audit preview");
  const storePath = path.join(metadataFixture.logsDir, "managed_agents.json");
  const stored = JSON.parse(fs.readFileSync(storePath)).find(a => a.key === agentKey);
  const memory = stored.log_path.replace(/\.raw\.log$/, ".memory.jsonl");
  for (const n of [1, 2]) fs.appendFileSync(memory, JSON.stringify({ type: "run_summary", content: `Original Summary ${n}\n\n` + "Keep this reading position.\n\n".repeat(60), status: "success", created_at: `2026-11-30T00:00:0${n}Z`, metadata: { summary_id: `audit-${n}`, run_number: n, attachments: [file] } }) + "\n");
  const results = [];
  for (const layout of ["split", "mobile"]) {
    if (process.env.TYCHO_REMOTE_UI_PANEL_POLL_LAYOUT && process.env.TYCHO_REMOTE_UI_PANEL_POLL_LAYOUT !== layout) continue;
    const context = await browser.newContext({ viewport: { width: layout === "mobile" ? 390 : 1440, height: 900 }, deviceScaleFactor: 1, isMobile: layout === "mobile", hasTouch: layout === "mobile" });
    const page = await context.newPage();
    let baselineServed = false;
    if (process.env.TYCHO_REMOTE_UI_PANEL_POLL_BASELINE_ASSET) await page.route("**/ui.js?*", async route => {
      const response = await route.fetch();
      const bundle = await response.text();
      const start = bundle.indexOf('void globalThis.TychoNotificationTrace?.record("app.started"');
      assert(start > 0, "missing app bundle boundary");
      baselineServed = true;
      await route.fulfill({ response, body: bundle.slice(0, start) + fs.readFileSync(process.env.TYCHO_REMOTE_UI_PANEL_POLL_BASELINE_ASSET, "utf8") });
    });
    let sourceGeneration = 0;
    await page.route(/\/servers\/(resources|activity)$/, async route => {
      const response = await route.fetch(), data = await response.json();
      for (const server of data.servers || []) for (const a of server.agents || []) if (a.key === agentKey) Object.assign(a, { run_count:100 + sourceGeneration, current_run_id:`audit-native-${sourceGeneration}`, unread:sourceGeneration % 2 === 1 });
      data.revision = `${data.revision}:audit-${sourceGeneration}`;
      await route.fulfill({response, json:data});
    });
    await page.route(`**/agents/${agentKey}`, async route => {
      if (route.request().method() !== "GET") return route.continue();
      const response = await route.fetch(), data = await response.json();
      if (data.agent) Object.assign(data.agent, { run_count:100 + sourceGeneration, current_run_id:`audit-native-${sourceGeneration}`, unread:sourceGeneration % 2 === 1 });
      await route.fulfill({response, json:data});
    });
    const errors = [];
    page.on("pageerror", e => errors.push(e.message));
    // Configure the normal scheduler; fetches still use the isolated Ruby server.
    await page.route("**/setup{,/summary}", async route => {
      const response = await route.fetch(); const data = await response.json();
      data.setup.refresh_intervals = { active_ms: 300, idle_ms: 300, hidden_ms: 300 };
      await route.fulfill({ response, json: data });
    });
    // Count completed production refreshes without changing their call path.
    await page.addInitScript(() => {
      window.auditPolls = 0;
      window.auditTimerCalls = 0;
      const timer = window.setTimeout;
      window.setTimeout = (callback, ms, ...args) => timer(() => {
        if (callback.name === "refresh") window.auditTimerCalls++;
        return callback(...args);
      }, callback.name === "pollAgentActivity" ? 300 : ms);
    });
    const requests = [];
    page.on("request", r => { if (["fetch", "xhr"].includes(r.resourceType())) requests.push({ method: r.method(), path: new URL(r.url()).pathname }); });
    await page.goto(`${baseUrl}/ui#agent/${agentKey}`, { waitUntil: "domcontentloaded" });
    await page.waitForFunction(() => state.initialRouteLoaded && !state.refreshInFlight);
    if (process.env.TYCHO_REMOTE_UI_PANEL_POLL_BASELINE_ASSET) assert(baselineServed);
    await page.evaluate(() => window.TychoAppearance.setPreference("dark"));
    const toggle = kind => page.locator(`.side-conversation-controls [data-side-conversation="${kind}"]`);
    const selected = async kind => (await toggle(kind).getAttribute("aria-pressed") ?? await toggle(kind).getAttribute("aria-current")) === "true";
    const choose = async kind => {
      if (!await toggle(kind).isVisible()) await page.locator(".side-conversation-more > summary").click();
      await toggle(kind).click();
    };
    // Entry must use Summary in the button group, not a Summary deep link.
    await choose("summary");
    await page.locator("[data-agent-summary-page]").waitFor();
    for (const kind of ["summary", "focus", "pull-requests", "attachment", "conversation"].filter(kind => !process.env.TYCHO_REMOTE_UI_PANEL_POLL_CASE || kind === process.env.TYCHO_REMOTE_UI_PANEL_POLL_CASE)) {
      if ((kind === "focus" || kind === "pull-requests") &&
          (!await selected(kind) || !await page.locator(`[data-side-kind="${kind}"]`).isVisible())) await choose(kind);
      await page.waitForFunction(() => document.body.dataset.routeLoading !== "true" &&
        !state.refreshInFlight && state.renderedRouteKey === routeStateKey(parseRoute()));
      let prFetch = null;
      if (kind === "pull-requests") {
        await page.waitForFunction(key => state.pullRequests[key] && !state.pullRequests[key].loading, agentKey);
        await page.locator(".agent-pr-diff-shell .pr-diff-list").waitFor({state:"attached"});
        await page.waitForFunction(() => Object.values(state.pullRequestDiffFetches).every(r => !r.inFlight));
        await page.waitForFunction(() => !state.pullRequestDiffRenderFrame && !state.pullRequestDiffRenderPendingKey);
        for (const details of await page.locator(".agent-pr-diff-shell details.pr-diff-management").all()) {
          if (await details.locator("[data-refresh-pr-diff]").count() && !await details.evaluate(e => e.open)) await details.locator(":scope > summary").click();
        }
        await page.evaluate(() => {
          window.prFetchPeers = [...document.querySelectorAll(".message-list, [data-agent-focus], [data-agent-summary-page], .summary-attachment-preview-pane")];
          window.prFetchShell = document.querySelector(".agent-pr-diff-shell");
          window.prFetchHash = location.hash;
        });
        await page.locator("[data-refresh-pr-diff]").first().click().catch(async error => {
          console.error(JSON.stringify({ layout, route: await page.evaluate(() => parseRoute()),
            controls: await page.locator("[data-refresh-pr-diff]").evaluateAll(elements => elements.map(element => ({
              visible: !!element.getClientRects().length,
              ancestors: [...(function* () { for (let node = element.parentElement; node; node = node.parentElement) yield node; })()]
                .filter(node => node.tagName === "DETAILS" || node.dataset.sideKind)
                .map(node => ({ tag: node.tagName, class: node.className, open: node.open, kind: node.dataset.sideKind })),
            }))) }));
          if (captureDir) await page.screenshot({ path: path.join(captureDir, `${layout}-pr-control-failure.png`) });
          throw error;
        });
        await page.locator("[data-pr-diff-viewer]").waitFor({state:"attached",timeout:10000}).catch(async error => { console.error(await page.locator(".agent-pr-diff-shell").textContent()); if (!baseline) throw error; });
        await page.waitForFunction(() => !state.pullRequests[parseRoute().key]?.loading &&
          Object.values(state.pullRequestDiffFetches).every(r => !r.inFlight));
        prFetch = await page.evaluate(() => ({ sameShell: document.querySelector(".agent-pr-diff-shell") === window.prFetchShell,
          peersConnected: window.prFetchPeers.every(node => node.isConnected), routeStable: location.hash === window.prFetchHash,
          visible: !!document.querySelector(".agent-pr-diff-shell")?.getClientRects().length }));
        console.log(JSON.stringify({ layout, phase: "explicit diff delivery", ...prFetch }));
        if (!baseline) assert(prFetch.sameShell && prFetch.peersConnected && prFetch.routeStable && prFetch.visible, "diff delivery changed peer panels or active navigation");
      }
      const previewHost = layout === "detail-only" ? ".agent-attachment-viewer" : ".summary-attachment-preview-pane";
      if (kind === "attachment" && layout === "detail-only") {
        await page.goto(`${baseUrl}/ui#agent/${agentKey}/attachment/${file.id}`);
        await page.locator(".agent-attachment-viewer iframe").waitFor();
        await page.locator("[data-focused-view-menu] > summary").click();
        await page.locator('[data-view-mode="full"]').click();
        await page.frameLocator(`${previewHost} iframe`).locator("input").fill("Keep iframe state");
      } else if (kind === "attachment") {
        await page.evaluate(({id,key}) => openSummaryAttachmentPreview(id,key,"summary"), {id:file.id,key:agentKey});
        await page.locator('.summary-attachment-preview-scroll[aria-busy="false"]').waitFor();
        await page.frameLocator(`${previewHost} iframe`).locator("input").fill("Keep iframe state");
      }
      if (kind === "conversation") {
        if (layout === "mobile") await choose("conversation");
        else {
          for (const peer of ["focus", "summary", "pull-requests"]) if (await selected(peer)) await choose(peer);
        }
      }
      await page.waitForFunction(() => !state.refreshInFlight && !state.loadingConversation && document.body.dataset.routeLoading !== "true" && state.renderedRouteKey === routeStateKey(parseRoute()));
      const collapse = page.locator("[data-focus-section]").nth(1);
      if (await collapse.count() && await collapse.isVisible() && await collapse.getAttribute("aria-expanded") === "true") await clickFocusAction(collapse);
      const editorVisible = await page.locator("#prompt-input").isVisible();
      if (editorVisible) await page.locator("#prompt-input").fill(`Keep ${layout} ${kind} draft`);
      else await page.locator("#prompt-input").evaluate((e, text) => { e.value = text; e.dispatchEvent(new Event("input", { bubbles: true })); }, `Keep ${layout} ${kind} draft`);
      await page.locator("#prompt-input").evaluate(e => e.setSelectionRange(2, 6));
      const selectors = { summary: "[data-agent-summary-page]", focus: "[data-agent-focus]", "pull-requests": "[data-agent-pr-diffs]", attachment: previewHost, conversation: ".message-list" };
      // PR shell has no data attribute in older builds.
      selectors["pull-requests"] = ".agent-pr-diff-shell";
      const selector = selectors[kind];
      await page.locator(selector).waitFor({ state: "attached" });
      const before = await page.evaluate(({ selector }) => {
        const node = document.querySelector(selector);
        if (!node) throw new Error(`Missing audit node ${selector}`);
        const scroll = node.querySelector(".pr-diff-detail, .agent-focus-scroll, .summary-attachment-preview-scroll") || node.closest("[data-preserve-scroll]") || node.querySelector("[data-preserve-scroll]");
        if (scroll) scroll.scrollTop = 120;
        window.auditNode = node; window.auditComposer = document.querySelector("#prompt-input");
        window.auditPanels = new Map([...document.querySelectorAll("[data-agent-summary-page], [data-agent-focus], .agent-pr-diff-shell, .summary-attachment-preview-pane, .message-list")].map(e => [e, { key: e.dataset.stateKey || e.className, text: (() => { const clone = e.cloneNode(true); clone.querySelectorAll("[data-summary-freshness-region]").forEach(n => n.remove()); return clone.textContent; })(), visible: !!e.getClientRects().length }]));
        state.lastShellUpdatedAt = null;
        scheduleAgentActivity(300);
        window.auditScrollKey = scroll?.dataset.stateKey; window.auditScroll = scroll; window.auditSourceCount = findAgent(parseRoute().key).run_count; window.auditActive = document.activeElement; window.auditActiveKey = document.activeElement?.dataset.stateKey || document.activeElement?.id || "";
        const snapshot = node.cloneNode(true); snapshot.querySelectorAll("[data-summary-freshness-region]").forEach(e => e.remove());
        return { text: snapshot.textContent, notice: node.querySelector("[data-summary-freshness-region]")?.textContent, scroll: scroll?.scrollTop || 0, collapsed: document.querySelectorAll('[data-focus-section][aria-expanded="false"]').length, selected: state.agentSidePanels.get(parseRoute().key)?.summaryId || "", preview: state.summaryAttachmentPreview?.id || "", runCount: findAgent(parseRoute().key).run_count, version: node.dataset.pollContentVersion, contentVersion: state.panelContentVersions?.get(`agent-messages:${parseRoute().key}`), polls: window.auditTimerCalls, visible: !!node.getClientRects().length };
      }, { selector });
      const start = requests.length;
      // Change the source while the reader is open. A catalog revision must not
      // silently replace the displayed snapshot or its DOM.
      sourceGeneration++;
      await saveFocus(`Background ${layout} ${kind}`);
      const response = await api.request.post(`${baseUrl}/agents/${agentKey}/messages`, { data: { prompt: `Background message ${layout} ${kind}`, start: false } });
      assert(response.ok(), await response.text());
      await page.waitForFunction(polls => window.auditTimerCalls >= polls + 2 && !state.refreshInFlight && findAgent(parseRoute().key).run_count > window.auditSourceCount, before.polls, { timeout: 25000 }).catch(async error => { console.error(JSON.stringify({ layout, kind, sourceGeneration, diagnostic: await page.evaluate(() => ({ route:parseRoute(), polls:window.auditTimerCalls, previous:window.auditSourceCount, count:findAgent(parseRoute().key)?.run_count, focus:document.hasFocus(), hidden:document.hidden, fullscreen:fullScreenEditorOpen(), inFlight:state.refreshInFlight, timer:state.timer, failure:state.failureCount, quiet:formPollQuietRemaining(), interval:refreshIntervals(), activity:state.activityRevision })) })); throw error; });
      const after = await page.evaluate(({selector}) => {
        const node = document.querySelector(selector), draft = document.querySelector("#prompt-input");
        const snapshot = node?.cloneNode(true); snapshot?.querySelectorAll("[data-summary-freshness-region]").forEach(e => e.remove());
        return { text: snapshot?.textContent, notice: node?.querySelector("[data-summary-freshness-region]")?.textContent, sameNode: node === window.auditNode, connected: window.auditNode.isConnected, sameComposer: draft === window.auditComposer, scroll: (window.auditScrollKey ? document.querySelector(`[data-state-key="${CSS.escape(window.auditScrollKey)}"]`) : window.auditScroll)?.scrollTop || 0,
          draft: draft?.value, focus: document.activeElement === window.auditActive || !!window.auditActiveKey && (document.activeElement?.dataset.stateKey || document.activeElement?.id) === window.auditActiveKey, selection: [draft?.selectionStart, draft?.selectionEnd], collapsed: document.querySelectorAll('[data-focus-section][aria-expanded="false"]').length, selected: state.agentSidePanels.get(parseRoute().key)?.summaryId || "", preview: state.summaryAttachmentPreview?.id || "", polls: window.auditTimerCalls,
          panels: [...window.auditPanels].map(([e, old]) => { const clone = e.cloneNode(true); clone.querySelectorAll("[data-summary-freshness-region]").forEach(n => n.remove()); return { ...old, connected: e.isConnected, stableText: clone.textContent === old.text, text: undefined }; }), version: node?.dataset.pollContentVersion, contentVersion: state.panelContentVersions?.get(`agent-messages:${parseRoute().key}`), pending: !!pendingConversationUpdate(parseRoute().key), runCount: findAgent(parseRoute().key)?.run_count, globalUnread: state.lastAppBadgeCount };
      }, {selector});
      const row = {layout, kind, prFetch, viewport:page.viewportSize(), before, after, requests: requests.slice(start), stableText: before.text === after.text};
      if (kind === "attachment") row.frameState = await page.locator(`${previewHost} iframe`).count()
        ? await page.frameLocator(`${previewHost} iframe`).locator("input").inputValue() : "preview cleared";
      results.push(row);
      if (captureDir) { fs.mkdirSync(captureDir,{recursive:true}); fs.writeFileSync(path.join(captureDir,"panel-poll-results.json"),JSON.stringify({engine:browser.version(),build,baseline,results},null,2)); await page.screenshot({path:path.join(captureDir,`${layout}-${kind}.png`)}); }
      console.log(JSON.stringify({layout,kind,sameNode:after.sameNode,stableText:row.stableText,requests:row.requests}));
      if (!baseline) {
        assert.equal(after.globalUnread, sourceGeneration % 2, "global unread indicator must remain live");
        assert(row.stableText, `${layout}/${kind}: background changed snapshot data`);
        assert(after.sameNode && after.connected, `${layout}/${kind}: background replaced snapshot node`);
        assert.equal(after.collapsed,before.collapsed, "Focus disclosure state");
        assert(after.panels.every(p => p.connected && p.stableText), "a hidden or peer panel changed on global polling");
        assert.equal(after.scroll,before.scroll, `${layout}/${kind}: scroll`);
        assert(after.sameComposer && after.focus, `${layout}/${kind}: editor/focus`);
        assert.deepEqual(after.selection,[2,6]);
        assert.equal(after.draft,`Keep ${layout} ${kind} draft`);
        assert.equal(after.selected,before.selected);
        assert.equal(after.preview,before.preview);
        if (row.frameState) assert.equal(row.frameState,"Keep iframe state");
        assert(!row.requests.some(r => /\/focus$|\/pull-requests|\/attachments\/|\/conversation$/.test(r.path) &&
          !/\/pull-requests\/[^/]+\/comments$/.test(r.path)), "poll fetched a full panel snapshot");
      }
    }
    if (!baseline && !process.env.TYCHO_REMOTE_UI_PANEL_POLL_CASE) {
      const actions = [];
      const draftText = `Keep ${layout} conversation draft`;
      // Metadata delivery remains live. Accept it through the real incremental loader.
      const pending = page.locator("[data-load-pending-conversation]:visible").first();
      await pending.waitFor();
      const delivered = page.waitForResponse(r => new URL(r.url()).pathname.endsWith(`/agents/${agentKey}/conversation`) && r.ok());
      await pending.click(); await delivered;
      await page.waitForFunction(() => !pendingConversationUpdate(parseRoute().key));
      assert((await page.locator(".message-list").textContent()).includes(`Background message ${layout} conversation`));
      assert.equal(await page.locator("#prompt-input").inputValue(),draftText);
      actions.push("incremental conversation delivery and draft retained");
      const show = async kind => {
        const pane = page.locator(`[data-side-kind="${kind}"]`);
        if (await pane.count() && await pane.isVisible()) return;
        if (layout !== "mobile" && await selected(kind)) await choose(kind);
        await choose(kind); await pane.waitFor();
        await page.waitForFunction(() => document.body.dataset.routeLoading !== "true" && state.renderedRouteKey === routeStateKey(parseRoute()));
      };
      await show("focus");
      await saveFocus("Explicit Focus");
      const focusRead = page.waitForResponse(r => new URL(r.url()).pathname.endsWith(`/agents/${agentKey}/focus`) && r.request().method() === "GET");
      await clickFocusAction(page.locator("[data-refresh-focus]")); await focusRead;
      await page.waitForFunction(() => document.querySelector("[data-agent-focus]")?.textContent.includes("Explicit Focus item 0"));
      actions.push("explicit Focus refresh");
      await show("summary");
      await page.locator('[data-agent-summary-page] [data-open-agent-summary-id="audit-1"]').first().click();
      await page.waitForFunction(() => document.querySelector("[data-agent-summary-page]")?.textContent.includes("Original Summary 1"));
      await page.waitForFunction(() => document.body.dataset.routeLoading !== "true" && !state.refreshInFlight);
      const historyPoll = await page.evaluate(() => { window.auditHistoricalNode = document.querySelector("[data-agent-summary-page]"); state.lastShellUpdatedAt = null; return window.auditTimerCalls; });
      await page.waitForFunction(n => window.auditTimerCalls >= n + 2 && !state.refreshInFlight,historyPoll);
      assert(await page.locator("[data-agent-summary-page]").evaluate(e => e === window.auditHistoricalNode));
      assert.equal(await page.evaluate(() => parseRoute().summaryId),"audit-1");
      actions.push("historical Summary selection through two timer polls");
      await page.locator("#header-more-button").click();
      const deliberateRead = page.waitForResponse(r => new URL(r.url()).pathname.endsWith(`/agents/${agentKey}`) && r.request().method() === "GET");
      await page.locator("#header-more-panel [data-refresh]").click(); await deliberateRead;
      await page.waitForFunction(() => !state.refreshInFlight);
      assert.equal(await page.evaluate(() => parseRoute().summaryId),"audit-1");
      assert.equal(await page.locator("#prompt-input").inputValue(),draftText);
      actions.push("explicit header refresh retains selected run and draft");
      await page.locator(`[data-agent-summary-page] button[data-preview-summary-attachment="${file.id}"]`).click();
      const frame = page.frameLocator(".summary-attachment-preview-pane iframe").locator("input");
      await frame.fill("Explicit reader state");
      await page.locator('.summary-attachment-preview-pane summary[aria-label="Attachment actions"]').click();
      const fileRead = page.waitForResponse(r => new URL(r.url()).pathname.endsWith(`/attachments/${file.id}`) && r.ok());
      await page.locator(".summary-attachment-preview-pane [data-refresh-attachment]").click(); await fileRead;
      await page.waitForFunction(() => !state.refreshInFlight);
      await frame.waitFor(); assert.equal(await frame.inputValue(),"Original preview");
      actions.push("explicit attachment refresh reloads iframe");
      const returnState = await page.evaluate(key => ({ hash: location.hash,
        summaryId: state.agentSidePanels.get(key)?.summaryId || parseRoute().summaryId }), agentKey);
      await page.goto(`${baseUrl}/ui#settings`);
      await page.locator("[data-appearance-preference]").waitFor();
      await page.goBack();
      // The mobile attachment action can open its own deep link. Return to the
      // actual prior route and retain the selected Summary in its panel state.
      await page.waitForFunction(hash => location.hash === hash && document.body.dataset.routeLoading !== "true" &&
        state.renderedRouteKey === routeStateKey(parseRoute()), returnState.hash);
      await page.locator("[data-agent-workspace]").waitFor({ state: "attached" });
      assert.equal(await page.evaluate(key => state.agentSidePanels.get(key)?.summaryId || parseRoute().summaryId, agentKey), returnState.summaryId);
      assert.equal(await page.locator("#prompt-input").inputValue(),draftText);
      actions.push("Settings navigation and return");
      if (captureDir) fs.writeFileSync(path.join(captureDir,`${layout}-deliberate-actions.json`),JSON.stringify(actions,null,2));
    }
    assert.deepEqual(errors,[]);
    await context.close();
  }
  await api.close();
};
