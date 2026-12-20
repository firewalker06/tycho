"use strict";

const { readCatalog, writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { fixture, pin } = require("../support/attachment_fixture.cjs");
const { browserContext } = require("./original_access.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [mode, target] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(mode) && target,
  "Usage: shell_surfaces_browser.cjs --original REPO | --ruby SERVER_RB | --binary EXECUTABLE");
const original = mode === "--original";
const draft = "Keep this draft, including its selection.\nA second line.";
const heading = "Collected the attachment examples.";

async function bounds(panel) {
  await panel.waitFor();
  return panel.evaluate(async element => {
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const { left, top, right, bottom } = element.getBoundingClientRect();
    const points = [[left + 6, top + 6], [right - 6, top + 6], [left + 6, bottom - 6], [right - 6, bottom - 6]];
    const style = getComputedStyle(element);
    return { left, top, right, bottom, width: visualViewport.width, height: visualViewport.height,
      overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
      hit: points.every(([x, y]) => element.contains(document.elementFromPoint(x, y))),
      background: style.backgroundColor, foreground: style.color, motion: style.animationDuration };
  });
}

function checkBounds(facts, inset = 0) {
  assert(facts.left >= -1 && facts.right <= facts.width + 1 && facts.top >= -1 && facts.bottom <= facts.height + 1, JSON.stringify(facts));
  assert(facts.left >= inset - 1 && facts.right <= facts.width - inset + 1, JSON.stringify(facts));
  assert.equal(facts.overflow, 0, JSON.stringify(facts));
  assert(facts.hit, JSON.stringify(facts));
}

async function checkFocus(control, ring = false) {
  await control.waitFor();
  const focus = await control.evaluate(async el => {
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const css = getComputedStyle(el);
    return { active: el === document.activeElement, style: css.outlineStyle, width: parseFloat(css.outlineWidth) };
  });
  assert(focus.active && (!ring || focus.width >= 2 && focus.style !== "none"), JSON.stringify(focus));
  return focus;
}

async function checkSafeArea(control, insets, focused = false) {
  await control.waitFor();
  if (focused) await checkFocus(control, true);
  const facts = await control.evaluate((element, safe) => {
    const rect = element.getBoundingClientRect();
    const view = visualViewport;
    const style = getComputedStyle(element);
    const ring = style.outlineStyle === "none" ? 0 : Math.max(0, parseFloat(style.outlineWidth) + parseFloat(style.outlineOffset));
    return {
      left: rect.left - ring - (view.offsetLeft + (safe?.left || 0)),
      right: view.offsetLeft + view.width - (safe?.right || 0) - rect.right - ring,
      top: rect.top - ring - (view.offsetTop + (safe?.top || 0)),
      bottom: view.offsetTop + view.height - (safe?.bottom || 0) - rect.bottom - ring,
    };
  }, insets);
  assert(Object.values(facts).every(gap => gap >= -1), JSON.stringify(facts));
}

async function checkConversationActions(page, insets) {
  const trigger = page.locator("#task-conversation-actions > summary");
  const menu = page.getByRole("menu", { name: "Conversation actions" });
  await trigger.focus();
  await page.keyboard.press("Enter");
  await checkSafeArea(trigger, insets, true);
  await checkSafeArea(menu, insets);
  await page.keyboard.press("Home");
  await checkSafeArea(menu.getByRole("menuitem", { name: "Refresh conversation" }), insets, true);
  await page.keyboard.press("End");
  await checkSafeArea(menu.getByRole("menuitem", { name: "Archive agent", exact: true }), insets, true);
  await page.keyboard.press("Control+k");
  const switcher = page.getByRole("dialog", { name: "Agent switcher" });
  await menu.waitFor({ state: "hidden" });
  await checkSafeArea(switcher, insets);
  await checkSafeArea(switcher.getByRole("searchbox"), insets, true);
  await page.keyboard.press("Escape");
  await switcher.waitFor({ state: "hidden" });
  await checkSafeArea(trigger, insets, true);
}

async function stripFacts(strip) {
  return strip.evaluate(el => {
    const css = getComputedStyle(el);
    const groups = [el, ...el.querySelectorAll(":scope > [data-agent-panel-controls], :scope > [data-agent-extra-controls]")];
    const items = groups.flatMap(group => [...group.querySelectorAll(":scope > :is(a, button), :scope > details > summary")])
      .filter(item => item.getClientRects().length && getComputedStyle(item).position !== "absolute");
    return { scroll: el.scrollLeft, max: el.scrollWidth - el.clientWidth, tab: el.getAttribute("tabindex"),
      mask: css.maskImage, bar: css.scrollbarWidth,
      items: items.map(item => ({ label: item.textContent.trim(), y: item.getBoundingClientRect().y,
        height: item.getBoundingClientRect().height, wrap: getComputedStyle(item).whiteSpace })) };
  });
}

async function scrollStrip(page, strip, touchSession) {
  await strip.waitFor();
  await strip.scrollIntoViewIfNeeded();
  let facts = await stripFacts(strip);
  const centers = facts.items.map(item => item.y + item.height / 2);
  assert(facts.items.length >= 3 && Math.max(...centers) - Math.min(...centers) <= 2, JSON.stringify(facts));
  assert(facts.items.every(item => item.height >= 38), JSON.stringify(facts));
  if (!facts.max) {
    assert.equal(facts.tab, null);
    return facts;
  }
  assert.equal(facts.tab, "0");
  assert.equal(facts.bar, "none");
  await strip.focus();
  await page.keyboard.press("Home");
  assert.equal((await stripFacts(strip)).scroll, 0);
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(el => el.scrollLeft > 0, await strip.elementHandle());
  await page.keyboard.press("End");
  await page.waitForFunction(el => Math.abs(el.scrollLeft - (el.scrollWidth - el.clientWidth)) <= 1 && getComputedStyle(el).maskImage !== "none", await strip.elementHandle());
  facts = await stripFacts(strip);
  assert(Math.abs(facts.scroll - facts.max) <= 1 && facts.mask.includes("linear-gradient"), JSON.stringify(facts));
  await checkFocus(strip, true);
  if (touchSession) {
    await page.keyboard.press("Home");
    await strip.scrollIntoViewIfNeeded();
    facts.touch = await swipeStrip(page, strip, touchSession);
  }
  return facts;
}

async function swipeStrip(page, strip, session) {
  const frames = () => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  await frames();
  const before = await strip.evaluate(el => {
    const box = el.getBoundingClientRect();
    const x = Math.floor(box.right - 18);
    const y = Math.floor(box.top + box.height / 2);
    const hit = document.elementFromPoint(x, y);
    const observer = new AbortController();
    const events = [];
    window.actionStripTouch = { el, events, observer };
    for (const type of ["touchstart", "touchmove", "touchend", "touchcancel", "scroll"]) {
      el.addEventListener(type, () => events.push({ type, left: el.scrollLeft }), { passive: true, signal: observer.signal });
    }
    return { x, y, hit: hit?.tagName, hitStrip: el.contains(hit), left: el.scrollLeft, pageTop: scrollY,
      dockTop: document.getElementById("task-agent-dock").scrollTop };
  });
  assert(before.hitStrip && before.left === 0, JSON.stringify(before));
  const dispatch = (type, x) => session.send("Input.dispatchTouchEvent", {
    type, touchPoints: x === undefined ? [] : [{ x, y: before.y }],
  });
  await dispatch("touchStart", before.x);
  await frames();
  for (let step = 1; step <= 5; step++) {
    await dispatch("touchMove", before.x - step * 25);
    await frames();
  }
  await dispatch("touchEnd");
  await frames();
  const after = await strip.evaluate(el => {
    const { el: start, events, observer } = window.actionStripTouch;
    observer.abort();
    delete window.actionStripTouch;
    return { sameStrip: el === start, left: el.scrollLeft, pageTop: scrollY,
      dockTop: document.getElementById("task-agent-dock").scrollTop, events };
  });
  const proof = JSON.stringify({ before, after });
  assert(after.sameStrip && after.left > 1, proof);
  assert.equal(after.pageTop, before.pageTop, proof);
  assert.equal(after.dockTop, before.dockTop, proof);
  assert(after.events.some(event => event.type === "touchstart") && after.events.some(event => event.type === "touchmove") &&
     after.events.some(event => event.type === "scroll" && event.left > 1), proof);
  return { before, after };
}

async function checkRunning(browser, vm, key) {
  vm.write("hold-later", "");
  const response = await vm.request(`/agents/${encodeURIComponent(key)}/messages`, { method: "POST", data: {
    prompt: "Collect the later attachment.", start: true, client_request_id: randomUUID(),
  } });
  assert(response.ok, await response.text());
  try {
    for (const [width, height] of [[480, 320], [844, 390], [320, 740]]) {
      const context = await browserContext(browser, vm.base, width, height, { hasTouch: true, isMobile: true });
      try {
        await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
        const page = await context.newPage();
        await page.goto(vm.base + "/ui#agent/" + encodeURIComponent(key));
        const stop = page.locator(original ? "[data-agent-floating-actions]" : ".task-turn-actions")
          .getByRole("button", { name: "Stop", exact: true });
        await stop.waitFor({ timeout: 12000 });
        await stop.scrollIntoViewIfNeeded();
        const geometry = await bounds(stop);
        checkBounds(geometry);
        let retained;
        if (!original && width === 320) {
          const strip = page.locator("[aria-label='Side Conversations'][data-action-strip]");
          await strip.scrollIntoViewIfNeeded();
          await strip.focus();
          await page.keyboard.press("ArrowRight");
          const before = (await stripFacts(strip)).scroll;
          assert(before > 0);
          vm.write("release-later", "");
          await page.getByText("Collected the later attachment.", { exact: true }).first().waitFor();
          const after = (await stripFacts(strip)).scroll;
          assert(Math.abs(before - after) <= 2, `The agent refresh moved its shortcut scroll from ${before} to ${after}`);
          await checkFocus(strip, true);
          retained = { before, after };
        }
        console.log(JSON.stringify({ mode, running: true, width, height, stop: geometry, retained }));
      } finally { await context.close(); }
    }
  } finally {
    vm.write("release-later", "");
  }
  await vm.completed(key, 2);
}

async function check(browser, vm, key, width, height, colorScheme, reducedMotion) {
  const touch = width < 900;
  const context = await browserContext(browser, vm.base, width, height, { colorScheme, reducedMotion, hasTouch: touch, isMobile: touch });
  try {
    await context.addInitScript(({ token, colorScheme }) => {
      localStorage.setItem("hq.remote.token", token);
      if (colorScheme) localStorage.setItem("hq.remote.appearance", colorScheme);
    }, { token: vm.token, colorScheme });
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    const insets = width === 480 || width === 844 ? { top: 8, left: 24, right: 24, bottom: 12 } :
      width === 740 ? { top: 5, left: 10, right: 48, bottom: 39 } : null;
    const touchSession = touch ? await context.newCDPSession(page) : null;
    if (touchSession) {
      // CDP native scrolling must fit inside Chrome's content area as well as the emulated viewport.
      const { windowId, bounds } = await touchSession.send("Browser.getWindowForTarget");
      await touchSession.send("Browser.setWindowBounds", { windowId, bounds: {
        width: Math.max(bounds.width, width + 120), height: Math.max(bounds.height, height + 160),
      } });
      if (insets) await touchSession.send("Emulation.setSafeAreaInsetsOverride", { insets });
    }
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const hash = "#agent/" + encodeURIComponent(key);
    await page.goto(vm.base + "/ui" + hash);
    const prompt = page.locator(original ? "#prompt-input" : "#task-composer textarea");
    const confirmed = page.locator(original ? "#confirmation-dialog" : ".attachment-confirm");
    const nav = page.locator(original ? ".app-header" : "header").first();
    await page.getByText(heading, { exact: true }).first().waitFor();
    await prompt.waitFor();
    await page.waitForFunction(theme => document.documentElement.dataset.appearance === theme, colorScheme);
    assert(await page.evaluate(motion => matchMedia(`(prefers-reduced-motion: ${motion})`).matches, reducedMotion));
    assert.deepEqual(await page.evaluate(() => [visualViewport.width, visualViewport.height]), [width, height]);
    if (!original) await checkConversationActions(page, insets);
    const activate = control => touch ? control.tap() : control.click();
    const disclosure = page.locator(original ? "[data-toggle-attachments]" : "#task-editor-attachments summary");
    const flyout = page.locator(original ? "[data-attachment-flyout]" : "#task-editor-attachments [popover]");
    const openAttachments = () => activate(disclosure);
    await prompt.fill(draft);
    await prompt.evaluate(el => el.setSelectionRange(5, 12));
    let strip;
    if (!original) {
      const promptActions = await scrollStrip(page, page.getByRole("group", { name: "Prompt actions" }), touchSession);
      const agentViews = await scrollStrip(page, page.locator("[aria-label='Side Conversations'][data-action-strip]"), touchSession);
      strip = { promptActions, agentViews };
      if (width <= 390) assert(agentViews.max > 1, JSON.stringify(agentViews));
    }

    await openAttachments();
    const flyoutGeometry = await bounds(flyout);
    checkBounds(flyoutGeometry, !original && insets ? insets.left : 0);
    if (!original) assert.equal(flyoutGeometry.motion, reducedMotion === "reduce" ? "0s" : "0.12s");
    await page.setViewportSize({ width: width + 16, height });
    checkBounds(await bounds(flyout));
    await page.setViewportSize({ width, height });
    const item = flyout.locator(original ? "[data-attachment-type-filter]" : "[data-attachment-filter]").first();
    if (original) await item.focus();
    else {
      await disclosure.focus();
      await page.keyboard.press("Home");
      await checkFocus(item, true);
      await page.keyboard.press("End");
      await checkFocus(flyout.locator("a[href], button:enabled").last(), true);
    }
    await page.keyboard.press("Escape");
    await flyout.waitFor({ state: "hidden" });
    await checkFocus(disclosure, true);
    await openAttachments();
    await flyout.waitFor();
    await nav.click({ position: { x: 12, y: 2 } });
    await flyout.waitFor({ state: "hidden" });
    if (!original && width === 390 && reducedMotion === "no-preference") {
      await openAttachments();
      await item.focus();
      await page.keyboard.press("Control+k");
      const switcher = page.locator("#agent-switcher");
      await switcher.getByRole("searchbox").waitFor();
      await flyout.waitFor({ state: "hidden" });
      await page.keyboard.press("Escape");
      await switcher.waitFor({ state: "hidden" });
      await checkFocus(disclosure, true);

      await disclosure.evaluate(trigger => {
        trigger.click();
        trigger.dispatchEvent(new KeyboardEvent("keydown", { key: "k", ctrlKey: true, bubbles: true, cancelable: true }));
      });
      await switcher.getByRole("searchbox").waitFor();
      await flyout.waitFor({ state: "hidden" });
      assert.equal(await disclosure.evaluate(trigger => trigger.parentElement.open), false);
      await page.keyboard.press("Escape");
      await switcher.waitFor({ state: "hidden" });
      await checkFocus(disclosure, true);
    }

    const wideEditor = width >= 900;
    const expand = page.getByRole("button", { name: wideEditor ? "Expand editor to panel height" : "Open full-screen editor", exact: true });
    await activate(expand);
    const editor = wideEditor
      ? page.locator(original ? ".composer-full-height" : "#task-composer-slot[data-expanded]")
      : page.getByRole("dialog", { name: "Full-screen editor", exact: true });
    await editor.waitFor();
    const panelPreview = !original && wideEditor;
    if (panelPreview) {
      assert.equal(await page.locator("#task-editor").isVisible(), false);
      await checkFocus(prompt, true);
      await page.keyboard.press("Escape");
      await editor.waitFor({ state: "hidden" });
      await checkFocus(prompt, true);
      assert.deepEqual(await prompt.evaluate(el => [el.selectionStart, el.selectionEnd]), [5, 12]);
    }
    const editorTrigger = original || panelPreview ? disclosure : editor.locator(".attachment-collection > summary");
    const editorFlyout = original || panelPreview ? flyout : editor.locator(".attachment-collection > [popover]");
    if (editorTrigger === disclosure) await openAttachments();
    else await activate(editorTrigger);
    checkBounds(await bounds(editorFlyout), !original && insets ? insets.left : 0);
    let actions;
    let preview;
    if (original) {
      await activate(editorFlyout.locator("[data-delete-attachment]").first());
    } else {
      await activate(editorFlyout.getByRole("link", { name: /Field notes/ }).first());
      preview = page.locator(panelPreview ? "#task-attachment-preview" : "#task-editor-preview");
      await preview.getByRole("heading", { name: "Field notes", exact: true }).waitFor();
      actions = preview.locator(".attachment-actions > summary");
      await activate(actions);
      checkBounds(await bounds(preview.locator(".attachment-actions > [popover]")));
      await activate(preview.getByRole("button", { name: "Delete attachment", exact: true }));
    }
    const dialog = await bounds(confirmed);
    checkBounds(dialog);
    const cancel = confirmed.getByRole("button", { name: "Cancel", exact: true });
    await checkFocus(cancel);
    if (!original) {
      const reply = page.waitForResponse(response => {
        const url = new URL(response.url());
        return response.ok() && url.pathname.startsWith("/ui/fragments/agents/") &&
          url.searchParams.has("attachment") && url.searchParams.get("embedded") === "1";
      });
      await page.evaluate(() => {
        dispatchEvent(new PageTransitionEvent("pagehide"));
        dispatchEvent(new PageTransitionEvent("pageshow"));
      });
      await (await reply).finished();
      await bounds(confirmed);
      await checkFocus(cancel);
    }
    await page.keyboard.press("Tab");
    assert(await confirmed.evaluate(el => el.contains(document.activeElement)), "The top dialog keeps keyboard focus");
    const touchCancel = width === 390 && reducedMotion === "reduce";
    if (original || touchCancel) await activate(cancel);
    else await page.keyboard.press("Escape");
    await confirmed.waitFor({ state: "hidden" });
    if (original) {
      if (await editorFlyout.isVisible()) {
        await page.keyboard.press("Escape");
        await editorFlyout.waitFor({ state: "hidden" });
        await checkFocus(editorTrigger);
      }
    } else {
      await checkFocus(actions, !touchCancel);
      await preview.waitFor();
      if (panelPreview) await activate(preview.getByRole("button", { name: "Close preview", exact: true }));
      else await page.keyboard.press("Escape");
      await preview.waitFor({ state: "hidden" });
      if (!panelPreview) await checkFocus(editorTrigger, true);
    }
    if (!panelPreview) {
      await editor.waitFor();
      if (original && wideEditor) await activate(page.getByRole("button", { name: "Collapse editor", exact: true }));
      else await page.keyboard.press("Escape");
      await editor.waitFor({ state: "hidden" });
    }
    assert.equal(await prompt.inputValue(), draft);
    assert.equal(new URL(page.url()).hash, hash);
    if (!original && !panelPreview) {
      await checkFocus(prompt, true);
      assert.deepEqual(await prompt.evaluate(el => [el.selectionStart, el.selectionEnd]), [5, 12]);
    }

    await page.goto(vm.base + "/ui#schedules");
    await page.getByText("Surface fixture schedule", { exact: true }).waitFor();
    const schedule = page.locator(original ? ".schedule-action-menu" : ".schedule-row-actions details");
    const scheduleTrigger = schedule.locator("summary");
    const scheduleMenu = schedule.locator(original ? ".schedule-action-popover" : "[popover]");
    await activate(scheduleTrigger);
    const scheduleGeometry = await bounds(scheduleMenu);
    const referenceScheduleClipped = original && height <= 390 && scheduleGeometry.bottom > height + 1;
    if (referenceScheduleClipped) {
      assert.equal(scheduleGeometry.overflow, 0);
      assert(scheduleGeometry.top >= 0 && scheduleGeometry.top < height &&
        scheduleGeometry.left >= -1 && scheduleGeometry.right <= width + 1, JSON.stringify(scheduleGeometry));
    } else checkBounds(scheduleGeometry, !original && insets ? insets.left : 0);
    await scheduleMenu.getByText("Edit schedule", { exact: true }).waitFor();
    if (!original) {
      await scheduleTrigger.focus();
      await page.keyboard.press("Home");
      await checkFocus(scheduleMenu.getByRole("menuitem", { name: "Run now", exact: true }), true);
      await page.keyboard.press("End");
      const lastAction = scheduleMenu.getByRole("menuitem", { name: "Delete schedule", exact: true });
      await checkFocus(lastAction, true);
      const lowerEdge = await lastAction.evaluate(control => {
        const menu = control.closest("[popover]");
        const rect = control.getBoundingClientRect();
        const style = getComputedStyle(control);
        const ring = Math.max(0, parseFloat(style.outlineWidth) + parseFloat(style.outlineOffset));
        const clipBottom = menu.getBoundingClientRect().top + menu.clientTop + menu.clientHeight;
        const hit = document.elementFromPoint(rect.left + rect.width / 2, rect.bottom - 2);
        return { actionBottom: rect.bottom, clipBottom, ring, reachable: control.contains(hit) };
      });
      assert(lowerEdge.actionBottom + lowerEdge.ring <= lowerEdge.clipBottom + 1 && lowerEdge.reachable,
        JSON.stringify(lowerEdge));
    }
    await page.keyboard.press("Escape");
    await scheduleMenu.waitFor({ state: "hidden" });
    if (!original) await checkFocus(scheduleTrigger, true);
    assert.deepEqual(errors, []);
    return { width, height, colorScheme, reducedMotion, insets, flyout: flyoutGeometry, dialog, strip, schedule: scheduleGeometry, referenceScheduleClipped };
  } finally {
    await context.close();
  }
}

(async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "shell-surfaces-"));
  let vm;
  let browser;
  try {
    let product = path.resolve(target);
    if (original) {
      product = path.join(root, "reference");
      fs.mkdirSync(product);
      const archive = path.join(root, "reference.tar");
      execFileSync("git", ["-C", target, "archive", "-o", archive, pin, "bin", "lib", "config",
        "test/browser/project_creation_server.rb", "test/support/test_environment.rb", "Gemfile", "Gemfile.lock"]);
      execFileSync("tar", ["-xf", archive, "-C", product]);
    }
    vm = await fixture(original ? "--reference" : mode, product);
    for (const relative of ["hq.yml", "state/catalog.json"]) {
      const record = path.join(vm.root, relative);
      const local = relative === "state/catalog.json";
      const data = JSON.parse(local ? readCatalog(record) : fs.readFileSync(record, "utf8"));
      data.projects[0].name = "Atlas internal integration workspace";
      if (local) writeCatalog(record, JSON.stringify(data));
      else fs.writeFileSync(record, JSON.stringify(data));
    }
    await vm.start();
    const key = await vm.create("Surface check");
    const saved = await vm.completed(key);
    assert(saved.attachments.length >= 7);
    const { conversation } = await vm.json("/agents/" + key + "/conversation");
    assert(conversation.some(block => block.role === "assistant" && block.content.includes(heading)));
    const schedule = await vm.request("/schedules", { method: "POST", data: { key: "surface-schedule",
      name: "Surface fixture schedule", project_key: "atlas", cron: "0 9 * * 1-5", timezone: "UTC",
      agent: "codex", message: "Confirm the schedule surfaces." } });
    assert(schedule.ok, await schedule.text());
    browser = await chromium.launch({ channel: "chrome" });
    const viewports = [[320, 740], [390, 844], [480, 320], [640, 360], [740, 320], [844, 390], [900, 700], [1440, 900]];
    const selected = process.env.SHELL_SURFACES_VIEWPORT;
    const sizes = selected ? viewports.filter(size => size.join("x") === selected) : viewports;
    assert(sizes.length, "SHELL_SURFACES_VIEWPORT must match a supported size");
    for (const [width, height] of sizes) {
      const themes = new Map();
      for (const colorScheme of ["light", "dark"]) {
        for (const reducedMotion of ["reduce", "no-preference"]) {
          try {
            const report = await check(browser, vm, key, width, height, colorScheme, reducedMotion);
            themes.set(colorScheme, [report.flyout.background, report.flyout.foreground,
              report.schedule.background, report.schedule.foreground]);
            console.log(JSON.stringify({ mode, ...report }));
          } catch (error) {
            throw Error(`${mode} ${width}×${height} ${colorScheme} ${reducedMotion}`, { cause: error });
          }
        }
      }
      assert.notDeepEqual(themes.get("light"), themes.get("dark"), `Both themes render the same colors at ${width}×${height}`);
    }
    if (!selected) await checkRunning(browser, vm, key);
  } finally {
    await browser?.close();
    await vm?.stop();
    if (vm) fs.rmSync(vm.root, { recursive: true, force: true });
    fs.rmSync(root, { recursive: true, force: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
