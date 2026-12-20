"use strict";

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const { browserContext, run, VIEWPORTS } = require("./original_access.cjs");

const sections = ["Connection", "Servers", "Notifications", "Automation", "Skills", "Configuration"];

async function geometry(page) {
  const observed = await page.evaluate(() => {
    const main = document.querySelector("#app main");
    const bounds = element => element.getBoundingClientRect();
    const nav = document.querySelector(".settings-section-nav");
    const { left: navLeft, right: navRight, height: navHeight, top: navTop } = bounds(nav);
    const buttons = [...document.querySelectorAll(".settings-section-nav button")].map(button => {
      const { left, right, top, height, width } = bounds(button);
      const label = document.createRange();
      label.selectNodeContents(button);
      return { left, right, top, height, width, fullyVisible: left >= navLeft && right <= navRight,
        contentWidth: button.scrollWidth, lines: label.getClientRects().length,
        hit: button.contains(document.elementFromPoint(left + width / 2, top + height / 2)) };
    });
    return { width: innerWidth, viewportWidth: visualViewport.width, scale: visualViewport.scale,
      pageOverflow: document.documentElement.scrollWidth - innerWidth,
      mainOverflow: main.scrollWidth - main.clientWidth,
      ribbonOverflow: nav.scrollWidth - nav.clientWidth, navHeight, navTop,
      headerBottom: bounds(document.querySelector("#app > header")).bottom, buttons };
  });
  assert.equal(observed.width, observed.viewportWidth);
  assert.equal(observed.scale, 1);
  assert(observed.pageOverflow <= 1 && observed.mainOverflow <= 1, JSON.stringify(observed));
  assert.equal(observed.buttons.length, sections.length);
  assert(observed.buttons.every(button => button.height >= 44 && button.top === observed.buttons[0].top
    && button.lines === 1 && button.contentWidth <= button.width + 1 && (!button.fullyVisible || button.hit)), JSON.stringify(observed));
  assert.equal(observed.navHeight, 52);
  assert.equal(observed.navTop - observed.headerBottom, observed.width < 1100 ? 0 : 12);
  assert(observed.width < 640 ? observed.ribbonOverflow > 100 : observed.ribbonOverflow <= 1);
  return observed;
}

async function focusVisible(target) {
  assert(await target.evaluate(node => document.activeElement === node && node.matches(":focus-visible")
    && getComputedStyle(node).outlineStyle !== "none" && parseFloat(getComputedStyle(node).outlineWidth) >= 2));
}

async function checkCase(browser, base, token, width, height, theme, output) {
  const context = await browserContext(browser, base, width, height, { colorScheme: theme });
  try {
    await context.addInitScript(mode => {
      if (!localStorage.getItem("hq.remote.appearance")) localStorage.setItem("hq.remote.appearance", mode);
    }, theme);
    await context.addInitScript(value => localStorage.setItem("hq.remote.token", value), token);
    const page = await context.newPage();
    const nav = page.getByRole("navigation", { name: "Jump to Settings section" });
    const jump = name => nav.getByRole("button", { name, exact: true });
    const openMore = page.getByRole("button", { name: "More actions", exact: true });
    const active = () => nav.locator('[aria-current="location"]').innerText();
    const recheck = async () => {
      await openMore.click();
      const response = page.waitForResponse(value => new URL(value.url()).pathname === "/ui/fragments/settings");
      await page.getByRole("button", { name: "Recheck status", exact: true }).click();
      const reply = await response;
      assert.equal(reply.status(), 200);
      await reply.finished();
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
    };

    await page.goto(base + "/ui#settings");
    await nav.waitFor();
    const firstGeometry = await geometry(page);
    assert.equal(firstGeometry.width, width);
    assert.equal(await active(), "Connection");
    assert.equal(await page.locator("html").getAttribute("data-appearance"), theme);
    await page.evaluate(() => document.fonts.ready);
    const settledGeometry = await geometry(page);
    const connection = page.locator(".settings-connection-row");
    const protection = connection.getByText("Remote UI token protected", { exact: true });
    await protection.waitFor();
    const measured = await connection.evaluate(row => {
      const title = row.querySelector("strong");
      const url = row.querySelector(".settings-url");
      const action = row.querySelector(".settings-copy-url");
      const textBounds = url.getBoundingClientRect();
      return { titleOverflow: title.scrollWidth - title.clientWidth, urlOverflow: url.scrollWidth - url.clientWidth,
        url: url.textContent, textBottom: textBounds.bottom, copyTop: action.getBoundingClientRect().top };
    });
    assert(measured.titleOverflow <= 1 && measured.urlOverflow <= 1, JSON.stringify(measured));
    assert.equal(measured.url, base + "/");
    if (width === 320) assert(measured.copyTop >= measured.textBottom + 1);

    await jump("Connection").focus();
    for (const section of sections.slice(1)) {
      await page.keyboard.press("Tab");
      const target = jump(section);
      await focusVisible(target);
      const [buttonBounds, navBounds] = await Promise.all([target.boundingBox(), nav.boundingBox()]);
      assert(buttonBounds.x >= navBounds.x - 1 && buttonBounds.x + buttonBounds.width <= navBounds.x + navBounds.width + 1);
    }
    await page.keyboard.press("Enter");
    const configuration = page.getByRole("heading", { name: "Configuration", exact: true });
    await focusVisible(configuration);
    assert.equal(await active(), "Configuration");
    const title = await configuration.boundingBox();
    const strip = await nav.boundingBox();
    assert(title.y >= strip.y + strip.height - 1 && title.y + title.height <= height);
    await page.keyboard.press("Tab");
    assert(await page.evaluate(() => document.activeElement.closest("#settings-configuration") !== null));
    const guide = page.locator(".appearance-guide");
    const palette = page.getByRole("heading", { name: "Palette", exact: true });
    const backdrop = page.getByRole("heading", { name: "Image backdrop", exact: true });
    const guideBottom = (await guide.boundingBox()).y + (await guide.boundingBox()).height;
    assert(guideBottom < (await palette.boundingBox()).y && guideBottom < (await backdrop.boundingBox()).y);

    await jump("Automation").click();
    const codex = page.locator('[data-harness="codex"]');
    await codex.locator(":scope > summary .settings-status-badge").getByText(/^(Ready|Missing)$/).waitFor();
    const harnessMenu = page.locator('[data-harness-actions="codex"] > summary');
    await harnessMenu.click();
    const check = page.getByRole("button", { name: "Check authentication", exact: true });
    await check.waitFor();
    await page.keyboard.press("Escape");
    await check.waitFor({ state: "hidden" });
    await focusVisible(harnessMenu);
    await jump("Skills").click();
    const skills = page.locator('[data-skill-installation-harness="codex"]');
    await skills.locator(".settings-status-mark").waitFor();
    await skills.locator(".settings-status-badge").getByText("Missing", { exact: true }).waitFor();
    await skills.getByRole("button", { name: "Install", exact: true }).and(page.locator('[data-variant="brand"]')).waitFor();

    await jump("Servers").click();
    const serverActions = page.getByLabel("Server actions", { exact: true });
    const addServer = page.getByRole("button", { name: "Add server", exact: true });
    await serverActions.click();
    await addServer.waitFor();
    await page.keyboard.press("Escape");
    await addServer.waitFor({ state: "hidden" });
    await focusVisible(serverActions);
    await serverActions.click();
    await page.getByRole("heading", { name: "Servers", exact: true }).click();
    await addServer.waitFor({ state: "hidden" });
    await serverActions.click();
    await addServer.click();
    const form = page.locator('[data-server-form="add"]');
    const name = form.getByLabel("Name", { exact: true });
    await name.fill("Disposable draft");
    await recheck();
    assert.equal(await active(), "Servers");
    assert.equal(await name.inputValue(), "Disposable draft");
    assert(await name.isVisible());
    await form.getByRole("button", { name: "Cancel", exact: true }).click();
    await form.waitFor({ state: "hidden" });

    if (width === 1440 && theme === "dark") {
      const local = page.locator('[data-server-row="local"]');
      await local.evaluate(row => { window.settingsRefreshRow = row; });
      await page.route("**/ui/fragments/servers", async route => {
        const response = await route.fetch();
        const body = (await response.text()).replace('data-server-row="local"', 'data-server-row="local" data-refresh-test');
        await route.fulfill({ response, body });
      });
      await serverActions.click();
      await page.getByRole("button", { name: "Refresh all", exact: true }).click();
      await local.and(page.locator("[data-refresh-test]")).waitFor();
      assert(await local.evaluate(row => row === window.settingsRefreshRow));
      await page.unroute("**/ui/fragments/servers");
    }

    await jump("Notifications").click();
    const state = page.locator("[data-push-state]");
    await page.waitForFunction(() => document.querySelector("[data-push-state]").textContent !== "Checking…");
    const notificationState = await state.innerText();
    const pushConfig = page.waitForResponse(value => new URL(value.url()).pathname === "/push/config");
    await recheck();
    assert.equal((await pushConfig).status(), 200);
    assert.equal(await active(), "Notifications");
    assert.equal(await state.innerText(), notificationState);

    await page.reload();
    await nav.waitFor();
    assert.equal(await page.locator("html").getAttribute("data-appearance"), theme);
    assert.equal(await nav.getByRole("button").count(), sections.length);
    await jump("Configuration").click();
    assert.equal(await page.getByLabel("Color mode", { exact: true }).inputValue(), theme);
    await jump("Connection").click();
    await page.evaluate(() => {
      const root = innerWidth < 1100 ? document.querySelector("#app main") : document.scrollingElement;
      root.scrollTop = 0;
      document.activeElement.blur();
    });
    await page.mouse.move(0, 0);
    await page.screenshot({ path: path.join(output, `987-settings-${theme}-${width}.png`) });
    if (width === 390 && theme === "dark") {
      for (const section of sections.slice(1)) {
        await jump(section).click();
        await page.mouse.move(0, 0);
        const name = section.toLowerCase();
        await page.screenshot({ path: path.join(output, `987-settings-dark-390-${name}.png`) });
      }
    }
    console.log(JSON.stringify({ width, height, theme, firstGeometry, settledGeometry, status: "pass",
      keyboard: "six jumps, visible focus, heading transfer, next field", refresh: "server draft, notifications, appearance" }));
  } finally {
    await context.close();
  }
}

const output = process.env.TNEXT_SETTINGS_EVIDENCE;
assert(output && path.isAbsolute(output), "Set TNEXT_SETTINGS_EVIDENCE to an absolute evidence directory");
fs.mkdirSync(output, { recursive: true });
const commit = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
console.log(JSON.stringify({ commit, deviceScaleFactor: 1, viewports: VIEWPORTS, themes: ["light", "dark"] }));
run(process.argv.slice(2), async (browser, fixture) => {
  await fixture(true, async ({ base, token }) => {
    for (const [width, height] of VIEWPORTS) {
      for (const theme of ["light", "dark"]) await checkCase(browser, base, token, width, height, theme, output);
    }
  });
}).catch(error => { console.error(error); process.exitCode = 1; });
