const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, metadataFixture, captureDir }) => {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  let releaseSetup;
  const setupGate = new Promise(resolve => { releaseSetup = resolve; });
  await page.route("**/setup", async route => { await setupGate; await route.continue(); });
  try {
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}`, { waitUntil: "networkidle" });
    await page.locator("#inquiry-form").waitFor();
    await page.getByText("More actions", { exact: true }).click();
    await page.locator("[data-edit-agent]").first().click();
    await page.getByText("Loading agent configuration", { exact: true }).first().waitFor();
    assert.equal(await page.locator("#agent-form").count(), 0, "do not expose a fallback harness while setup loads");
    releaseSetup();
    await page.locator("#agent-form").waitFor();
    await page.waitForFunction(() => !document.body.dataset.routeLoading);
    assert.equal(await page.locator("#agent-harness").inputValue(), "synthetic-claude");
    await page.locator("#agent-name").fill("Edited synthetic parent");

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
