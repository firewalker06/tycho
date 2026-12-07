const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  const assertions = [], observations = {};
  const check = (name, actual, expected) => {
    assertions.push({ check: name, samples: 1, op: "eq", expect: expected });
    observations[name] = [actual];
    assert.equal(actual, expected, name);
  };
  for (const [size, width] of [["compact", 390], ["split", 1000], ["desktop", 1440], ["wide", 2400]]) {
    const context = await browser.newContext({ viewport: { width, height: 1000 }, deviceScaleFactor: 1, reducedMotion: "reduce" });
    const page = await context.newPage(), errors = [], posts = [];
    page.on("pageerror", error => errors.push(error.message));
    const ref = { id: "large-pr", repository: "example/fixture", number: 12, title: "Large diff fixture",
      url: "https://github.com/example/fixture/pull/12", snapshot: { snapshot_id: "large-snapshot", fresh: true } };
    const file = (count, name) => ({ path: name, status: "modified", additions: count - 2, deletions: 1,
      hunks: [0, 150].map((start, hi) => ({ header: `@@ -${start + 1},150 +${start + 11},150 @@`, lines: [
        ...Array.from({ length: hi ? count - 150 : 150 }, (_, i) => ({
          kind: start + i === 0 ? "context" : start + i === 1 ? "removed" : "added",
          old_number: start + i < 2 ? start + i + 1 : null,
          new_number: start + i === 1 ? null : start + i + 11,
          content: `const value${start + i} = "fixture";` + " ".repeat(160) + "end",
        })), { kind: "meta", content: "\\ No newline at end of file" },
      ] })) });
    const files = [file(300, "inline.js"), file(301, "large.ts")];
    const diff = { ...ref, snapshot_id: "large-snapshot", head_sha: "immutable-head", base_sha: "immutable-base", files };
    const inline = [{ id: 91, path: "large.ts", line: 11, side: "RIGHT", body: "Existing thread", user: { login: "Reviewer" } }];
    await page.route("**/agents/*/pull-requests**", async route => {
      const pathname = new URL(route.request().url()).pathname;
      if (route.request().method() === "POST") {
        assert.ok(pathname.endsWith("/comments"), "Only fixture comments may be posted");
        const payload = route.request().postDataJSON();
        posts.push(payload);
        const comment = { id: 1001, path: payload.path, line: 13, side: "RIGHT", body: payload.body };
        inline.push(comment);
        return route.fulfill({ contentType: "application/json", body: JSON.stringify({ comment }) });
      }
      const body = pathname.endsWith("/comments") ? { inline, discussion: [] } :
        pathname.endsWith("/pull-requests") ? { pull_requests: [ref], catalog_revision: 1 } : { diff };
      return route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
    });
    const url = `${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/pr-diffs/large-pr`;
    for (const theme of ["dark", "light"]) {
      const prefix = `${size}:${theme}`;
      await page.goto(url);
      await page.reload();
      await page.locator(".rq-line").first().waitFor();
      await page.evaluate(value => TychoAppearance.setPreference(value), theme);
      const action = name => page.locator(`.rq [data-rq="${name}"]`);
      check(`${prefix}:300-inline-rows`, await page.locator('.rq-line:not(.meta)').count(), 300);
      check(`${prefix}:300-no-prompt`, await action("full-diff").count(), 0);
      const style = await page.locator('[data-rq="line"]').first().evaluate(el => ({
        border: getComputedStyle(el).borderWidth, shadow: getComputedStyle(el).boxShadow,
        gutter: getComputedStyle(el.parentElement).borderRightWidth,
      }));
      check(`${prefix}:number-border`, style.border, "0px");
      check(`${prefix}:number-shadow`, style.shadow, "none");
      check(`${prefix}:gutter-border`, style.gutter, "0px");
      await action("line").first().focus();
      const focus = await action("line").first().evaluate(el => getComputedStyle(el).outlineWidth);
      check(`${prefix}:focus-width`, focus, "2px");
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `${size}-${theme}-300.png`) });
      await page.evaluate(() => {
        window.largeWork = { syntax: 0, language: 0, rows: 0 };
        const syntax = reviewSyntax, language = ensureCodeHighlighterLoaded, rows = reviewLines;
        reviewSyntax = (...args) => { largeWork.syntax++; return syntax(...args); };
        ensureCodeHighlighterLoaded = (...args) => { largeWork.language++; return language(...args); };
        reviewLines = (...args) => { largeWork.rows++; return rows(...args); };
      });
      // Mark the small file reviewed; advancement must defer the next file.
      await action("review").click();
      await action("full-diff").waitFor();
      check(`${prefix}:301-no-inline-rows`, await page.locator(".rq-line, .rq-hunk, .rq-code").count(), 0);
      const work = await page.evaluate(() => largeWork);
      for (const [name, value] of Object.entries(work)) check(`${prefix}:301-inline-${name}-calls`, value, 0);
      await page.locator(".rq-deferred").evaluate(el => el.scrollIntoView({ block: "center" }));
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `${size}-${theme}-301-deferred.png`) });
      await action("reply").first().click();
      await page.locator("[data-rq-body]").fill("Keep this draft");
      await page.locator(".pr-diff-management").first().locator("summary").click();
      await page.locator('[data-add-pr-diff-form] input').fill("https://github.com/example/fixture/pull/13");
      await action("full-diff").click();
      await page.locator("[data-rq-full-diff]").waitFor();
      check(`${prefix}:dedicated-route`, /file=large.ts&snapshot=large-snapshot/.test(page.url()), true);
      check(`${prefix}:301-full-rows`, await page.locator('.rq-line:not(.meta)').count(), 301);
      check(`${prefix}:same-revision`, await page.locator(".rq-revision").innerText(), "Revision immutable-head");
      check(`${prefix}:draft-survives-open`, await page.locator("[data-rq-body]").inputValue(), "Keep this draft");
      await page.locator("[data-rq-body]").fill("Edited in full diff");
      await action("cancel").click();
      await page.locator('[data-rq="line"][data-line="0:1"]').click();
      check(`${prefix}:old-coordinate`, await page.locator(".rq-selection").innerText(), "Old line 2");
      await page.locator('[data-rq="line"][data-line="0:2"]').click();
      await action("code-ref").click();
      check(`${prefix}:code-reference`, await page.locator('[data-rq-notice="code"]').innerText(), "Code reference added to the Tycho draft.");
      await action("inline").click();
      await page.locator("[data-rq-body]").fill("Fixture comment");
      const previousPosts = posts.length;
      await action("post").click();
      await page.locator("[data-rq-body]").waitFor({ state: "detached" });
      check(`${prefix}:one-explicit-post`, posts.length, previousPosts + 1);
      check(`${prefix}:comment-revision`, posts.at(-1).snapshot_id, "large-snapshot");
      check(`${prefix}:comment-file`, posts.at(-1).path, "large.ts");
      check(`${prefix}:comment-line-index`, posts.at(-1).line_index, 2);
      await action("thread-ref").first().click();
      check(`${prefix}:thread-reference`, await page.locator('[data-rq-notice="inline:91"]').innerText(), "Reference added to the Tycho draft.");
      const scroll = await page.locator(".rq-code").evaluate(async el => {
        el.scrollIntoView({ block: "center" });
        el.scrollLeft = el.scrollWidth;
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        const gutter = el.querySelector(".rq-gutter").getBoundingClientRect(), box = el.getBoundingClientRect();
        return { moved: el.scrollLeft > 0, pinned: Math.abs(gutter.left - box.left - el.clientLeft) < 1 };
      });
      check(`${prefix}:horizontal-scroll`, scroll.moved, true);
      check(`${prefix}:sticky-gutter`, scroll.pinned, true);
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `${size}-${theme}-301-full.png`) });
      await action("reply").first().click();
      await page.locator("[data-rq-body]").fill("Draft from full page");
      await page.locator("[data-rq-return]").click();
      await action("full-diff").waitFor();
      check(`${prefix}:same-file-on-return`, await page.locator(".rq-file-heading").innerText().then(t => t.includes("large.ts")), true);
      check(`${prefix}:progress-on-return`, await page.locator(".rq-progress").innerText(), "1/2 files reviewed");
      check(`${prefix}:management-open-on-return`, await page.locator(".pr-diff-management").first().evaluate(el => el.open), true);
      check(`${prefix}:management-input-on-return`, await page.locator('[data-add-pr-diff-form] input').inputValue(), "https://github.com/example/fixture/pull/13");
      check(`${prefix}:draft-on-return`, await page.locator("[data-rq-body]").inputValue(), "Draft from full page");
      check(`${prefix}:return-scroll`, await page.evaluate(() => {
        const saved = reviewQueues.get(pullRequestDiffKey(parseRoute().key, "large-pr")).fullDiffReturn.view;
        return [...document.querySelectorAll(".side-conversation-body[data-state-key]")].every(el => {
          const expected = saved.scrollContainers[el.dataset.stateKey];
          return !expected || Math.abs(el.scrollTop - expected.top) <= 1;
        });
      }), true);
      check(`${prefix}:no-large-dom-on-return`, await page.locator(".rq-line, .rq-hunk").count(), 0);
      await action("full-diff").click();
      await page.locator("[data-rq-full-diff]").waitFor();
      await page.goBack();
      await action("full-diff").waitFor();
      check(`${prefix}:browser-back-no-large-dom`, await page.locator(".rq-line, .rq-hunk").count(), 0);
      // A copied route must never silently show another revision.
      await page.goto(`${url}?file=large.ts&snapshot=unavailable`);
      await page.getByText("Diff revision unavailable", { exact: true }).waitFor();
      check(`${prefix}:wrong-revision-no-rows`, await page.locator(".rq-line").count(), 0);
    }
    check(`${size}:page-errors`, errors.length, 0);
    await context.close();
  }
  if (captureDir) {
    fs.writeFileSync(path.join(captureDir, "large-assertions.json"), JSON.stringify(assertions, null, 2));
    fs.writeFileSync(path.join(captureDir, "large-observations.json"), JSON.stringify(observations, null, 2));
    fs.writeFileSync(path.join(captureDir, "large-environment.json"), JSON.stringify({ browser: browser.version(), deviceScaleFactor: 1, viewports: [390, 1000, 1440, 2400], height: 1000, themes: ["dark", "light"], fixture: "300/301 source rows across two hunks plus two meta rows", repeats: 1 }, null, 2));
  }
  console.log(`Review large diff: ${assertions.length} checks passed`);
};
