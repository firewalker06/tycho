"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { createHash } = require("node:crypto");
const { browserContext, run } = require("./original_access.cjs");
const { expectRoot } = require("./appearance_browser.cjs");
const { fixture: attachmentFixture } = require("../support/attachment_fixture.cjs");

const color = page => page.getByLabel("Color mode", { exact: true });
const library = page => page.getByLabel("Library image", { exact: true });
const upload = page => page.getByLabel("Upload image", { exact: true });
const imageOptions = page => page.getByText("Image options", { exact: true });
const status = page => page.locator("#theme-image-status, [data-theme-image-status]").first();
const preview = page => page.locator(".theme-image-preview img");
const boot = page => page.locator("#boot, #tycho-boot-shell").first();
const bootText = page => page.locator("#boot-message, #tycho-boot-message").first();
const digest = bytes => createHash("sha256").update(bytes).digest("hex");

async function access(context, fixture, first = true) {
  const page = await context.newPage();
  page.setDefaultTimeout(15000);
  await page.goto(fixture.base + "/ui#settings");
  if (first && fixture.token) {
    const token = page.locator('input[type=password]').first();
    await token.fill(fixture.token);
    await token.press("Enter");
  }
  await color(page).waitFor();
  return page;
}
async function expectValue(control, expected) {
  await control.page().waitForFunction(({ selector, expected }) => document.querySelector(selector)?.value === expected,
    { selector: await control.evaluate(element => "#" + element.id), expected });
}
async function openOptions(page) {
  const summary = imageOptions(page);
  if (!await summary.evaluate(node => node.parentElement.open)) await summary.click();
}
async function refresh(page) {
  await openOptions(page);
  await page.getByRole("button", { name: "Refresh library", exact: true }).click();
}
async function raster(page, colorA, colorB, type = "image/png") {
  return Buffer.from(await page.evaluate(({ colorA, colorB, type }) => {
    const canvas = document.createElement("canvas");
    canvas.width = 640;
    canvas.height = 240;
    const ink = canvas.getContext("2d");
    ink.fillStyle = colorA;
    ink.fillRect(0, 0, 640, 240);
    ink.fillStyle = colorB;
    ink.fillRect(265, 20, 375, 220);
    return canvas.toDataURL(type).split(",")[1];
  }, { colorA, colorB, type }), "base64");
}
async function previewBytes(page) {
  await preview(page).waitFor();
  return Buffer.from(await preview(page).evaluate(async image => {
    await image.decode();
    return Array.from(new Uint8Array(await (await fetch(image.src)).arrayBuffer()));
  }));
}
async function setRange(page, label, value) {
  const control = page.getByRole("slider", { name: label, exact: true });
  await control.fill(String(value));
}
async function expectSaved(page, bytes, mode) {
  const saved = await previewBytes(page);
  assert.equal(digest(saved), digest(bytes));
  assert.equal(await color(page).inputValue(), mode);
  assert.equal(await page.evaluate(() => localStorage.getItem("hq.remote.appearance")), mode);
  assert.equal(await page.locator("html").getAttribute("data-image-backdrop"), "ready");
}

async function checkImages(browser, fixture, otherHost, original) {
  const { base, token } = fixture;
  const options = { colorScheme: "light" };
  const a = await browserContext(browser, base, 1440, 1000, options);
  const b = await browserContext(browser, base, 390, 844, options);
  const c = await browserContext(browser, otherHost.base, 390, 844, options);
  const headers = { Authorization: "Bearer " + token };
  try {
    const page = await access(a, fixture);
    await expectValue(color(page), "dark");
    await color(page).selectOption("light");
    await color(page).selectOption("dark");
    await upload(page).setInputFiles({ name: "bad.svg", mimeType: "image/svg+xml", buffer: Buffer.from("<svg/>") });
    await page.getByText(/Choose a PNG, JPEG/).waitFor();
    const shared = raster(page, "#c9843b", "#1d637b");
    await upload(page).setInputFiles({ name: "Dark synthetic.png", mimeType: "image/png", buffer: await shared });
    await preview(page).waitFor();
    const listing = await a.request.get(base + "/appearance/images", { headers });
    assert.equal(listing.status(), 200);
    const { images } = await listing.json();
    assert.equal(images.length, 1);
    const dark = images[0];
    const read = await a.request.get(base + "/appearance/images/" + dark.id + "/blob", { headers });
    assert.equal(read.status(), 200);
    assert.match(read.headers()["cache-control"], /private/);
    assert.equal(read.headers().etag.replaceAll('"', ""), dark.version);
    const darkBytes = await read.body();
    assert.equal(digest(darkBytes), dark.version);
    assert.equal((await a.request.get(base + "/appearance/images/" + dark.id + "/blob")).status(), 401);
    assert.equal((await a.request.get(base + "/appearance/images")).status(), 401);
    assert.equal((await a.request.put(base + "/appearance/images/bad-data", {
      headers, data: { name: "Malformed", data: Buffer.from("not a PNG").toString("base64") }
    })).status(), 422);

    await openOptions(page);
    await setRange(page, "Image strength", 0.7);
    await setRange(page, "Vignette", 0.35);
    await setRange(page, "Horizontal focal position", 89);
    await setRange(page, "Vertical focal position", 23);
    await page.waitForFunction(() => document.querySelector(".theme-image-preview img")?.style.objectPosition === "89% 23%");
    await expectSaved(page, darkBytes, "dark");
    if (process.env.TYCHO_APPEARANCE_CAPTURE) {
      await preview(page).screenshot({ path: path.join(process.env.TYCHO_APPEARANCE_CAPTURE, "saved-preview.png") });
    }
    if (!original) {
      const layer = await page.locator("#appearance-backdrop").evaluate(node => ({
        position: getComputedStyle(node, "::before").backgroundPosition,
        strength: getComputedStyle(node, "::before").opacity,
        vignette: getComputedStyle(node, "::after").opacity
      }));
      assert.deepEqual(layer, { position: "89% 23%", strength: "0.7", vignette: "0.35" });
    }
    const download = page.waitForEvent("download");
    await page.getByRole("button", { name: "Download saved image", exact: true }).click();
    const file = await download;
    assert.match(file.suggestedFilename(), /\.png$/);
    assert.equal(digest(fs.readFileSync(await file.path())), dark.version);

    // A second browser shares the host's catalog and bytes. Its choice and settings are local.
    const phone = await access(b, fixture);
    await expectValue(library(phone), "");
    await expectValue(color(phone), "dark");
    assert.equal(await phone.evaluate(() => localStorage.getItem("hq.remote.appearance")), null);
    await color(phone).selectOption("light");
    await color(phone).selectOption("dark");
    await library(phone).selectOption(dark.id);
    await openOptions(phone);
    assert.equal(await phone.getByRole("slider", { name: "Image strength" }).inputValue(), "0.2");
    await expectSaved(phone, darkBytes, "dark");
    const remote = await access(c, otherHost);
    await expectValue(library(remote), "");
    assert.equal(await library(remote).locator("option").count(), 1);

    // Change mode in the desktop browser, then keep a different image and strength there.
    await color(page).selectOption("light");
    await expectValue(library(page), "");
    await upload(page).setInputFiles({ name: "Light synthetic.jpg", mimeType: "image/jpeg", buffer: await raster(page, "#ead09b", "#8bc7ae", "image/jpeg") });
    await preview(page).waitFor();
    const lightBytes = await previewBytes(page);
    const lightId = await library(page).inputValue();
    assert(lightId && lightId !== dark.id);
    assert.equal(lightBytes.subarray(1, 4).toString(), "PNG");
    assert.notEqual(digest(lightBytes), dark.version);
    await setRange(page, "Image strength", 0.45);
    await expectSaved(page, lightBytes, "light");
    await page.reload();
    await expectSaved(page, lightBytes, "light");
    await openOptions(page);
    assert.equal(await page.getByRole("slider", { name: "Image strength" }).inputValue(), "0.45");
    await color(page).selectOption("dark");
    await expectSaved(page, darkBytes, "dark");
    assert.equal(await page.getByRole("slider", { name: "Image strength" }).inputValue(), "0.7");
    assert.equal(await page.getByRole("slider", { name: "Vignette" }).inputValue(), "0.35");
    assert.equal(await page.getByRole("slider", { name: "Horizontal focal position" }).inputValue(), "89");
    assert.equal(await page.getByRole("slider", { name: "Vertical focal position" }).inputValue(), "23");
    await expectSaved(phone, darkBytes, "dark");
    await phone.reload();
    await expectSaved(phone, darkBytes, "dark");
    await openOptions(phone);
    assert.equal(await phone.getByRole("slider", { name: "Image strength" }).inputValue(), "0.2");

    // A failed replacement drops stale bytes until a successful retry.
    const written = await a.request.put(base + "/appearance/images/" + dark.id, {
      headers, data: { name: "Dark replacement", data: (await raster(page, "#4d075c", "#6ed919")).toString("base64") }
    });
    assert.equal(written.status(), 200);
    const replacement = (await written.json()).image;
    const blobPath = "**/appearance/images/" + dark.id + "/blob";
    let fail = true;
    await page.route(blobPath, route => fail ? route.fulfill({ status: 503, json: { error: "Fixture unavailable" } }) : route.continue());
    await refresh(page);
    await preview(page).waitFor({ state: "hidden" });
    assert.match(await status(page).textContent(), /retry|unavailable|damaged/i);
    fail = false;
    await refresh(page);
    assert.equal(digest(await previewBytes(page)), replacement.version);
    await refresh(phone);
    await phone.waitForFunction(async expected => {
      const image = document.querySelector(".theme-image-preview img");
      if (!image?.getAttribute("src")) return false;
      const bytes = await (await fetch(image.src)).arrayBuffer();
      const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
      return Array.from(hash, byte => byte.toString(16).padStart(2, "0")).join("") === expected;
    }, replacement.version);

    // Theme photos keep the saved library choice and separate slide values.
    await page.getByRole("button", { name: "Use Cyberspace (dark)", exact: true }).click();
    await page.getByText(/Cyberspace photo is active/).waitFor();
    await setRange(page, "Image strength", 0.55);
    await page.getByRole("button", { name: "Use saved image", exact: true }).click();
    assert.equal(digest(await previewBytes(page)), replacement.version);
    assert.equal(await page.getByRole("slider", { name: "Image strength" }).inputValue(), "0.7");
    await page.getByRole("button", { name: "Use theme photo", exact: true }).click();
    assert.equal(await page.getByRole("slider", { name: "Image strength" }).inputValue(), "0.55");
    await page.getByRole("button", { name: "Use saved image", exact: true }).click();

    // Connection failure may show the saved raster. Explicit permission denial suppresses it.
    let rejection = 503;
    await phone.route("**/appearance/images", route => rejection ? route.fulfill({ status: rejection, json: { error: "Fixture unavailable" } }) : route.continue());
    await refresh(phone);
    await phone.getByText(/Server images unavailable/).waitFor();
    assert.equal(digest(await previewBytes(phone)), replacement.version);
    rejection = 403;
    await refresh(phone);
    await phone.getByText(/Authentication required/).waitFor();
    await preview(phone).waitFor({ state: "hidden" });
    rejection = 0;
    await refresh(phone);
    assert.equal(digest(await previewBytes(phone)), replacement.version);

    page.once("dialog", dialog => dialog.dismiss());
    await page.getByRole("button", { name: "Delete from server", exact: true }).click();
    assert.equal((await a.request.get(base + "/appearance/images/" + dark.id + "/blob", { headers })).status(), 200);
    page.once("dialog", dialog => dialog.accept());
    await page.getByRole("button", { name: "Delete from server", exact: true }).click();
    await page.getByText(/Missing server image/).waitFor({ state: "attached" });
    await page.getByText(/Cyberspace photo is active/).waitFor();
    await refresh(phone);
    await preview(phone).waitFor({ state: "hidden" });
    await phone.getByRole("button", { name: "Clear selection", exact: true }).click();
    await expectValue(library(phone), "");
    assert.equal((await a.request.get(base + "/appearance/images/" + dark.id + "/blob", { headers })).status(), 404);
    assert.equal((await a.request.delete(base + "/appearance/images/" + dark.id, { headers })).status(), 200);
    await fixture.restart(token);
    const surviving = (await (await a.request.get(base + "/appearance/images", { headers })).json()).images;
    assert(surviving.some(image => image.id === lightId));
    console.log(original ? "Original library lifecycle passed" : "Two browsers and a second protected host passed upload, API and byte equality, reload, independent choices and adjustments, replacement retry, offline fallback, permission denial, photo override, download and deletion");

    // Seed the original browser-only record format. Settings is the migration entry point.
    const legacy = await raster(phone, "#34676a", "#e5d4b1", "image/webp");
    await phone.evaluate(async data => {
      const db = await new Promise((resolve, reject) => {
        const open = indexedDB.open("tycho-backdrop-images", 1);
        open.onerror = reject;
        open.onsuccess = () => resolve(open.result);
      });
      await new Promise((resolve, reject) => {
        const tx = db.transaction("backdrops", "readwrite");
        tx.objectStore("backdrops").put({ mode: "dark", assetId: "legacy-fixture", name: "Browser fixture",
          width: 640, height: 240, x: 73, y: 24, intensity: 0.6, blob: new Blob([new Uint8Array(data)], { type: "image/webp" }) });
        tx.oncomplete = resolve;
        tx.onerror = reject;
      });
      db.close();
    }, [...legacy]);
    await phone.reload();
    const migrate = phone.getByRole("button", { name: "Upload local image", exact: true });
    await migrate.waitFor();
    assert.equal(digest(await previewBytes(phone)), digest(legacy));
    assert.equal((await (await b.request.get(base + "/appearance/images", { headers })).json()).images.length, surviving.length);
    await migrate.click();
    await migrate.waitFor({ state: "hidden" });
    await openOptions(phone);
    assert.equal(await phone.getByRole("slider", { name: "Horizontal focal position" }).inputValue(), "73");
    assert.equal(await phone.getByRole("slider", { name: "Image strength" }).inputValue(), "0.6");
    const migrated = await previewBytes(phone);
    assert.equal(migrated.subarray(1, 4).toString(), "PNG");
    assert.equal((await (await b.request.get(base + "/appearance/images", { headers })).json()).images.length, surviving.length + 1);
    console.log("Original browser-only record remained private until explicit migration. WebP preview, PNG upload and previous adjustment values checked.");
  } finally { await c.close(); await b.close(); await a.close(); }
}

async function paint(page, pixel, dimensions, filename) {
  await boot(page).waitFor();
  const rendered = await page.evaluate(({ selector, width, height }) => {
    const box = document.querySelector(selector).getBoundingClientRect();
    const root = document.documentElement;
    const text = document.querySelector("#boot-message, #tycho-boot-message");
    const textBox = text.getBoundingClientRect();
    return {
      width: box.width, height: box.height, fits: textBox.width > 0 && textBox.left >= 0 &&
        textBox.right <= width && textBox.top >= 0 && textBox.bottom <= height,
      canvas: getComputedStyle(root).backgroundColor,
      theme: document.querySelector("meta[name=theme-color]").content,
      animation: document.querySelector(selector).dataset.animation,
    };
  }, { selector: "#boot, #tycho-boot-shell", width: dimensions[0], height: dimensions[1] });
  assert.equal(rendered.width, dimensions[0]);
  assert.equal(rendered.height, dimensions[1]);
  assert(rendered.fits);
  const screenshot = await page.screenshot(filename ? { path: filename } : {});
  const sampled = await page.evaluate(async data => {
    const image = new Image();
    image.src = "data:image/png;base64," + data;
    await image.decode();
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 1;
    const ctx = canvas.getContext("2d");
    ctx.drawImage(image, 6, 6, 1, 1, 0, 0, 1, 1);
    return Array.from(ctx.getImageData(0, 0, 1, 1).data);
  }, screenshot.toString("base64"));
  assert.deepEqual(sampled, [...pixel, 255]);
  const frames = await page.evaluate(() => window.bootPaintColors);
  assert.deepEqual(frames, ["rgb(" + pixel.join(", ") + ")"]);
  return { ...rendered, sampled, frames, text: await bootText(page).textContent() };
}

async function checkBoot(browser, fixture, original, width, height) {
  const directory = process.env.TYCHO_APPEARANCE_CAPTURE;
  const context = await browserContext(browser, fixture.base, width, height, { colorScheme: "dark", reducedMotion: "no-preference" });
  await context.addInitScript(value => {
    Math.random = () => value;
    window.bootPaintColors = [];
    let frames = 0;
    function sample() {
      const startup = document.querySelector("#boot, #tycho-boot-shell");
      if (startup && startup.getBoundingClientRect().height > 0) {
        const canvas = getComputedStyle(startup).backgroundColor;
        if (!window.bootPaintColors.includes(canvas)) window.bootPaintColors.push(canvas);
      }
      if (++frames < 120) requestAnimationFrame(sample);
    }
    requestAnimationFrame(sample);
  }, width < 400 ? 0.2 : 0.8);
  const page = await context.newPage();
  page.setDefaultTimeout(15000);
  const url = fixture.base + "/ui/#settings";
  const evidence = {};
  try {
    const base = [width, height];
    let release;
    const held = new Promise(resolve => { release = resolve; });
    const endpoint = "**/ui.js?*";
    const holdScript = async route => { await held; await route.continue(); };
    await page.route(endpoint, holdScript, { times: 1 });
    await page.goto(url, { waitUntil: "commit" });
    await page.waitForFunction(() => ["The factory must grow", "Orchestrating the orchestrator"].includes(
      document.querySelector("#boot-message, #tycho-boot-message")?.textContent));
    const imagePath = part => directory ? path.join(directory, width + "-" + part + ".png") : undefined;
    evidence.firstPaint = await paint(page, [40, 42, 54], base, imagePath("initial"));
    assert.equal(evidence.firstPaint.animation, width < 400 ? "legacy" : "curves");
    assert(await boot(page).evaluate(node => node.getAnimations({ subtree: true }).length > 0));
    await page.emulateMedia({ reducedMotion: "reduce" });
    await page.waitForFunction(() => document.querySelector("#boot, #tycho-boot-shell").getAnimations({ subtree: true }).length === 0);
    release();
    await color(page).waitFor();
    const text = page.getByLabel("Startup text", { exact: true });
    await text.fill("  \n <em>Fixture startup</em>  \n  ");
    await page.getByRole("button", { name: "Use Waking Up (light)", exact: true }).click();
    await expectRoot(page, "light", "builtin:waking-up", "rgb(244, 239, 230)");
    await page.route("**/setup/summary", route => route.abort("internetdisconnected"), { times: 1 });
    await page.reload();
    await page.getByText(/You appear to be offline/).waitFor();
    await page.getByRole("button", { name: "Retry", exact: true }).filter({ visible: true }).first().click();
    await color(page).waitFor();

    let continueRequest;
    const pending = new Promise(resolve => { continueRequest = resolve; });
    await page.route(endpoint, async route => { await pending; await route.continue(); }, { times: 1 });
    await page.reload({ waitUntil: "commit" });
    await page.waitForFunction(() => document.querySelector("#boot-message, #tycho-boot-message")?.textContent === "<em>Fixture startup</em>");
    assert.equal(await bootText(page).locator("em").count(), 0);
    evidence.reloadPaint = await paint(page, [244, 239, 230], base, imagePath("reload"));
    assert.equal(evidence.reloadPaint.theme, "#f4efe6");
    assert.equal(await boot(page).evaluate(node => node.getAnimations({ subtree: true }).length), 0);
    continueRequest();
    await color(page).waitFor();
    assert.match(await text.inputValue(), /Fixture startup/);
    assert.equal(page.url(), url);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
    console.log(JSON.stringify({ width, height, ...evidence }));
  } finally { await context.close(); }
}

async function checkAttachmentAppearance(browser) {
  const [target, executable] = process.argv.slice(2);
  const input = target === "--binary" ? path.resolve(executable) : path.join(__dirname, "../../app/server.rb");
  const fixture = await attachmentFixture(target, input);
  try {
    await fixture.start();
    let attachment, attachmentPng;
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      const context = await browserContext(browser, fixture.base, width, height);
      try {
        const page = await access(context, fixture);
        if (!attachment) {
          attachmentPng = await raster(page, "#658a75", "#dda563");
          fixture.write("pixel.png", attachmentPng);
          const agent = await fixture.completed(await fixture.create());
          attachment = agent.attachments.find(item => item.title === "Sample image");
          assert(attachment);
        }
        await color(page).selectOption("light");
        await page.reload();
        await expectValue(color(page), "light");
        const url = fixture.base + "/ui#attachment/" + attachment.id;
        await page.goto(url);
        const image = page.getByRole("img", { name: "Sample image", exact: true });
        await image.waitFor();
        const measured = await image.evaluate(async element => {
          await element.decode();
          const bytes = new Uint8Array(await (await fetch(element.src)).arrayBuffer());
          return { width: element.naturalWidth, bytes: Array.from(bytes) };
        });
        assert.equal(measured.width, 640);
        assert.deepEqual(Buffer.from(measured.bytes), attachmentPng);
        await expectRoot(page, "light", "nord", "rgb(229, 233, 240)");
        assert.equal(await page.evaluate(() => localStorage.getItem("hq.remote.appearance")), "light");
        assert.equal(page.url(), url);
        if (width === 390 && process.env.TYCHO_APPEARANCE_CAPTURE) {
          await image.screenshot({ path: path.join(process.env.TYCHO_APPEARANCE_CAPTURE, "saved-attachment.png") });
        }
        console.log(`${width}x${height}: Settings Light survived reload and the saved attachment rendered its original PNG bytes`);
      } finally { await context.close(); }
    }
  } finally { await fixture.stop(); }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  if (!process.env.TYCHO_APPEARANCE_BOOT_ONLY) {
    await fixture(true, first => fixture(true, second => checkImages(browser, first, second, original)));
  }
  if (!process.env.TYCHO_APPEARANCE_IMAGES_ONLY) {
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      await fixture(false, sample => checkBoot(browser, sample, original, width, height));
    }
    if (!original) await checkAttachmentAppearance(browser);
  }
}).catch(error => { console.error(error); process.exitCode = 1; });
