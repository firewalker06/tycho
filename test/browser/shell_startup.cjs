"use strict";

const assert = require("node:assert/strict");
const { createHash } = require("node:crypto");
const { browserContext, run, VIEWPORTS } = require("./original_access.cjs");

const noScripts = "JavaScript is required to open Tycho. Enable it, then reload this page.";
const paths = {
  "/ui.css": "text/css", "/ui.js": "application/javascript", "/ui-helpers.js": "application/javascript",
  "/favicon.png": "image/png", "/favicon.svg": "image/svg+xml", "/apple-touch-icon.png": "image/png",
  "/remote-logo.png": "image/png", "/remote-logo-light.png": "image/png", "/remote-logo-horizontal.png": "image/png",
  "/remote-logo-horizontal-light.png": "image/png", "/now-mascot/d.webp": "image/webp",
  "/now-mascot/e.webp": "image/webp", "/now-mascot/f.webp": "image/webp",
  "/harness-logos/antigravity-icon-one-color.svg": "image/svg+xml", "/harness-logos/claude-spark-clay.svg": "image/svg+xml",
  "/harness-logos/deepseek-icon.svg": "image/svg+xml", "/harness-logos/openai-blossom-dark.svg": "image/svg+xml",
  "/harness-logos/opencode-logo-dark.svg": "image/svg+xml", "/harness-logos/pi-logo-auto.svg": "image/svg+xml",
  "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-normal-153fc85b7029.woff2": "font/woff2",
  "/fonts/plus-jakarta-sans/plus-jakarta-sans-v12-latin-wght-italic-bb113d8f5be8.woff2": "font/woff2",
};

async function checkAssets(browser, { base }, original, width, height) {
  const context = await browserContext(browser, base, width, height, { javaScriptEnabled: false });
  try {
    const page = await context.newPage();
    for (const path of ["/", "/ui", "/ui/"]) {
      const reply = await page.goto(base + path);
      assert.equal(reply.status(), 200);
      assert.match(await reply.headerValue("content-type"), /^text\/html/);
      const version = await reply.headerValue("x-tycho-asset-version");
      assert(version);
      assert.equal((await page.locator("noscript").first().textContent()).trim(), noScripts);
      // The text engine skips noscript content. Measure the element instead.
      assert(await page.locator("noscript").first().evaluate(node => node.getBoundingClientRect().width > 0));
      for (const selector of ["link[rel=manifest]", "link[rel=stylesheet]", "link[rel=icon]", "link[rel=apple-touch-icon]", "script[src]"]) {
        const references = await page.locator(selector).evaluateAll(nodes => nodes.map(node => node.src || node.href));
        assert(references.length > 0);
        for (const reference of references) assert.equal(new URL(reference).searchParams.get("v"), version);
      }
      if (path !== "/" || width !== 1440) continue;
      const protectedPaths = original ? ["/setup/summary", "/setup"]
        : ["/setup/summary", "/ui/fragments/settings", "/schedule-view?route=%23schedules"];
      for (const endpoint of protectedPaths) {
        const protectedReply = await context.request.get(base + endpoint);
        assert.equal(protectedReply.status(), 401, endpoint);
      }
      const manifest = await context.request.get(base + "/manifest.webmanifest?v=" + version);
      assert.match(manifest.headers()["content-type"], /^application\/manifest\+json/);
      assert.equal(manifest.headers()["x-tycho-asset-version"], version);
      const data = await manifest.json();
      assert.equal(data.start_url, "/");
      assert.equal(data.display, "standalone");
      assert.equal(data.short_name, "Tycho");
      assert.deepEqual(data.icons.map(icon => icon.sizes), ["192x192", "512x512", "512x512"]);
      assert.match(data.icons[2].purpose, /maskable/);
      const assets = { ...paths };
      for (const icon of data.icons) {
        const url = new URL(icon.src, base);
        assert.equal(url.searchParams.get("v"), version);
        assets[url.pathname] = "image/png";
      }
      const hash = createHash("sha256");
      for (const [name, type] of Object.entries(assets)) {
        const asset = await context.request.get(base + name + "?v=" + version);
        assert.equal(asset.status(), 200, name);
        assert.equal(asset.headers()["content-type"].split(";")[0], type, name);
        assert.equal(asset.headers()["x-tycho-asset-version"], version, name);
        const bytes = await asset.body();
        assert(bytes.length > 0);
        if (/^(image|font)\//.test(type)) hash.update(bytes);
      }
      console.log(JSON.stringify({ assetVersion: version, checkedAssets: Object.keys(assets).length + 1,
        originalArtworkAndFontSha256: hash.digest("hex") }));
    }
  } finally { await context.close(); }
  console.log(`${width}x${height} passed all shell entry URLs and no-script instruction`);
}

async function checkStartup(browser, { base, token }, original, width, height) {
  const lookup = original ? "**/setup" : "**/ui/fragments/settings";
  const boot = original ? "#tycho-boot-shell" : "#boot";
  const context = await browserContext(browser, base, width, height);
  await context.addInitScript(token => {
    localStorage.setItem("hq.remote.token", token);
    localStorage.setItem("hq.remote.appearance", "light");
    window.shellFrames = [];
    function sample() {
      const body = document.body;
      if (body) window.shellFrames.push(getComputedStyle(document.documentElement).backgroundColor);
      if (window.shellFrames.length < 120) requestAnimationFrame(sample);
    }
    requestAnimationFrame(sample);
  }, token);
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    const heading = page.getByRole("heading", { name: "Settings", exact: true, level: 1 });
    const ready = page.getByRole("button", { name: "Copy URL", exact: true });
    const retry = page.getByRole("button", { name: "Retry", exact: true }).filter({ visible: true }).first();
    const url = base + "/ui#settings";
    let release;
    const held = new Promise(resolve => { release = resolve; });
    await page.route("**/setup/summary", async route => { await held; await route.continue(); }, { times: 1 });
    const setup = page.waitForRequest(response => response.url() === base + "/setup/summary");
    await page.goto(base + "/ui/#project/atlas");
    await setup;
    await page.locator(boot).waitFor();
    const motion = await page.locator(`${boot} circle`).evaluateAll(circles => circles.map(circle => getComputedStyle(circle).animationName));
    assert(motion.length > 0 && motion.every(name => name === "none"), JSON.stringify(motion));
    await page.waitForFunction(() => window.shellFrames.length > 0);
    const colors = await page.evaluate(() => [...new Set(window.shellFrames)]);
    assert.deepEqual(colors, ["rgb(229, 233, 240)"], "first visible frames in stored light mode");
    release();
    await page.getByRole("heading", { name: "Atlas", level: 1, exact: true }).waitFor();
    await page.locator(boot).waitFor({ state: "hidden" });

    let releaseRoute;
    const heldRoute = new Promise(resolve => { releaseRoute = resolve; });
    const holdRoute = async route => { await heldRoute; await route.continue(); };
    await page.route(lookup, holdRoute);
    const selectedRoute = page.waitForRequest(request => request.url() === base + (original ? "/setup" : "/ui/fragments/settings"));
    await page.goto(url);
    await selectedRoute;
    if (original) await page.locator(boot).waitFor();
    else assert.equal(await ready.isVisible(), false);
    releaseRoute();
    await ready.waitFor();
    await page.unroute(lookup, holdRoute);

    let attempts = 0;
    let failure = 503;
    await page.route(lookup, route => {
      ++attempts;
      if (failure === "offline") return route.abort("internetdisconnected");
      return failure ? route.fulfill({ status: failure, json: { error: "Fixture route unavailable" } }) : route.continue();
    });
    await page.reload();
    await retry.waitFor();
    assert.equal(await ready.isVisible(), false);
    assert.equal(page.url(), url);
    failure = 0;
    await ready.waitFor({ timeout: 18000 });
    await heading.waitFor();
    assert(attempts >= 2);
    assert.equal(page.url(), url);
    await page.getByText("Connection details", { exact: true }).click();
    await page.getByText(/^token required$/i).filter({ visible: true }).first().waitFor();

    failure = 404;
    await page.reload();
    await retry.waitFor();
    const failed = attempts;
    await page.waitForTimeout(2500);
    if (!original) assert.equal(attempts, failed, "a missing route should wait for Retry");
    failure = 0;
    await retry.click();
    await ready.waitFor();
    assert.equal(page.url(), url);

    let simulateOffline = true;
    await page.route("**/setup/summary", route => simulateOffline ? route.abort("internetdisconnected") : route.continue());
    await page.goto(base + "/ui/#agents");
    await page.getByText(/You appear to be offline/).waitFor();
    await retry.waitFor();
    simulateOffline = false;
    await retry.click();
    await page.getByRole("heading", { name: "Agents", exact: true, level: 1 }).waitFor();
    assert.equal(new URL(page.url()).hash, "#agents");

    if (!original) {
      await page.route("**/ui.js?*", route => route.abort("failed"), { times: 1 });
      await page.reload();
      await page.getByText("Tycho could not finish loading its browser files.", { exact: true }).waitFor();
      await retry.click();
      await page.getByRole("heading", { name: "Agents", exact: true, level: 1 }).waitFor();
    }
    console.log(`${width}x${height} passed held setup and route, light first frames, reduced motion, 503 recovery, missing route Retry, offline Retry${original ? "" : ", browser script Retry"}`);
  } finally { await context.close(); }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  const failures = [];
  for (const [width, height] of VIEWPORTS) {
    try {
      await fixture(true, sample => checkAssets(browser, sample, original, width, height));
      await fixture(true, sample => checkStartup(browser, sample, original, width, height));
    } catch (error) { failures.push(`${width}x${height} ${error.stack}`); }
  }
  assert.deepEqual(failures, []);
}).catch(error => { console.error(error); process.exitCode = 1; });
