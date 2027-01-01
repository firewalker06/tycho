"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { run, browserContext } = require("./original_access.cjs");
const { fixture: lifecycleFixture } = require("./connected_servers_browser.cjs");

const cases = [
  [1440, 1000, "dark"], [390, 844, "dark"],
  [1100, 840, "light"], [320, 740, "light"],
];
const tabs = [["now", "Needs attention"], ["agents", "Agents"], ["schedules", "Schedules"]];
const results = [];
const mode = process.argv[2];
const output = process.env.MAIN_PAGES_REPORT;

function hasRestoredFocus(control) {
  return control.evaluate(async el => {
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    return el === document.activeElement;
  });
}

async function measure(page, route) {
  return page.evaluate(route => {
    const rect = el => {
      const { x, y, width, height } = el.getBoundingClientRect();
      return { x, y, width, height };
    };
    const nav = document.querySelector('nav[aria-label="Primary navigation"]');
    const links = [...nav.querySelectorAll("a, button")];
    const active = nav.querySelector('[aria-current="page"]');
    const pixels = document.createElement("canvas").getContext("2d");
    pixels.fillStyle = getComputedStyle(active).backgroundColor;
    pixels.fillRect(0, 0, 1, 1);
    const title = document.querySelector("header h1");
    const subtitle = document.querySelector("#screen-subtitle,#connection");
    return {
      route, header: rect(document.querySelector("header")), title: rect(title),
      subtitle: rect(subtitle), subtitleText: subtitle.innerText.trim(), logo: rect(document.querySelector("header .brand-logo")),
      titleSize: getComputedStyle(title).fontSize, titleWeight: getComputedStyle(title).fontWeight,
      labels: links.map(el => el.innerText.trim() || el.getAttribute("aria-label")),
      active: active.getAttribute("aria-label") || active.textContent.trim(),
      selectedColor: [...pixels.getImageData(0, 0, 1, 1).data],
      hit: links.every(el => {
        const b = rect(el);
        return b.width >= 44 && b.height >= 44 && el.contains(document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2));
      }),
      overflow: document.documentElement.scrollWidth - innerWidth,
    };
  }, route);
}

// Reference measurements use Tycho 6375f0e, default fonts, one local host and two projects.
function checkGeometry(m, width, theme) {
  const desktop = width >= 1100;
  const left = desktop ? 169 + (m.route === "now" ? Math.max(0, (width - 1248) / 2) : 0) : 0;
  const right = desktop ? width - 1 - (m.route === "now" ? Math.max(0, (width - 1248) / 2) : 0) : width;
  const tall = width === 320 && m.route === "now";
  const wrapped = mode !== "--original" && width <= 390 && m.route === "agents";
  function near(value, expected, label) {
    assert(Math.abs(value - expected) <= 2, width + " " + m.route + " " + label + ": " + value + " vs " + expected);
  }
  near(m.header.x, left, "header left");
  near(m.header.x + m.header.width, right, "header right");
  near(m.header.height, wrapped ? 78 : tall ? 86.6 : 65, "header height");
  near(m.title.x, desktop ? left + 67 : width === 320 ? 70 : 74, "title left");
  near(m.title.y - m.header.y, 10, "title top");
  near(m.subtitle.y - m.title.y - m.title.height, 4, "subtitle gap");
  near(m.subtitle.height, wrapped ? 31.2 : 18.4, "subtitle line height");
  near(m.logo.x, m.title.x - (desktop ? 44 : 48), "logo left");
  near(m.logo.height, 32, "logo height");
  const expectedColor = theme === "dark" ? [76, 67, 101, 255] : desktop ? [188, 212, 224, 255] : [229, 233, 240, 255];
  m.selectedColor.forEach((value, i) => near(value, expectedColor[i], "selected tab color"));
  assert.equal(m.titleSize, "18px");
  assert.equal(m.titleWeight, "750");
  assert.deepEqual(m.labels, ["Now", "Agents", "Schedules"]);
  assert.equal(m.active.toLowerCase(), m.route);
  assert(m.hit && m.overflow <= 1, JSON.stringify(m));
  if (m.route === "agents") assert.equal(m.subtitleText, "0 managed / 2 projects / 0 unread");
  else assert.match(m.subtitleText, /^Connected \/ refreshed /);
}

async function exercise(browser, fixture, original, [width, height, theme]) {
  const context = await browserContext(browser, fixture.base, width, height, { colorScheme: theme, timezoneId: "UTC" });
  await context.addInitScript(({ token, theme }) => {
    localStorage.setItem("hq.remote.token", token);
    localStorage.setItem("hq.remote.appearance", theme);
    sessionStorage.setItem("hq.remote.agentSort", "project_asc");
  }, { token: fixture.token, theme });
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    for (const [route, title] of tabs) {
      if (route === "now") await page.goto(fixture.base + "/ui#now");
      else await page.getByRole("navigation", { name: "Primary navigation" })
        .getByRole(original ? "button" : "link", { name: title, exact: true }).click();
      await page.getByRole("heading", { level: 1, name: title, exact: true }).waitFor();
      if (route === "now") await page.locator(original ? ".now-empty" : "#all-clear").waitFor();
      if (route === "agents") await page.getByText("0 managed / 2 projects / 0 unread", { exact: true }).waitFor();
      if (route === "schedules") await page.getByRole("heading", { name: "Create your first schedule" }).waitFor();
      await page.evaluate(async () => {
        await document.fonts.ready;
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      });
      assert.equal(new URL(page.url()).hash, "#" + route);
      const measurement = await measure(page, route);
      checkGeometry(measurement, width, theme);
      const more = page.getByRole("button", { name: route === "schedules" ? "Schedules actions" : "Settings actions", exact: true });
      await more.focus();
      await page.keyboard.press("Enter");
      const settings = page.getByRole("menuitem", { name: /^Settings\b/ });
      await settings.waitFor();
      const panel = await page.locator(original ? ".header-more-panel" : "#shell-more-items").boundingBox();
      const { header } = measurement;
      assert(Math.abs(panel.y - header.y - header.height - 8) <= 2, route + " menu opens below the header");
      assert(Math.abs(header.x + header.width - panel.x - panel.width - 12) <= 2, route + " menu right inset");
      if (route === "schedules") assert(Math.abs(panel.width - 280) <= 1, "Schedule menu width");
      measurement.openMenu = panel;
      const restart = page.getByRole("menuitem", { name: /^Restart server\b/ });
      await restart.waitFor();
      if (!original) {
        assert(await restart.isDisabled());
        assert.match(await restart.innerText(), /This host does not support restart/);
        await page.keyboard.press("End");
        assert.equal(await restart.evaluate(el => el === document.activeElement), false);
        assert.equal(await page.locator("#shell-host-dialog").isVisible(), false);
      }
      await page.keyboard.press("Escape");
      await settings.waitFor({ state: "hidden" });
      assert(await hasRestoredFocus(more), "More menu returns keyboard focus");
      if (route !== "schedules") {
        const create = page.getByRole("button", { name: "Create", exact: true });
        await create.focus();
        await page.keyboard.press("ArrowDown");
        const first = page.getByRole("menuitem", { name: /^New agent\b/ });
        await first.waitFor();
        await page.waitForFunction(() => document.activeElement?.textContent.includes("New agent"));
        const style = await first.evaluate(row => {
          const css = getComputedStyle(row);
          const menu = row.parentElement;
          const bounds = menu.getBoundingClientRect();
          return {
            inside: bounds.left >= 0 && bounds.right <= innerWidth,
            filled: css.backgroundColor !== getComputedStyle(menu).backgroundColor &&
              css.backgroundColor !== "rgba(0, 0, 0, 0)",
            ring: css.outlineWidth, radius: css.borderRadius, padding: css.padding,
            gap: css.columnGap, icon: css.gridTemplateColumns.split(" ")[0],
          };
        });
        if (!original) assert.deepEqual(style, {
          inside: true, filled: true, ring: "2px", radius: "6px", padding: "7px 10px",
          gap: "10px", icon: "24px",
        });
        await page.keyboard.press("ArrowDown");
        assert.match(await page.locator(":focus").innerText(), /New project/);
        await page.keyboard.press("Home");
        assert(await hasRestoredFocus(first));
        await page.keyboard.press("End");
        assert.match(await page.locator(":focus").innerText(), /New project/);
        await page.keyboard.press("ArrowUp");
        assert(await hasRestoredFocus(first));
        await page.keyboard.press("Escape");
        await first.waitFor({ state: "hidden" });
        assert(await hasRestoredFocus(create), "Create menu returns keyboard focus");
        if (!original && route === "agents") {
          await page.reload();
          await create.press("ArrowUp");
          const second = page.getByRole("menuitem", { name: "New project" });
          assert(await hasRestoredFocus(second));
          assert(await second.evaluate(row => row.matches(":focus-visible") &&
            getComputedStyle(row).backgroundColor !== "rgba(0, 0, 0, 0)"));
          await page.keyboard.press("Escape");
          assert(await hasRestoredFocus(create));
        }
      }
      results.push({ width, height, theme, ...measurement, menus: "pass" });
    }
    assert.deepEqual(errors, []);
  } finally { await context.close(); }
}

async function checkHostActions(browser) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "main-pages-host-"));
  const host = await lifecycleFixture(mode, path.resolve(process.argv[3]), root, "Atlas", "fixture");
  let context;
  try {
    await host.start();
    context = await browserContext(browser, host.base, 390, 844);
    const page = await context.newPage();
    page.setDefaultTimeout(15000);
    const instance = async () => (await (await host.api("/setup/summary")).json()).setup.server.instance;
    const start = await instance();
    await page.goto(host.base + "/ui#now");
    const more = page.getByRole("button", { name: "Settings actions", exact: true });
    await more.click();
    const restart = page.getByRole("menuitem", { name: /^Restart server/ });
    await restart.waitFor();
    assert(await restart.isEnabled());
    assert.match(await restart.innerText(), /Reload Remote UI/);
    const colors = await restart.evaluate(button => [
      getComputedStyle(button.querySelector("span")).color,
      getComputedStyle(button.querySelector(".icon")).color,
    ]);
    assert.deepEqual(colors, ["rgb(255, 85, 85)", "rgb(255, 85, 85)"]);
    await page.keyboard.press("End");
    assert(await hasRestoredFocus(restart));
    await page.keyboard.press("Enter");
    const dialog = page.getByRole("dialog");
    await dialog.getByRole("button", { name: "Cancel" }).click();
    assert.equal(await instance(), start);

    await more.click();
    await page.getByRole("menuitem", { name: /^Update Tycho/ }).click();
    await dialog.getByRole("button", { name: "Update Tycho" }).click();
    await dialog.getByText(/updater failed/i).waitFor();
    assert.equal(await instance(), start);
    fs.writeFileSync(path.join(root, "allow-update"), "");
    await dialog.getByRole("button", { name: "Update Tycho" }).click();
    await page.waitForURL(url => url.searchParams.has("restart") && url.hash === "#now");
    assert.notEqual(await instance(), start);
    assert.equal(fs.readFileSync(path.join(root, "update-attempts"), "utf8"), "xx");

    await page.getByRole("link", { name: "Agents", exact: true }).click();
    const previous = await instance();
    const location = page.url();
    await more.click();
    await page.getByRole("menuitem", { name: /^Restart server/ }).click();
    await dialog.getByRole("button", { name: "Restart server" }).click();
    await page.waitForURL(url => url.href !== location && url.hash === "#agents");
    assert.notEqual(await instance(), previous);
  } finally {
    try { await context?.close(); } finally {
      await host.stop();
      fs.rmSync(root, { recursive: true, force: true });
    }
  }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  await fixture(true, async sample => {
    for (const scenario of cases) await exercise(browser, sample, original, scenario);
  }, 2);
  if (!original) await checkHostActions(browser);
  if (output) fs.writeFileSync(output, JSON.stringify({ mode, browser: browser.version(), cases: results,
    controlledHost: original ? "reference uses a separate host" : "cancel, failed update, retry and restart passed" }, null, 2) + "\n");
  console.log(results.length + " reference layout, navigation and keyboard menu cases passed");
}).catch(error => { console.error(error); process.exitCode = 1; });
