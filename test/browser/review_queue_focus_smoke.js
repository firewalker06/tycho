const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

// B1 plan: same isolated PR route at five audit sizes, fresh dark contexts,
// DPR 1 (zoom model 2), reduced motion. Two trials per Cancel/Escape flow.
// Exact expected action, enabled/visible focus, and panel clearance >= -1 CSS px.
module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  const results = [], failures = [];
  for (const [device, viewport] of Object.entries({
    mobile: { width: 390, height: 844 }, desktop: { width: 1440, height: 900 },
    wide: { width: 2400, height: 1100 }, narrowSplit: { width: 1000, height: 900 },
    zoomModel: { width: 720, height: 450 },
  })) {
    const context = await browser.newContext({ viewport, deviceScaleFactor: device === "zoomModel" ? 2 : 1, hasTouch: device === "mobile", reducedMotion: "reduce" });
    const page = await context.newPage(), errors = [], writes = [];
    page.on("pageerror", error => errors.push(error.message));
    const files = ["focus-first.rb", "focus-second.js"].map(name => ({ path: name, hunks: [{ header: "@@ -4 +4 @@", lines: [{ kind: "context", content: "fixture", old_number: 4, new_number: 4 }] }] }));
    const ref = { id: "focus-pr", repository: "example/fixture", number: 12, title: "Focus fixture", url: "https://github.com/example/fixture/pull/12", snapshot: { snapshot_id: "focus-snapshot", fresh: true } };
    const inline = [{ id: 91, path: files[0].path, line: 4, side: "RIGHT", user: { login: "fixture-reviewer" }, body: "Focus root" }];
    const diff = { ...ref, snapshot_id: "focus-snapshot", files, head_sha: "fixture-head", base_sha: "fixture-base" };
    await page.route("**/agents/*/pull-requests**", async route => {
      const req = route.request(), pathname = new URL(req.url()).pathname;
      const send = body => route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
      if (pathname.endsWith("/comments")) {
        if (req.method() === "POST") {
          const body = req.postDataJSON(); writes.push(body);
          return send({ comment: { id: 1000 + writes.length, body: body.body, path: body.path, in_reply_to_id: body.reply_to || undefined } });
        }
        return send({ inline, discussion: [] });
      }
      if (pathname.endsWith("/pull-requests")) return send({ pull_requests: [ref], catalog_revision: 1 });
      return send({ diff });
    });
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/pr-diffs/focus-pr`);
    await page.getByText("Focus root", { exact: true }).waitFor();
    await page.evaluate(() => TychoAppearance.setPreference("dark"));
    const rq = page.locator(".rq"), action = name => rq.locator(`[data-rq="${name}"]`);
    const changeFile = async index => {
      if (await rq.locator("[data-rq-select]").isVisible()) await rq.locator("[data-rq-select]").selectOption(String(index));
      else await action("file").nth(index).click();
    };
    const cases = [];
    const record = async (name, expected) => {
      const focus = await page.evaluate(() => {
        const el = document.activeElement, rect = el.getBoundingClientRect();
        const pane = el.closest(".side-conversation-pane")?.getBoundingClientRect();
        return { tag: el.tagName, action: el.dataset.rq || null, id: el.dataset.id || null,
          visible: Boolean(el.getClientRects().length) && getComputedStyle(el).visibility !== "hidden",
          enabled: !el.matches(":disabled"), top: rect.top, bottom: rect.bottom, paneTop: pane?.top, paneBottom: pane?.bottom };
      });
      cases.push({ name, expected, focus });
      if (focus.action !== expected || !focus.visible || !focus.enabled || !Number.isFinite(focus.paneTop) ||
          focus.top < focus.paneTop - 1 || focus.bottom > focus.paneBottom + 1) failures.push({ device, name, expected, focus });
    };
    const dismiss = async method => {
      if (method === "escape") await rq.locator("[data-rq-body]").press("Escape");
      else { await action("cancel").focus(); await page.keyboard.press("Enter"); }
      await page.waitForFunction(() => !document.querySelector("[data-rq-body]"));
    };
    for (let trial = 0; trial < 2; trial++) {
      for (const method of ["cancel", "escape"]) {
        await action("code").click(); await changeFile(0);
        await action("inline").click(); await action("discussion").click();
        await dismiss(method); await record(`inline-cross-tab-${method}-${trial}`, "discussion");

        await action("code").click(); await action("reply").first().click(); await changeFile(1);
        await dismiss(method); await record(`reply-cross-file-${method}-${trial}`, "code");

        await changeFile(0); await action("inline").click(); await changeFile(1);
        await dismiss(method); await record(`inline-cross-file-${method}-${trial}`, "code");

        await changeFile(0); await action("inline").click();
        await dismiss(method); await record(`inline-original-${method}-${trial}`, "inline");

        await action("reply").first().click();
        await dismiss(method); await record(`reply-original-${method}-${trial}`, "reply");

        await action("discussion").click(); await action("new-discussion").click(); await action("code").click();
        await dismiss(method); await record(`discussion-cross-tab-${method}-${trial}`, "code");
      }
    }
    for (const kind of ["inline", "reply"]) {
      await action("code").click(); await changeFile(0);
      await action(kind).first().click();
      await rq.locator("[data-rq-body]").fill("Fixture-only focus receipt");
      if (kind === "inline") await action("discussion").click(); else await changeFile(1);
      await action("post").click();
      await page.waitForFunction(() => !document.querySelector("[data-rq-body]"));
      await record(`${kind}-post-after-navigation`, kind === "inline" ? "discussion" : "code");
    }
    assert.deepEqual(errors, []);
    const result = { device, viewport, browser: browser.version(), cases, fixtureWrites: writes.length };
    results.push(result);
    if (captureDir) {
      fs.writeFileSync(path.join(captureDir, `${device}-b1-focus.json`), JSON.stringify(result, null, 2));
      await page.screenshot({ path: path.join(captureDir, `${device}-b1-focus.png`) });
    }
    await context.close();
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "b1-focus-results.json"), JSON.stringify({ results, failures }, null, 2));
  assert.deepEqual(failures, [], "B1 focus restoration must select an enabled, visible expected control");
  console.log("B1 focus checks: passed at all five audit sizes");
};
