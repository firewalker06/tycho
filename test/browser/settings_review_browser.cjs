"use strict";

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const { browserContext, run } = require("./original_access.cjs");

const reviewTheme = {
  id: "review-slate", name: "Review Slate", mode: "dark",
  colors: {
    canvas: "#354050", surface: "#121b28", sunken: "#111924",
    text: "#f7faff", muted: "#c7d5e7", border: "#8495af", accent: "#52688a",
    inverse: "#ffffff", info: "#94caff", success: "#a0e2c2", warning: "#f1bd7d", danger: "#f6aab5",
  },
};

function button(scope, name) {
  return scope.getByRole("button", { name, exact: true });
}

function luminance(rgb) {
  const channels = rgb.match(/\d+/g).map(value => Number(value) / 255);
  const [red, green, blue] = channels.map(value => value <= 0.04045
    ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
  return 0.2126 * red + 0.7152 * green + 0.0722 * blue;
}

function contrast({ text, background }) {
  const values = [luminance(text), luminance(background)];
  return (Math.max(...values) + 0.05) / (Math.min(...values) + 0.05);
}

function colors(control, pseudo = null) {
  return control.evaluate((node, pseudo) => {
    const style = getComputedStyle(node);
    const surface = node.closest(".settings-section-card");
    const canvas = document.createElement("canvas").getContext("2d");
    canvas.fillStyle = getComputedStyle(surface).backgroundColor;
    canvas.fillRect(0, 0, 1, 1);
    canvas.fillStyle = style.backgroundColor;
    canvas.fillRect(0, 0, 1, 1);
    const [red, green, blue] = canvas.getImageData(0, 0, 1, 1).data;
    const background = `rgb(${red}, ${green}, ${blue})`;
    if (!pseudo) return { text: style.color, background };

    const hint = getComputedStyle(node, pseudo);
    canvas.globalAlpha = Number(hint.opacity);
    canvas.fillStyle = hint.color;
    canvas.fillRect(0, 0, 1, 1);
    const [r, g, b] = canvas.getImageData(0, 0, 1, 1).data;
    return { text: `rgb(${r}, ${g}, ${b})`, background };
  }, pseudo);
}

async function palette(page, nav, output) {
  const copy = button(page.locator("#settings-connection"), "Copy URL");
  const mode = page.getByLabel("Color mode", { exact: true });
  for (const [theme, text, background] of [
    ["dark", "rgb(248, 248, 242)", "rgb(40, 42, 54)"],
    ["light", "rgb(46, 52, 64)", "rgb(236, 239, 244)"],
  ]) {
    await button(nav, "Configuration").click();
    await mode.selectOption(theme);
    await button(nav, "Connection").click();
    await page.mouse.move(0, 0);
    assert.deepEqual(await colors(copy), { text, background });
    console.log(JSON.stringify({ check: "default-copy-colors", width: 390, theme, text, background }));
    await button(nav, "Servers").click();
    await page.getByLabel("Server actions", { exact: true }).click();
    await button(page, "Add server").click();
    const add = page.locator('[data-server-form="add"]');
    for (const label of ["Name", "URL", "Remote token"]) {
      const field = add.getByLabel(label, { exact: true });
      const ratio = contrast(await colors(field, "::placeholder"));
      assert(ratio >= 4.5, `${theme} ${label} placeholder contrast was ${ratio}`);
      console.log(JSON.stringify({ check: "add-server-placeholder-contrast", theme, label, ratio }));
    }
    await button(add, "Cancel").click();
  }
  await button(nav, "Configuration").click();
  await mode.selectOption("dark");
  await page.getByText("Edit or import theme JSON", { exact: true }).click();
  await page.getByLabel("Theme JSON", { exact: true }).fill(JSON.stringify(reviewTheme));
  await button(page, "Save theme").click();
  await page.waitForFunction(id => document.documentElement.dataset.theme === id, reviewTheme.id);
  await button(nav, "Connection").click();
  await page.mouse.move(0, 0);
  const expected = { text: "rgb(247, 250, 255)", background: "rgb(18, 27, 40)" };
  const rest = await colors(copy);
  assert.deepEqual(rest, expected);
  assert(contrast(rest) >= 4.5);
  await page.screenshot({ path: path.join(output, "987-review-slate-390-copy-url.png") });
  await copy.hover();
  const hover = await colors(copy);
  assert.notEqual(hover.background, rest.background);
  assert(contrast(hover) >= 4.5);
  console.log(JSON.stringify({ check: "review-copy-contrast", width: 390, rest, hover,
    restRatio: contrast(rest), hoverRatio: contrast(hover) }));
}

async function analyzeIcon(row, icon) {
  const glyph = row.locator(".server-status-icon > svg");
  await glyph.waitFor();
  assert.equal(await glyph.locator("rect").count(), icon === "Server" ? 2 : 1);
  const geometry = await row.evaluate(element => {
    const metrics = selector => element.querySelector(selector).getBoundingClientRect().toJSON();
    return {
      row: element.getBoundingClientRect().toJSON(), glyph: metrics(".server-status-icon > svg"),
      info: metrics(".server-row-info"), menu: metrics(".server-menu"), copy: metrics(".server-copy"),
      rowOverflow: element.scrollWidth - element.clientWidth,
      mainOverflow: document.querySelector("main").scrollWidth - document.querySelector("main").clientWidth,
      pageOverflow: document.documentElement.scrollWidth - innerWidth,
    };
  });
  const { glyph: art, info, menu, copy } = geometry;
  assert(art.width > 0 && art.height > 0 && art.right <= info.left + 1 && info.right <= copy.left + 1);
  assert(copy.right <= menu.left + 1 && Math.abs(copy.top - menu.top) <= 1);
  assert(art.left >= geometry.row.left - 1 && menu.right <= geometry.row.right + 1);
  assert(Math.max(geometry.rowOverflow, geometry.mainOverflow, geometry.pageOverflow) <= 1);
  return { icon, ...geometry };
}

async function serverIdentity(page, nav, server, peer, width, output) {
  await button(nav, "Servers").click();
  await server.getByLabel("Server actions", { exact: true }).click();
  await button(server, "Add server").click();
  const add = server.locator('[data-server-form="add"]');
  await add.getByLabel("Name", { exact: true }).fill(`Review peer ${width}`);
  await add.getByLabel("URL", { exact: true }).fill(peer);
  await button(add, "Add server").click();
  const row = server.locator("[data-server-row]").filter({ hasText: `Review peer ${width}` });
  await row.getByText("Online", { exact: true }).waitFor();
  const before = await analyzeIcon(row, "Server");
  const choose = async icon => {
    await row.getByLabel(`Review peer ${width} actions`, { exact: true }).click();
    await button(row, "Edit identity").click();
    const form = row.locator('[data-server-form="identity"]');
    await form.getByRole("radio", { name: icon, exact: true }).check();
    await button(form, "Save identity").click();
    await page.locator("#action-announcement").filter({ hasText: "Identity saved." }).waitFor();
    assert.equal(await server.locator("[data-server-feedback]").boundingBox(), null);
    return analyzeIcon(row, icon);
  };
  const computer = await choose("Computer");
  await page.reload();
  await button(nav, "Servers").click();
  const reloaded = await analyzeIcon(row, "Computer");
  await row.scrollIntoViewIfNeeded();
  await page.mouse.move(0, 0);
  await page.screenshot({ path: path.join(output, `987-server-computer-${width}.png`) });
  const restoredServer = await choose("Server");
  console.log(JSON.stringify({ check: "mobile-server-icon", width, before, computer, reloaded, restoredServer }));
}

const output = process.env.TYCHO_SETTINGS_EVIDENCE;
assert(output && path.isAbsolute(output), "Set TYCHO_SETTINGS_EVIDENCE to an absolute evidence directory");
fs.mkdirSync(output, { recursive: true });
const commit = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
console.log(JSON.stringify({ commit, viewports: [[320, 844], [390, 844]], deviceScaleFactor: 1 }));
run(process.argv.slice(2), async (browser, fixture) => {
  for (const width of [320, 390]) {
    await fixture(false, async ({ base }) => {
      await fixture(false, async ({ base: peer }) => {
        const context = await browserContext(browser, base, width, 844);
        try {
          const page = await context.newPage();
          await page.goto(base + "/ui#settings");
          const nav = page.getByRole("navigation", { name: "Jump to Settings section" });
          await nav.waitFor();
          await page.evaluate(() => document.fonts.ready);
          if (width === 390) await palette(page, nav, output);
          await serverIdentity(page, nav, page.locator("#settings-servers"), peer, width, output);
        } finally {
          await context.close();
        }
      });
    });
  }
}).catch(error => { console.error(error); process.exitCode = 1; });
