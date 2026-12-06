const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

async function checkCatalogManagement(browser, baseUrl, agentKey) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  try {
    const getCatalog = async () => {
      const response = await page.request.get(`${baseUrl}/agents/${encodeURIComponent(agentKey)}/pull-requests`);
      assert.ok(response.ok(), `Catalog response: ${response.status()}`);
      return response.json();
    };
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}`);
    const initial = await getCatalog();
    assert.deepEqual(initial.pull_requests, [], "The fixture must start with an empty server catalog");

    await page.locator("#header-more-button").click();
    const review = page.locator(`[data-open-agent-pr-diffs="${agentKey}"]`);
    await review.waitFor();
    assert.match(await review.innerText(), /Review\s+No pull requests · Attach one/);
    await review.click();

    const shell = page.locator(".agent-pr-diff-shell");
    const empty = shell.locator(".empty-state").filter({ hasText: "No pull requests" });
    const url = "https://github.com/example/web/pull/123";
    await empty.waitFor();
    const attach = shell.locator("[data-add-pr-diff-form]");
    await attach.locator('input[name="url"]').fill(url);
    await attach.getByRole("button", { name: "Attach" }).click();
    const remove = shell.locator("[data-remove-pr-diff]");
    await remove.waitFor({ state: "attached" });
    if (!await remove.isVisible()) {
      await shell.locator("summary").filter({ hasText: "PR details" }).click();
    }
    assert.equal(await shell.getByRole("link", { name: "Open pull request" }).getAttribute("href"), url);
    assert.deepEqual((await getCatalog()).pull_requests.map(item => item.url), [url]);

    await remove.click();
    await page.locator("[data-confirmation-accept]").click();
    await empty.waitFor();
    const final = await getCatalog();
    assert.deepEqual(final.pull_requests, [], "Removal must persist in the server catalog");
    assert.ok(final.catalog_revision >= initial.catalog_revision + 2, "Attach and remove must advance the catalog");
  } finally {
    await page.close();
  }
}

module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  await checkCatalogManagement(browser, baseUrl, agentKey);
  console.log("Review catalog: empty, attach, and remove passed");
  const evidence = [], assertions = [], observations = {};
  const check = (name, value, op, expect) => {
    observations[name] = [value];
    assertions.push({ check: name, samples: 1, op, expect });
    assert.ok(op === "le" ? value <= expect : value === expect, `${name}: ${value}`);
  };
  for (const [name, viewport] of Object.entries({
    mobile: { width: 390, height: 844 }, desktop: { width: 1440, height: 900 },
    narrowSplit: { width: 1000, height: 900 }, wide: { width: 2400, height: 1100 },
  })) {
    const context = await browser.newContext({ viewport, deviceScaleFactor: 1, hasTouch: name === "mobile", reducedMotion: "reduce" });
    const page = await context.newPage(), errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const ref = { id: "fixture-pr", repository: "example/fixture", number: 12, title: "Review layout fixture",
      url: "https://github.com/example/fixture/pull/12", snapshot: { snapshot_id: "fixture-snapshot", fresh: true } };
    const files = ["first.rb", "second.js", "third.rb"].map(file => ({ path: file, status: "modified", additions: 1, deletions: 1,
      hunks: [{ header: "@@ -41,3 +41,3 @@", lines: [
        { kind: "context", old_number: 41, new_number: 41, content: "class Fixture" },
        { kind: "removed", old_number: 42, content: "  old_value" },
        { kind: "added", new_number: 42, content: "  new_value" + " ".repeat(140) + "long source" },
      ] }] }));
    const diff = { ...ref, snapshot_id: "fixture-snapshot", head_sha: "fixture-head", base_sha: "fixture-base", files };
    let inline = [{ id: 91, path: files[0].path, line: 41, side: "RIGHT", user: { login: "Reviewer" }, body: "Review this source" }];
    await page.route("**/agents/*/pull-requests**", async route => {
      assert.equal(route.request().method(), "GET", "layout fixture must not post to GitHub");
      const pathname = new URL(route.request().url()).pathname;
      const body = pathname.endsWith("/comments") ? { inline, discussion: [] } :
        pathname.endsWith("/pull-requests") ? { pull_requests: [ref], catalog_revision: 1 } : { diff };
      await route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
    });
    const url = `${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/pr-diffs/fixture-pr`;
    await page.goto(url);
    await page.locator(".rq-thread").first().waitFor();
    check(`${name}:no-old-accessible-name`, await page.locator('[aria-label*="Review Queue"]').count(), "eq", 0);
    const row = { name, viewport, browser: browser.version(), themes: [] };
    for (const theme of ["dark", "light"]) {
      await page.evaluate(value => TychoAppearance.setPreference(value), theme);
      const geometry = await page.evaluate(() => {
        const rect = selector => document.querySelector(selector).getBoundingClientRect();
        const heading = document.querySelector(".rq-file-heading");
        return {
          reviewName: document.querySelector(".rq").getAttribute("aria-label"),
          paneName: document.querySelector(".side-conversation-pull-requests").getAttribute("aria-label"),
          buttonName: document.querySelector('[data-side-conversation="pull-requests"]').textContent.trim(),
          closed: [...document.querySelectorAll(".pr-diff-management")].every(e => !e.open),
          headingFirst: Boolean(heading.compareDocumentPosition(document.querySelector(".rq-view-actions")) & Node.DOCUMENT_POSITION_FOLLOWING),
          step: document.querySelector(".rq-step").textContent,
          distinct: getComputedStyle(document.querySelector('[data-rq="inline"]')).color !== getComputedStyle(document.querySelector('[data-rq="code-ref"]')).color,
          rowHeight: rect(".rq-line").height, gutter: rect(".rq-gutter").width,
          codeTop: rect(".rq-code").top, dockTop: rect("[data-agent-dock]").top,
          queueWidth: rect(".rq").width,
        };
      });
      const prefix = `${name}:${theme}`;
      check(`${prefix}:review-accessible-name`, geometry.reviewName, "eq", "Review");
      check(`${prefix}:pane-accessible-name`, geometry.paneName, "eq", "Review");
      check(`${prefix}:review-button-name`, geometry.buttonName, "eq", "Review");
      check(`${prefix}:closed-management`, geometry.closed, "eq", true);
      check(`${prefix}:heading-order`, geometry.headingFirst, "eq", true);
      check(`${prefix}:step`, geometry.step, "eq", "01");
      check(`${prefix}:destination-distinct`, geometry.distinct, "eq", true);
      check(`${prefix}:gutter-px`, geometry.gutter, "le", 84);
      check(`${prefix}:row-px`, geometry.rowHeight, "le", name === "mobile" ? 44 : 34);
      check(`${prefix}:visible-source`, geometry.codeTop + geometry.rowHeight <= geometry.dockTop, "eq", true);
      await page.locator(".rq-code").evaluate(e => { e.scrollLeft = 500; });
      const pinned = await page.evaluate(() => Math.abs(document.querySelector(".rq-gutter").getBoundingClientRect().left - document.querySelector(".rq-code").getBoundingClientRect().left));
      check(`${prefix}:pinned-gutter-px`, pinned, "le", 2);
      await page.locator(".rq-code").evaluate(e => { e.scrollLeft = 0; });
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `${name}-${theme}-initial.png`) });
      row.themes.push({ theme, ...geometry, pinned });
    }
    // Disclosure state and unfinished management input must survive a refresh.
    await page.locator(".pr-diff-management").first().locator("summary").click();
    await page.locator('[data-add-pr-diff-form] input').fill("https://github.com/example/fixture/pull/13");
    await page.evaluate(async () => { await refresh({ force: true }); });
    check(`${name}:management-stays-open`, await page.locator(".pr-diff-management").first().evaluate(e => e.open), "eq", true);
    check(`${name}:management-draft`, await page.locator('[data-add-pr-diff-form] input').inputValue(), "eq", "https://github.com/example/fixture/pull/13");
    files[0].path = "lib/" + "x".repeat(220) + ".rb";
    inline = Array.from({ length: 8 }, (_, i) => ({ id: 91 + i, path: files[0].path, line: 41, side: "RIGHT",
      user: { login: "author".repeat(50) }, created_at: "metadata".repeat(50), body: "Long body ".repeat(60) }));
    await page.reload();
    await page.locator(".rq-thread").first().waitFor();
    row.crowded = await page.evaluate(() => {
      const panel = document.querySelector(".side-conversation-body") || document.querySelector(".pr-diff-detail");
      return { panelOverflow: panel.scrollWidth - panel.clientWidth, pageOverflow: document.documentElement.scrollWidth - innerWidth,
        threadOverflow: Math.max(...[...document.querySelectorAll(".rq-thread")].map(e => e.scrollWidth - e.clientWidth)) };
    });
    for (const [metric, value] of Object.entries(row.crowded)) check(`${name}:${metric}-px`, value, "le", 1);
    await page.locator(".rq-thread").first().evaluate(e => e.scrollIntoView({ block: "start" }));
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `${name}-crowded.png`) });
    check(`${name}:page-errors`, errors.length, "eq", 0);
    evidence.push(row);
    await context.close();
  }
  if (captureDir) {
    for (const [file, data] of Object.entries({ "results.json": evidence, "assertions.json": assertions, "observations.json": observations })) {
      fs.writeFileSync(path.join(captureDir, file), JSON.stringify(data, null, 2));
    }
  }
  console.log(`Review layout: ${assertions.length} checks passed`);
};
