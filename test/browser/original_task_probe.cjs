const assert = require("node:assert/strict");

module.exports = async ({ browser, baseUrl }) => {
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, serviceWorkers: "block" });
  try {
    await context.route("**/*", route => {
      return new URL(route.request().url()).origin === baseUrl ? route.continue() : route.abort();
    });
    const page = await context.newPage();
    await page.goto(baseUrl + "/ui#agents");
    await page.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "New agent" });
    const prompt = dialog.getByRole("textbox", { name: "Prompt" });
    await dialog.getByRole("button", { name: "Options" }).click();
    for (const label of ["Project", "Harness", "Model", "Effort"]) {
      await dialog.getByRole("combobox", { name: label, exact: true }).waitFor();
    }
    await dialog.getByRole("textbox", { name: "Name (optional)" }).fill("Pinned probe");
    await dialog.getByRole("combobox", { name: "Project" }).selectOption("web");
    await prompt.fill("Trace the pinned workflow.");
    await prompt.press("Shift+Enter");
    await prompt.press("End");
    await prompt.press("x");
    assert.equal(await prompt.inputValue(), "Trace the pinned workflow.\nx");
    const created = page.waitForResponse(response => response.url() === baseUrl + "/agents" && response.request().method() === "POST");
    await dialog.getByRole("button", { name: "Create and run" }).click();
    const reply = await created;
    assert.equal(reply.request().postDataJSON().project_key, "web");
    assert.equal(reply.request().postDataJSON().start, true);
    assert(reply.ok());
    const { agent } = await reply.json();
    const fragment = "#agent/" + encodeURIComponent(agent.key);
    await page.waitForURL(baseUrl + "/ui" + fragment);
    const readConversation = () => context.request.get(baseUrl + "/agents/" + encodeURIComponent(agent.key) + "/conversation");
    let blocks = [];
    for (let count = 0; count < 60 && !blocks.some(block => block.kind === "run_summary"); count++) {
      const response = await readConversation();
      assert(response.ok());
      blocks = (await response.json()).conversation;
      if (!blocks.some(block => block.kind === "run_summary")) await new Promise(resolve => setTimeout(resolve, 200));
    }
    const result = blocks.find(block => block.kind === "run_summary");
    assert(result, "original must return a run_summary block");
    await page.reload();
    const summary = page.getByRole("button", { name: "Open full summary", exact: true });
    try {
      await summary.waitFor({ timeout: 5000 });
    } catch (error) {
      console.error(await page.locator("body").ariaSnapshot());
      throw error;
    }
    await summary.click();
    await page.waitForURL(url => url.hash.startsWith(fragment + "/summary/"));
    await page.getByText("Rendered semantic run summary details.", { exact: true }).waitFor();
    const href = page.url();
    await page.reload();
    await page.getByText("Rendered semantic run summary details.", { exact: true }).waitFor();
    assert.equal(page.url(), href);
    console.log(JSON.stringify({
      conversationHash: fragment, summaryHash: new URL(href).hash,
      blocks: blocks.map(({ kind, role }) => ({ kind, role })),
      resultFields: Object.keys(result), metadata: result.metadata,
      content: result.content
    }, null, 2));
  } finally {
    await context.close();
  }
};
