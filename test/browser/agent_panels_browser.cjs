"use strict";

const assert = require("node:assert/strict");
const { readFile } = require("node:fs/promises");
const { randomUUID } = require("node:crypto");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { run, browserContext } = require("./original_access.cjs");

const widthCases = [1440, 1439, 900, 899, 390];
const height = 900;
const transcript = (intro, label, count) => [intro, ...Array.from({ length: count }, (_, index) =>
  label + " " + (index + 1) + " compares the Atlas export totals.")
].join("\n\n");
const fixtureEnd = "Shipping check 40 compares the Atlas export totals.";

async function sample(browser, fixture, original) {
  const { base, token } = fixture;
  const headers = { Authorization: "Bearer " + token };
  const scope = await browser.newContext();
  const requests = scope.request;
  const method = async (route, verb = "GET", data) => {
    const response = await requests.fetch(base + route, { method: verb, data, headers, timeout: 12000 });
    const body = await response.text();
    assert(response.ok(), verb + " " + route + " " + body);
    return JSON.parse(body);
  };
  const conversationRoute = key => base + "/ui#agent/" + key;
  const summaryRoute = key => conversationRoute(key) + "/summary";
  const button = (view, name) => view.getByRole("button", { name, exact: true });
  const errors = [];
  const peerCases = process.env.TYCHO_TEST_PEERS === "1";
  const routeFor = key => "/agents/" + key;

  async function waitRun(key, count) {
    for (let i = 0; i < 100; i++) {
      const { agent } = await method(routeFor(key));
      if (agent.finished_at && !agent.running && agent.run_count >= count) return agent;
      await delay(150);
    }
    throw Error("Fixture run did not finish");
  }

  async function followup(key, content) {
    await method(routeFor(key) + "/messages", "POST", { client_request_id: randomUUID(), prompt: content, start: true });
  }

  try {
    const { agent: created } = await method("/agents", "POST", { project_key: "atlas", name: "Atlas release panel",
      template_key: "custom", prompt: transcript("Audit Atlas totals.", "Warehouse check", 36),
      start: true, client_request_id: randomUUID() });
    const key = created.key;
    await waitRun(key, 1);
    await followup(key, transcript("Verify Atlas shipping.", "Shipping check", 40));
    const agent = await waitRun(key, 2);
    const file = agent.attachments?.find(item => item.title === "Shipping checklist");
    if (peerCases) assert(file?.id && file?.path, "Combined peer build must publish the attachment ID");
    if (peerCases) {
      const blob = base + "/attachments/" + file.id + "/blob";
      assert.equal((await requests.get(blob)).status(), 401);
      const own = await requests.get(blob, { headers });
      assert.equal(own.status(), 200);
      assert.equal((await own.body()).toString(), "Atlas shipping checklist\nCompare the export totals.\n");
      const { agent: other } = await method("/agents", "POST", { project_key: "atlas", name: "Other agent", start: false,
        template_key: "custom", prompt: "Other agent fixture", client_request_id: randomUUID() });
      const foreign = await requests.get(base + "/ui/fragments/agents/" + other.key + "?attachment=" + file.id + "&embedded=1", { headers });
      assert.equal(foreign.status(), 404);
    }
    const items = Array.from({ length: 29 }, (_, index) => ({ title: "Verify export batch " + (index + 1) }));
    if (file) items[0].attachments = [{ type: "file", title: "Source checklist", path: file.path }];
    await method(routeFor(key) + "/focus", "PUT", { revision: 0, sections: [
      { title: "Release inspection", items },
      { title: "Handoff", items: [{ title: "Send the corrected report" }] },
    ] });

    for (const width of widthCases) {
      const context = await browserContext(browser, base, width, height, { hasTouch: width < 900, isMobile: width < 900 });
      const page = await context.newPage();
      page.setDefaultTimeout(14000);
      page.on("pageerror", error => errors.push(error.message));
      const strip = page.getByRole("group", { name: "Side Conversations" });
      const originalKinds = { conversation: '[data-agent-conversation-pane]', focus: '[data-side-kind="focus"]',
        summary: '[data-side-kind="summary"]', attachment: '[data-side-kind="attachment"]' };
      const pane = kind => page.locator(original ? originalKinds[kind] : '[data-agent-pane="' + kind + '"]');
      const control = (kind, label) => original ? strip.locator('[data-side-conversation="' + kind + '"]') :
        strip.getByRole(["conversation", "summary"].includes(kind) ? "link" : "button", { name: label, exact: true });
      const resultText = label => original ? pane("summary").getByText(label, { exact: false }).first() :
        pane("summary").getByRole("heading", { name: label, exact: true });
      const latest = resultText("Atlas delivery report");
      const audit = resultText("Atlas audit report");
      const measurements = [];

      async function clickSummaryNav(label) {
        const control = pane("summary").getByRole(original ? "button" : "link", { name: label, exact: true });
        await control.click();
      }

      async function assertGeometry(kinds, count) {
        for (const kind of kinds) await pane(kind).waitFor();
        const grid = page.locator("[data-agent-workspace]");
        const model = await grid.evaluate((element, options) => {
          const bounds = element.getBoundingClientRect();
          const style = getComputedStyle(element);
          const panels = options.kinds.map(kind => {
            const target = element.querySelector(options.original ? options.originalKinds[kind] : '[data-agent-pane="' + kind + '"]');
            return target.getBoundingClientRect().toJSON();
          });
          return { slots: Number(element.dataset.panelSlots), columns: style.gridTemplateColumns.split(/\s+/).length,
            left: bounds.x, inner: element.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight),
            gap: parseFloat(style.columnGap), panels,
            fits: document.documentElement.scrollWidth <= innerWidth + 1 && document.documentElement.scrollHeight <= innerHeight + 1 };
        }, { original, originalKinds, kinds });
        if (!original && width >= 1100 && kinds.length > 1) {
          assert((await page.locator("#primary-nav").boundingBox()).width < 80);
        }
        assert.equal(model.slots, count);
        assert.equal(model.columns, count);
        assert.equal(model.gap, 12);
        const slotWidth = (model.inner - (count - 1) * model.gap) / count;
        const widthError = Math.max(...model.panels.map(panel => Math.abs(panel.width - slotWidth)));
        const positionError = Math.max(...model.panels.map((panel, index) =>
          Math.abs(panel.x - model.left - index * (slotWidth + model.gap))));
        assert(widthError < 2 && positionError < 2, JSON.stringify({ width, kinds, model }));
        assert.equal(model.fits, true, JSON.stringify(model));
        measurements.push({ kinds, count: model.slots, widthError, positionError, fits: Number(model.fits) });
      }

      try {
        await page.goto(conversationRoute(key));
        await page.getByLabel("Remote token", { exact: true }).fill(token);
        await button(page, "Save").click();
        const slots = width >= 1440 ? 3 : width >= 900 ? 2 : 1;
        await pane("conversation").waitFor();
        const focus = control("focus", "Focus");
        await focus.waitFor();
        if (width >= 900) {
          await assertGeometry(["conversation", "focus"], slots);
          await focus.click();
          await pane("focus").waitFor({ state: "hidden" });
          await assertGeometry(["conversation"], slots);
        } else {
          await assertGeometry(["conversation"], slots);
          assert.equal(await pane("focus").isVisible(), false);
        }
        // The URL is the public entry point for a standalone Summary selection.
        const openingSummary = original ? null : page.waitForResponse(response => {
          const url = new URL(response.url());
          return response.ok() && response.request().method() === "GET" &&
            url.pathname === "/ui/fragments/agents/" + key && url.searchParams.has("summary");
        });
        await control("summary", "Summary").click();
        if (openingSummary) {
          await (await openingSummary).finished();
          await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
        }
        await latest.waitFor().catch(async error => {
          const text = (await pane("summary").allTextContents()).join(" ").trim().slice(0, 600);
          throw Error("First Summary did not show the latest result at " + width + "px. Visible text: " + text, { cause: error });
        });
        await assertGeometry(width >= 900 ? ["conversation", "summary"] : ["summary"], slots);
        const summaryPort = () => pane("summary").locator(original ? ".side-conversation-body" : "[data-panel-scroll]");
        const conversationPort = () => pane("conversation").locator(original ? "[data-agent-conversation-scroll]" : ".task-conversation-scroll");
        const scrollTarget = await summaryPort().elementHandle();
        let summaryScroll;
        try {
          await page.waitForFunction(node => {
            if (node.scrollHeight - node.clientHeight < 180) return false;
            node.scrollTop = 180;
            return node.scrollTop > 80;
          }, scrollTarget);
          summaryScroll = await scrollTarget.evaluate(node => node.scrollTop);
        } finally {
          await scrollTarget.dispose();
        }
        assert(summaryScroll > 80, "Summary scrolls inside its slot");
        if (width >= 900) {
          const port = conversationPort();
          await port.getByText(fixtureEnd).first().waitFor({ state: "visible" });
          await port.hover();
          const metrics = await port.evaluate(node => ({
            top: node.scrollTop, clientHeight: node.clientHeight, scrollHeight: node.scrollHeight,
            overflowY: getComputedStyle(node).overflowY, pageTop: window.scrollY,
          }));
          assert(["auto", "scroll"].includes(metrics.overflowY), JSON.stringify({ width, metrics }));
          assert(metrics.scrollHeight - metrics.clientHeight >= 280, JSON.stringify({ width, metrics }));
          const direction = metrics.top >= 140 ? -1 : 1;
          const handle = await port.elementHandle();
          let afterTop;
          try {
            await page.mouse.wheel(0, 240 * direction);
            await page.waitForFunction(({ node, top, direction }) =>
              (node.scrollTop - top) * direction > 120, { node: handle, top: metrics.top, direction });
            afterTop = await handle.evaluate(node => node.scrollTop);
          } finally {
            await handle.dispose();
          }
          assert.equal(await page.evaluate(() => window.scrollY), metrics.pageTop);
          assert.equal(await summaryPort().evaluate(node => node.scrollTop), summaryScroll);
          console.log(JSON.stringify({ width, conversationScroll: { ...metrics, afterTop }, summaryScroll }));
        }
        await summaryPort().evaluate(node => node.scrollTop = 0);

        await focus.click();
        if (width >= 1440) {
          await assertGeometry(["conversation", "summary", "focus"], slots);
          await page.setViewportSize({ width: 1439, height });
          await pane("summary").waitFor({ state: "hidden" });
          await assertGeometry(["conversation", "focus"], 2);
          const summaryControl = control("summary", "Summary");
          const oldPressed = await summaryControl.getAttribute("aria-pressed");
          await summaryControl.click();
          if (original && oldPressed === "true") {
            await strip.locator('[data-side-conversation="summary"][aria-pressed="false"]').waitFor();
            await summaryControl.click();
          }
          await pane("summary").waitFor();
          await page.setViewportSize({ width, height });
          await pane("summary").waitFor();
        } else {
          await pane("focus").waitFor();
          await pane("summary").waitFor({ state: "hidden" });
          await control("summary", "Summary").click();
          await latest.waitFor();
        }
        await page.goto(summaryRoute(key));
        await latest.waitFor();
        await clickSummaryNav("Previous summary");
        await audit.waitFor();
        await clickSummaryNav("Next summary");
        await latest.waitFor();

        if (original) {
          // The pinned fixed-slot UI exposes one layout action where the header renders it.
          const balance = button(pane("summary"), "Conversation and detail");
          if (await balance.isVisible()) await balance.click();
          await latest.waitFor();
        } else {
          if (await pane("focus").isVisible()) await focus.click();
          const choices = ["Balanced", "Widen detail", "Full view"];
          let mode = "Balanced";
          const layout = page.locator("#agent-header-layout").or(pane("summary"));
          for (const choice of choices) {
            const menu = layout.getByLabel("View layout: " + mode, { exact: true });
            await menu.click();
            await layout.getByRole("menuitemradio", { name: choice, exact: true }).click();
            mode = choice;
            await layout.getByLabel("View layout: " + mode, { exact: true }).waitFor();
            await latest.waitFor();
            const kinds = width >= 900 && mode !== "Full view" ? ["conversation", "summary"] : ["summary"];
            if (mode === "Full view" && await pane("focus").isVisible()) kinds.unshift("focus");
            await assertGeometry(kinds, slots);
            if (mode === "Full view") assert.equal(await pane("conversation").isVisible(), false);
          }
          assert.equal(await pane("summary").getByLabel("Choose summary attachment").count(), 0);
          await pane("summary").getByRole("link", { name: "Shipping checklist", exact: true }).waitFor();
          const ref = pane("summary").getByLabel("Choose summary reference", { exact: true });
          await ref.click();
          const refs = pane("summary").getByRole("region", { name: "Summary references" });
          assert.equal(await refs.getByRole("link", { name: "Shipping guide", exact: true }).getAttribute("href"), "https://example.test/atlas-shipping");
          await page.keyboard.press("Escape");
          await refs.waitFor({ state: "hidden" });
          await page.reload();
          await latest.waitFor();
          await layout.getByLabel("View layout: Full view", { exact: true }).waitFor();
          await assertGeometry(["summary"], slots);
          if (width === 1440) {
            const path = "**/ui/fragments/agents/**";
            await page.route(path, async route => {
              const response = await route.fetch();
              const html = await response.text();
              await route.fulfill({ response, body: html.replaceAll("Atlas delivery report", "Refreshed delivery report") });
            });
            const trigger = layout.getByLabel("View layout: Full view", { exact: true });
            await trigger.click();
            await page.locator("[data-conversation-refresh]").evaluate(button => button.dispatchEvent(new MouseEvent("click")));

            await pane("summary").getByText("Refreshed delivery report", { exact: true }).first().waitFor();
            assert.equal(await page.locator('[data-panel-layout="summary"]').count(), 1);
            assert.equal(await trigger.evaluate(node => node.parentElement.open), true);
            await page.unroute(path);
            await page.keyboard.press("Escape");
          }
        }

        if (peerCases && [1440, 900, 390].includes(width)) {
          await page.goto(conversationRoute(key));
          await page.reload();
          await pane("conversation").waitFor();
          if (width < 900) await focus.click();
          await pane("focus").waitFor();
          const fileLink = pane("focus").getByRole("link", { name: /Source checklist/ });
          await fileLink.waitFor();
          const storedHref = "#agent/" + key + "/attachment/" + file.id;
          assert.equal(await fileLink.getAttribute("href"), storedHref);
          assert.equal(await fileLink.getAttribute("data-preview-attachment"), file.id);
          const download = pane("focus").getByRole("button", { name: /Download Source checklist/ });
          assert.equal(await download.getAttribute("data-attachment-download"), file.id);
          const downloaded = page.waitForEvent("download");
          await download.click();
          const blob = await downloaded;
          assert.equal(blob.suggestedFilename(), "shipping-checklist.txt");
          const body = "Atlas shipping checklist\nCompare the export totals.\n";
          assert.equal(await readFile(await blob.path(), "utf8"), body);
          await fileLink.click();
          const peer = pane("attachment");
          const sourcePanes = width >= 900 ? ["conversation", "focus"] : ["focus"];
          const previewPanes = width >= 900 ? ["conversation", "attachment"] : ["attachment"];
          if (width >= 1440) previewPanes.splice(1, 0, "focus");
          const viewer = peer.locator("#task-attachment-preview");
          const previewText = view => view.getByRole("region", { name: "Attachment preview", exact: true })
            .getByText("Atlas shipping checklist", { exact: false }).first();
          await previewText(viewer).waitFor();
          assert.equal(await viewer.locator("[data-attachment-viewer]").getAttribute("data-attachment-viewer"), file.id);
          assert.equal(page.url(), conversationRoute(key));
          await assertGeometry(previewPanes, slots);
          await viewer.getByLabel("View layout: Balanced", { exact: true }).click();
          await viewer.getByRole("menuitemradio", { name: "Widen detail", exact: true }).click();
          await viewer.getByLabel("View layout: Widen detail", { exact: true }).waitFor();
          await assertGeometry(previewPanes, slots);
          await viewer.getByLabel("View layout: Widen detail", { exact: true }).click();
          await viewer.getByRole("menuitemradio", { name: "Balanced", exact: true }).click();
          const source = await pane("focus").boundingBox();
          const detail = await peer.boundingBox();
          if (width === 1440) assert(detail.x >= source.x + source.width);
          else assert.equal(source, null);

          await button(viewer, "Close preview").click();
          await peer.waitFor({ state: "hidden" });
          await assertGeometry(sourcePanes, slots);
          assert.equal(await fileLink.evaluate(link => link === document.activeElement), true);
          assert.equal(page.url(), conversationRoute(key));

          const attachment = control("attachment", "Attachment");
          await attachment.click();
          await previewText(viewer).waitFor();
          await attachment.click();
          await peer.waitFor({ state: "hidden" });
          await pane("focus").waitFor();

          await fileLink.click();
          await viewer.getByRole("link", { name: "Open attachment", exact: true }).click();
          await page.waitForURL("**" + storedHref);
          await previewText(viewer).waitFor();
          await assertGeometry(previewPanes, slots);
          await button(viewer, "Close preview").click();
          await page.waitForURL(conversationRoute(key));
          await assertGeometry(sourcePanes, slots);

          const direct = await context.newPage();
          await direct.goto(base + "/ui" + storedHref);
          const directPeer = direct.locator('[data-agent-pane="attachment"]');
          await previewText(directPeer).waitFor();
          const directConversation = direct.locator('[data-agent-pane="conversation"]');
          assert.equal(await directConversation.isVisible(), width >= 900);
          await directPeer.getByLabel("View layout: Balanced", { exact: true }).click();
          await directPeer.getByRole("menuitemradio", { name: "Full view", exact: true }).click();
          await directConversation.waitFor({ state: "hidden" });
          await direct.reload();
          await previewText(directPeer).waitFor();
          assert.equal(await directPeer.getByLabel("View layout: Full view", { exact: true }).isVisible(), true);
          assert.equal(await directConversation.isVisible(), false);
          assert.equal(new URL(direct.url()).hash, storedHref);
          await button(directPeer, "Close preview").click();
          await direct.waitForURL(conversationRoute(key));
          await directConversation.waitFor();
          if (width === 390) {
            const directSummary = direct.locator('[data-agent-pane="summary"]');
            await direct.goto(summaryRoute(key));
            await directSummary.getByRole("heading", { name: "Atlas delivery report", exact: true }).waitFor();
            await direct.goBack();
            await direct.waitForURL(conversationRoute(key));
            await directConversation.waitFor();
            assert.equal(await directSummary.isVisible(), false);
          }
          await direct.close();
          console.log(JSON.stringify({ focusAttachment: true, width, height, slots, detailWidth: detail.width,
            sourceBeside: source !== null, returnFocus: true, reopened: true, downloadBytes: Buffer.byteLength(body),
            direct: true, directReload: true, attachmentModes: true, summaryBack: width === 390 ? true : null }));
        }
        console.log(JSON.stringify({ width, slots, summaryModes: original ? "pinned public control" : "balanced, wide, full and reload", peerCases, measurements }));
      } finally { await context.close(); }
    }

    const live = await browserContext(browser, base, 1440, height);
    try {
      const page = await live.newPage();
      await page.goto(summaryRoute(key));
      await page.getByLabel("Remote token", { exact: true }).fill(token);
      await button(page, "Save").click();
      const board = page.locator(original ? '[data-side-kind="summary"]' : '[data-agent-pane="summary"]');
      if (original) await board.getByText("Atlas delivery report").first().waitFor();
      else await board.getByRole("heading", { name: "Atlas delivery report" }).waitFor();
      const port = board.locator(original ? ".side-conversation-body" : "[data-panel-scroll]");
      await port.evaluate(node => node.scrollTop = 200);
      const scroll = await port.evaluate(node => node.scrollTop);
      const focusToggle = original ? page.locator('.side-conversation-controls [data-side-conversation="focus"]') :
        button(page, "Focus");
      await focusToggle.click();
      const focusPane = page.locator(original ? '[data-side-kind="focus"]' : '[data-agent-pane="focus"]');
      await button(focusPane, "Collapse group: Handoff").click();
      const collapsed = button(focusPane, "Expand group: Handoff");
      const selectedControl = await collapsed.elementHandle();
      const update = "Audit Atlas totals following the release.";
      await followup(key, update);
      await waitRun(key, 3);
      if (original) {
        const observed = await page.waitForResponse(response => response.ok() && response.request().method() === "GET" &&
          new URL(response.url()).pathname.includes("/agents"));
        await observed.finished();
      } else {
        // Polls can reuse history. Check the rendered update even when the next fragment omits it.
        await page.locator('[data-agent-pane="conversation"]').getByText(update, { exact: true }).first().waitFor();
      }
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      assert.equal(await port.evaluate(node => node.scrollTop), scroll);
      assert.equal(await board.isVisible(), true);
      assert.equal(await selectedControl.evaluate(node => node.isConnected && node === document.activeElement &&
        node.getAttribute("aria-expanded") === "false"), true);
      await selectedControl.dispose();
      console.log("Live run retained Summary scroll and the focused, collapsed Focus control");
    } finally { await live.close(); }
    assert.deepEqual(errors, []);
  } finally { await scope.close(); }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  await fixture(true, values => sample(browser, values, original), 1, path.join(__dirname, "../fixtures/agent_panels_worker.rb"));
}).catch(error => { console.error(error); process.exitCode = 1; });
