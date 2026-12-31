"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { browserContext, run, VIEWPORTS } = require("./original_access.cjs");

const tabs = [["now", "Needs attention"], ["agents", "Agents"], ["schedules", "Schedules"], ["settings", "Settings"]];
const navigationViewports = VIEWPORTS.map(([width, height]) => [width, width === 320 ? 740 : height]);

async function checkNavigation(browser, { base }, original, width, height) {
  const narrow = width < 1100;
  const context = await browserContext(browser, base, width, height, { permissions: ["clipboard-read", "clipboard-write"] });
  await context.addInitScript(() => sessionStorage.setItem("hq.remote.agentSort", "project_asc"));
  const page = await context.newPage();
  page.setDefaultTimeout(10000);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const nav = page.getByRole("navigation", { name: "Primary navigation" });
  const control = name => nav.getByRole(original ? "button" : "link", { name, exact: true });
  const moreSelector = original ? "#header-more-button" : "#shell-more summary";
  const more = page.locator(moreSelector);
  const navTarget = page.locator(original ? "#bottom-nav" : "#primary-nav");
  const mobileSettings = page.locator(original ? "[data-open-settings]" : "#more-settings").filter({ visible: true });
  const settingsRail = page.locator(original ? ".sidebar-settings-link" : "#rail-settings");
  const back = page.getByRole(original ? "button" : "link", { name: "Back", exact: true });
  const close = page.getByRole(original ? "button" : "link", { name: "Close detail view", exact: true });
  const frames = () => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  const activate = item => narrow ? item.tap() : item.click();

  async function current(route, title) {
    await page.getByRole("heading", { name: title, exact: true, level: 1 }).waitFor();
    if (route !== "settings") {
      const name = route[0].toUpperCase() + route.slice(1);
      assert.equal(await control(name).getAttribute("aria-current"), "page");
      assert.equal(await nav.locator('[aria-current="page"]').count(), 1);
    } else if (!narrow) {
      assert.equal(await settingsRail.getAttribute("aria-current"), "page");
    }
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1), true);
  }

  async function tabTo(target) {
    // Let the destination's queued focus and layout updates finish before tabbing.
    await frames();
    let observation;
    for (let step = 0; step < 100; ++step) {
      await page.keyboard.press("Tab");
      observation = await target.evaluate(async element => {
        const name = control => control?.getAttribute("aria-label") || control?.id || control?.localName;
        const read = () => {
          const active = document.activeElement;
          const style = getComputedStyle(element);
          return { active: name(active), focused: active === element, connected: element.isConnected,
            focusVisible: element.matches(":focus-visible"), outlineStyle: style.outlineStyle,
            outlineWidth: parseFloat(style.outlineWidth) };
        };
        const target = name(element);
        const first = read();
        if (!first.focused) return { target, first };

        const bounds = () => {
          const { x, y, width, height } = element.getBoundingClientRect();
          return [x, y, width, height].join(",");
        };
        const start = performance.now();
        let previous = bounds();
        let stableFrames = 0;
        while (performance.now() - start < 2500) {
          await new Promise(requestAnimationFrame);
          const current = bounds();
          stableFrames = current === previous ? stableFrames + 1 : 0;
          if (!element.isConnected || stableFrames === 2) {
            return { target, first, settled: read(), layoutStable: stableFrames === 2 };
          }
          previous = current;
        }
        return { target, first, settled: read(), layoutStable: false };
      });
      if (!observation.first.focused) continue;

      const { settled, layoutStable } = observation;
      const evidence = JSON.stringify({ width, height, ...observation });
      assert(settled.connected, `Focused control was detached: ${evidence}`);
      assert(layoutStable && settled.focused, `Focus did not settle on the same control: ${evidence}`);
      assert(settled.focusVisible && settled.outlineStyle !== "none" && settled.outlineWidth >= 2,
        `Expected a visible keyboard outline at least 2 CSS px wide: ${evidence}`);
      console.log(evidence);
      return;
    }
    throw Error(`Could not reach navigation control with Tab: ${JSON.stringify(observation)}`);
  }

  try {
    await page.goto(base + "/ui#now");
    await current(...tabs[0]);
    await page.locator(".now-empty p").waitFor();
    await page.locator(original ? "#tycho-boot-shell" : "#boot").waitFor({ state: "hidden" });
    await frames();
    assert.equal(await nav.locator(original ? "button" : "a").count(), 3);
    const geometry = await nav.evaluate(el => ({
      nav: el.getBoundingClientRect().toJSON(), pad: parseFloat(getComputedStyle(el).paddingBottom),
      captionBottom: document.querySelector(".now-empty p").getBoundingClientRect().bottom,
      targets: [...el.querySelectorAll("a, button")].map(control => {
        const r = control.getBoundingClientRect();
        return { width: r.width, height: r.height, left: r.left, right: r.right, top: r.top, bottom: r.bottom,
          hit: control.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)) };
      }),
    }));
    if (narrow) {
      assert(geometry.pad >= 8);
      assert(Math.abs(geometry.nav.bottom - height) <= 1);
      assert(geometry.captionBottom <= geometry.nav.top + 1, "Now caption is visible above the tab bar");
    }
    for (const target of geometry.targets) {
      assert(target.width >= 44 && target.height >= 44 && target.hit, JSON.stringify(geometry));
      assert(target.left >= -1 && target.top >= -1 && target.right <= width + 1 && target.bottom <= height + 1);
    }

    for (const [route, title] of [...tabs.slice(1, 3), tabs[0]]) {
      await activate(control(route[0].toUpperCase() + route.slice(1)));
      assert.equal(new URL(page.url()).hash, "#" + route);
      await current(route, title);
    }
    await tabTo(control("Agents"));
    await page.keyboard.press("Enter");
    await current(...tabs[1]);
    await tabTo(control("Schedules"));
    await page.keyboard.press("Enter");
    await current(...tabs[2]);
    await tabTo(control("Now"));
    await page.keyboard.press("Enter");
    await current(...tabs[0]);
    if (narrow) {
      await activate(more);
      await activate(mobileSettings);
    } else await activate(settingsRail);
    await current(...tabs[3]);
    if (narrow && !original) {
      await activate(more);
      assert.equal(await mobileSettings.getAttribute("aria-current"), "page");
      await page.keyboard.press("Escape");
    }
    await page.goBack();
    await current(...tabs[0]);
    if (narrow) {
      await activate(more);
      await mobileSettings.waitFor();
      await page.keyboard.press("Escape");
      await page.waitForFunction(selector => document.querySelector(selector) === document.activeElement, moreSelector);
      await mobileSettings.waitFor({ state: "hidden" });
      await tabTo(more);
      await page.keyboard.press("Enter");
      if (!(await mobileSettings.evaluate(el => el.contains(document.activeElement)))) await tabTo(mobileSettings);
      await page.keyboard.press("Enter");
    } else {
      await tabTo(settingsRail);
      await page.keyboard.press("Enter");
    }
    await current(...tabs[3]);
    await page.getByRole("button", { name: "Copy URL", exact: true }).waitFor();
    await activate(page.getByText("Connection details", { exact: true }));
    const auth = page.getByText(/^local access$/i).filter({ visible: true }).first();
    await auth.waitFor();
    await activate(page.getByRole("button", { name: "Copy URL", exact: true }));
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), base + "/");
    const settingsNav = page.getByRole("navigation", { name: "Jump to Settings section" });
    const navBefore = await navTarget.boundingBox();
    for (const section of ["Servers", "Notifications", "Automation", "Skills", "Configuration", "Connection"]) {
      const jump = settingsNav.getByRole("button", { name: section, exact: true });
      await activate(jump);
      await frames();
      if (section === "Connection" || !original) {
        await settingsNav.locator('[aria-current="location"]').filter({ hasText: section }).waitFor();
      }
    }
    if (narrow) {
      const navAfter = await navTarget.boundingBox();
      assert(Math.abs(navAfter.y - navBefore.y) <= 1 && Math.abs(navAfter.y + navAfter.height - height) <= 1);
    }
    await page.goBack();
    await current(...tabs[0]);
    await page.goForward();
    await current(...tabs[3]);
    await page.reload();
    await current(...tabs[3]);
    for (const [route, title] of [...tabs, ["search", "Agents"], ["projects", "Agents"], ["setup", "Settings"], ["invalid", "Needs attention"]]) {
      await page.goto(base + "/ui/#" + route);
      const active = route === "search" || route === "projects" ? "agents" : route === "setup" ? "settings" : route === "invalid" ? "now" : route;
      await current(active, title);
    }

    if (!original) {
      await activate(control("Schedules"));
      await current(...tabs[2]);
      await activate(page.getByRole("link", { name: "Create schedule", exact: true }));
      const form = page.locator("#schedule-form");
      await form.getByLabel("Name", { exact: true }).fill("Navigation schedule");
      await form.getByLabel("Run message", { exact: true }).fill("Read the fixture workspace.");
      await activate(form.getByRole("button", { name: "Create schedule", exact: true }));
      await current(...tabs[2]);
      const row = page.locator(".schedule-row").filter({ hasText: "Navigation schedule" });
      await row.waitFor();
      assert.equal(await nav.getByRole("link", { name: "Schedules", exact: true }).count(), 1);
      if (narrow) {
        await activate(more);
        await activate(mobileSettings);
        await current(...tabs[3]);
        await page.goBack();
        await current(...tabs[2]);
      }
      await activate(page.getByRole("link", { name: "New schedule", exact: true }));
      await form.waitFor();
      if (narrow) assert.equal(await nav.isVisible(), false);
      await activate(back);
      await row.waitFor();
      await activate(row.locator("summary"));
      await activate(row.getByRole("menuitem", { name: "Edit schedule", exact: true }));
      await form.waitFor();
      assert.equal(await form.getByLabel("Name", { exact: true }).inputValue(), "Navigation schedule");
      await page.reload();
      await form.waitFor();
      await activate(back);
      await row.waitFor();
      await current(...tabs[2]);
      console.log(`${width}x${height} passed schedule create, populated list, editor, reload and Back`);
    }

    await page.goto(base + "/ui#agents");
    if (!original) await page.locator('[data-catalog-tab="projects"]').click();
    const lastLink = page.getByText("Fixture project 17", { exact: true }).first();
    await lastLink.waitFor();
    if (narrow) {
      await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
      await page.waitForFunction(selector => document.querySelector(selector).getBoundingClientRect().top >= innerHeight - 1,
        original ? "#bottom-nav" : "#primary-nav");
      await page.evaluate(() => window.scrollBy(0, -20));
      await page.waitForFunction(selector => document.querySelector(selector).getBoundingClientRect().bottom <= innerHeight + 1,
        original ? "#bottom-nav" : "#primary-nav");
      await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
      await frames();
      await control("Agents").focus({ preventScroll: true });
      await frames();
      const clearance = await page.evaluate(({ selector, original }) => {
        const nav = document.querySelector(selector).getBoundingClientRect();
        const main = document.querySelector("main");
        const content = original ? main.lastElementChild : document.querySelector("#catalog");
        return { contentPadding: parseFloat(getComputedStyle(main).paddingBottom), navHeight: nav.height,
          lastBottom: content.getBoundingClientRect().bottom, restNavTop: innerHeight - nav.height };
      }, { selector: original ? "#bottom-nav" : "#primary-nav", original });
      console.log(JSON.stringify({ width, height, clearance }));
      assert(clearance.lastBottom <= clearance.restNavTop + 2);
      await activate(control("Agents"));
      await page.waitForFunction(() => scrollY === 0);
    }

    await page.goto(base + "/ui#project/atlas");
    await page.getByRole("heading", { name: "Atlas", level: 1, exact: true }).waitFor();
    if (narrow) assert.equal(await nav.isVisible(), false);
    await activate(back);
    await current(...tabs[1]);

    const created = await fetch(base + "/agents", { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ project_key: "atlas", agent: "codex", name: "Navigation fixture",
        prompt: "Keep this agent idle.", start: false, client_request_id: randomUUID() }) });
    assert(created.ok, `Fixture agent: HTTP ${created.status}`);
    const key = encodeURIComponent((await created.json()).agent.key);
    const summary = "#agent/" + key + "/summary";
    await page.goto(base + "/ui" + summary);
    await activate(narrow ? back : close);
    await page.waitForURL(url => url.hash === "#agent/" + key);
    assert.deepEqual(errors, []);
    console.log(`${width}x${height} passed navigation, history, settings, detail Back and Close`);
  } finally { await context.close(); }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  const failures = [];
  for (const [width, height] of navigationViewports) {
    try { await fixture(false, sample => checkNavigation(browser, sample, original, width, height), 18); }
    catch (error) { failures.push(`${width}x${height} ${error.stack}`); }
  }
  assert.deepEqual(failures, []);
}).catch(error => { console.error(error); process.exitCode = 1; });
