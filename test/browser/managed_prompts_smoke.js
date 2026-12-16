const assert = require("node:assert/strict");

const KEYS = [
  "agent_context", "run_output", "tycho_skill", "first_run_title", "later_run_title", "resume",
  "attachment_guidance", "project_context", "schedule", "queue_work", "delegated_reports", "context_handoff",
  "context_handoff_rejected", "handoff_active_state", "handoff_archived_state", "handoff_active_instruction",
  "handoff_archived_instruction", "sleep_recovery", "validation_retry", "structured_output", "response_style",
];

module.exports = async function managedPromptsSmoke({ page, baseUrl, captureDir }) {
  const saved = "Browser run output keeps 80% capacity. Agent %{agent_key}.";
  for (const viewport of [{ width: 1440, height: 900 }, { width: 390, height: 844 }]) {
    await page.setViewportSize(viewport);
    await page.goto(`${baseUrl}/ui#settings`, { waitUntil: "networkidle" });
    const details = page.locator("#managed-prompt-settings");
    await details.waitFor({ state: "visible" });
    if (await details.getAttribute("open") === null) await details.locator(":scope > summary").click();
    const form = page.locator("#managed-prompt-settings-form");
    await form.waitFor({ state: "visible" });
    assert.equal(await form.locator("textarea").count(), KEYS.length, "all managed prompt editors appear once");
    for (const key of KEYS) assert.equal(await form.locator(`textarea[name="${key}"]`).count(), 1, `${key} editor appears once`);
    for (const label of ["Every managed run", "Schedule-owned agent setup", "Queued work delivery", "Child report arrival", "Output correction retry"]) {
      assert(await form.getByText(label, { exact: true }).isVisible(), `${label} is visible`);
    }
    const activeCondition = "Condition: handoff keeps the source active (archive_source false).";
    const archiveCondition = "Condition: handoff is set to archive the source after replacement starts.";
    assert.equal(await form.getByText(activeCondition, { exact: true }).count(), 2, "active policy labels two fields");
    assert.equal(await form.getByText(archiveCondition, { exact: true }).count(), 2, "archive policy labels two fields");
    for (const key of ["handoff_active_state", "handoff_active_instruction"]) {
      const field = form.locator(`label.ui-field:has(textarea[name="${key}"])`);
      assert.equal(await field.getByText(activeCondition, { exact: true }).count(), 1, `${key} has the active-source policy`);
    }
    for (const key of ["handoff_archived_state", "handoff_archived_instruction"]) {
      const field = form.locator(`label.ui-field:has(textarea[name="${key}"])`);
      assert.equal(await field.getByText(archiveCondition, { exact: true }).count(), 1, `${key} has the archive-source policy`);
    }
    assert(await form.getByText(/result schema exists and retries are enabled/).isVisible());
    assert(await form.getByText(/Codex, Claude, OpenCode, Pi, Antigravity, and DSH/).isVisible());

    if (viewport.width === 1440) {
      await form.locator('textarea[name="run_output"]').fill(saved);
      const response = page.waitForResponse((candidate) => candidate.url().includes("/settings/managed-prompts") && candidate.request().method() === "PATCH");
      await form.getByRole("button", { name: "Save Tycho prompts", exact: true }).click();
      assert.equal((await response).status(), 200, "managed prompt settings save");
      await page.reload({ waitUntil: "networkidle" });
      await details.waitFor({ state: "visible" });
      if (await details.getAttribute("open") === null) await details.locator(":scope > summary").click();
      assert.equal(await page.locator('textarea[name="run_output"]').inputValue(), saved, "saved prompt reloads from the server");
    } else {
      assert.equal(await form.locator('textarea[name="run_output"]').inputValue(), saved, "desktop-saved prompt remains visible on mobile reload");
    }
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true, "settings editor does not overflow");
    await form.locator('textarea[name="run_output"]').scrollIntoViewIfNeeded();
    if (captureDir) await page.screenshot({ path: `${captureDir}/managed-prompts-${viewport.width}.png`, fullPage: true });
  }
};
