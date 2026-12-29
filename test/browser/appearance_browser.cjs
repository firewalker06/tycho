"use strict";

const assert = require("node:assert/strict");
const { browserContext, run } = require("./original_access.cjs");

async function expectRoot(page, mode, theme, canvas) {
  await page.waitForFunction(expected => {
    const root = document.documentElement;
    return root.dataset.appearance === expected.mode && root.dataset.theme === expected.theme &&
      getComputedStyle(root).backgroundColor === expected.canvas;
  }, { mode, theme, canvas });
}

async function openSettings(context, base) {
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  await page.goto(base + "/ui#settings");
  await page.getByRole("button", { name: "Configuration", exact: true }).click();
  await page.getByLabel("Color mode", { exact: true }).waitFor();
  return page;
}

async function checkPalettes(browser, { base }, width, height) {
  const context = await browserContext(browser, base, width, height, { colorScheme: "light" });
  await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: base });
  try {
    const page = await openSettings(context, base);
    const mode = page.getByLabel("Color mode", { exact: true });
    const dark = page.getByLabel("Dark theme", { exact: true });
    const editor = page.getByLabel("Theme JSON", { exact: true });
    const save = page.getByRole("button", { name: "Save theme", exact: true });
    assert.equal(await mode.inputValue(), "dark");
    await expectRoot(page, "dark", "dracula", "rgb(40, 42, 54)");
    await mode.selectOption("system");
    await expectRoot(page, "light", "nord", "rgb(229, 233, 240)");
    await page.reload();
    await mode.waitFor();
    assert.equal(await mode.inputValue(), "system");
    await expectRoot(page, "light", "nord", "rgb(229, 233, 240)");
    await page.emulateMedia({ colorScheme: "dark" });
    await expectRoot(page, "dark", "dracula", "rgb(40, 42, 54)");
    await mode.selectOption("light");
    await expectRoot(page, "light", "nord", "rgb(229, 233, 240)");
    await page.getByText("Read guide", { exact: true }).click();
    await page.getByText(/Return a JSON object|Return JSON with/).first().waitFor();
    await page.getByRole("button", { name: "Copy agent guide", exact: true }).click();
    assert.match(await page.evaluate(() => navigator.clipboard.readText()), new RegExp("/appearance/images"));
    await page.getByText("Edit or import theme JSON", { exact: true }).click();
    const sample = JSON.parse(await editor.inputValue());
    await editor.fill("{broken");
    await save.click();
    await page.getByText(/Enter valid JSON/).waitFor();
    await editor.fill(JSON.stringify({ ...sample, photo: "https://example.invalid/asset.png" }));
    await save.click();
    await page.getByText(/Unknown theme fields/).waitFor();
    const entry = { ...sample, id: "proof-plum", name: "Proof Plum", colors: { ...sample.colors, canvas: "#30123a" } };
    await editor.fill(JSON.stringify(entry));
    await save.click();
    assert.equal(await dark.inputValue(), entry.id);
    assert.equal(await mode.inputValue(), "light");
    await expectRoot(page, "light", "nord", "rgb(229, 233, 240)");
    await page.getByRole("button", { name: "Load dark JSON", exact: true }).click();
    assert.deepEqual(JSON.parse(await editor.inputValue()), entry);
    await editor.fill(JSON.stringify({ ...entry, mode: "light" }));
    await save.click();
    await page.getByText(/different id when you change/).waitFor();
    await page.getByRole("button", { name: "Use Proof Plum (dark)", exact: true }).click();
    await expectRoot(page, "dark", entry.id, "rgb(48, 18, 58)");
    await page.reload();
    await mode.waitFor();
    await expectRoot(page, "dark", entry.id, "rgb(48, 18, 58)");
    assert.equal(await page.evaluate(() => localStorage.getItem("hq.remote.appearance")), "dark");
    const sameBrowser = await openSettings(context, base);
    await expectRoot(sameBrowser, "dark", entry.id, "rgb(48, 18, 58)");
    await page.getByRole("button", { name: "Delete Proof Plum (dark, proof-plum)", exact: true }).click();
    await expectRoot(page, "dark", "dracula", "rgb(40, 42, 54)");
    await expectRoot(sameBrowser, "dark", "dracula", "rgb(40, 42, 54)");
    const photoTiles = ["Senggigi Beach (light)", "Depok City (dark)", "Waking Up (light)", "Cyberspace (dark)"];
    for (const title of photoTiles) await page.getByRole("button", { name: "Use " + title, exact: true }).waitFor();
    const photo = page.getByRole("button", { name: "Use Cyberspace (dark)", exact: true });
    await photo.click();
    await expectRoot(page, "dark", "builtin:cyberpunk", "rgb(11, 19, 35)");
    assert.equal(await photo.getAttribute("aria-pressed"), "true");
    const asset = await context.request.get(base + "/theme-photos/cyberspace.webp");
    assert.equal(asset.status(), 200);
    const data = await asset.body();
    assert.equal(data.toString("ascii", 8, 12), "WEBP");
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    console.log(`${width}x${height}: dark default, live System with reload, explicit Light, guide and clipboard, two JSON rejections, import/export, reload, tab sync, deletion, four gallery tiles and WebP asset (${data.length} bytes)`);
  } finally { await context.close(); }
}

if (require.main === module) {
  run(process.argv.slice(2), async (browser, fixture) => {
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      await fixture(false, sample => checkPalettes(browser, sample, width, height));
    }
  }).catch(error => { console.error(error); process.exitCode = 1; });
}

module.exports = { expectRoot, openSettings };
