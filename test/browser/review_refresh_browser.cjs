"use strict";

const assert = require("node:assert/strict");
const { mkdir } = require("node:fs/promises");
const path = require("node:path");
const { fixture, pull } = require("../support/review_fixture.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && product, "Pass --ruby APP or --binary HOST");
const evidence = process.env.TYCHO_REVIEW_EVIDENCE;

async function trial(browser, scenario) {
  const vm = await fixture(target, path.resolve(product));
  const context = await browser.newContext({
    viewport: { width: 320, height: 844 }, isMobile: true, hasTouch: true, serviceWorkers: "block"
  });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
  await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
  const page = await context.newPage();
  const patchGate = [];
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(10000);
  const queue = page.locator("[data-review-queue][data-full=false]");
  const snapshot = page.locator(".review-snapshot");
  const manage = page.locator(".review-manage");
  const restore = label => page.getByText(label, { exact: true }).waitFor();

  try {
    await vm.start();
    const agent = await vm.create("Linked review refresh fixture");
    const api = "/agents/" + agent + "/pull-requests";
    const selection = "#agent/" + agent + "/pr-diffs/";
    const attach = async url => {
      const { catalog_revision } = await vm.json(api);
      const result = await vm.json(api, 201, { method: "POST", data: { url, catalog_revision } });
      return result.pull_request_id;
    };
    const amber = await attach(vm.pullUrl);
    const cobalt = await attach(vm.secondPullUrl);
    const refreshPath = api + "/" + amber + "/refresh";
    const fragmentPath = "/ui/fragments/agents/" + agent + "/review";
    let fragmentReads = 0;
    page.on("request", request => {
      if (new URL(request.url()).pathname === fragmentPath) fragmentReads++;
    });

    const refreshAmber = () => page.locator('[data-review-action="' + amber + '/refresh"]').click();
    const switchTo = async id => {
      await manage.locator("summary").waitFor();
      if (await manage.getAttribute("open") === null) await manage.locator("summary").click();
      const selected = manage.locator('a[href="' + selection + id + '"]');
      await selected.click();
      await manage.locator('a[aria-current="page"][href="' + selection + id + '"]').waitFor();
    };
    const amberResponse = () => {
      const response = page.waitForResponse(response => new URL(response.url()).pathname === refreshPath &&
        response.request().method() === "POST");
      response.catch(() => {});
      return response;
    };
    const visibleRevision = head => snapshot.filter({ hasText: head }).waitFor();
    const holdPatch = () => {
      const gate = Promise.withResolvers();
      patchGate.push(gate);
      vm.control.pausePatch = gate.promise;
      return gate;
    };
    const waitForPatch = async count => {
      const deadline = Date.now() + 5000;
      while (vm.requests.filter(item => item.route === pull && item.diff).length < count) {
        assert(Date.now() < deadline, "Amber did not reach the delayed provider read");
        await new Promise(resolve => setTimeout(resolve, 25));
      }
    };

    await page.goto(vm.origin + "/ui" + selection + cobalt);
    await restore("Diff not fetched");
    await page.locator('[data-review-action="' + cobalt + '/refresh"]').click();
    await visibleRevision(vm.headOne);
    await switchTo(amber);
    await restore("Diff not fetched");
    if (scenario !== "first-fetch") {
      await refreshAmber();
      await visibleRevision(vm.headOne);
      vm.control.head = vm.headTwo;
    }

    let olderResult, deliverOlder;
    if (scenario === "overlap") {
      olderResult = Promise.withResolvers();
      deliverOlder = Promise.withResolvers();
      patchGate.push(deliverOlder);
      await page.route(url => url.pathname === refreshPath, async route => {
        const response = await route.fetch();
        olderResult.resolve(await response.json());
        await deliverOlder.promise;
        await route.fulfill({ response });
      }, { times: 1 });
    }

    const requestsBefore = vm.requests.filter(item => item.route === pull && item.diff).length;
    const old = holdPatch();
    const olderResponse = amberResponse();
    await refreshAmber();
    await waitForPatch(requestsBefore + 1);
    await switchTo(cobalt);
    await page.locator('[data-review-queue][data-file="second.js"]').waitFor();
    await switchTo(amber);
    if (scenario === "first-fetch") await restore("Diff not fetched");
    else await visibleRevision(vm.headOne);

    if (scenario === "overlap") {
      old.resolve();
      assert.equal((await olderResult.promise).diff.head_sha, vm.headTwo);
      vm.control.head = vm.headThree;
      const newer = holdPatch();
      await refreshAmber();
      await restore("Loading PR diff");
      await waitForPatch(requestsBefore + 2);
      const readsBeforeRelease = fragmentReads;
      deliverOlder.resolve();
      assert.equal((await (await olderResponse).json()).diff.head_sha, vm.headTwo);
      await page.evaluate(() => new Promise(requestAnimationFrame));
      assert.equal(fragmentReads, readsBeforeRelease, "An older refresh triggered a new fragment load");
      assert.match(await snapshot.textContent(), new RegExp(vm.headOne));
      assert.equal(await page.getByText("Loading PR diff", { exact: true }).isVisible(), true);
      const newerResponse = amberResponse();
      newer.resolve();
      assert.equal((await (await newerResponse).json()).diff.head_sha, vm.headThree);
      await page.getByText("Loading PR diff", { exact: true }).waitFor({ state: "hidden" });
      await visibleRevision(vm.headThree);
      const scrolled = await queue.locator(".review-code").evaluate(code => code.scrollWidth > code.clientWidth);
      assert(scrolled, "The long line should scroll inside the diff");
    } else {
      if (scenario === "changed-revision") {
        await queue.locator("[data-review-picker]").selectOption("second.js");
        await page.locator('[data-review-queue][data-file="second.js"]').waitFor();
      }
      old.resolve();
      const expected = scenario === "first-fetch" ? vm.headOne : vm.headTwo;
      assert.equal((await (await olderResponse).json()).diff.head_sha, expected);
      await visibleRevision(expected);
      if (scenario === "first-fetch") await queue.locator("[data-review-row]").filter({ hasText: "fixture_one" }).first().waitFor();
      else assert.equal(await queue.getAttribute("data-file"), "second.js");
    }

    assert.equal(new URL(page.url()).hash, selection + amber);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 320, "Review must fit the viewport");
    assert.deepEqual(vm.posts, []);
    assert.deepEqual(errors, []);
    if (evidence) await page.screenshot({ path: path.join(evidence, scenario + "-settled.png") });
    console.log(JSON.stringify({ scenario, previous: scenario === "first-fetch" ? null : vm.headOne,
      current: await snapshot.textContent(), selectedFile: await queue.getAttribute("data-file"), providerWrites: vm.posts.length }));
  } catch (error) {
    if (evidence) await page.screenshot({ path: path.join(evidence, scenario + "-failure.png") }).catch(() => {});
    throw error;
  } finally {
    for (const gate of patchGate) gate.resolve();
    await context.close();
    await vm.dispose();
  }
}

(async () => {
  if (evidence) await mkdir(evidence, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    args: ["--disable-background-networking", "--proxy-server=http://127.0.0.1:9"]
  });
  try {
    for (const scenario of ["first-fetch", "changed-revision", "overlap"]) {
      try {
        await trial(browser, scenario);
      } catch (error) {
        console.error(scenario, error);
        process.exitCode = 1;
      }
    }
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
