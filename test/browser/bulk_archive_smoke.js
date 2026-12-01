const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { createHash } = require("node:crypto");
const { execFileSync } = require("node:child_process");

module.exports = async ({ browser, baseUrl, captureDir, metadataFixture }) => {
  const fixtureEnv = { ...process.env };
  for (const [key, value] of Object.entries(JSON.parse(fs.readFileSync(metadataFixture.env_path)))) {
    if (value === null) delete fixtureEnv[key];
    else fixtureEnv[key] = value;
  }
  const baseline = process.env.TYCHO_REMOTE_UI_BULK_ARCHIVE_BASELINE;
  const results = [];
  for (const width of [1440, 390]) {
    const context = await browser.newContext({ viewport: { width, height: 900 }, deviceScaleFactor: 1, colorScheme: "dark" });
    const page = await context.newPage();
    page.setDefaultTimeout(30000);
    const stage = name => {
      if (captureDir) fs.appendFileSync(path.join(captureDir, "bulk-stages.log"), `${width}: ${name}\n`);
    };
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    if (baseline) await page.route("**/ui.js*", route => route.fulfill({ body: ["prompt_submissions.js", "inquiry_submissions.js", "now_mascot.js"].map(file => fs.readFileSync(path.join(__dirname, "../../lib/hq/remote_ui/assets", file), "utf8")).join("\n") + "\n" + fs.readFileSync(baseline, "utf8"), contentType: "application/javascript" }));
    const create = async (name, parent) => {
      const response = await context.request.post(`${baseUrl}/agents`, { data: {
        project_key: "web", template_key: "custom", agent: "codex", name,
        prompt: "Synthetic bulk archive fixture", ...(parent ? { parent_agent_key: parent.key } : {}),
      } });
      assert(response.ok(), await response.text());
      return (await response.json()).agent;
    };
    const question = async agent => execFileSync(metadataFixture.ruby,
      [path.join(__dirname, "bulk_archive_fixture.rb"), agent.key], { env: fixtureEnv });
    const runSelected = async () => {
      await page.waitForFunction(() => !state.refreshInFlight);
      for (let attempt = 0; attempt < 2 && !(await page.locator("[data-run-bulk-archive]:visible").count()); attempt++) {
        if (width < 600) await page.locator(".agent-mobile-toolbar-trigger").press("Enter");
        else await page.locator("[data-toggle-bulk-archive]:visible").first().click();
      }
      await page.locator("[data-run-bulk-archive]:visible").first().click();
      await page.locator("[data-confirmation-accept]").waitFor();
      await page.waitForFunction(() => document.activeElement?.matches("[data-confirmation-cancel]"));
    };
    const open = async agents => {
      await page.goto(`${baseUrl}/ui#agents`, { waitUntil: "networkidle" });
      await page.evaluate(() => { cancelBulkArchiveMode(); navigate({ type: "tab", tab: "agents" }); });
      if (width < 600) {
        await page.locator(".agent-mobile-toolbar-menu").evaluate(node => { node.open = false; });
        await page.locator(".agent-mobile-toolbar-trigger").press("Enter");
      }
      await page.locator("[data-toggle-bulk-archive]:visible").first().click();
      for (const agent of agents) {
        const input = page.locator(`[data-select-agent='${agent.key}']`);
        if (!(await input.isVisible())) {
          for (const toggle of await page.locator('[data-toggle-agent-tree][aria-expanded="false"]:visible').all()) await toggle.click();
        }
        await input.check();
      }
      await runSelected();
    };
    const active = async key => (await (await context.request.get(`${baseUrl}/agents`)).json()).agents.some(agent => agent.key === key);
    const accept = async () => {
      const response = page.waitForResponse(response => response.url().endsWith("/agents/archive") && response.request().method() === "POST");
      await page.locator("[data-confirmation-accept]").click();
      return (await response).json();
    };
    let scopeChecks = {};
    if (!baseline) {
      const parent = await create(`Scope parent ${width}`);
      const child = await create(`Scope child ${width}`, parent);
      const posts = [];
      const recordArchive = request => {
        if (request.url().endsWith("/agents/archive") && request.method() === "POST") posts.push(request.postDataJSON());
      };
      page.on("request", recordArchive);
      await open([parent, child]);
      const late = await create(`Late descendant ${width}`, child);
      await page.evaluate(async () => { await refresh({ force: true }); });
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `scope-before-${width}.png`) });
      const responsePromise = page.waitForResponse(response => response.url().endsWith("/agents/archive") && response.request().method() === "POST");
      const data = await accept();
      const response = await responsePromise;
      const result = { width, status: response.status(), data, parentActive: await active(parent.key), childActive: await active(child.key), lateActive: await active(late.key), requested: response.request().postDataJSON() };
      if (captureDir) fs.writeFileSync(path.join(captureDir, `scope-first-${width}.json`), JSON.stringify(result, null, 2));
      assert.equal(response.status(), 409, "A new descendant requires fresh confirmation");
      assert.equal(data.details.scope_changed, true);
      assert(result.parentActive && result.childActive && result.lateActive);
      assert.equal(data.archive_count, undefined, "A stale scope must not report archive success");
      assert.deepEqual(posts[0].keys.toSorted(), [parent.key, child.key].toSorted(), "Refresh must not silently expand the old confirmation");
      const waitForSelection = async () => page.waitForFunction(keys =>
        !state.refreshInFlight && state.bulkArchiveMode && keys.every(key => state.bulkArchiveSelection.has(key) &&
          state.agents.some(agent => agent.key === key) && !state.archivedAgentKeys.has(key) &&
          document.querySelector(`[data-select-agent='${key}']`)?.checked), [parent.key, child.key]);
      await waitForSelection();
      assert.equal(await page.locator("#confirmation-dialog").evaluate(node => node.open), false);
      await page.waitForFunction(() => document.querySelector("#growl")?.textContent.includes("confirm again"));
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `scope-conflict-${width}.png`) });
      assert.equal(posts.length, 1, "A conflict must not auto-retry with a larger scope");

      // Another writer changes the next confirmation, without a client refresh.
      await runSelected();
      assert.match(await page.locator('[data-confirmation-choice="includeDescendants"]').locator("..").innerText(), /1 additional/);
      const secondLate = await create(`Second late descendant ${width}`, parent);
      const second = await accept();
      assert.equal(second.details.scope_changed, true);
      await waitForSelection();
      assert.equal(posts.length, 2);
      for (const agent of [parent, child, late, secondLate]) assert(await active(agent.key));

      // Fresh scope, then cancellation: neither consent nor a POST survives Cancel.
      await runSelected();
      assert.match(await page.locator('[data-confirmation-choice="includeDescendants"]').locator("..").innerText(), /2 additional/);
      await page.locator("[data-confirmation-cancel]").click();
      assert.equal(posts.length, 2);
      for (const agent of [parent, child, late, secondLate]) assert(await active(agent.key));
      await waitForSelection();

      await runSelected();
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `scope-reconfirm-${width}.png`) });
      const retried = await accept();
      const expectedKeys = [parent.key, child.key, late.key, secondLate.key].toSorted();
      assert.equal(retried.archive_count, 4);
      assert.equal(posts.length, 3);
      assert.deepEqual(posts[2].keys.toSorted(), expectedKeys);
      assert.equal(new Set(posts[2].keys).size, 4);
      assert.deepEqual(posts[2].expected_descendant_scope.root_keys.toSorted(), [parent.key, child.key].toSorted());
      assert.deepEqual(posts[2].expected_descendant_scope.member_keys.toSorted(), expectedKeys);
      for (const agent of [parent, child, late, secondLate]) assert.equal(await active(agent.key), false);
      await page.waitForFunction(keys => keys.every(key => !state.agents.some(agent => agent.key === key)), expectedKeys);
      await page.evaluate(async () => { await refresh({ force: true }); });
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `scope-retried-${width}.png`) });
      page.off("request", recordArchive);
      const optOutParent = await create(`Scope opt-out ${width}`);
      await open([optOutParent]);
      await page.locator('[data-confirmation-choice="includeDescendants"]').uncheck();
      const optOutChild = await create(`Unselected new child ${width}`, optOutParent);
      const optOutRequest = page.waitForRequest(request => request.url().endsWith("/agents/archive") && request.method() === "POST");
      const optOutResult = await accept();
      assert.equal(optOutResult.archive_count, 1);
      assert.equal((await optOutRequest).postDataJSON().expected_descendant_scope, undefined);
      assert(await active(optOutChild.key));
      scopeChecks = { scopeConflict: true, repeatedScopeConflict: true, noUnconfirmedExpansion: true,
        scopeCancel: true, scopeRetry: true, scopeOptOut: true, scopeArchived: retried.archive_count, scopePosts: posts.length };
      if (process.env.TYCHO_REMOTE_UI_BULK_ARCHIVE_SCOPE_ONLY === "1") {
        assert.deepEqual(errors, []);
        results.push({ width, ...scopeChecks });
        await context.close();
        continue;
      }
    }
    const parent = await create(`Bulk parent ${width}`);
    const child = await create(`Bulk child ${width}`, parent);
    const grandchild = await create(`Bulk grandchild ${width}`, child);
    const inquiry = await create(`Bulk question ${width}`);
    await question(inquiry);
    await open([parent, inquiry]);
    if (baseline) {
      const controls = await page.locator("[data-confirmation-choice]").count();
      assert.equal(controls, 0, "Pinned baseline must be served");
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `bulk-baseline-${width}.png`) });
      const data = await accept();
      results.push({ width, baseline: true, controls, response: data,
        parentActive: await active(parent.key), childActive: await active(child.key), inquiryActive: await active(inquiry.key) });
      await context.close();
      continue;
    }
    const ignore = page.locator('[data-confirmation-choice="ignoreQuestions"]');
    const descendants = page.locator('[data-confirmation-choice="includeDescendants"]');
    assert(await ignore.isChecked());
    assert(await descendants.isChecked());
    assert(await ignore.isVisible());
    assert(await descendants.isVisible());
    await ignore.focus();
    await ignore.press("Space");
    assert.equal(await ignore.isChecked(), false);
    await ignore.press("Space");
    const geometry = await page.locator("#confirmation-dialog").evaluate(dialog => ({
      overflow: dialog.scrollWidth - dialog.clientWidth,
      minChoiceHeight: Math.min(...[...dialog.querySelectorAll(".ui-confirmation-choice")].map(node => node.getBoundingClientRect().height)),
      left: dialog.getBoundingClientRect().left,
      right: dialog.getBoundingClientRect().right,
    }));
    assert(geometry.overflow <= 1 && geometry.left >= 0 && geometry.right <= width);
    assert(geometry.minChoiceHeight >= 44);
    await page.evaluate(async () => { await refresh({ force: true }); });
    assert(await ignore.isChecked());
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `bulk-defaults-${width}.png`) });
    await page.locator("[data-confirmation-cancel]").click();
    assert(await active(parent.key));
    assert(await active(inquiry.key));
    // Both alternatives: preserve questions and unselected descendants.
    await open([parent, inquiry]);
    await ignore.uncheck();
    await descendants.uncheck();
    const alternative = await accept();
    assert.deepEqual(alternative.archived.map(item => item.agent_key), [parent.key]);
    assert(await active(child.key));
    assert(await active(grandchild.key));
    assert(await active(inquiry.key));
    await page.waitForFunction(key => document.querySelector("#growl")?.textContent.includes(key), inquiry.key);
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `bulk-retained-${width}.png`) });
    stage("independent choices");
    // Each option can change independently of the other.
    const keepQuestion = await create(`Keep question ${width}`);
    const archiveChild = await create(`Archive child ${width}`, keepQuestion);
    await question(keepQuestion);
    await open([keepQuestion]);
    await ignore.uncheck();
    const keepQuestionResult = await accept();
    assert.deepEqual(keepQuestionResult.archived.map(item => item.agent_key), [archiveChild.key]);
    assert(await active(keepQuestion.key));
    await open([keepQuestion]);
    await ignore.uncheck();
    stage("empty operation");
    const noPost = [];
    const recordPost = request => { if (request.method() === "POST" && request.url().endsWith("/agents/archive")) noPost.push(request.url()); };
    page.on("request", recordPost);
    await page.locator("[data-confirmation-accept]").click();
    await page.waitForFunction(() => document.querySelector("#growl")?.textContent.includes("No agents archived"));
    page.off("request", recordPost);
    assert.deepEqual(noPost, []);
    stage("keep descendants");
    const archiveQuestion = await create(`Archive question ${width}`);
    const keepChild = await create(`Keep child ${width}`, archiveQuestion);
    await question(archiveQuestion);
    await open([archiveQuestion]);
    await descendants.uncheck();
    const keepChildResult = await accept();
    assert.deepEqual(keepChildResult.archived.map(item => item.agent_key), [archiveQuestion.key]);
    assert(await active(keepChild.key));
    // Defaults: overlapping selected child/grandchild plus inquiry and an ordinary agent.
    stage("mixed overlap");
    const leaf = await create(`Bulk leaf ${width}`, grandchild);
    const ordinary = await create(`Bulk ordinary ${width}`);
    await open([child, grandchild, inquiry, ordinary]);
    const requested = page.waitForRequest(request => request.url().endsWith("/agents/archive") && request.method() === "POST");
    const defaults = await accept();
    const body = (await requested).postDataJSON();
    assert.equal(new Set(body.keys).size, 5);
    assert.equal(body.keys.length, 5);
    assert.deepEqual(Object.keys(body.expected_work_states).sort(), body.keys.toSorted());
    assert.equal(defaults.archived.length, 5);
    for (const agent of [child, grandchild, leaf, inquiry, ordinary]) assert.equal(await active(agent.key), false);
    // Real work-state conflict: question added after confirmation, no archive.
    stage("work changed");
    const changed = await create(`Bulk changed ${width}`);
    await open([changed]);
    await question(changed);
    const conflict = await accept();
    assert.equal(conflict.details.work_changed, true);
    assert(await active(changed.key));
    await page.waitForFunction(key => state.agents.some(agent => agent.key === key), changed.key);
    // Partial server response: only confirmed keys stay removed.
    stage("partial result");
    const ok = await create(`Bulk confirmed ${width}`);
    const fail = await create(`Bulk refused ${width}`);
    await open([ok, fail]);
    await page.route("**/agents/archive", async route => {
      await route.fulfill({ json: { archived: [{ agent_key: ok.key }], skipped: [], failed: [{ agent_key: fail.key, error: "Synthetic refusal" }] } });
    }, { times: 1 });
    await accept();
    await page.waitForFunction(key => state.agents.some(agent => agent.key === key), fail.key);
    assert.equal(await page.evaluate(key => state.agents.some(agent => agent.key === key), ok.key), false);
    await page.waitForFunction(key => document.querySelector("#growl")?.textContent.includes(key), fail.key);
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `bulk-partial-${width}.png`) });
    assert.deepEqual(errors, []);
    results.push({ width, ...scopeChecks, defaultsVisible: true, cancel: true, alternatives: true, independentChoices: true, emptySelectionNoPost: true, keyboard: true, geometry, mixed: true, deduplicatedKeys: body.keys.length, realArchived: defaults.archived.length, workChanged: true, partialFailure: true });
    await context.close();
  }
  const assets = ["app.js", "design_system.css"].map(file => [file, createHash("sha256").update(fs.readFileSync(path.join(__dirname, "../../lib/hq/remote_ui/assets", file))).digest("hex")]);
  const archiveSources = ["lib/hq/domain/agent_store.rb", "lib/hq/remote_server.rb"].map(file =>
    [file, createHash("sha256").update(fs.readFileSync(path.join(__dirname, "../..", file))).digest("hex")]);
  const report = { archiveSources: Object.fromEntries(archiveSources), browser: browser.version(), baseline: Boolean(baseline), deviceScaleFactor: 1, colorScheme: "dark", height: 900, assets: Object.fromEntries(assets), results };
  if (captureDir) fs.writeFileSync(path.join(captureDir, baseline ? "bulk-baseline.json" : "bulk-results.json"), JSON.stringify(report, null, 2));
  console.log(JSON.stringify(report));
};
