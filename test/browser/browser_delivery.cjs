"use strict";

const assert = require("node:assert/strict");
const { createHash, randomUUID } = require("node:crypto");
const http = require("node:http");
const { inflateSync } = require("node:zlib");
const { run, browserContext } = require("./original_access.cjs");

const baseline = process.env.TYCHO_BROWSER_BASELINE === "1";
const width = 1440;
const height = 1000;
const budgets = { shell: 125000, projects: 140000, agent: 320000, settings: 185000 };
const expectedFeatures = {
  shell: [], projects: ["lifecycle"], agent: ["agent", "lifecycle"], settings: ["settings", "trace"],
};
const baseScripts = ["/ui-helpers.js", "/ui.js"];

async function scriptBytes(page) {
  await page.waitForFunction(() => performance.getEntriesByType("resource").some(entry => entry.initiatorType === "script"));
  const assets = await page.evaluate(() => performance.getEntriesByType("resource")
    .filter(entry => entry.initiatorType === "script")
    .map(entry => ({ path: new URL(entry.name).pathname, version: new URL(entry.name).searchParams.get("v"),
      body: entry.decodedBodySize, network: entry.transferSize ? entry.encodedBodySize : 0,
      transfer: entry.transferSize })));
  return { assets, decodedBodyBytes: assets.reduce((sum, item) => sum + item.body, 0),
    networkBodyBytes: assets.reduce((sum, item) => sum + item.network, 0) };
}

function featureName(asset) {
  return /^\/ui-feature\/(.+)-[a-f\d]{16}\.js$/.exec(asset.path)?.[1];
}

async function contextFor(browser, token, extra = {}) {
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", serviceWorkers: "block", ...extra });
  await context.addInitScript(value => {
    if (value) localStorage.setItem("hq.remote.token", value);
    sessionStorage.setItem("hq.remote.agentSort", "project_asc");
  }, token || "");
  return context;
}

async function ready(page, name) {
  if (name === "agent") {
    await page.getByRole("heading", { name: "Delivery fixture", exact: true, level: 1 }).waitFor();
  } else if (name === "settings") {
    await page.getByRole("button", { name: "Copy URL", exact: true }).waitFor();
  } else {
    await page.getByRole("searchbox", { name: "Filter agents and projects" }).waitFor();
    await page.locator('a.catalog-project-link[href="#project/atlas"]').waitFor();
  }
}

async function measure(browser, { base, token }, original) {
  const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json" };
  const response = await fetch(base + "/agents", { method: "POST", headers, body: JSON.stringify({
    project_key: "atlas", name: "Delivery fixture", agent: "codex", template_key: "custom",
    client_request_id: randomUUID(), start: false, prompt: "Read the delivery fixture",
  }) });
  assert(response.ok, "Seed an idle agent: HTTP " + response.status + " " + (response.ok ? "" : await response.text()));
  const { agent } = await response.json();
  assert(agent?.key);
  const agentHash = "#agent/" + encodeURIComponent(agent.key);
  const cases = { shell: "#now", projects: "#agents", agent: agentHash, settings: "#settings" };
  const results = {};
  for (const [name, hash] of Object.entries(cases)) {
    const context = await contextFor(browser, name === "shell" ? null : token);
    try {
      if (name !== "shell") await context.addInitScript(value => localStorage.setItem("hq.remote.token", value), token);
      const page = await context.newPage();
      const errors = [];
      page.on("pageerror", error => errors.push(error.message));
      const documentReply = await page.goto(base + "/ui" + hash);
      if (name === "shell") await page.getByLabel("Remote token", { exact: true }).waitFor();
      else await ready(page, name);
      if (!baseline && !original) {
        await page.locator("#feature-status").waitFor({ state: "hidden" });
      }
      results[name] = await scriptBytes(page);
      assert.deepEqual(errors, []);
      if (!baseline && !original) {
        const { assets, networkBodyBytes } = results[name];
        const version = await documentReply.headerValue("x-tycho-asset-version");
        assert(networkBodyBytes > 0 && networkBodyBytes <= budgets[name], name + " script body budget");
        assert.deepEqual(assets.filter(asset => featureName(asset)).map(featureName).sort(), expectedFeatures[name]);
        assert.deepEqual(assets.filter(asset => !featureName(asset)).map(asset => asset.path).sort(), baseScripts);
        assert(assets.every(asset => asset.path.endsWith("-" + version + ".js") || asset.version === version));
      }
    } finally { await context.close(); }
  }
  if (!baseline && !original) {
    results.encoding = await checkFeatureEncoding(base, results.agent.assets.find(asset => featureName(asset) === "agent").path);
    results.cached = await checkCacheAndBack(browser, base, token);
    results.recovery = await checkRecovery(browser, base, token, agentHash);
  }
  console.log(JSON.stringify({ viewport: [width, height], deviceScaleFactor: 1, colorScheme: "dark", results }, null, 2));
}

async function requestFeature(url, method, preference) {
  const headers = preference === null ? {} : { "Accept-Encoding": preference };
  return new Promise((resolve, reject) => {
    const request = http.request(url, { method, headers, signal: AbortSignal.timeout(5000) }, async response => {
      try {
        const chunks = [];
        for await (const chunk of response) chunks.push(chunk);
        resolve({ status: response.statusCode, headers: response.headers, body: Buffer.concat(chunks) });
      } catch (error) { reject(error); }
    });
    request.on("error", reject);
    request.end();
  });
}

async function checkFeatureEncoding(base, path) {
  const url = base + path;
  const cases = [
    [null, null],
    ["", null],
    ["identity", null],
    ["deflate", "deflate"],
    ["gzip, deflate, br, zstd", "deflate"],
    ["identity;q=1, deflate;q=0.2", null],
    [["identity;q=1", "deflate;q=0.2"], null],
    ["deflate;q=0.8, identity;q=0.4", "deflate"],
    ["deflate;q=0.5, identity;q=0.5", "deflate"],
    ["deflate;q=0, identity", null],
    ["*;q=1, deflate;q=0", null],
    ["*;q=1, deflate;q=0.2, identity;q=0.6", null],
    ["*;q=0, DeFlAtE ; Q=0.7", "deflate"],
    ["*;q=0.4, identity;q=0", "deflate"],
    ["*;q=0, identity;q=0.8", null],
    ["gzip, deflate;q=0, identity;q=0", null, 406],
    ["*;q=0", null, 406],
  ];
  let identity, compressedBytes;
  const observations = [];
  for (const [preference, coding, status = 200] of cases) {
    const get = await requestFeature(url, "GET", preference);
    const head = await requestFeature(url, "HEAD", preference);
    const label = JSON.stringify(preference);
    const responseHeaders = ["content-encoding", "content-length", "content-type", "cache-control", "vary", "x-tycho-asset-version"];
    assert.equal(get.status, status, label);
    assert.equal(head.status, get.status, label);
    assert.deepEqual(responseHeaders.map(name => head.headers[name]), responseHeaders.map(name => get.headers[name]), label);
    assert.equal(get.headers["content-encoding"] ?? null, coding, label);
    assert.equal(get.headers.vary, "Accept-Encoding", label);
    assert.equal(get.headers["cache-control"], status === 200 ? "public, max-age=31536000, immutable" : "no-store", label);
    assert.equal(Number(get.headers["content-length"]), get.body.length, label);
    assert.equal(head.body.length, 0, label);
    let decodedSha256 = null;
    if (status === 200) {
      const decoded = coding === "deflate" ? inflateSync(get.body) : get.body;
      identity ??= decoded;
      assert.deepEqual(decoded, identity, label);
      if (coding === "deflate") {
        assert(get.body.length > 0 && get.body.length < identity.length, label);
        compressedBytes = get.body.length;
      }
      decodedSha256 = createHash("sha256").update(decoded).digest("hex");
    }
    observations.push({ preference, status, coding, contentLength: get.body.length, headBodyBytes: head.body.length,
      cache: get.headers["cache-control"], vary: get.headers.vary, assetVersion: get.headers["x-tycho-asset-version"], decodedSha256 });
  }
  return { compressedBytes, identityBytes: identity.length, observations };
}

async function checkCacheAndBack(browser, base, token) {
  const context = await contextFor(browser, token);
  try {
    const page = await context.newPage();
    await page.goto(base + "/ui#agents");
    await ready(page, "projects");
    const settingsReply = page.waitForResponse(reply => featureName({ path: new URL(reply.url()).pathname }) === "settings");
    await page.locator("#rail-settings").click();
    await ready(page, "settings");
    assert.match(await (await settingsReply).headerValue("cache-control"), /public, max-age=31536000, immutable/);

    await page.goBack();
    await ready(page, "projects");
    await page.goForward();
    await ready(page, "settings");
    const first = await scriptBytes(page);
    assert.equal(first.assets.filter(asset => featureName(asset) === "settings").length, 1, "Back and Forward reuse the controller");

    const warm = await context.newPage();
    await warm.goto(base + "/ui#settings");
    await ready(warm, "settings");
    const cached = (await scriptBytes(warm)).assets.filter(asset => ["settings", "trace"].includes(featureName(asset)));
    assert.equal(cached.length, 2);
    assert(cached.every(asset => asset.transfer === 0 && asset.body > 0), "Reopen uses the browser cache");

    await page.reload();
    await ready(page, "settings");
    assert.equal(new URL(page.url()).hash, "#settings");
    return { settingsAndTrace: cached, back: true, forward: true, refresh: true };
  } finally { await context.close(); }
}

async function checkRecovery(browser, base, token, agentHash) {
  const context = await contextFor(browser, null);
  try {
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    await page.goto(base + "/ui" + agentHash);
    const field = page.getByLabel("Remote token", { exact: true });
    await field.waitFor();
    assert.equal(new URL(page.url()).hash, agentHash);
    assert(!(await scriptBytes(page)).assets.some(featureName), "Protected route waits for the token");
    await field.fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await ready(page, "agent");
    assert.equal(new URL(page.url()).hash, agentHash);
    await page.locator('#primary-nav a[href="#agents"]').evaluate(link => link.click());
    await ready(page, "projects");
    await context.setOffline(true);
    await page.locator("#rail-settings").click();
    await page.locator("#retry-feature").waitFor();
    assert.equal(new URL(page.url()).hash, "#settings");
    await context.setOffline(false);
    await ready(page, "settings");
    await page.goBack();
    await ready(page, "projects");
    await page.locator('a.catalog-project-link[href="#project/atlas"]').click();
    await page.getByRole("heading", { name: "Atlas", exact: true, level: 1 }).waitFor();
    await page.getByText("1 agent on this project", { exact: true }).waitFor();
    assert.deepEqual(errors, []);
  } finally { await context.close(); }

  // Use a separate cold context to interrupt the first request for the Create controller.
  const action = await browserContext(browser, base, width, height);
  try {
    await action.addInitScript(value => {
      localStorage.setItem("hq.remote.token", value);
      sessionStorage.setItem("hq.remote.agentSort", "project_asc");
    }, token);
    const page = await action.newPage();
    await page.route(/\/ui-feature\/agent-[a-f\d]{16}\.js$/, route => route.abort("failed"), { times: 1 });
    await page.goto(base + "/ui#agents");
    await ready(page, "projects");
    await page.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    const retry = page.locator("#retry-feature");
    await retry.waitFor();
    assert.equal(new URL(page.url()).hash, "#agents");
    await retry.click();
    const dialog = page.locator("#task-dialog");
    await dialog.getByRole("textbox", { name: "Prompt" }).waitFor();
    await dialog.getByRole("button", { name: "Close", exact: true }).click();
    await dialog.waitFor({ state: "hidden" });
    const create = page.getByRole("button", { name: "Create", exact: true });
    await page.waitForFunction(button => button === document.activeElement, await create.elementHandle());
    await ready(page, "projects");
  } finally { await action.close(); }
  return { protectedAgent: true, offlineSettings: true, createAfterScriptRetry: true, returnToProjects: true };
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  await fixture(true, sample => measure(browser, sample, original), 1, require.resolve("../fixtures/daily_codex.rb"));
}).catch(error => { console.error(error); process.exitCode = 1; });
