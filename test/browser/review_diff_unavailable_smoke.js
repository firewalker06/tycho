const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  const assertions = [], observations = {}, failures = [];
  const check = (name, actual, expected) => {
    assertions.push({ check: name, samples: 1, op: "eq", expect: expected });
    observations[name] = [actual];
    if (actual !== expected) failures.push(`${name}: expected ${expected}, got ${actual}`);
  };
  for (const [size, width] of [["compact", 390], ["desktop", 1440]]) {
    for (const theme of ["dark", "light"]) {
      for (const entry of ["direct", "in-app"]) {
        for (const missing of ["removed", "no-snapshot"]) {
          const prefix = `${size}-${theme}-${entry}-${missing}`;
          const context = await browser.newContext({ viewport: { width, height: 900 }, deviceScaleFactor: 1, reducedMotion: "reduce" });
          const page = await context.newPage(), errors = [];
          page.on("pageerror", error => errors.push(error.message));
          let releaseCatalog;
          const catalogGate = new Promise(resolve => { releaseCatalog = resolve; });
          let diffRequests = 0;
          const ref = { id: "unavailable-pr", repository: "example/fixture", number: 12, title: "Unfetched PR", snapshot: null };
          await page.route("**/agents/*/pull-requests**", async route => {
            assert.equal(route.request().method(), "GET", "Unavailable fixtures must not write to GitHub");
            const pathname = new URL(route.request().url()).pathname;
            if (pathname.endsWith("/pull-requests")) {
              await catalogGate;
              return route.fulfill({ contentType: "application/json", body: JSON.stringify({ pull_requests: missing === "removed" ? [] : [ref], catalog_revision: 1 }) });
            }
            diffRequests++;
            return route.fulfill({ contentType: "application/json", body: JSON.stringify({ diff: null }) });
          });
          const route = { type: "agentPullRequests", key: agentKey, pullRequestId: ref.id, diffFile: "large.ts", diffSnapshot: "snapshot" };
          const url = `${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/pr-diffs/${ref.id}`;
          if (entry === "direct") {
            await page.goto(`${url}?file=large.ts&snapshot=snapshot`);
            await page.getByText("Loading diff", { exact: true }).waitFor();
            check(`${prefix}:catalog-fetch-loads`, await page.getByText("Loading diff", { exact: true }).isVisible(), true);
            releaseCatalog();
          } else {
            releaseCatalog();
            await page.goto(url);
            await page.getByText(missing === "removed" ? "No pull requests" : "Diff not fetched", { exact: true }).waitFor();
            await page.evaluate(value => navigate(value), route);
          }
          await page.waitForFunction(key => state.pullRequests[key]?.loading === false, agentKey);
          await page.evaluate(async value => {
            TychoAppearance.setPreference(value);
            await document.fonts.ready;
            await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          }, theme);
          const heading = missing === "removed" ? "Pull request unavailable" : "Diff snapshot unavailable";
          if (captureDir) await page.screenshot({ path: path.join(captureDir, `${prefix}.png`) });
          check(`${prefix}:unavailable`, await page.getByText(heading, { exact: true }).count(), 1);
          check(`${prefix}:no-spinner`, await page.getByText("Loading diff", { exact: true }).count(), 0);
          check(`${prefix}:no-diff-fetch`, diffRequests, 0);
          check(`${prefix}:no-source-dom`, await page.locator(".rq-line, .rq-hunk").count(), 0);
          await page.locator("[data-rq-return]").click();
          await page.getByText(missing === "removed" ? "No pull requests" : "Diff not fetched", { exact: true }).waitFor();
          check(`${prefix}:returned-to-review`, new URL(page.url()).hash.includes("?file="), false);
          if (missing === "no-snapshot") {
            check(`${prefix}:can-fetch-on-return`, await page.getByRole("button", { name: "Fetch diff", exact: true }).isVisible(), true);
          } else {
            check(`${prefix}:can-attach-on-return`, await page.locator("[data-add-pr-diff-form]").isVisible(), true);
          }
          check(`${prefix}:page-errors`, errors.length, 0);
          await context.close();
        }
      }
      // Keep the real loading state while a saved diff request is in flight.
      const prefix = `${size}-${theme}-active-fetch`;
      const context = await browser.newContext({ viewport: { width, height: 900 }, deviceScaleFactor: 1, reducedMotion: "reduce" });
      const page = await context.newPage();
      let releaseDiff;
      const diffGate = new Promise(resolve => { releaseDiff = resolve; });
      const ref = { id: "loading-pr", repository: "example/fixture", number: 12, snapshot: { snapshot_id: "snapshot" } };
      await page.route("**/agents/*/pull-requests**", async route => {
        assert.equal(route.request().method(), "GET");
        const pathname = new URL(route.request().url()).pathname;
        if (pathname.endsWith("/pull-requests")) {
          return route.fulfill({ contentType: "application/json", body: JSON.stringify({ pull_requests: [ref], catalog_revision: 1 }) });
        }
        if (pathname.endsWith("/comments")) return route.fulfill({ contentType: "application/json", body: '{"inline":[],"discussion":[]}' });
        await diffGate;
        return route.fulfill({ contentType: "application/json", body: JSON.stringify({ diff: { snapshot_id: "snapshot", head_sha: "immutable-head", files: [{ path: "large.ts", hunks: [{ header: "@@ -1 +1 @@", lines: [{ kind: "added", new_number: 1, content: "const value = true;" }] }] }] } }) });
      });
      await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/pr-diffs/loading-pr?file=large.ts&snapshot=snapshot`);
      await page.waitForFunction(key => isPullRequestDiffFetching(key, "loading-pr"), agentKey);
      await page.evaluate(value => TychoAppearance.setPreference(value), theme);
      check(`${prefix}:loading-visible`, await page.getByText("Loading diff", { exact: true }).isVisible(), true);
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `${prefix}.png`) });
      releaseDiff();
      await page.locator("[data-rq-full-diff]").waitFor();
      check(`${prefix}:resolved`, await page.locator(".rq-line").count(), 1);
      check(`${prefix}:same-revision`, await page.locator(".rq-revision").innerText(), "Revision immutable-head");
      await context.close();
    }
  }
  if (captureDir) {
    fs.writeFileSync(path.join(captureDir, "unavailable-assertions.json"), JSON.stringify(assertions, null, 2));
    fs.writeFileSync(path.join(captureDir, "unavailable-observations.json"), JSON.stringify(observations, null, 2));
    fs.writeFileSync(path.join(captureDir, "unavailable-environment.json"), JSON.stringify({ browser: browser.version(), widths: [390, 1440], height: 900, deviceScaleFactor: 1, themes: ["dark", "light"], entries: ["direct", "in-app"], repeats: 1 }, null, 2));
  }
  assert.deepEqual(failures, [], failures.join("\n"));
  console.log(`Review unavailable links: ${assertions.length} checks passed`);
};
