const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, metadataFixture, captureDir }) => {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  let releaseSetup;
  const setupGate = new Promise(resolve => { releaseSetup = resolve; });
  await page.route("**/setup", async route => {
    await setupGate;
    const response = await route.fetch();
    const data = await response.json();
    data.setup.harnesses.push({ name: "synthetic-late", adapter: "claude" });
    await route.fulfill({ response, json: data });
  });
  try {
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}`, { waitUntil: "networkidle" });
    await page.locator("#inquiry-form").waitFor();
    await page.waitForFunction(() => liveReady === true);
    const original = await page.evaluate(async key => (await (await fetch(`/agents/${key}`)).json()).agent, agentKey);
    const configuration = agent => Object.fromEntries(["agent", "model", "reasoning_effort", "template_key", "prompt", "sandbox_mode", "response_style"].map(key => [key, agent[key]]));
    await page.getByText("More actions", { exact: true }).click();
    await page.locator("[data-edit-agent]").first().click();
    await page.locator("#agent-form").waitFor({ timeout: 5000 });
    assert.equal(await page.locator("#agent-harness").inputValue(), "synthetic-claude", "preserve the stored harness while setup is delayed");
    assert.equal(await page.locator("#agent-model").inputValue(), "synthetic-model");
    assert.equal(await page.locator("#agent-reasoning-effort").inputValue(), "medium");
    await page.locator("#agent-name").fill("Edited synthetic parent");
    await page.locator("#agent-name").focus();
    assert.equal(await page.locator('#agent-harness option[value="synthetic-late"]').count(), 0);
    releaseSetup();
    await page.locator('#agent-harness option[value="synthetic-late"]').waitFor({ state: "attached", timeout: 10000 });
    assert.equal(await page.locator("#agent-name").inputValue(), "Edited synthetic parent");
    assert(await page.locator("#agent-name").evaluate(element => element === document.activeElement), "late setup must preserve title focus");
    assert.equal(await page.locator("#agent-harness").inputValue(), "synthetic-claude");
    assert.equal(await page.locator("#agent-model").inputValue(), "synthetic-model");
    assert.equal(await page.locator("#agent-reasoning-effort").inputValue(), "medium");

    // A fixture-only rejection exercises the configuration error path.
    await page.route(`**/agents/${agentKey}`, async route => {
      if (route.request().method() === "PATCH") {
        await route.fulfill({ status: 409, contentType: "application/json", body: JSON.stringify({ error: "Synthetic configuration rejected" }) });
      } else await route.continue();
    }, { times: 1 });
    await page.locator("#agent-form button[type=submit]").click();
    await page.locator("#agent-form [role=alert]").getByText("Synthetic configuration rejected", { exact: true }).waitFor();
    assert.equal(await page.locator("#agent-name").inputValue(), "Edited synthetic parent");
    assert.equal(await page.locator("#agent-harness").inputValue(), "synthetic-claude");
    await page.locator("#agent-form button[type=submit]").click();
    await page.locator("#screen-title").getByText("Edited synthetic parent", { exact: true }).waitFor();
    const detail = await page.evaluate(async key => (await (await fetch(`/agents/${key}`)).json()).agent, agentKey);
    assert.equal(detail.name, "Edited synthetic parent");
    assert.equal(detail.agent, "synthetic-claude");
    assert.equal(detail.model, "synthetic-model");
    assert.equal(detail.reasoning_effort, "medium");
    assert.deepEqual(configuration(detail), configuration(original), "title-only save must preserve all other configuration fields");
    assert.equal(detail.awaiting_input, true);
    assert.equal(detail.delegation.children.length, 4);
    assert.equal(detail.prompt_queue.pending_count, 2);

    await page.getByText("More actions", { exact: true }).click();
    await page.locator("[data-archive-agent]").first().click();
    await page.locator("[data-clone-agent]").click();
    await page.locator("#agent-form").waitFor();
    assert.equal(await page.locator("#agent-harness").inputValue(), "synthetic-claude");
    for (const viewport of [{ width: 1440, height: 900 }, { width: 390, height: 844 }]) {
      await page.setViewportSize(viewport);
      const cloneResponse = page.waitForResponse(response => response.url().endsWith(`/agents/${agentKey}/clone`) && response.request().method() === "POST");
      await page.locator("#agent-form button[type=submit]").click();
      const response = await cloneResponse;
      assert.equal(response.status(), 409);
      const result = await response.json();
      assert.equal(result.error, "Answer or retire the unresolved inquiry before context replacement");
      await page.locator("#agent-form [role=alert]").getByText(result.error, { exact: true }).waitFor();
      assert.equal(await page.locator("#agent-name").inputValue(), "Edited synthetic parent");
      const alert = page.locator("#agent-form [role=alert]");
      const alertBounds = await alert.evaluate(element => {
        const rect = element.getBoundingClientRect();
        const actions = document.querySelector("#agent-form .form-actions").getBoundingClientRect();
        return { top: rect.top, bottom: rect.bottom, actionTop: actions.top, focused: element === document.activeElement };
      });
      assert(alertBounds.focused && alertBounds.top >= 0 && alertBounds.bottom <= Math.min(viewport.height, alertBounds.actionTop), "error must be focused and visible above the actions");
      if (captureDir) {
        fs.mkdirSync(captureDir, { recursive: true });
        await page.screenshot({ path: path.join(captureDir, `delegated-actions-${viewport.width}.png`) });
      }
    }
    const after = await page.evaluate(async key => (await (await fetch(`/agents/${key}`)).json()).agent, agentKey);
    assert.equal(after.archived, false);
    assert.equal(after.prompt_queue.pending_count, 2);
    assert.equal(after.delegation.children.length, 4);

    const unavailableSetup = await browser.newPage({ viewport: { width: 390, height: 844 } });
    try {
      await unavailableSetup.route("**/setup", route => route.fulfill({ status: 503, contentType: "application/json", body: JSON.stringify({ error: "Synthetic setup unavailable" }) }));
      await unavailableSetup.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/edit`, { waitUntil: "networkidle" });
      await unavailableSetup.locator("#agent-form").waitFor({ timeout: 10000 });
      assert.equal(await unavailableSetup.locator("#agent-harness").inputValue(), "synthetic-claude", "a missing catalog must preserve the stored harness");
      assert.equal(await unavailableSetup.evaluate(() => BUILTIN_AGENT_HARNESSES.includes("synthetic-claude")), false, "adding a stored option must not alter built-in harnesses");
      assert.equal(await unavailableSetup.locator("#agent-model").inputValue(), "synthetic-model");
      assert.equal(await unavailableSetup.locator("#agent-reasoning-effort").inputValue(), "medium");
      await unavailableSetup.locator("#agent-name").fill("Edited without setup");
      await unavailableSetup.locator("#agent-form button[type=submit]").click();
      await unavailableSetup.locator("#screen-title").getByText("Edited without setup", { exact: true }).waitFor();
      const saved = await unavailableSetup.evaluate(async key => (await (await fetch(`/agents/${key}`)).json()).agent, agentKey);
      assert.equal(saved.agent, "synthetic-claude");
      assert.equal(saved.model, "synthetic-model");
      assert.equal(saved.reasoning_effort, "medium");
      assert.equal(saved.prompt_queue.pending_count, 2);
      assert.equal(saved.delegation.children.length, 4);
    } finally { await unavailableSetup.close(); }

    const missingProfile = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    try {
      await missingProfile.route("**/setup", async route => {
        const response = await route.fetch();
        const data = await response.json();
        data.setup.harnesses = data.setup.harnesses.filter(item => item.name !== "synthetic-claude");
        await route.fulfill({ response, json: data });
      });
      await missingProfile.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/clone`, { waitUntil: "networkidle" });
      await missingProfile.locator("#agent-form").waitFor({ timeout: 10000 });
      await missingProfile.waitForFunction(() => state.setupDetailed === true);
      assert.equal(await missingProfile.locator("#agent-harness").inputValue(), "synthetic-claude", "an absent catalog entry must remain selected");
      assert.equal(await missingProfile.locator("#agent-model").inputValue(), "synthetic-model");
      assert.equal(await missingProfile.locator("#agent-reasoning-effort").inputValue(), "medium");
    } finally { await missingProfile.close(); }

    // A late catalog must not replace a form or disturb an in-flight request.
    const inflight = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    let releaseLate, releaseSave, noteSave;
    const lateGate = new Promise(resolve => { releaseLate = resolve; });
    const saveGate = new Promise(resolve => { releaseSave = resolve; });
    const saveSeen = new Promise(resolve => { noteSave = resolve; });
    let saveCount = 0;
    try {
      await inflight.route("**/setup", async route => {
        await lateGate;
        const response = await route.fetch();
        const data = await response.json();
        data.setup.harnesses.push({ name: "synthetic-inflight", adapter: "claude" });
        await route.fulfill({ response, json: data });
      });
      await inflight.route(`**/agents/${agentKey}`, async route => {
        if (route.request().method() !== "PATCH") return route.continue();
        saveCount++;
        noteSave();
        await saveGate;
        await route.fulfill({ status: 409, contentType: "application/json", body: JSON.stringify({ error: "Synthetic held save" }) });
      });
      await inflight.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/edit`, { waitUntil: "domcontentloaded" });
      await inflight.locator("#agent-form").waitFor();
      await inflight.locator("#agent-name").fill("Held synthetic title");
      await inflight.evaluate(() => { window.heldAgentForm = document.querySelector("#agent-form"); });
      await inflight.locator("#agent-form button[type=submit]").click();
      await saveSeen;
      releaseLate();
      await inflight.locator('#agent-harness option[value="synthetic-inflight"]').waitFor({ state: "attached", timeout: 10000 });
      assert(await inflight.evaluate(() => window.heldAgentForm === document.querySelector("#agent-form")), "late setup must keep the in-flight form");
      assert.equal(await inflight.locator("#agent-form").getAttribute("aria-busy"), "true");
      assert.equal(await inflight.locator("#agent-name").inputValue(), "Held synthetic title");
      assert.equal(await inflight.locator("#agent-harness").inputValue(), "synthetic-claude");
      assert.equal(saveCount, 1);
      releaseSave();
      await inflight.locator("#agent-form [role=alert]").getByText("Synthetic held save", { exact: true }).waitFor();
      assert.equal(await inflight.locator("#agent-name").inputValue(), "Held synthetic title");
    } finally {
      releaseLate();
      releaseSave();
      await inflight.close();
    }

    const navigated = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    let releaseNavigation;
    const navigationGate = new Promise(resolve => { releaseNavigation = resolve; });
    try {
      await navigated.route("**/setup", async route => { await navigationGate; await route.continue(); });
      await navigated.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/edit`, { waitUntil: "domcontentloaded" });
      await navigated.locator("#agent-form").waitFor();
      await navigated.locator("[data-cancel-agent-form]").click();
      await navigated.locator("#inquiry-form").waitFor();
      await navigated.evaluate(() => { window.retainedInquiry = document.querySelector("#inquiry-form"); });
      releaseNavigation();
      await navigated.waitForFunction(() => state.setupDetailed === true);
      assert.equal(await navigated.locator("#agent-form").count(), 0, "late setup must not restore a form on another route");
      assert(await navigated.locator("#inquiry-form").isVisible());
      assert(await navigated.evaluate(() => window.retainedInquiry === document.querySelector("#inquiry-form")), "late setup must not replace another route's editor");
    } finally {
      releaseNavigation();
      await navigated.close();
    }

    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(metadataFixture.leaf_key)}`, { waitUntil: "networkidle" });
    await page.getByText("More actions", { exact: true }).click();
    await page.locator("[data-edit-agent]").first().click();
    await page.locator("#agent-name").fill("Edited synthetic leaf");
    await page.locator("#agent-form button[type=submit]").click();
    await page.locator("#screen-title").getByText("Edited synthetic leaf", { exact: true }).waitFor();
    await page.getByText("More actions", { exact: true }).click();
    await page.locator("[data-archive-agent]").first().click();
    await page.locator("[data-clone-agent]").click();
    const leafClone = page.waitForResponse(response => response.url().endsWith(`/agents/${metadataFixture.leaf_key}/clone`) && response.request().method() === "POST");
    await page.locator("#agent-form button[type=submit]").click();
    assert.equal((await leafClone).status(), 201);
    await page.waitForURL(url => !url.hash.endsWith("/clone"));
    console.log("delegated actions: custom harness, error visibility, ownership and leaf comparison passed");
  } finally {
    releaseSetup();
    await page.close();
  }
};
