const fs = require("fs");
const path = require("path");

module.exports = async function attachmentPreviewSmoke({ browser, baseUrl, agentKey, otherAgentKey, captureDir }) {
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 } });
  const errors = [];
  const raceResults = [];
  page.on("pageerror", (error) => errors.push(error.message));
  const agent = (await (await page.request.get(`${baseUrl}/agents/${agentKey}`)).json()).agent;
  const attachments = Object.fromEntries(agent.attachments.map((item) => [item.title, item]));
  const summaryUrl = `${baseUrl}/ui#agent/${agentKey}/summary/preview-current`;
  const pane = page.locator(".summary-attachment-preview-pane");
  const previewButton = (title) => page.locator(`.agent-detail-pane [data-preview-summary-attachment="${attachments[title].id}"]:visible`).first();
  async function open(title) {
    await previewButton(title).click();
    await page.waitForFunction(() => document.querySelector(".summary-attachment-preview-scroll")?.getAttribute("aria-busy") === "false");
  }
  async function assert(condition, message) { if (!condition) throw new Error(message); }
  async function capture(name) {
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `${name}.png`), fullPage: false });
  }
  if (process.env.TYCHO_REMOTE_UI_ATTACHMENT_LAYOUT_ONLY === "1") {
    const htmlPath = attachments["Interactive report"].path;
    const writeHtmlAtSize = (heading, size) => {
      const start = `<html><body><h1>${heading}</h1>`;
      const end = "</body></html>";
      fs.writeFileSync(htmlPath, start + " ".repeat(size - Buffer.byteLength(start) - Buffer.byteLength(end)) + end);
    };
    writeHtmlAtSize("Tablet layout guide", 5_000_000);
    const layouts = [];
    const layoutFailures = [];
    for (const [title, width] of [["Notes", 899], ["Notes", 900], ["Notes", 1024], ["Interactive report", 1024], ["Interactive report", 1439], ["Interactive report", 1440]]) {
      await page.setViewportSize({ width, height: 820 });
      const id = attachments[title].id;
      await page.goto(`${baseUrl}/ui#agent/${agentKey}/attachment/${id}`, { waitUntil: "networkidle" });
      await page.locator(".agent-attachment-viewer").waitFor();
      await page.evaluate((key) => {
        state.agentDetailViewMode[`${key}:attachment`] = "full";
        render();
      }, agentKey);
      if (title === "Interactive report") await page.locator(".agent-attachment-viewer iframe").contentFrame().locator("h1").waitFor();
      const measurement = await page.evaluate(({ title, width }) => {
        const box = (selector) => {
          const element = document.querySelector(selector);
          if (!element) return null;
          const rect = element.getBoundingClientRect();
          return { x: rect.x, right: rect.right, width: rect.width };
        };
        const workspace = document.querySelector(".agent-workspace");
        return {
          title, width, workspace: box(".agent-workspace"), detail: box(".agent-detail-pane"),
          viewer: box(".agent-attachment-viewer"), columns: getComputedStyle(workspace).gridTemplateColumns,
          mode: workspace.classList.contains("agent-workspace-full-view"),
          overflow: document.documentElement.scrollWidth > innerWidth,
        };
      }, { title, width });
      layouts.push(measurement);
      await capture(`attachment-layout-${title === "Notes" ? "small" : "html"}-${width}`);
      console.log(`attachment-layout-measurement: ${JSON.stringify(measurement)}`);
      if (!measurement.mode || measurement.detail.width < measurement.workspace.width - 2 ||
          measurement.viewer.width < measurement.detail.width - 6 || measurement.overflow) {
        layoutFailures.push(measurement);
      }
    }
    const splitLayouts = [];
    for (const width of [1024, 1439, 1440]) {
      await page.setViewportSize({ width, height: 820 });
      await page.goto(summaryUrl, { waitUntil: "networkidle" });
      await open("Release review");
      const measurement = await page.evaluate((width) => {
        const box = (selector) => {
          const rect = document.querySelector(selector).getBoundingClientRect();
          return { x: rect.x, right: rect.right, width: rect.width };
        };
        const workspace = document.querySelector(".agent-workspace");
        const summary = document.querySelector(".agent-detail-pane");
        const preview = document.querySelector(".summary-attachment-preview-pane");
        return { width, workspace: box(".agent-workspace"), summary: box(".agent-detail-pane"), preview: box(".summary-attachment-preview-pane"),
          visible: preview.getClientRects().length > 0, columns: getComputedStyle(workspace).gridTemplateColumns,
          mode: workspace.dataset.visiblePanels || "", overflow: document.documentElement.scrollWidth > innerWidth,
          gaps: preview.getBoundingClientRect().left >= summary.getBoundingClientRect().right };
      }, width);
      splitLayouts.push(measurement);
      await capture(`attachment-layout-normal-split-${width}`);
      await assert(measurement.visible && measurement.gaps && measurement.preview.width > 100 && !measurement.overflow,
        `Normal Summary split layout failed: ${JSON.stringify(measurement)}`);
      if (width >= 1440) {
        await assert(measurement.summary.width >= 440 && measurement.preview.width >= 430,
          `Three-panel Summary split is too narrow: ${JSON.stringify(measurement)}`);
      }
      await page.evaluate(() => closeSummaryAttachmentPreview());
    }
    if (captureDir) fs.writeFileSync(path.join(captureDir, "attachment-layout-results.json"), JSON.stringify({ layouts, splitLayouts }, null, 2));
    if (layoutFailures.length) throw new Error(`Full-display attachment does not fill the content area: ${JSON.stringify(layoutFailures)}`);
    await assert(errors.length === 0, `Browser errors: ${errors.join("; ")}`);
    console.log(`attachment-layout-smoke: ok ${JSON.stringify({ layouts, splitLayouts })}`);
    await page.close();
    return;
  }
  await page.goto(summaryUrl, { waitUntil: "networkidle" });
  await previewButton("Release review").waitFor();
  await open("Release review");
  // A shell reconciliation must keep the live preview connected. Re-inserting
  // an identical iframe restarts its document; text previews also lose selection.
  const originalReview = fs.readFileSync(attachments["Release review"].path, "utf8");
  const pollResults = [];
  for (const title of ["Release review", "Interactive report"]) {
    await open(title);
    const id = attachments[title].id;
    let attachmentReads = 0;
    const countRead = (request) => {
      if (request.url().includes(`/attachments/${id}`)) attachmentReads += 1;
    };
    page.on("request", countRead);
    await page.evaluate(() => {
      window.pollPreviewNode = document.querySelector(".summary-attachment-preview-pane .attachment-viewer");
      window.pollPreviewScroll = document.querySelector(".summary-attachment-preview-scroll");
      window.pollPreviewScroll.scrollTop = 250;
      window.pollPreviewScrollTop = window.pollPreviewScroll.scrollTop;
      window.pollPreviewDisconnects = 0;
      window.pollPreviewObserver = new MutationObserver((records) => {
        for (const record of records) {
          for (const node of record.removedNodes) {
            if (node === window.pollPreviewNode || node.contains?.(window.pollPreviewNode)) window.pollPreviewDisconnects += 1;
          }
        }
      });
      window.pollPreviewObserver.observe(document.querySelector("#view"), { childList: true, subtree: true });
    });
    if (title === "Interactive report") {
      await pane.locator("iframe").contentFrame().locator("body").waitFor();
      await pane.locator("iframe").contentFrame().locator("body").evaluate((body) => { body.dataset.readerState = "kept"; });
    }
    for (let cycle = 0; cycle < 3; cycle += 1) {
      await page.evaluate(async (cycle) => {
        // Also exercise the preview anchor when no live editor is available.
        if (cycle === 1) document.querySelector("#composer")?.remove();
        state.lastShellUpdatedAt = null;
        // Require the normal poll render path even if all fixture data is equal.
        state.renderedViewHtml = "";
        await refresh();
      }, cycle);
    }
    const result = await page.evaluate(() => ({
      sameNode: window.pollPreviewNode === document.querySelector(".summary-attachment-preview-pane .attachment-viewer"),
      disconnects: window.pollPreviewDisconnects,
      scrollBefore: window.pollPreviewScrollTop,
      scrollAfter: document.querySelector(".summary-attachment-preview-scroll").scrollTop,
    }));
    await page.evaluate(() => window.pollPreviewObserver.disconnect());
    page.off("request", countRead);
    result.attachmentReads = attachmentReads;
    pollResults.push({ title, ...result });
    await assert(result.sameNode && result.disconnects === 0 && result.scrollBefore === result.scrollAfter && attachmentReads === 0,
      `Polling refreshed the open attachment: ${JSON.stringify({ title, ...result })}`);
    if (title === "Interactive report") {
      await assert(await pane.locator("iframe").contentFrame().locator("body").getAttribute("data-reader-state") === "kept", "Polling restarted the HTML document");
    }
    await capture(`attachment-poll-stable-${title === "Release review" ? "markdown" : "html"}`);
    // The explicit Refresh cache action must still load changed source content.
    const changed = title === "Release review" ? "# Manually refreshed review\n\nUpdated source content." : "<h1>Manually refreshed report</h1>";
    fs.writeFileSync(attachments[title].path, changed);
    await pane.locator("summary[aria-label='Attachment actions']").click();
    await pane.locator(`[data-refresh-attachment="${id}"]`).click();
    if (title === "Release review") await pane.getByRole("heading", { name: "Manually refreshed review", exact: true }).waitFor();
    else await pane.locator("iframe").contentFrame().getByRole("heading", { name: "Manually refreshed report" }).waitFor();
    await capture(`attachment-manual-refresh-${title === "Release review" ? "markdown" : "html"}`);
    // Restore the shared fixture for the existing lifecycle and layout checks.
    fs.writeFileSync(attachments[title].path, title === "Release review" ? originalReview : "<h1>Interactive report</h1><script>document.body.dataset.preview = 'ready'</script>");
  }
  const additionalPollResults = [];
  for (const { title, width } of [
    { title: "Notes", width: 1920 },
    { title: "Diagram", width: 1920 },
    { title: "Interactive report", width: 1920 },
  ]) {
    await page.setViewportSize({ width: 1920, height: 900 });
    await page.goto(summaryUrl, { waitUntil: "networkidle" });
    await previewButton(title).waitFor({ state: "visible" });
    await open(title);
    await page.setViewportSize({ width, height: 900 });
    const id = attachments[title].id;
    let attachmentReads = 0;
    const countRead = (request) => {
      if (request.url().includes(`/attachments/${id}`)) attachmentReads += 1;
    };
    page.on("request", countRead);
    await page.evaluate(() => {
      window.pollPreviewNode = document.querySelector(".summary-attachment-preview-pane .attachment-viewer");
      window.pollPreviewScroll = document.querySelector(".summary-attachment-preview-scroll");
      window.pollPreviewScroll.scrollTop = 250;
      window.pollPreviewScrollTop = window.pollPreviewScroll.scrollTop;
      window.pollPreviewDisconnects = 0;
      window.pollPreviewObserver = new MutationObserver((records) => {
        for (const record of records) {
          for (const node of record.removedNodes) {
            if (node === window.pollPreviewNode || node.contains?.(window.pollPreviewNode)) window.pollPreviewDisconnects += 1;
          }
        }
      });
      window.pollPreviewObserver.observe(document.querySelector("#view"), { childList: true, subtree: true });
    });
    if (title === "Interactive report") {
      await pane.locator("iframe").contentFrame().locator("body").waitFor();
      await pane.locator("iframe").contentFrame().locator("body").evaluate((body) => { body.dataset.readerState = "kept-wide-layout"; });
    }
    if (title === "Diagram") await pane.locator("img").evaluate((image) => image.decode());
    for (let cycle = 0; cycle < 3; cycle += 1) {
      await page.evaluate(async () => {
        state.lastShellUpdatedAt = null;
        state.renderedViewHtml = "";
        await refresh({ preserveFocusedWorkspace: true });
      });
    }
    const result = await page.evaluate(() => ({
      sameNode: window.pollPreviewNode === document.querySelector(".summary-attachment-preview-pane .attachment-viewer"),
      disconnects: window.pollPreviewDisconnects,
      scrollBefore: window.pollPreviewScrollTop,
      scrollAfter: document.querySelector(".summary-attachment-preview-scroll").scrollTop,
      imageUrlBefore: window.pollPreviewNode.querySelector("img")?.src || null,
      imageUrlAfter: document.querySelector(".summary-attachment-preview-pane img")?.src || null,
    }));
    if (title === "Interactive report") {
      result.htmlReaderState = await pane.locator("iframe").contentFrame().locator("body").getAttribute("data-reader-state");
    }
    await page.evaluate(() => window.pollPreviewObserver.disconnect());
    page.off("request", countRead);
    result.attachmentReads = attachmentReads;
    additionalPollResults.push({ title, width, ...result });
    await assert(result.sameNode && result.disconnects === 0 && result.scrollBefore === result.scrollAfter && attachmentReads === 0,
      `Global polling refreshed the ${title} preview: ${JSON.stringify({ title, width, ...result })}`);
    if (title === "Notes") await assert(result.scrollBefore > 0, "Plain-text preview did not keep its scroll position");
    if (title === "Diagram") await assert(result.imageUrlBefore === result.imageUrlAfter, "Global polling reloaded the image preview");
    if (title === "Interactive report") await assert(result.htmlReaderState === "kept-wide-layout", "Global polling restarted the HTML document");
    await capture(`attachment-poll-stable-${title.toLowerCase().replaceAll(" ", "-")}-${width}`);
  }
  await page.setViewportSize({ width: 390, height: 844 });
  const mobileAttachmentId = attachments["Interactive report"].id;
  await page.goto(`${baseUrl}/ui#agent/${agentKey}/attachment/${mobileAttachmentId}`, { waitUntil: "networkidle" });
  await page.locator(".agent-attachment-viewer iframe").contentFrame().locator("body").waitFor();
  await page.locator(".agent-attachment-viewer iframe").contentFrame().locator("body").evaluate((body) => { body.dataset.readerState = "kept-mobile"; });
  let mobileAttachmentReads = 0;
  const countMobileAttachmentRead = (request) => {
    if (request.url().includes(`/attachments/${mobileAttachmentId}`)) mobileAttachmentReads += 1;
  };
  page.on("request", countMobileAttachmentRead);
  await page.evaluate(() => {
    window.mobilePollPreview = document.querySelector(".agent-attachment-viewer");
    window.mobilePollDisconnects = 0;
    window.mobilePollObserver = new MutationObserver((records) => {
      for (const record of records) {
        for (const node of record.removedNodes) {
          if (node === window.mobilePollPreview || node.contains?.(window.mobilePollPreview)) window.mobilePollDisconnects += 1;
        }
      }
    });
    window.mobilePollObserver.observe(document.querySelector("#view"), { childList: true, subtree: true });
  });
  for (let cycle = 0; cycle < 3; cycle += 1) {
    await page.evaluate(async () => {
      state.lastShellUpdatedAt = null;
      state.renderedViewHtml = "";
      await refresh();
    });
  }
  const mobilePoll = await page.evaluate(() => ({
    sameNode: window.mobilePollPreview === document.querySelector(".agent-attachment-viewer"),
    disconnects: window.mobilePollDisconnects,
  }));
  mobilePoll.htmlReaderState = await page.locator(".agent-attachment-viewer iframe").contentFrame().locator("body").getAttribute("data-reader-state");
  await page.evaluate(() => window.mobilePollObserver.disconnect());
  page.off("request", countMobileAttachmentRead);
  await assert(mobilePoll.sameNode && mobilePoll.disconnects === 0 && mobileAttachmentReads === 0 && mobilePoll.htmlReaderState === "kept-mobile",
    `Global polling refreshed the standalone mobile preview: ${JSON.stringify({ ...mobilePoll, attachmentReads: mobileAttachmentReads })}`);
  additionalPollResults.push({ title: "Interactive report", width: 390, layout: "standalone attachment", ...mobilePoll, attachmentReads: mobileAttachmentReads });
  await page.setViewportSize({ width: 1920, height: 900 });
  await page.goto(summaryUrl, { waitUntil: "networkidle" });
  await open("Interactive report");
  const htmlId = attachments["Interactive report"].id;
  const htmlPath = attachments["Interactive report"].path;
  const initialHtml = fs.readFileSync(htmlPath, "utf8");
  const writeHtmlAtSize = (heading, size) => {
    const start = `<html><body><h1>${heading}</h1>`;
    const end = "</body></html>";
    fs.writeFileSync(htmlPath, start + " ".repeat(size - Buffer.byteLength(start) - Buffer.byteLength(end)) + end);
  };
  const refreshHtml = async () => {
    await pane.locator("summary[aria-label='Attachment actions']").click();
    await pane.locator(`[data-refresh-attachment="${htmlId}"]`).click();
  };
  writeHtmlAtSize("Five million byte preview", 5_000_000);
  await refreshHtml();
  await pane.locator("iframe.html-attachment-frame").contentFrame().getByRole("heading", { name: "Five million byte preview" }).waitFor();
  const maxHtmlResponse = (await (await page.request.get(`${baseUrl}/attachments/${htmlId}`)).json()).attachment;
  await assert(Buffer.byteLength(maxHtmlResponse.content) === 5_000_000 && !maxHtmlResponse.content_truncated && Object.hasOwn(maxHtmlResponse, "preview_assets"),
    "The client did not receive the inclusive 5,000,000-byte HTML preview payload");
  const htmlFrame = pane.locator("iframe.html-attachment-frame");
  await assert((await htmlFrame.getAttribute("sandbox")).split(/\s+/).sort().join(" ") === "allow-popups allow-scripts",
    "The maximum-size HTML preview lost its sandbox restrictions");
  await capture("attachment-html-five-million-preview");
  writeHtmlAtSize("Over preview limit", 5_000_001);
  await refreshHtml();
  await pane.getByText("This HTML file is too large to preview safely.").waitFor();
  const oversizedHtmlResponse = (await (await page.request.get(`${baseUrl}/attachments/${htmlId}`)).json()).attachment;
  await assert(Buffer.byteLength(oversizedHtmlResponse.content) === 5_000_000 && oversizedHtmlResponse.content_truncated && !Object.hasOwn(oversizedHtmlResponse, "preview_assets"),
    "The server did not return the truncated HTML fallback above the 5,000,000-byte boundary");
  await assert(await pane.locator("iframe.html-attachment-frame").count() === 0,
    "The client rendered an iframe for HTML above the preview limit");
  await capture("attachment-html-over-limit-fallback");
  fs.writeFileSync(htmlPath, initialHtml);
  await page.goto(summaryUrl, { waitUntil: "networkidle" });
  await page.locator(".agent-summary-viewer .summary-outcome-grid").waitFor();
  async function scheduledGlobalPoll() {
    await page.evaluate(async () => {
      const previousSequence = state.resourceRequestSequence;
      state.lastShellUpdatedAt = null;
      schedule(50);
      const deadline = Date.now() + 12_000;
      while (state.resourceRequestSequence === previousSequence || state.refreshInFlight) {
        if (Date.now() > deadline) throw new Error("No completed timer-driven global poll");
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
      if (!state.lastShellUpdatedAt) throw new Error("The global poll did not refresh the shell");
    });
  }
  const countWithoutPreviewBefore = await page.locator(".agent-summary-viewer .summary-outcome-grid").innerText();
  await page.evaluate((key) => { findAgent(key).run_count = 737; }, agentKey);
  await scheduledGlobalPoll();
  const countWithoutPreviewAfter = await page.locator(".agent-summary-viewer .summary-outcome-grid").innerText();
  await assert(countWithoutPreviewAfter === countWithoutPreviewBefore,
    `A global poll changed the open Summary snapshot: ${JSON.stringify({ before: countWithoutPreviewBefore, after: countWithoutPreviewAfter })}`);
  await open("Interactive report");
  await pane.locator("iframe").contentFrame().locator("body").evaluate((body) => { body.dataset.reviewPollState = "kept"; });
  const reviewComposer = page.locator("#composer textarea");
  await reviewComposer.scrollIntoViewIfNeeded();
  await reviewComposer.click();
  await page.keyboard.type("edit");
  await page.keyboard.press("Meta+z");
  const undoBeforePoll = await reviewComposer.inputValue();
  await page.keyboard.press("Meta+Shift+z");
  const redoBeforePoll = await reviewComposer.inputValue();
  await page.evaluate(() => {
    window.reviewPreviewNode = document.querySelector(".summary-attachment-preview-pane");
    window.reviewComposerNode = document.querySelector("#composer textarea");
    window.reviewPreviewDisconnects = 0;
    window.reviewPreviewObserver = new MutationObserver((records) => {
      for (const record of records) {
        for (const node of record.removedNodes) {
          if (node === window.reviewPreviewNode || node.contains?.(window.reviewPreviewNode)) window.reviewPreviewDisconnects += 1;
        }
      }
    });
    window.reviewPreviewObserver.observe(document.querySelector("#view"), { childList: true, subtree: true });
  });
  let reviewAttachmentReads = 0;
  const countReviewAttachmentRead = (request) => {
    if (request.url().includes(`/attachments/${htmlId}`)) reviewAttachmentReads += 1;
  };
  page.on("request", countReviewAttachmentRead);
  await page.evaluate((key) => { findAgent(key).run_count = 738; }, agentKey);
  const countWithPreviewBefore = await page.locator(".agent-summary-viewer .summary-outcome-grid").innerText();
  await assert(countWithPreviewBefore === countWithoutPreviewAfter, "Opening a preview changed the Summary snapshot");
  for (let cycle = 0; cycle < 3; cycle += 1) await scheduledGlobalPoll();
  const reviewPoll = await page.evaluate((agentKey) => ({
    samePreview: window.reviewPreviewNode === document.querySelector(".summary-attachment-preview-pane"),
    previewDisconnects: window.reviewPreviewDisconnects,
    sameComposer: window.reviewComposerNode === document.querySelector("#composer textarea"),
    composerConnected: window.reviewComposerNode?.isConnected === true,
    runCount: document.querySelector(".agent-summary-viewer .summary-outcome-grid")?.innerText.match(/Total Runs\s+(\d+)/i)?.[1],
  }));
  reviewPoll.htmlReaderState = await pane.locator("iframe").contentFrame().locator("body").getAttribute("data-review-poll-state");
  await page.evaluate(() => window.reviewPreviewObserver.disconnect());
  page.off("request", countReviewAttachmentRead);
  await assert(undoBeforePoll === "" && redoBeforePoll === "edit", "The composer undo history did not work before polling");
  await assert(reviewPoll.samePreview && reviewPoll.previewDisconnects === 0,
    `Global polling replaced the open Summary preview: ${JSON.stringify(reviewPoll)}`);
  await assert(reviewPoll.sameComposer && reviewPoll.composerConnected,
    `Global polling replaced the mounted composer: ${JSON.stringify(reviewPoll)}`);
  await assert(String(reviewPoll.runCount) === countWithPreviewBefore.match(/Total Runs\s+(\d+)/i)?.[1],
    `Global polling changed the Summary snapshot with the preview open: ${JSON.stringify(reviewPoll)}`);
  await assert(reviewPoll.htmlReaderState === "kept" && reviewAttachmentReads === 0,
    `Global polling reloaded the HTML preview: ${JSON.stringify({ ...reviewPoll, reviewAttachmentReads })}`);
  await page.locator("#composer textarea").focus();
  await page.keyboard.press("Meta+z");
  const undoAfterPoll = await page.locator("#composer textarea").inputValue();
  await page.keyboard.press("Meta+Shift+z");
  const redoAfterPoll = await page.locator("#composer textarea").inputValue();
  await assert(undoAfterPoll === "" && redoAfterPoll === "edit",
    `Global polling cleared native composer undo history: ${JSON.stringify({ undoAfterPoll, redoAfterPoll })}`);
  const reviewGlobalPollResults = { countWithoutPreviewBefore, countWithoutPreviewAfter, countWithPreviewBefore, ...reviewPoll, reviewAttachmentReads, undoBeforePoll, redoBeforePoll, undoAfterPoll, redoAfterPoll };
  console.log(`review-global-poll-results: ${JSON.stringify(reviewGlobalPollResults)}`);
  await capture("attachment-poll-summary-count-composer-undo");
  console.log(`attachment-poll-results: ${JSON.stringify(pollResults)}`);
  console.log(`attachment-additional-poll-results: ${JSON.stringify(additionalPollResults)}`);
  if (captureDir) fs.writeFileSync(path.join(captureDir, "attachment-poll-results.json"), JSON.stringify({ thirdPanel: pollResults, alternateLayouts: additionalPollResults, summaryAndComposer: reviewGlobalPollResults }, null, 2));
  if (process.env.TYCHO_REMOTE_UI_ATTACHMENT_POLL_ONLY === "1") {
    await assert(errors.length === 0, `Browser errors: ${errors.join("; ")}`);
    console.log("attachment-poll-smoke: ok");
    await page.close();
    return;
  }
  await page.setViewportSize({ width: 1920, height: 1080 });
  await page.goto(summaryUrl, { waitUntil: "networkidle" });
  await open("Release review");
  await page.evaluate((key) => {
    const agent = findAgent(key);
    agent.latest_inquiry = {
      id: "attachment-preview-height-fixture",
      message: "Choose a review action. The attachment remains open beside this form.",
      fields: [{ key: "response", label: "Response", input_type: "multiline", required: true }],
    };
    agent.status = "input_required";
    agent.awaiting_input = true;
    render();
  }, agentKey);
  const fullHeightButton = page.locator(".agent-dock [data-toggle-inquiry-full-screen]");
  await fullHeightButton.waitFor();
  await assert(await fullHeightButton.getAttribute("aria-label") === "Full height" &&
    await fullHeightButton.getAttribute("title") === "Full height" &&
    await fullHeightButton.locator("svg").evaluate((svg) => svg.querySelector('path[d="m8 18 4 4 4-4"]') !== null),
    "Wide split inquiry control did not show the full-height icon and label");
  const focusBeforeButton = async (button) => {
    await button.evaluate((target) => {
      const before = document.createElement("button");
      before.type = "button";
      before.textContent = "Focus start";
      before.style.cssText = "position:absolute;left:-10000px;";
      before.dataset.inquiryFocusStart = "";
      target.before(before);
      before.focus();
    });
    await page.keyboard.press("Tab");
  };
  await focusBeforeButton(fullHeightButton);
  await assert(await fullHeightButton.evaluate((button) => button === document.activeElement), "Keyboard focus did not reach the full-height control");
  const fullHeightControlPosition = await page.evaluate(() => {
    const button = document.querySelector(".agent-dock [data-toggle-inquiry-full-screen]").getBoundingClientRect();
    const banner = document.querySelector(".agent-dock .inquiry-banner").getBoundingClientRect();
    return { topInset: button.top - banner.top, rightInset: banner.right - button.right, bottomInset: banner.bottom - button.bottom };
  });
  // Keep the existing 2 px outline, 2 px offset and 2 px extra clearance.
  await assert(fullHeightControlPosition.topInset >= 6 && fullHeightControlPosition.rightInset >= 6,
    `Full-height control or focus ring is too close to the inquiry card edge: ${JSON.stringify(fullHeightControlPosition)}`);
  await assert(await page.evaluate(() => {
    const button = document.querySelector(".agent-dock [data-toggle-inquiry-full-screen]");
    const style = getComputedStyle(button);
    return style.outlineStyle !== "none" && style.outlineOffset === "2px";
  }), "Full-height control must keep its visible keyboard focus ring");
  await capture("inquiry-normal-split");
  if (captureDir) {
    const clip = await page.evaluate(() => {
      const button = document.querySelector(".agent-dock [data-toggle-inquiry-full-screen]").getBoundingClientRect();
      const banner = document.querySelector(".agent-dock .inquiry-banner").getBoundingClientRect();
      const y = Math.max(0, banner.y - 8);
      return { x: Math.max(0, button.right - 112), y, width: 120, height: Math.min(100, innerHeight - y) };
    });
    await page.screenshot({ path: path.join(captureDir, "inquiry-button-before.png"), clip });
  }
  await page.locator("[data-inquiry-focus-start]").evaluate((node) => node.remove());
  await fullHeightButton.click();
  await page.locator(".inquiry-form-full-height").waitFor();
  await assert(await pane.isVisible(), "Full-height inquiry closed the split attachment preview");
  const fullHeightLayout = await page.evaluate(() => {
    const box = (selector) => {
      const rect = document.querySelector(selector).getBoundingClientRect();
      return { x: rect.x, y: rect.y, width: rect.width, height: rect.height, right: rect.right, bottom: rect.bottom };
    };
    return { dock: box(".agent-dock"), inquiry: box(".inquiry-form-full-height"), preview: box(".summary-attachment-preview-pane"), viewport: { width: innerWidth, height: innerHeight } };
  });
  await assert(fullHeightLayout.inquiry.height > 0.85 * fullHeightLayout.viewport.height &&
    fullHeightLayout.inquiry.x < fullHeightLayout.preview.x && fullHeightLayout.inquiry.right <= fullHeightLayout.preview.x,
    `Full-height inquiry did not fill the left pane beside the attachment: ${JSON.stringify(fullHeightLayout)}`);
  if (captureDir) await page.screenshot({ path: path.join(captureDir, "inquiry-full-height-split.png"), fullPage: false });
  await fullHeightButton.click();
  await page.locator(".inquiry-form-full-height").waitFor({ state: "detached" });
  await assert(await pane.isVisible(), "Exiting full-height inquiry closed the split attachment preview");
  await page.evaluate(() => {
    state.summaryAttachmentPreview = null;
    render();
  });
  const fullScreenButton = page.locator(".agent-dock [data-toggle-inquiry-full-screen]");
  await assert(await fullScreenButton.getAttribute("aria-label") === "Open full-screen inquiry" &&
    await fullScreenButton.locator("svg").evaluate((svg) => svg.querySelector('path[d="M15 3h6v6"]') !== null),
    "Regular layout did not keep the full-screen icon and label");
  const fullScreenPosition = await page.evaluate(() => {
    const button = document.querySelector(".agent-dock [data-toggle-inquiry-full-screen]").getBoundingClientRect();
    const banner = document.querySelector(".agent-dock .inquiry-banner").getBoundingClientRect();
    return { topInset: button.top - banner.top, rightInset: banner.right - button.right, bottomInset: banner.bottom - button.bottom };
  });
  await assert(fullScreenPosition.topInset >= 6 && fullScreenPosition.rightInset >= 6,
    `Regular full-screen control or focus ring is too close to the inquiry card edge: ${JSON.stringify(fullScreenPosition)}`);
  await focusBeforeButton(fullScreenButton);
  await assert(await fullScreenButton.evaluate((button) => button === document.activeElement), "Keyboard focus did not reach the regular full-screen control");
  await assert(await fullScreenButton.evaluate((button) => {
    const style = getComputedStyle(button);
    return style.outlineStyle !== "none" && style.outlineOffset === "2px";
  }), "Regular full-screen control must keep its visible keyboard focus ring");
  await page.locator("[data-inquiry-focus-start]").evaluate((node) => node.remove());
  await previewButton("Release review").focus();
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.querySelector(".summary-attachment-preview-scroll")?.getAttribute("aria-busy") === "false");
  await assert(await pane.locator("h1").innerText() === "Release review", "Markdown did not use the existing renderer");
  await assert(await page.evaluate(() => document.activeElement?.hasAttribute("data-close-summary-attachment-preview")), "Opening did not focus the close control");
  async function measureLayout() {
    return page.evaluate(() => {
      const box = (selector) => {
        const element = document.querySelector(selector);
        if (!element) return null;
        const r = element.getBoundingClientRect();
        return { x: r.x, right: r.right, width: r.width, bottom: r.bottom };
      };
      const shell = document.querySelector(".app-shell");
      return {
        shell: box(".app-shell"), shellMaxWidth: getComputedStyle(shell).maxWidth,
        workspace: box(".agent-workspace"), conversation: box(".agent-conversation-pane"),
        summary: box(".agent-detail-pane"), preview: box(".summary-attachment-preview-pane"),
        split: shell.matches(":has(.content.agent-split-active)"),
        viewport: innerWidth, overflow: document.documentElement.scrollWidth > innerWidth,
      };
    });
  }
  const wideLayouts = [];
  const closedLayouts = [];
  for (const width of [1760, 1920, 2200, 2560]) {
    await page.setViewportSize({ width, height: 1080 });
    const measured = await measureLayout();
    wideLayouts.push(measured);
    const expectedWidth = Math.min(width, 2200);
    await assert(measured.split && measured.shellMaxWidth === "2200px" && Math.abs(measured.shell.width - expectedWidth) < 1 &&
      Math.abs(measured.shell.x - (width - expectedWidth) / 2) < 1,
      `Preview shell does not use available width: ${JSON.stringify(measured)}`);
    await assert(measured.workspace.width >= measured.shell.width - 200 && measured.shell.right - measured.preview.right < 20 &&
      Math.abs(measured.conversation.width + measured.summary.width + measured.preview.width + 24 - measured.workspace.width) < 1,
      `Preview panes leave unused horizontal space: ${JSON.stringify(measured)}`);
    await assert(measured.conversation.width >= 380 && measured.summary.width >= 440 && measured.preview.width >= 440 &&
      measured.conversation.right <= measured.summary.x && measured.summary.right <= measured.preview.x && !measured.overflow,
      `Three readable panes do not fit: ${JSON.stringify(measured)}`);
    await capture(`attachment-preview-wide-${width}`);
    await page.locator("[data-close-summary-attachment-preview]").click();
    const closed = await measureLayout();
    closedLayouts.push(closed);
    await assert(!closed.preview && closed.shellMaxWidth === "1600px" && Math.abs(closed.shell.width - 1600) < 1 &&
      Math.abs(closed.shell.x - (width - 1600) / 2) < 1 && closed.workspace.width <= 1400 && !closed.overflow,
      `Closing preview did not restore split sizing: ${JSON.stringify(closed)}`);
    await open("Release review");
  }
  console.log(`attachment-preview-widths: ${JSON.stringify(wideLayouts)}`);
  await page.setViewportSize({ width: 1920, height: 1080 });
  const layout = await measureLayout();
  await capture("attachment-preview-wide");
  const independentScroll = await page.evaluate(() => {
    const preview = document.querySelector(".summary-attachment-preview-scroll");
    const summary = document.querySelector(".agent-detail-pane");
    const conversation = document.querySelector(".agent-conversation-scroll");
    const before = [summary.scrollTop, conversation.scrollTop, window.scrollY];
    preview.scrollTop = 380;
    return { before, after: [summary.scrollTop, conversation.scrollTop, window.scrollY], preview: preview.scrollTop };
  });
  await assert(independentScroll.preview > 0 && JSON.stringify(independentScroll.before) === JSON.stringify(independentScroll.after), "Preview does not scroll independently");
  await page.evaluate(async () => { await refresh({ force: true, preserveFocusedWorkspace: true }); });
  await assert(await pane.count() === 1 && await pane.locator("h1").innerText() === "Release review", "Polling lost the selected attachment");
  await page.locator(".summary-attachment-preview-scroll").focus();
  await page.keyboard.press("PageDown");
  await assert(await page.evaluate(() => document.activeElement?.classList.contains("summary-attachment-preview-scroll")), "Preview scroll region is not keyboard accessible");
  await page.keyboard.press("Escape");
  await assert(await pane.count() === 0 && await previewButton("Release review").evaluate((button) => button === document.activeElement), "Escape did not close and restore focus");

  await open("Notes");
  await page.locator("[data-close-summary-attachment-preview]").click();
  await assert(await pane.count() === 0, "Close button did not remove the preview");
  await page.evaluate(() => { state.agentDetailViewMode[`${parseRoute().key}:summary`] = "full"; render(); });
  await open("Notes");
  await assert(await page.locator(".agent-conversation-pane").isVisible(), "Preview from Full view hid the Conversation");
  await assert((await pane.innerText()).includes("Plain text preview"), "Text did not render");
  await open("Diagram");
  await assert(await pane.locator("img").evaluate((image) => image.complete && image.naturalWidth > 0 && image.src.startsWith("blob:")), "Image did not use the authenticated blob renderer");
  await open("Interactive report");
  const sandbox = await pane.locator("iframe").getAttribute("sandbox");
  await assert(!sandbox.includes("allow-same-origin") && !(await pane.locator("iframe").getAttribute("srcdoc")).includes("frame-src https:"), "HTML sandbox was weakened");
  await open("External reference");
  await assert(await pane.locator("iframe").count() === 0 && await pane.getByText("Open link", { exact: true }).getAttribute("target") === "_blank", "External content lacks a safe fallback");
  await assert(page.context().pages().length === 1, "Preview opened an external site without a click");
  await open("Download package");
  await assert(await pane.getByText("Download file", { exact: true }).count() >= 1, "Binary download fallback is absent");
  // Repeat an ID while its first request is held, then release the old response last.
  async function assertRepeatedIdRace(title, image = false) {
    const attachment = attachments[title];
    const payload = (await (await page.request.get(`${baseUrl}/attachments/${attachment.id}`)).json());
    const pattern = image ? `**/attachments/${attachment.id}/blob*` : `**/attachments/${attachment.id}`;
    let held;
    let signalHeld;
    const heldReady = new Promise((resolve) => { signalHeld = resolve; });
    let count = 0;
    const response = (stale) => image
      ? { status: 200, contentType: "image/svg+xml", body: `<svg xmlns="http://www.w3.org/2000/svg" width="${stale ? 17 : 29}" height="20"><rect width="100%" height="100%" fill="${stale ? "red" : "blue"}"/></svg>` }
      : { status: 200, contentType: "application/json", body: JSON.stringify({ ...payload, attachment: { ...payload.attachment, content: stale ? "STALE_RESPONSE_A" : "CURRENT_RESPONSE_A" } }) };
    await page.evaluate(() => {
      window.previewRaceSettled = [];
      window.previewRaceOriginalOpen = openSummaryAttachmentPreview;
      openSummaryAttachmentPreview = async (...args) => {
        try { return await window.previewRaceOriginalOpen(...args); }
        finally { window.previewRaceSettled.push(args[0]); }
      };
      window.previewRaceCreatedUrls = [];
      window.previewRaceOriginalCreateUrl = URL.createObjectURL;
      URL.createObjectURL = (blob) => { const url = window.previewRaceOriginalCreateUrl(blob); window.previewRaceCreatedUrls.push(url); return url; };
    });
    await page.route(pattern, async (route) => {
      count += 1;
      if (count === 1) { held = route; signalHeld(); return; }
      await route.fulfill(response(false));
    });
    await previewButton(title).click();
    // Wait for the actual request to be held; UI loading alone precedes image fetches.
    await Promise.race([heldReady, new Promise((_, reject) => setTimeout(() => reject(new Error("First repeated-ID request was not held")), 10_000))]);
    await open("Release review");
    await open(title);
    if (image) await pane.locator("img").evaluate((image) => image.decode());
    const current = await page.evaluate((id) => ({ content: state.attachmentDetails[id]?.content, url: state.attachmentImageUrls[id] }), attachment.id);
    await held.fulfill(response(true));
    await page.waitForFunction((id) => window.previewRaceSettled.filter((item) => item === id).length === 2, attachment.id);
    await page.evaluate(() => render());
    await page.evaluate(async () => { await refresh({ force: true, preserveFocusedWorkspace: true }); render(); });
    if (image) {
      await pane.locator("img").evaluate((image) => image.decode());
      await assert(await pane.locator("img").evaluate((image) => image.naturalWidth === 29), "Delayed repeated-ID image replaced current preview after render/polling");
      await assert(await page.evaluate((value) => state.attachmentImageUrls[value.id] === value.url && window.previewRaceCreatedUrls.length === 1, { id: attachment.id, url: current.url }), "Stale image response allocated or replaced a blob URL");
    } else {
      await assert((await pane.innerText()).includes("CURRENT_RESPONSE_A") && !(await pane.innerText()).includes("STALE_RESPONSE_A"), "Delayed repeated-ID metadata replaced current preview after render/polling");
      await assert(await page.evaluate((id) => state.attachmentDetails[id].content === "CURRENT_RESPONSE_A", attachment.id), "Stale metadata poisoned the shared cache");
    }
    raceResults.push({ kind: image ? "image" : "metadata", sequence: "A -> B -> A; newest response first, delayed response last", ordinaryRender: "current content preserved", polling: "current content preserved", staleBlobAllocated: false });
    await page.unroute(pattern);
    await page.evaluate(() => { window.previewRaceSettled = []; });
    // A late response after leaving the Summary must not reopen its pane.
    let leaving;
    let signalLeaving;
    const leavingReady = new Promise((resolve) => { signalLeaving = resolve; });
    await page.route(pattern, (route) => { leaving = route; signalLeaving(); });
    await previewButton(title).click();
    await Promise.race([leavingReady, new Promise((_, reject) => setTimeout(() => reject(new Error("Leaving request was not held")), 10_000))]);
    await page.goto(`${baseUrl}/ui#agent/${otherAgentKey}`, { waitUntil: "domcontentloaded" });
    await leaving.fulfill(response(true));
    await page.waitForFunction((id) => window.previewRaceSettled.includes(id), attachment.id);
    await page.unroute(pattern);
    await page.evaluate(() => { openSummaryAttachmentPreview = window.previewRaceOriginalOpen; URL.createObjectURL = window.previewRaceOriginalCreateUrl; });
    await page.evaluate(() => render());
    await assert(await pane.count() === 0, "A late response reopened the preview after agent navigation");
    await page.goto(summaryUrl, { waitUntil: "networkidle" });
  }
  await assertRepeatedIdRace("Notes");
  await assertRepeatedIdRace("Diagram", true);

  fs.unlinkSync(attachments["Missing report"].path);
  await open("Missing report");
  await assert(/not readable|not found/i.test(await pane.innerText()), "Missing file has no useful error");

  // A failed metadata request must replace old content, not retain the old preview.
  await page.route(`**/attachments/${attachments.Notes.id}`, (route) => route.fulfill({ status: 500, contentType: "application/json", body: JSON.stringify({ error: "Preview service unavailable" }) }));
  await open("Notes");
  await assert((await pane.innerText()).includes("Attachment unavailable") && !(await pane.innerText()).includes("Release review"), "Failed load retained old content");
  await page.unroute(`**/attachments/${attachments.Notes.id}`);

  await open("Release review");
  await page.goto(`${baseUrl}/ui#agent/${agentKey}/summary/preview-prior`, { waitUntil: "networkidle" });
  await assert(await pane.count() === 0, "Run selection retained a preview");
  await page.goto(summaryUrl, { waitUntil: "networkidle" });
  await open("Release review");
  await page.goto(`${baseUrl}/ui#agent/${otherAgentKey}`, { waitUntil: "networkidle" });
  await assert(await pane.count() === 0, "Agent selection retained a preview");

  await page.goto(summaryUrl, { waitUntil: "networkidle" });
  await open("Release review");
  await page.evaluate(() => { findAgent(parseRoute().key).run_count += 1; syncFocusedSummaryFreshness(findAgent(parseRoute().key)); });
  await assert(await pane.count() === 1, "Global status changes cleared the open preview snapshot");
  await page.evaluate(() => { findAgent(parseRoute().key).current_run_id = "deliberate-new-context"; render(); });
  await assert(await pane.count() === 0, "Deliberate context change retained a stale preview");

  // Verify the exact boundary and resize into the existing detail view.
  await page.goto(summaryUrl, { waitUntil: "networkidle" });
  const resizedLayouts = [];
  for (const width of [1759, 1440, 390]) {
    await page.setViewportSize({ width: 1920, height: 1080 });
    await page.goto(summaryUrl, { waitUntil: "networkidle" });
    await open("Release review");
    await page.setViewportSize({ width, height: 900 });
    await page.waitForFunction(() => document.querySelector(".agent-workspace")?.clientWidth >= 1284 ? document.querySelector(".agent-workspace")?.dataset.visiblePanels === "conversation summary preview" : document.querySelector(".agent-workspace")?.dataset.visiblePanels !== "conversation summary preview");
    const narrow = await measureLayout();
    resizedLayouts.push(narrow);
    await assert(!narrow.overflow && narrow.shell.width <= width &&
      await page.evaluate(() => parseRoute().type === "agentSummary" && Boolean(state.summaryAttachmentPreview)),
      `Resize lost selection or overflowed: ${JSON.stringify(narrow)}`);
    await page.setViewportSize({ width: 1920, height: 1080 });
    await page.waitForFunction(() => document.querySelector(".agent-workspace")?.dataset.visiblePanels === "conversation summary preview");
    await assert(await pane.isVisible(), "Resize back to wide lost the preview");
  }

  for (const [name, width, height] of [["normal", 1320, 900], ["mobile", 390, 844]]) {
    await page.setViewportSize({ width, height });
    await page.goto(summaryUrl, { waitUntil: "networkidle" });
    await previewButton("Release review").waitFor({ state: "visible" });
    await previewButton("Release review").scrollIntoViewIfNeeded();
    await assert(!(await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)), `${name} Summary has horizontal overflow`);
    await capture(`attachment-summary-${name}`);
    const originalOpen = page.locator(".agent-detail-pane .summary-attachment-row").filter({ hasText: "Release review" });
    await assert((await originalOpen.getAttribute("href")).includes(`/attachment/${attachments["Release review"].id}`), "Existing open action changed");
    await assert(await page.locator(`.agent-detail-pane [data-download-attachment="${attachments["Release review"].id}"]`).count() === 1, "Existing download action is absent");
    await previewButton("Release review").click();
    if (name === "mobile") {
      await page.waitForURL(/\/attachment\//);
      await page.locator(".agent-attachment-viewer h1").waitFor();
      await assert(await pane.count() === 0, "Mobile detail fallback changed");
    } else {
      await page.waitForFunction(() => document.querySelector(".summary-attachment-preview-scroll")?.getAttribute("aria-busy") === "false");
      await assert(await pane.isVisible() && !(await page.locator(".agent-conversation-pane").isVisible()), "Constrained desktop must show Summary and new attachment");
    }
    await assert(!(await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)), `${name} detail has layout errors`);
    await capture(`attachment-detail-${name}`);
  }
  await assert(errors.length === 0, `Browser errors: ${errors.join("; ")}`);
  if (captureDir) fs.writeFileSync(path.join(captureDir, "attachment-preview-results.json"), JSON.stringify({ layout, wideLayouts, closedLayouts, resizedLayouts, independentScroll, raceResults, errors, tested: ["1920", "2200", "2560", "closed at each wide width", "1760", "1759", "1440", "1320", "390", "keyboard", "polling", "run/agent lifecycle", "secure renderers", "missing file", "metadata failure", "repeated-ID metadata/image races after render/polling", "delayed response after navigation"] }, null, 2));
  console.log(`attachment-preview-smoke: ok ${JSON.stringify(layout)}`);
  await page.close();
};
