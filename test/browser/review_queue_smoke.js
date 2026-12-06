const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  await require("./review_queue_focus_smoke")({ browser, baseUrl, agentKey, captureDir });
  const evidence = [];
  for (const [device, viewport] of Object.entries({ desktop: { width: 1440, height: 900 }, mobile: { width: 390, height: 844 } })) {
    const context = await browser.newContext({ viewport, hasTouch: device === "mobile", reducedMotion: "reduce" });
    const page = await context.newPage(), errors = [], writes = [];
    page.on("pageerror", e => errors.push(e.message));
    const ref = { id: "fixture-pr", repository: "example/fixture", number: 12, title: "Review fixture", url: "https://github.com/example/fixture/pull/12", snapshot: { snapshot_id: "fixture-snapshot", fresh: true } };
    const files = ["first.rb", "second.js", "binary.png"].map((name, i) => ({ path: name, status: "modified", binary: i === 2, additions: 1, deletions: 1,
      hunks: i === 2 ? [] : [{ header: "@@ -4,2 +4,2 @@", lines: [
        { kind: "context", old_number: 4, new_number: 4, content: i ? "export function fixture() {" : "class Fixture" },
        { kind: "removed", old_number: 5, content: "  old_value" },
        { kind: "added", new_number: 5, content: '  return "<script>unsafe</script>"' + " ".repeat(140) + "long line" }
      ] }] }));
    const diff = { ...ref, snapshot_id: "fixture-snapshot", head_sha: "fixture-head", base_sha: "fixture-base", files, additions: 2, deletions: 2 };
    let inline = [{ id: 91, user: { login: "fixture-reviewer" }, body: "<img src=x onerror=alert(1)> Check the value.", path: "first.rb", line: 5, side: "RIGHT", created_at: "2026-12-05" }];
    let discussion = [{ id: 217, user: { login: "fixture-author" }, body: "Ready for fixture review." }], failRead = false, failPost = false, delayPost = false;
    await page.route("**/agents/*/pull-requests**", async route => {
      const request = route.request(), pathname = new URL(request.url()).pathname;
      const send = body => route.fulfill({ contentType: "application/json", body: JSON.stringify(body) });
      if (pathname.endsWith("/comments")) {
        if (request.method() === "POST") {
          writes.push(request.postDataJSON());
          if (delayPost) await new Promise(r => setTimeout(r, 250));
          if (failPost) return route.fulfill({ status: 422, contentType: "application/json", body: JSON.stringify({ error: "Fixture denied post" }) });
          const payload = request.postDataJSON();
          const comment = { id: 1000 + writes.length, body: payload.body, user: { login: "fixture-you" }, path: payload.path, line: 4, side: "RIGHT", ...(payload.kind === "reply" ? { in_reply_to_id: payload.reply_to } : {}) };
          if (payload.kind === "discussion") discussion.push(comment); else inline.push(comment);
          return send({ comment });
        }
        await new Promise(r => setTimeout(r, 200));
        if (failRead) return route.fulfill({ status: 403, contentType: "application/json", body: JSON.stringify({ error: "Fixture denied comments" }) });
        return send({ inline, discussion });
      }
      if (pathname.endsWith("/pull-requests")) return send({ pull_requests: [ref], catalog_revision: 1 });
      return send({ diff });
    });
    const originalInline = inline.slice(), navigation = [];
    inline.push(
      { id: 92, path: "first.rb", line: 4, side: "RIGHT", body: "Second navigation root" },
      { id: 93, path: "first.rb", line: 5, side: "RIGHT", body: "Third navigation root" },
      { id: 191, path: "first.rb", in_reply_to_id: 91, body: "Navigation reply" },
      { id: 94, path: "second.js", line: 4, side: "RIGHT", body: "Other file root" },
    );
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/pr-diffs/fixture-pr`);
    const navRoot = page.locator(".rq");
    const navAction = name => navRoot.locator(`[data-rq="${name}"]`);
    const changeNavigationFile = async index => {
      if (await navAction("file").nth(index).isVisible()) await navAction("file").nth(index).click();
      else await navRoot.locator("[data-rq-select]").selectOption(String(index));
    };
    for (const [first, sequence] of [
      ["previous", [["thread-prev", 93], ["thread-prev", 92], ["thread-next", 93], ["thread-next", 91], ["thread-prev", 93]]],
      ["next", [["thread-next", 91], ["thread-next", 92], ["thread-prev", 91], ["thread-prev", 93], ["thread-next", 91]]],
    ]) {
      if (first === "next") await page.reload();
      await navRoot.getByText("Third navigation root", { exact: true }).waitFor();
      for (const phase of ["fresh", "file-reset"]) {
        if (phase === "file-reset") { await changeNavigationFile(1); await changeNavigationFile(0); }
        for (const [action, id] of sequence) {
          await navAction(action).focus();
          await page.keyboard.press("Enter");
          const actual = await page.evaluate(() => document.activeElement.id);
          navigation.push({ first, phase, action, expected: `rq-thread-${id}`, actual });
          assert.equal(actual, `rq-thread-${id}`, `${device}: ${first} / ${phase} / ${action}`);
        }
      }
    }
    await navRoot.locator(':is([data-rq="thread"], [data-rq="thread-line"])[data-id="91"]:visible').click();
    await navAction("thread-next").click();
    assert.equal(await page.evaluate(() => document.activeElement.id), "rq-thread-92", "marker selection must set the navigation cursor");
    if (captureDir) {
      fs.writeFileSync(path.join(captureDir, `${device}-thread-navigation.json`), JSON.stringify(navigation, null, 2));
      await page.screenshot({ path: path.join(captureDir, `${device}-thread-navigation.png`) });
    }
    inline = originalInline;
    await page.reload();
    await page.locator(".rq").waitFor();
    await page.getByText("Check the value.", { exact: false }).waitFor();
    assert.equal(await page.locator(".rq img").count(), 0, "GitHub body must stay text");
    assert(await page.locator(".rq-keyword, .rq .token.keyword").count() > 0, "source must be highlighted");
    const rq = page.locator(".rq"), action = name => rq.locator(`[data-rq="${name}"]`);
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `${device}-initial-review-queue.png`) });
    assert.equal(await action("line").first().getAttribute("aria-pressed"), "true");
    await action("line").first().focus();
    await page.keyboard.press("ArrowDown");
    assert.equal(await page.evaluate(() => document.activeElement.dataset.line), "0:1");
    await page.keyboard.press("Enter");
    await action("inline").click();
    assert.equal(await page.evaluate(() => document.activeElement.hasAttribute("data-rq-body")), true);
    const editorVisibility = await rq.locator("[data-rq-body]").evaluate(el => {
      const box = el.getBoundingClientRect(), pane = el.closest(".side-conversation-pane").getBoundingClientRect();
      return { top: box.top, bottom: box.bottom, paneTop: pane.top, paneBottom: pane.bottom };
    });
    assert(editorVisibility.top >= editorVisibility.paneTop - 1 && editorVisibility.bottom <= editorVisibility.paneBottom + 1, "focused editor must be visible: " + JSON.stringify(editorVisibility));
    await rq.locator("[data-rq-body]").fill("Anchored fixture draft");
    if (await action("file").nth(1).isVisible()) await action("file").nth(1).click();
    else await rq.locator("[data-rq-select]").selectOption("1");
    assert((await rq.locator(".rq-compose").textContent()).includes("first.rb:5"), "draft must retain original anchor");
    assert.equal(await rq.locator("[data-rq-body]").inputValue(), "Anchored fixture draft");
    failPost = true;
    await action("post").click();
    await rq.getByText(/Fixture denied post/).waitFor();
    assert.equal(writes.length, 1);
    assert.equal(writes[0].path, "first.rb");
    assert.equal(writes[0].line_index, 1, "deleted line must keep its own index");
    assert.equal(await rq.locator("[data-rq-body]").inputValue(), "Anchored fixture draft");
    failPost = false; delayPost = true;
    await action("post").click();
    await page.waitForFunction(() => !document.querySelector("[data-rq-body]"));
    assert.equal(writes.length, 2);
    assert.equal(await page.evaluate(() => document.activeElement.dataset.rq), "code", "posting an anchored draft in another file must use the visible current tab");
    await page.evaluate(() => {
      window.rqClicks = [];
      document.addEventListener("click", event => {
        const button = event.target.closest("[data-rq]");
        if (button) window.rqClicks.push({ action: button.dataset.rq, detail: event.detail });
      }, true);
    });
    await action("review").dblclick();
    assert((await rq.locator(".rq-progress").textContent()).includes("1/3"), "double activation must advance only once");
    assert((await rq.locator(".rq-file-heading").textContent()).includes("binary.png"), JSON.stringify(await page.evaluate(() => window.rqClicks)));
    await action("review").click();
    assert((await rq.locator(".rq-file-heading").textContent()).includes("first.rb"));
    assert.equal(await action("line").first().getAttribute("aria-pressed"), "true", "advance must reset to a valid line");
    await action("review").click();
    await rq.getByText("3/3 files reviewed · Review complete").waitFor();
    assert.equal(await page.evaluate(() => document.activeElement.dataset.rq), "unreview");
    await action("unreview").click();
    assert.equal(await page.evaluate(() => document.activeElement.dataset.rq), "review");
    await action("code-ref").focus();
    const before = await page.evaluate(() => ({ x: scrollX, y: scrollY, focus: document.activeElement.dataset.rq }));
    await page.keyboard.press("Enter");
    assert.equal(await action("code-ref").evaluate(el => document.activeElement === el), true);
    const after = await page.evaluate(() => ({ x: scrollX, y: scrollY, focus: document.activeElement.dataset.rq }));
    assert.deepEqual(after, before, "adding a reference must not move focus or page scroll");
    assert.equal(writes.length, 2, "Tycho reference must not post to GitHub");
    await action("thread-next").click();
    assert.equal(await page.evaluate(() => document.activeElement.id), "rq-thread-91");
    await action("reply").first().click();
    await action("cancel").click();
    assert.equal(await page.evaluate(() => document.activeElement.dataset.rq), "reply");
    await action("thread-ref").first().focus();
    const threadBefore = await page.evaluate(() => ({ y: scrollY, action: document.activeElement.dataset.rq }));
    await page.keyboard.press("Enter");
    assert.deepEqual(await page.evaluate(() => ({ y: scrollY, action: document.activeElement.dataset.rq })), threadBefore);
    assert.equal(writes.length, 2);
    await action("reply").first().click();
    await rq.locator("[data-rq-body]").fill("Fixture thread reply");
    await action("post").click();
    await page.waitForFunction(() => !document.querySelector("[data-rq-body]"));
    assert.equal(writes.at(-1).kind, "reply");
    assert.equal(writes.at(-1).reply_to, 91);
    assert((await action("code").textContent()).includes("(2)"), "replies must not inflate thread counts");
    await action("discussion").click();
    await action("new-discussion").click();
    await rq.locator("[data-rq-body]").fill("Fixture top level");
    await action("post").click();
    await page.waitForFunction(() => !document.querySelector("[data-rq-body]"));
    await rq.getByText("Fixture top level", { exact: true }).waitFor();
    assert.equal(writes.at(-1).kind, "discussion");
    assert((await action("discussion").textContent()).includes("(2)"), "discussion counts must update");
    failRead = true;
    await action("reload").click();
    await rq.getByText(/Fixture denied comments/).waitFor();
    assert(await rq.getByText("Fixture top level", { exact: true }).isVisible(), "read error must preserve comments");
    failRead = false;
    await action("reload").click();
    await page.waitForFunction(() => !document.querySelector(".rq .error-message") && !document.querySelector('[data-rq="reload"]').disabled);
    await action("code").click();
    const geometry = await page.evaluate(() => ({ page: document.documentElement.scrollWidth, viewport: innerWidth }));
    assert(geometry.page <= geometry.viewport + 1, JSON.stringify(geometry));
    await rq.locator(".rq-code").evaluate(el => { el.scrollLeft = 500; });
    const gutter = await rq.locator(".rq-gutter").first().boundingBox(), code = await rq.locator(".rq-code").boundingBox();
    assert(Math.abs(gutter.x - code.x) <= 2, "gutter must stay pinned during horizontal scroll: " + JSON.stringify({ gutter, code }));
    const transform = await action("code-ref").evaluate(el => getComputedStyle(el).transform);
    assert.equal(transform, "none");
    await rq.locator(".rq-code").evaluate(el => { el.scrollLeft = 0; });
    assert.equal(await rq.locator("[data-rq-select]").inputValue(), "0", "selector must match the active file after advance");
    if (device === "desktop") {
      await page.setViewportSize({ width: 2400, height: 1100 });
      await page.waitForFunction(() => document.querySelector(".rq-rail").getBoundingClientRect().width > 0);
      assert(await action("file").first().isVisible(), "wide split panel must expose the file rail");
      if (captureDir) await page.screenshot({ path: path.join(captureDir, "desktop-wide-review-queue.png") });
      await page.setViewportSize(viewport);
    }
    await action("inline").click();
    await rq.locator("[data-rq-body]").fill("Preserved across polling");
    inline.push({ id: 901, user: { login: "fixture-incoming" }, body: "Incoming fixture thread", path: "first.rb", line: 4, side: "RIGHT" });
    await page.evaluate(key => {
      window.reviewReaderNode = document.querySelector(".rq");
      window.reviewPeerNodes = [...document.querySelectorAll(".message-list, [data-agent-focus], [data-agent-summary-page]")];
      window.reviewRouteRenders = 0;
      const original = render;
      render = (...args) => { window.reviewRouteRenders++; return original(...args); };
      reviewQueues.get(pullRequestDiffKey(key, "fixture-pr")).lastCommentRead = 0;
      schedule(0);
    }, agentKey);
    await rq.getByText("Incoming fixture thread", { exact: true }).waitFor();
    assert((await action("code").textContent()).includes("(3)"), "incoming threads must update live counts");
    assert((await rq.locator(".rq-file-heading").textContent()).includes("3 threads"));
    assert.equal(await rq.locator("[data-rq-body]").inputValue(), "Preserved across polling");
    assert.equal(await page.evaluate(() => document.activeElement.hasAttribute("data-rq-body")), true);
    assert(await page.evaluate(() => document.querySelector(".rq") === window.reviewReaderNode && window.reviewPeerNodes.every(node => node.isConnected)), "comment delivery must retain Review and peer nodes");
    assert.equal(await page.evaluate(() => window.reviewRouteRenders), 0, "comment delivery must not render the route");
    await rq.locator("[data-rq-body]").press("Escape");
    assert.equal(await page.evaluate(() => document.activeElement.dataset.rq), "inline");
    await rq.locator(".rq-file-heading").scrollIntoViewIfNeeded();
    for (const theme of ["dark", "light", "system"]) {
      await page.evaluate(value => TychoAppearance.setPreference(value), theme);
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `${device}-${theme}-review-queue.png`), fullPage: false });
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1));
    }
    await action("open-draft").click();
    await page.locator("#prompt-input").waitFor();
    assert((await page.locator("#prompt-input").inputValue()).includes("GitHub thread reference"));
    assert(await page.locator("[data-remove-pr-context]").count() > 0, "code reference must reach Conversation");
    assert.deepEqual(errors, []);
    evidence.push({ device, viewport, browser: browser.version(), writes: writes.length, geometry, threadNavigation: navigation, keyboard: "pass", anchors: "pass", safeRendering: "pass", referenceFocusScroll: "pass", stickyGutter: "pass", reducedMotion: "pass" });
    await context.close();
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "review-queue-evidence.json"), JSON.stringify(evidence, null, 2));
  console.log(JSON.stringify(evidence));
};
