const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  // PR 430 at f6c3b9f37b4e6e0e6a4a92e1c6b89fa09d0def7f has the reported line 70.
  // Keep that original patch as the independent source of row coordinates.
  const patch = fs.readFileSync(path.join(__dirname, "../fixtures/review/pr_430.diff"), "utf8");
  const hunks = [];
  let old, next;
  for (const text of patch.split("\n")) {
    const header = text.match(/^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/);
    if (header) {
      old = Number(header[1]); next = Number(header[2]);
      hunks.push({ header: text, lines: [] });
    } else if (hunks.length && /^[ +\-]/.test(text)) {
      const kind = text[0] === "+" ? "added" : text[0] === "-" ? "removed" : "context";
      hunks.at(-1).lines.push({ kind, content: text.slice(1),
        old_number: kind === "added" ? null : old++, new_number: kind === "removed" ? null : next++ });
    }
  }
  const file = { path: "lib/hq/domain/context_pressure.rb", status: "modified", hunks };
  const ref = { id: "alignment-pr", repository: "example/fixture", number: 430,
    title: "PR 430 alignment fixture", url: "https://github.com/example/fixture/pull/430",
    snapshot: { snapshot_id: "alignment-snapshot", fresh: true } };
  const longSource = '\t  paths = Dir.glob("' + "long-path/".repeat(70) + '#{session_id}.jsonl", base: root)  ';
  const supplemental = { path: "supplemental.rb", status: "modified", hunks: [{ header: "@@ -1,1 +1,2 @@", lines: [
    { kind: "removed", old_number: 1, new_number: null, content: "  old_path  " },
    { kind: "added", old_number: null, new_number: 1, content: longSource },
    { kind: "added", old_number: null, new_number: 2, content: "" },
  ] }] };
  const diff = { ...ref, snapshot_id: "alignment-snapshot", files: [file, supplemental] };
  const expected = hunks.flatMap((h, hi) => h.lines.map((line, li) => ({ ...line, id: `${hi}:${li}` })));
  const target = expected.find(l => l.content.includes('paths = Dir.glob('));
  assert.equal(target.new_number, 70, "Reported PR 430 line");
  assert.ok(target && target.content.includes('#{session_id}'));
  assert.ok(expected.some(l => l.content === ""), "Intentional blank lines in the PR patch");
  const baseline = process.env.TYCHO_REVIEW_ALIGNMENT_BASELINE === "1";
  const evidence = [];
  for (const width of [390, 1000, 2400]) {
    const context = await browser.newContext({ viewport: { width, height: 1000 }, deviceScaleFactor: 1, reducedMotion: "reduce" });
    const page = await context.newPage(), posts = [], errors = [];
    page.on("pageerror", error => errors.push(error.message));
    await page.route("**/agents/*/pull-requests**", route => {
      const pathname = new URL(route.request().url()).pathname;
      if (route.request().method() === "POST") {
        assert.ok(pathname.endsWith("/comments"));
        posts.push(route.request().postDataJSON());
        return route.fulfill({ contentType: "application/json", body: JSON.stringify({ comment: { id: 1001, body: "Fixture only" } }) });
      }
      const body = pathname.endsWith("/comments") ? { inline: [], discussion: [] } :
        pathname.endsWith("/pull-requests") ? { pull_requests: [ref], catalog_revision: 1 } : { diff };
      return route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
    });
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/pr-diffs/alignment-pr`);
    await page.locator(".rq-line").first().waitFor();
    await page.waitForFunction(() => codeHighlighterReady("ruby"));
    await page.waitForFunction(() => document.querySelector(".rq-source-text .token.interpolation"));
    const action = name => page.locator(`.rq [data-rq="${name}"]`);
    for (const theme of ["dark", "light"]) {
      await page.evaluate(value => TychoAppearance.setPreference(value), theme);
      const rendered = await page.locator(".rq-line").evaluateAll(rows => rows.map(row => ({
        content: row.querySelector(".rq-source-text").textContent,
        old: row.querySelector(".rq-number-old").textContent,
        next: row.querySelector(".rq-number-new").textContent,
        sign: row.querySelector(".rq-change-sign").textContent,
        id: row.querySelector('[data-rq="line"]').dataset.line,
      })));
      assert.deepEqual(rendered, expected.map(l => ({ content: l.content, old: String(l.old_number ?? ""),
        next: String(l.new_number ?? ""), sign: l.kind === "added" ? "+ " : l.kind === "removed" ? "- " : "  ", id: l.id })));
      const measurements = [];
      const row = page.locator(`.rq-line:has([data-line="${target.id}"])`);
      await row.scrollIntoViewIfNeeded();
      for (const fraction of [0, 0.5, 1]) {
        await page.locator(".rq-code").evaluate(async (el, fraction) => {
          el.scrollLeft = fraction * (el.scrollWidth - el.clientWidth);
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        }, fraction);
        const geometry = await page.locator(".rq-code").evaluate(el => {
          const rows = [...el.querySelectorAll(".rq-line")];
          const heights = rows.map(r => r.getBoundingClientRect().height);
          const spans = rows.flatMap(r => [...r.querySelectorAll(".rq-source-text .token.content")]);
          return { maxHeight: Math.max(...heights), minHeight: Math.min(...heights), scroll: el.scrollLeft,
            tokens: spans.map(s => ({ display: getComputedStyle(s).display, padding: getComputedStyle(s).padding })),
            aligned: rows.every(r => {
              const n = r.querySelector(".rq-gutter").getBoundingClientRect();
              const code = r.querySelector("code").getBoundingClientRect();
              const source = r.querySelector(".rq-source-text");
              const range = document.createRange();
              range.selectNodeContents(source);
              const fragments = [...range.getClientRects()].filter(rect => rect.width > 0);
              return Math.abs((n.top + n.bottom - code.top - code.bottom) / 2) <= 1 &&
                fragments.every(rect => rect.top >= code.top - 1 && rect.bottom <= code.bottom + 1);
            }),
            pinned: Math.abs(rows[0].querySelector(".rq-gutter").getBoundingClientRect().left - el.getBoundingClientRect().left - el.clientLeft) < 1 };
        });
        if (baseline) assert.ok(geometry.maxHeight > geometry.minHeight * 2, "Baseline must reproduce split source rows");
        else {
          assert.ok(geometry.maxHeight - geometry.minHeight <= 1, JSON.stringify(geometry));
          assert.ok(geometry.aligned && geometry.pinned, JSON.stringify(geometry));
          assert.ok(geometry.tokens.length && geometry.tokens.every(t => t.display === "inline" && t.padding === "0px"));
        }
        measurements.push({ fraction, ...geometry });
        if (captureDir) await page.screenshot({ path: path.join(captureDir, `${baseline ? "before" : "after"}-${width}-${theme}-${fraction}.png`) });
      }
      if (captureDir) fs.writeFileSync(path.join(captureDir, `${baseline ? "before" : "after"}-${width}-${theme}.html`), await page.locator(".rq").evaluate(el => el.outerHTML));
      for (const selected of [target, expected.find(l => l.kind === "removed"), expected.find(l => l.kind === "context")]) {
        await page.locator(`[data-rq="line"][data-line="${selected.id}"]`).click();
        assert.equal(await page.locator(".rq-selection").innerText(), [selected.old_number != null ? `Old line ${selected.old_number}` : "", selected.new_number != null ? `New line ${selected.new_number}` : ""].filter(Boolean).join(" · "));
        await action("code-ref").click();
        const reference = await page.evaluate(({ key, id }) => pendingPullRequestContextsFor(key).flatMap(c => c.lines).find(l => `${l.hunk_index}:${l.line_index}` === id), { key: agentKey, id: selected.id });
        assert.deepEqual({ ...reference, id: selected.id, path: undefined, hunk_index: undefined, line_index: undefined, side: undefined },
          { ...selected, path: undefined, hunk_index: undefined, line_index: undefined, side: undefined });
        await action("inline").click();
        await page.locator("[data-rq-body]").fill("Fixture only");
        await action("post").click();
        await page.locator("[data-rq-body]").waitFor({ state: "detached" });
        const [hi, li] = selected.id.split(":").map(Number);
        assert.equal(posts.at(-1).hunk_index, hi);
        assert.equal(posts.at(-1).line_index, li);
        assert.equal(posts.at(-1).snapshot_id, diff.snapshot_id);
        assert.equal(posts.at(-1).path, file.path);
      }
      await action("next").click();
      await page.waitForFunction(() => document.querySelector(".rq-source-text .token.interpolation"));
      assert.deepEqual(await page.locator(".rq-source-text").allTextContents(), ["  old_path  ", longSource, ""]);
      const supplementalScroll = [];
      for (const fraction of [0, 0.5, 1]) {
        const result = await page.locator(".rq-code").evaluate(async (el, fraction) => {
          const max = el.scrollWidth - el.clientWidth;
          el.scrollLeft = max * fraction;
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
          const rows = [...el.querySelectorAll(".rq-line")];
          return { max, left: el.scrollLeft, heights: rows.map(r => r.getBoundingClientRect().height),
            pinned: rows.every(r => Math.abs(r.querySelector(".rq-gutter").getBoundingClientRect().left - el.getBoundingClientRect().left - el.clientLeft) < 1) };
        }, fraction);
        assert.ok(result.max > 100 && result.pinned, JSON.stringify(result));
        assert.ok(Math.abs(result.left - result.max * fraction) <= 1);
        if (!baseline) assert.ok(result.heights.every(h => h === 24), JSON.stringify(result));
        supplementalScroll.push(result);
        if (captureDir) await page.locator(".rq-code").screenshot({ path: path.join(captureDir, `${baseline ? "before" : "after"}-${width}-${theme}-long-${fraction}.png`) });
      }
      if (captureDir) fs.writeFileSync(path.join(captureDir, `${baseline ? "before" : "after"}-${width}-${theme}-long.html`), await page.locator(".rq").evaluate(el => el.outerHTML));
      await action("previous").click();
      evidence.push({ width, theme, baseline, browser: browser.version(), rows: rendered.length, target, measurements, supplementalScroll });
    }
    assert.deepEqual(errors, []);
    await context.close();
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, baseline ? "before.json" : "after.json"), JSON.stringify(evidence, null, 2));
};
