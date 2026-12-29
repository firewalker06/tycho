"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { fixture } = require("../support/review_fixture.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, product] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(target) && product, "Pass --ruby APP or --binary HOST");
const viewports = [{ width: 1440, height: 900 }, { width: 390, height: 844 }];
const evidence = process.env.TYCHO_REVIEW_SYNTAX_EVIDENCE;
const patchName = "a-nested.patch";
const minimumContrast = 4.5;

function rubySource(bytes) {
  // Each 'é' takes two UTF-8 bytes. Review counts source bytes without newlines.
  const lines = ["class Limit", ...Array(127).fill("  #" + "é".repeat(255)), "end"];
  const used = lines.reduce((total, line) => total + Buffer.byteLength(line), 0);
  lines.splice(-1, 0, "  #" + "a".repeat(bytes - used - 3));
  return lines.join("\n") + "\n";
}

async function measurePatch(code) {
  const tokens = code.locator("[data-code-language=diff] > .token:is(.deleted, .inserted)");
  await tokens.last().waitFor();
  await code.page().waitForFunction(() => {
    const row = document.querySelector(".review-code .review-line.added");
    return row && getComputedStyle(row).backgroundColor !== "rgba(0, 0, 0, 0)";
  });
  assert.equal(await tokens.count(), 4);
  return tokens.evaluateAll(nodes => {
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 1;
    const paint = canvas.getContext("2d", { willReadFrequently: true });
    const pixel = () => Array.from(paint.getImageData(0, 0, 1, 1).data).slice(0, 3);
    const luminance = rgb => rgb.map(value => value / 255).reduce((sum, channel, index) => {
      const linear = channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4;
      return sum + linear * [0.2126, 0.7152, 0.0722][index];
    }, 0);
    const fill = color => {
      paint.fillStyle = color;
      paint.fillRect(0, 0, 1, 1);
    };
    return nodes.map(node => {
      const row = node.closest("[data-review-row]");
      const layers = [];
      for (let parent = node; parent; parent = parent.parentElement) {
        layers.unshift(getComputedStyle(parent).backgroundColor);
      }
      fill("#fff");
      layers.forEach(fill);
      const background = pixel();
      fill(getComputedStyle(node).color);
      const foreground = pixel();
      const [darker, lighter] = [luminance(foreground), luminance(background)].sort((a, b) => a - b);
      return {
        row: row.classList.contains("added") ? "added" : "removed",
        token: node.classList.contains("deleted") ? "deleted" : "inserted",
        sign: row.querySelector("code").textContent[0],
        source: node.textContent,
        background, foreground, contrast: (lighter + 0.05) / (darker + 0.05),
      };
    });
  });
}

async function trial(browser, vm, url, viewport, theme) {
  const phone = viewport.width === 390;
  const context = await browser.newContext({
    viewport, colorScheme: theme, deviceScaleFactor: 1, isMobile: phone, hasTouch: phone,
    serviceWorkers: "block", reducedMotion: "reduce",
  });
  let page;
  try {
    await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
    await context.addInitScript(({ token, theme }) => {
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", theme);
    }, { token: vm.token, theme });
    page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.setDefaultTimeout(10000);
    const queue = page.locator("[data-review-queue]");
    const code = queue.locator(".review-code");
    const selectFile = async file => {
      const picker = queue.locator("[data-review-picker]");
      if (phone) await picker.selectOption(file);
      else await queue.locator('[data-review-file="' + file + '"]').click();
      await queue.locator(".review-source h3").getByText(file, { exact: true }).waitFor();
    };

    await page.goto(url);
    await queue.waitFor();
    assert.equal(await page.locator("html").getAttribute("data-appearance"), theme);
    await selectFile(patchName);
    const samples = await measurePatch(code);
    if (evidence) {
      await code.scrollIntoViewIfNeeded();
      await page.evaluate(() => document.fonts.ready);
      await page.screenshot({ path: path.join(evidence, `${viewport.width}x${viewport.height}-${theme}-nested-patch.png`) });
    }
    await page.reload();
    assert.deepEqual(await measurePatch(code), samples);

    await selectFile("limit.rb");
    await code.locator('[data-code-language="ruby"] .token.keyword').getByText("class", { exact: true }).waitFor();
    await selectFile("over.rb");
    await code.getByText(/class Limit/).first().waitFor();
    assert.equal(await code.locator("[data-code-language]").count(), 0);
    assert.deepEqual(errors, []);
    return { ...viewport, theme, samples, atLimit: "highlighted", aboveLimit: "plain text" };
  } catch (error) {
    console.error(vm.diagnostics());
    if (page) console.error((await page.locator("body").innerText().catch(() => "")).slice(0, 1500));
    throw error;
  } finally {
    await context.close();
  }
}

(async () => {
  const before = { [patchName]: "@@ -1 +1 @@\n-previous old source\n+previous new source\n" };
  const after = { [patchName]: "@@ -1 +1 @@\n-current old source\n+current new source\n",
    "limit.rb": rubySource(65536), "over.rb": rubySource(65537) };
  const vm = await fixture(target, path.resolve(product), { before, after });
  let browser;
  try {
    await vm.start();
    const agent = await vm.create("Review syntax fixture");
    const api = "/agents/" + agent + "/pull-requests";
    const { catalog_revision } = await vm.json(api);
    const { pull_request_id: id } = await vm.json(api, 201, { method: "POST", data: { url: vm.pullUrl, catalog_revision } });
    const { diff } = await vm.json(api + "/" + id + "/refresh", 200, { method: "POST", data: {} });
    for (const [file, bytes] of [["limit.rb", 65536], ["over.rb", 65537]]) {
      const source = diff.files.find(entry => entry.path === file);
      const size = source.hunks.flatMap(hunk => hunk.lines).reduce((sum, line) => sum + Buffer.byteLength(line.content), 0);
      assert.equal(size, bytes);
    }
    if (evidence) fs.mkdirSync(evidence, { recursive: true });
    browser = await chromium.launch({
      executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      args: ["--disable-background-networking"],
    });
    const url = vm.origin + "/ui#agent/" + agent + "/pr-diffs/" + id;
    const trials = [];
    for (const viewport of viewports) {
      for (const theme of ["dark", "light"]) {
        const result = await trial(browser, vm, url, viewport, theme);
        trials.push(result);
        console.log(JSON.stringify(result));
      }
    }
    for (const { width, theme, samples } of trials) {
      assert.deepEqual(samples.map(({ row, token, sign, source }) => [row, token, sign, source]), [
        ["removed", "deleted", "-", "-previous old source"],
        ["removed", "inserted", "-", "+previous new source"],
        ["added", "deleted", "+", "-current old source"],
        ["added", "inserted", "+", "+current new source"],
      ]);
      assert.notDeepEqual(samples[0].background, samples[2].background);
      assert.notDeepEqual(samples[0].foreground, samples[1].foreground);
      for (const { row, token, contrast } of samples) {
        assert(contrast >= minimumContrast, `${width}px ${theme}: ${token} token on ${row} row has ${contrast.toFixed(2)}:1 contrast`);
      }
    }
    assert.equal(vm.requests.filter(item => item.method === "POST").length, 0);
    assert.deepEqual(vm.bad, []);
  } finally {
    try { await browser?.close(); } finally { await vm.dispose(); }
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
