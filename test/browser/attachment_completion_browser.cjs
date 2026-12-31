"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/attachment_fixture.cjs");

const [target, source] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && source);
const original = target === "--reference";
const designGuide = process.env.ATTACHMENT_DESIGN_GUIDE ? fs.readFileSync(process.env.ATTACHMENT_DESIGN_GUIDE) : null;
const scripts = {
  "mermaid.min.js": "mermaid@12.2.0",
  "marked.umd.js": "marked@18.0.3",
  "purify.min.js": "dompurify@3.4.17",
};
if (original) assert(process.env.ATTACHMENT_REFERENCE_ASSETS, "Provide the pinned browser libraries in a local directory.");

const charts = [
  "flowchart LR\n  A[Start] --> B{Ready?}\n  B -->|yes| C[Done]",
  "sequenceDiagram\n  Alice->>Bob: Review\n  Bob-->>Alice: Done",
  "classDiagram\n  Animal <|-- Duck\n  Animal : +String name",
  "stateDiagram-v2\n  [*] --> Draft\n  Draft --> Ready\n  Ready --> [*]",
  "erDiagram\n  USER ||--o{ TASK : owns",
  "flowchart LR\n  A -->",
];
const note = "Composer fixture bytes.\n";
const jsonSource = '{"status":"ready","active":true,"count":7}';
const diffSource = "@@ -1,2 +1,2 @@\n-old\n+new\n context\n";
const erbSource = "<main><%= title %></main>";
const longName = "release-" + "verification".repeat(8) + ".txt";
const codeUploads = [
  { name: longName, mimeType: "text/plain", buffer: Buffer.from("Ready to ship") },
  { name: "uploaded.json", mimeType: "application/json", buffer: Buffer.from(jsonSource) },
  { name: "change.diff", mimeType: "text/plain", buffer: Buffer.from(diffSource) },
  { name: "view.html.erb", mimeType: "text/plain", buffer: Buffer.from(erbSource) },
];
const report = `<!doctype html><html lang="en" data-theme="light"><head><title>Local design guide</title>
  <style>
    :root { color: #141414; background: #fff; }
    :root[data-theme="dark"] { color: #eee; background: #222; }
    button:focus-visible { outline: 3px solid currentColor; }
  </style></head><body><h1>Local design guide</h1>
  <button id="go">Run preview</button><button id="theme" aria-pressed="false">Dark theme</button>
  <output id="result">Waiting</output></body></html>`;
const sidecar = `
  const result = document.querySelector("output");
  result.value = "Ready for preview";
  document.querySelector("#go").onclick = () => {
    let opaque = false;
    try { parent.document.title; } catch { opaque = true; }
    result.value = opaque ? "Updated in opaque frame" : "Bad origin";
  };
  document.querySelector("#theme").onclick = event => {
    const button = event.currentTarget;
    const dark = button.getAttribute("aria-pressed") === "false";
    button.setAttribute("aria-pressed", String(dark));
    document.documentElement.dataset.theme = dark ? "dark" : "light";
  };
`;

function renderedContrast(node) {
  const parse = value => (value.match(/[\d.]+/g) || []).map(Number);
  const luminance = rgb => rgb.slice(0, 3).map(value => value / 255)
    .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4)
    .reduce((result, value, i) => result + value * [0.2126, 0.7152, 0.0722][i], 0);
  const foreground = parse(getComputedStyle(node).color);
  let background = [255, 255, 255];
  for (let element = node; element; element = element.parentElement) {
    const color = parse(getComputedStyle(element).backgroundColor);
    if (color.length === 3 || color[3] === 1) {
      background = color;
      break;
    }
  }
  const [low, high] = [luminance(foreground), luminance(background)].sort((a, b) => a - b);
  return (high + 0.05) / (low + 0.05);
}

async function checkHighlightRecoveryAndContrast(page, open, id, width) {
  const prismPath = /\/ui-feature\/prism-/;
  let requests = 0;
  await page.route(prismPath, route => ++requests === 1 ? route.abort() : route.continue());
  const failed = page.waitForEvent("requestfailed", request => prismPath.test(request.url()));
  await open("#attachment/" + id);
  await failed;
  const code = page.locator(".attachment-code code");
  const formatted = JSON.stringify(JSON.parse(jsonSource), null, 2);
  assert.equal(await code.textContent(), formatted);
  assert.equal(await code.locator(".token").count(), 0);
  await page.getByLabel("Attachment actions", { exact: true }).press("Enter");
  await page.getByRole("button", { name: "Refresh cache", exact: true }).click();
  await code.locator(".token.boolean").waitFor();
  assert.equal(requests, 2);
  await page.unroute(prismPath);

  const ratios = {};
  for (const theme of ["builtin:garden", "builtin:senggigi-beach", "builtin:waking-up", "builtin:coast"]) {
    await page.evaluate(id => {
      localStorage.setItem("hq.remote.themes.v1", JSON.stringify({ custom: [], selected: { light: id } }));
    }, theme);
    await page.reload();
    await code.locator(".token.boolean").waitFor();
    assert.equal(await page.locator("html").getAttribute("data-theme"), theme);
    ratios[theme] = {};
    for (const type of ["property", "string", "number", "boolean"]) {
      const ratio = await code.locator(".token." + type).first().evaluate(renderedContrast);
      assert(ratio >= 4.5, `${width}px ${theme} ${type} contrast ${ratio.toFixed(2)}:1`);
      ratios[theme][type] = Number(ratio.toFixed(2));
    }
  }
  await page.evaluate(() => localStorage.removeItem("hq.remote.themes.v1"));
  await page.reload();
  console.log(JSON.stringify({ width, prismRetried: true, jsonContrast: ratios }));
}

async function checkFileBlocks(page) {
  await page.reload();
  const rows = page.locator('[data-message-role="user"] .attachment-row');
  await rows.last().waitFor();
  await page.locator("#task-upload:enabled").waitFor();
  const settle = () => page.evaluate(async () => {
    await document.fonts.ready;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  });
  await settle();
  assert.equal(await rows.count(), 5);
  const preview = page.locator("#task-attachment-preview");
  const source = page.url();
  for (const [name, content] of [["composer-note.txt", note.trim()], [longName, "Ready to ship"]]) {
    const link = rows.getByRole("link", { name, exact: true });
    const row = rows.filter({ hasText: name });
    assert.match(await row.innerText(), /file \/ \d+ B/);
    const style = await row.evaluate(node => {
      const { gap, backgroundColor, borderWidth } = getComputedStyle(node);
      return { gap, backgroundColor, borderWidth };
    });
    assert.deepEqual(style, { gap: "10px", backgroundColor: "rgba(0, 0, 0, 0)", borderWidth: "1px" });
    await link.focus();
    await page.keyboard.press("Tab");
    const download = row.getByRole("button", { name: "Download " + name, exact: true });
    assert(await download.evaluate(node => node.matches(":focus-visible") &&
      getComputedStyle(node).outlineStyle !== "none"));
    assert.equal(await row.evaluate(node => node.scrollWidth <= node.clientWidth + 1), true);
    await row.evaluate(node => {
      node.scrollIntoView({ block: "center" });
      node.addEventListener("click", () => {
        window.fileTopAtOpen = node.getBoundingClientRect().top;
      }, { capture: true, once: true });
    });
    if (name === longName) await link.press("Enter");
    else await row.click({ position: { x: 12, y: 20 } });
    await preview.locator(".attachment-document").getByText(content, { exact: true }).waitFor();
    assert.equal(page.url(), source);
    const top = await page.evaluate(() => window.fileTopAtOpen);
    if (name === longName && await row.isVisible()) {
      await row.evaluate(node => node.closest(".task-conversation-scroll").scrollBy(0, 110));
      assert(Math.abs((await row.boundingBox()).y - top) > 100);
    }
    await preview.getByRole("button", { name: "Close preview" }).press("Enter");
    await preview.waitFor({ state: "hidden" });
    assert(await link.evaluate(node => node === document.activeElement));
    assert(Math.abs((await row.boundingBox()).y - top) < 2);
    await settle();
    assert(Math.abs((await row.boundingBox()).y - top) < 2);
  }
}

async function checkCodeUploads(page, vm, open, agent, width) {
  const code = page.locator(".attachment-code code");
  const openUpload = async name => {
    const item = agent.attachments.find(file => file.filename === name);
    assert(item?.id, "Missing uploaded file " + name);
    await open("#attachment/" + item.id);
    return item;
  };
  const json = await openUpload("uploaded.json");
  await code.locator(".token.boolean").waitFor();
  assert.equal(await code.textContent(), JSON.stringify(JSON.parse(jsonSource), null, 2));
  assert.equal(await (await vm.request(json.blob_path)).text(), jsonSource);
  await page.reload();
  await code.locator(".token.boolean").waitFor();

  await openUpload("change.diff");
  for (const mode of ["light", "dark"]) {
    await page.evaluate(value => localStorage.setItem("hq.remote.appearance", value), mode);
    await page.reload();
    assert.equal(await page.locator("html").getAttribute("data-appearance"), mode);
    const foregrounds = [];
    for (const selector of [".inserted-sign.inserted .prefix.inserted", ".deleted-sign.deleted .prefix.deleted", ".unchanged .prefix"]) {
      const token = code.locator(".token" + selector);
      foregrounds.push(await token.evaluate(node => getComputedStyle(node).color));
      assert(await token.evaluate(renderedContrast) >= 4.5, `${mode} diff contrast for ${selector}`);
    }
    assert.equal(new Set(foregrounds).size, 3, `${mode} diff colors`);
    assert.equal(await code.textContent(), diffSource);
  }

  await openUpload("view.html.erb");
  await code.locator(".token.tag").first().waitFor();
  assert.equal(await code.textContent(), erbSource);
  console.log(JSON.stringify({ width, uploadedJsonFormatted: true, diffAliases: true, erbMarkup: true }));
}

async function checkDesignGuide(page, frame, vm, item, width, height) {
  const guide = frame.contentFrame();
  await guide.getByRole("heading", { name: "Tycho Design System", exact: true }).waitFor();
  const root = guide.locator("html");
  const disclosure = guide.locator(".guide-contents-disclosure");
  const narrow = await root.evaluate(() => matchMedia("(max-width: 899px)").matches);
  const trigger = disclosure.locator("summary");
  const foundations = disclosure.getByRole("link", { name: "Foundations", exact: true });
  const route = page.url();
  if (narrow) {
    await trigger.press("Enter");
    assert(await trigger.evaluate(node => node.parentElement.open));
    await trigger.press("Tab");
  } else {
    await disclosure.getByRole("link", { name: "Actions", exact: true }).press("Shift+Tab");
  }
  const focus = await foundations.evaluate(node => ({
    active: node === document.activeElement,
    focusVisible: node.matches(":focus-visible"),
    activeLabel: document.activeElement?.textContent?.trim().slice(0, 80)
  }));
  assert(focus.active && focus.focusVisible, width + " px guide focus: " + JSON.stringify(focus));
  await page.keyboard.press("Enter");
  const section = guide.getByRole("heading", { name: "Foundations", exact: true });
  await section.waitFor();
  assert(await section.evaluate(node => node === document.activeElement));
  if (narrow) assert(!await disclosure.evaluate(node => node.open));
  assert.equal(page.url(), route);

  const appearance = guide.getByRole("combobox", { name: "Appearance", exact: true });
  const colors = () => root.evaluate(node => [node.dataset.appearance, node.dataset.theme, node.dataset.backdrop,
    getComputedStyle(node).getPropertyValue("--ds-background-canvas").trim()]);
  const dark = await colors();
  assert.equal(dark[0], "dark");
  await appearance.selectOption("nord");
  const light = await colors();
  assert.deepEqual(light.slice(0, 3), ["light", "nord", "none"]);
  assert.notEqual(light[3], dark[3]);
  await appearance.selectOption("builtin:senggigi-beach");
  assert.deepEqual((await colors()).slice(0, 3), ["light", "builtin:senggigi-beach", "photo"]);
  assert.equal(await page.locator("html").getAttribute("data-appearance"), "light");
  assert.equal(await frame.getAttribute("sandbox"), "allow-popups allow-scripts");
  assert(await root.evaluate(() => {
    try { void parent.document; return false; } catch { return true; }
  }));
  const bytes = await (await vm.request("/attachments/" + item.id + "/blob")).arrayBuffer();
  assert.deepEqual(Buffer.from(bytes), designGuide);
  console.log(JSON.stringify({ width, height, frameWidth: await root.evaluate(() => innerWidth),
    keyboardContents: true, focusMovedToHeading: true, themes: ["Dracula", "Nord", "Senggigi Beach"],
    outerAppearance: "light", sandbox: "opaque", downloadedHtmlBytes: bytes.byteLength }));
}

async function check(browser, width, height) {
  const vm = await fixture(target, path.resolve(source));
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light",
    isMobile: width === 390, hasTouch: width === 390, serviceWorkers: original ? "block" : "allow",
    storageState: { cookies: [], origins: [{ origin: vm.base, localStorage: [{ name: "hq.remote.appearance", value: "light" }] }] } });
  await context.route("**/*", route => {
    const url = new URL(route.request().url());
    if (url.origin === vm.base) return route.continue();
    const filename = path.posix.basename(url.pathname);
    if (original && url.hostname === "cdn.jsdelivr.net" && scripts[filename] && url.pathname.includes(scripts[filename])) {
      return route.fulfill({ path: path.join(process.env.ATTACHMENT_REFERENCE_ASSETS, filename), contentType: "application/javascript" });
    }
    return route.abort();
  });
  try {
    vm.write("report.js", sidecar);
    vm.write("data.json", jsonSource);
    const htmlBytes = designGuide || Buffer.from(report.replace('</body>', '<script src="report.js"></script></body>'));
    vm.write("card.html", htmlBytes);
    const fences = "~~~";
    vm.write("reports/notes.md", "# Chart fixtures\n\n" + charts.map(chart => fences + "mermaid\n" + chart + "\n" + fences).join("\n\n"));
    await vm.start();
    const key = await vm.create();
    const agent = await vm.completed(key);
    const items = Object.fromEntries(agent.attachments.map(item => [item.title, item]));
    const page = await context.newPage();
    page.setDefaultTimeout(30000);
    const open = hash => page.goto(vm.base + "/ui" + hash);
    await open("");
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    if (!original && !designGuide) await checkHighlightRecoveryAndContrast(page, open, items["Sample data"].id, width);
    await open("#attachment/" + items["HTML card"].id);
    const frame = page.getByTitle("HTML card preview", { exact: true });
    if (designGuide) {
      await checkDesignGuide(page, frame, vm, items["HTML card"], width, height);
      return;
    }
    const document = frame.contentFrame();
    await document.getByText("Ready for preview", { exact: true }).waitFor();
    const run = document.getByRole("button", { name: "Run preview" });
    if (width === 390) await run.tap();
    else await run.click();
    const updatedText = document.getByText("Updated in opaque frame", { exact: true });
    let htmlInteraction = width === 390 ? "tap" : "click";
    if (original && width === 390) {
      try {
        await updatedText.waitFor({ timeout: 5000 });
      } catch (error) {
        if (error.name !== "TimeoutError") throw error;
        await run.press("Enter");
        try {
          await updatedText.waitFor({ timeout: 5000 });
          htmlInteraction = "keyboard";
        } catch (keyboardError) {
          if (keyboardError.name !== "TimeoutError") throw keyboardError;
          const output = await document.locator("output").textContent();
          assert.notEqual(output, "Bad origin");
          htmlInteraction = "unconfirmed";
        }
      }
    } else {
      await updatedText.waitFor();
    }
    const opaque = htmlInteraction !== "unconfirmed";
    assert.equal(await frame.getAttribute("sandbox"), "allow-popups allow-scripts");
    const htmlApi = "/attachments/" + items["HTML card"].id;
    assert((await vm.json(htmlApi)).attachment.preview_assets["report.js"].startsWith("data:application/javascript;base64,"));
    const theme = document.getByRole("button", { name: "Dark theme" });
    const root = document.locator("html");
    await run.focus();
    await page.keyboard.press("Tab");
    assert(await theme.evaluate(button => button.matches(":focus-visible")));
    assert.equal(await theme.getAttribute("aria-pressed"), "false");
    await page.keyboard.press("Space");
    assert.equal(await theme.getAttribute("aria-pressed"), "true");
    assert.equal(await root.evaluate(node => getComputedStyle(node).backgroundColor), "rgb(34, 34, 34)");
    assert.equal(await page.locator("html").getAttribute("data-appearance"), "light");
    await page.keyboard.press("Enter");
    assert.equal(await theme.getAttribute("aria-pressed"), "false");
    assert.equal(await root.evaluate(node => getComputedStyle(node).backgroundColor), "rgb(255, 255, 255)");
    assert.deepEqual(Buffer.from(await (await vm.request(htmlApi + "/blob")).arrayBuffer()), htmlBytes);
    console.log(JSON.stringify({ width, height, opaque, companion: true, htmlInteraction,
      keyboardTheme: true, hostTheme: "light", downloadedHtmlBytes: htmlBytes.length }));

    await open("#attachment/" + items["Field notes"].id);
    const blocks = page.locator(original ? ".markdown-code-block" : ".attachment-code");
    await blocks.last().waitFor();
    assert.equal(await blocks.count(), charts.length);
    assert.equal(await page.locator("html").getAttribute("data-appearance"), "light");
    const contrast = await blocks.first().locator("code").evaluate(renderedContrast);
    assert(contrast >= 4.5, "Light preview source contrast " + contrast);
    for (let index = 0; index < charts.length; index++) {
      const block = blocks.nth(index);
      if (original) {
        await block.locator("[data-toggle-markdown-code-menu]").click();
        await block.locator("[data-preview-mermaid-code]").click();
        if (index < charts.length - 1) await block.locator(".mermaid svg").waitFor();
        else await block.locator("[data-mermaid-error=true]").filter({ hasText: "A -->" }).waitFor();
      } else {
        await block.getByLabel("Code actions").click();
        await block.getByRole("button", { name: "Preview chart" }).click();
        if (index < charts.length - 1) await block.locator("iframe").contentFrame().locator("svg").waitFor();
        else {
          await block.getByText("Chart preview is unavailable.", { exact: false }).waitFor();
          await block.locator("pre").filter({ hasText: "A -->" }).waitFor();
        }
      }
    }
    console.log(JSON.stringify({ width, height, charts: charts.length - 1, invalidFallback: true, lightContrast: contrast }));

    const textApi = "/attachments/" + items["Removed source"].id;
    for (const [file, endpoint, limit, html] of [
      ["card.html", htmlApi, 5000000, true], ["transient.txt", textApi, 524288, false],
    ]) {
      for (const size of [limit, limit + 1]) {
        const prefix = html ? "<html>" : "";
        vm.write(file, prefix + "x".repeat(size - prefix.length));
        const detail = (await vm.json(endpoint)).attachment;
        assert.equal(Buffer.byteLength(detail.content), limit);
        assert.equal(detail.content_truncated, size > limit);
        if (html) assert.equal(Object.hasOwn(detail, "preview_assets"), size <= limit);
      }
    }
    const oversizePage = await context.newPage();
    await oversizePage.goto(vm.base + "/ui#attachment/" + items["HTML card"].id);
    await oversizePage.getByText("This HTML file is too large to preview safely.", { exact: false }).waitFor();
    assert.equal(await oversizePage.getByTitle("HTML card preview", { exact: true }).count(), 0);
    await oversizePage.getByLabel("Attachment actions", { exact: true }).press("Enter");
    const [download] = await Promise.all([
      oversizePage.waitForEvent("download"),
      oversizePage.getByRole(original ? "menuitem" : "button", { name: "Download file", exact: true }).click(),
    ]);
    assert.equal(download.suggestedFilename(), "card.html");
    assert.deepEqual(fs.readFileSync(await download.path()), fs.readFileSync(path.join(vm.workspace, "card.html")));
    await oversizePage.close();
    fs.unlinkSync(path.join(vm.workspace, "transient.txt"));
    const lostPage = await context.newPage();
    await lostPage.goto(vm.base + "/ui#attachment/" + items["Removed source"].id);
    await lostPage.getByText(/Attachment (?:not found|file is not readable)/).first().waitFor();
    await lostPage.close();
    assert.equal((await vm.request(textApi + "/blob")).status, 404);
    vm.write("card.html", "<h1>Republished report</h1>");
    await vm.json(htmlApi, 200, { method: "DELETE" });
    assert.equal((await vm.request(htmlApi)).status, 404);
    const request = original ? { response_mode: "receipt", client_request_id: "client-report-republished",
      expected_server_id: agent.delegation.server_id } :
      { client_request_id: "client-report-republished" };
    const res = await vm.request("/agents/" + key + "/messages", {
      method: "POST", data: { ...request, prompt: "Reattach the report.", start: true },
    });
    assert(res.ok, await res.clone().text());
    const updated = await vm.completed(key, 2, 6);
    const replacement = updated.attachments.find(item => item.title === "HTML card");
    assert(replacement);
    assert.notEqual(replacement.id, items["HTML card"].id);
    await open("#agent/" + key);
    const [chooser] = await Promise.all([
      page.waitForEvent("filechooser"), page.getByRole("button", { name: "Upload file", exact: true }).click(),
    ]);
    const files = [{ name: "composer-note.txt", mimeType: "text/plain", buffer: Buffer.from(note) }];
    if (!original) files.push(...codeUploads);
    await chooser.setFiles(files);
    const pendingFile = original ? page.getByText("composer-note.txt", { exact: true }).first() :
      page.getByRole("button", { name: "Remove composer-note.txt", exact: true });
    await pendingFile.waitFor();
    const box = original ? page.locator("#prompt-input") : page.locator("#task-composer textarea");
    await box.fill("Inspect composer upload.");
    const receipt = page.waitForResponse(reply => new URL(reply.url()).pathname === "/agents/" + key + "/messages" &&
      reply.request().method() === "POST");
    if (original) await box.press("Control+Enter");
    else await page.getByRole("button", { name: "Send prompt", exact: true }).click();
    const accepted = await receipt;
    assert(accepted.ok(), await accepted.text());
    const intent = accepted.request().postDataJSON().client_request_id;
    const done = await vm.completed(key, 3);
    assert.equal(done.summary, "Worker read the exact composer upload.");
    const upload = done.attachments.find(item => item.title === "composer-note.txt");
    assert(upload?.id);
    const metadata = original ? await accepted.json() : await vm.json("/agents/" + key + "/message-receipts/" + intent);
    if (original) assert.equal(metadata.receipt?.client_request_id, intent);
    else assert(JSON.stringify(metadata).includes("composer-note.txt"));
    assert(!JSON.stringify(metadata).includes(Buffer.from(note).toString("base64")));
    if (!original) await checkFileBlocks(page);
    if (!original) await checkCodeUploads(page, vm, open, done, width);
    await vm.stop();
    await vm.start();
    const restartedPage = await context.newPage();
    await restartedPage.goto(vm.base + "/ui#attachment/" + upload.id);
    await restartedPage.getByText(note.trim(), { exact: true }).filter({ visible: true }).waitFor();
    const bytes = await (await vm.request("/attachments/" + upload.id + "/blob")).arrayBuffer();
    assert.deepEqual(Buffer.from(bytes), Buffer.from(note));
    console.log(JSON.stringify({ width, height, chrome: browser.version(), opaque, companion: true, htmlInteraction,
      charts: charts.length - 1, invalidFallback: true, lightContrast: contrast, htmlLimit: 5000000, textLimit: 524288, lostViewer: true,
      reattached: true, composerReceipt: true, workerBytes: true, restarted: true }));
  } finally {
    await context.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
}

(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  });
  try {
    if (designGuide) console.log(target + " Chrome " + browser.version());
    for (const [width, height] of [[1440, 1000], [390, 844]]) await check(browser, width, height);
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
