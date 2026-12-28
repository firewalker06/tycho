"use strict";

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const path = require("node:path");
const { browserContext, run, VIEWPORTS } = require("./original_access.cjs");

const noScripts = "JavaScript is required to open Tycho. Enable it, then reload this page.";

async function checkEntry(browser, base, width, height) {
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
  await fixture(true, async ({ base }) => {
    execFileSync("ruby", [path.join(__dirname, "../http/shell_assets.rb"), new URL(base).port,
      original ? "original" : "next"], { stdio: "inherit" });
    for (const [width, height] of VIEWPORTS) await checkEntry(browser, base, width, height);
  });
  const failures = [];
  for (const [width, height] of VIEWPORTS) {
    try {
      await fixture(true, sample => checkStartup(browser, sample, original, width, height));
    } catch (error) { failures.push(`${width}x${height} ${error.stack}`); }
  }
  assert.deepEqual(failures, []);
}).catch(error => { console.error(error); process.exitCode = 1; });
