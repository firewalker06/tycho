"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/attachment_fixture.cjs");

const [target, source] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && source);
const original = target === "--reference";
const packet = [0, 128, 255, 3, 10, 13, 10];
const filenames = ["picker.txt", "clipboard.txt", "drop.bin"];

async function transfer(box, name, files) {
  return box.evaluate((input, { name, files }) => {
    const data = new DataTransfer();
    for (const file of files) {
      data.items.add(new File([Uint8Array.from(file.bytes)], file.name, { type: file.type, lastModified: 100 }));
    }
    const event = name === "paste" ? new ClipboardEvent(name, { bubbles: true, cancelable: true, clipboardData: data }) :
      new DragEvent(name, { bubbles: true, cancelable: true, dataTransfer: data });
    return !input.dispatchEvent(event);
  }, { name, files });
}

async function checkLegacyFileWarning(vm, page) {
  const key = await vm.create("Recovered draft", { start: false });
  const agentPath = "/agents/" + key;
  const composer = page.locator("#task-composer");
  const box = composer.getByRole("textbox", { name: "Prompt", exact: true });
  const picker = composer.locator('input[type="file"]');
  const warning = composer.getByText(/Reload cleared 2 unsent files/);
  const send = page.getByRole("button", { name: "Send prompt", exact: true });
  const remove = page.getByRole("button", { name: "Remove unconfirmed submission", exact: true });
  const messagePath = "**" + agentPath + "/messages";
  const isMessage = request => request.method() === "POST" && new URL(request.url()).pathname === agentPath + "/messages";
  const unsent = "Read these composer files. Keep the edited text.";
  const newer = "Keep this next draft after acceptance.";

  await page.goto(vm.base + "/ui#agent/" + key);
  await page.locator('[data-agent-result][data-title="Recovered draft"]').waitFor();
  await box.fill("Read these composer files.");
  await picker.setInputFiles(["notes.txt", "totals.txt"].map(name => ({
    name, mimeType: "text/plain", buffer: Buffer.from("draft data\n"),
  })));
  await composer.getByText("totals.txt", { exact: true }).waitFor();
  // Convert this draft to the count-only format saved by older revisions.
  const name = await page.evaluate(key => window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key), key);
  await page.addInitScript(name => {
    const flag = "fixture-old-draft:" + name;
    if (sessionStorage.getItem(flag)) return;
    const draft = JSON.parse(sessionStorage.getItem(name));
    delete draft.draft_files_id;
    sessionStorage.setItem(name, JSON.stringify(draft));
    sessionStorage.setItem(flag, "1");
  }, name);
  await page.reload();
  await warning.waitFor();

  await picker.setInputFiles({ name: "replacement.bin", mimeType: "application/octet-stream", buffer: Buffer.alloc(20 * 1024 * 1024 + 1) });
  const rejection = composer.getByText(/Attachment skipped: replacement\.bin/);
  await rejection.waitFor();
  await box.fill("Read these composer files. Keep the recovered text.");
  assert(await warning.isVisible(), "The lost-file warning must stay visible beside the upload error");
  assert(await rejection.isVisible());
  assert(await rejection.evaluate(error => {
    const dock = error.closest("#task-agent-dock");
    const bounds = dock.getBoundingClientRect();
    const bottom = Math.min(innerHeight, bounds.bottom);
    return [dock.querySelector("#task-missing-files"), error].every(message => {
      const rect = message.getBoundingClientRect();
      return rect.top >= bounds.top - 1 && rect.bottom <= bottom + 1;
    });
  }), "Both file notices must fit inside the dock and viewport");
  assert.equal(await composer.locator("#task-upload-list li").count(), 0);

  let interrupt;
  const interruption = new Promise(resolve => { interrupt = resolve; });
  await page.route(messagePath, async route => {
    await interruption;
    await route.abort("connectionreset").catch(() => {});
  });
  const interrupted = page.waitForRequest(isMessage);
  await send.click();
  try {
    await interrupted;
    await box.fill(unsent);
    await page.reload();
  } finally {
    interrupt();
    await page.unroute(messagePath);
  }
  page.once("dialog", dialog => void dialog.accept());
  await remove.click();
  await remove.waitFor({ state: "hidden" });
  assert.equal(await box.inputValue(), unsent);
  assert(await warning.isVisible(), "Removing an unconfirmed submission must restore its lost-file warning");
  assert.equal((await vm.json(agentPath)).agent.run_count, 0);
  await page.reload();
  await warning.waitFor();
  assert.equal(await box.inputValue(), unsent);

  let release;
  const hold = new Promise(resolve => { release = resolve; });
  await page.route(messagePath, async route => {
    await hold;
    await route.continue();
  });
  const posted = page.waitForRequest(isMessage);
  const accepted = page.waitForResponse(response => isMessage(response.request()));
  await send.click();
  try {
    await posted;
    await box.fill(newer);
  } finally { release(); }
  const reply = await accepted;
  assert(reply.ok(), await reply.text());
  await page.unroute(messagePath);
  const done = await vm.completed(key, 1, 0);
  assert.equal(done.run_count, 1);
  await warning.waitFor({ state: "hidden" });
  assert.equal(await box.inputValue(), newer);
  await page.reload();
  await box.waitFor();
  assert.equal(await box.inputValue(), newer);
  assert.equal(await warning.count(), 0, "Acceptance must clear only the original draft's warning");
}

async function checkSendRowStaysVisible(vm, page) {
  const key = await vm.create("Send row visibility", { start: false });
  const composer = page.locator("#task-composer");
  const box = composer.getByRole("textbox", { name: "Prompt", exact: true });
  const input = composer.locator('input[type="file"]');
  const send = page.getByRole("button", { name: "Send prompt", exact: true });
  const names = ["one.txt", "two.txt", "three.txt", "four.txt", "five.txt"];

  await page.evaluate(() => localStorage.setItem("hq.remote.appearance", "light"));
  await page.goto(vm.base + "/ui#agent/" + key);
  await box.waitFor();
  await box.fill("Read these composer files.");
  await page.reload();
  await page.locator('html[data-theme="nord"] #task-send-prompt:enabled').waitFor();
  assert.equal(await box.inputValue(), "Read these composer files.");
  const colors = await send.evaluate(button => {
    const { backgroundColor, color } = getComputedStyle(button);
    return { backgroundColor, color };
  });
  assert.deepEqual(colors, { backgroundColor: "rgb(136, 192, 208)", color: "rgb(46, 52, 64)" });

  async function assertSendFullyVisible(label) {
    assert(await send.evaluate((button, dockText) => {
      const dock = button.closest("#task-agent-dock");
      const bounds = dock.getBoundingClientRect();
      const bottom = Math.min(innerHeight, bounds.bottom);
      const rect = button.getBoundingClientRect();
      return rect.top >= bounds.top - 1 && rect.bottom <= bottom + 1;
    }), "Send prompt must stay fully visible inside the dock and viewport with " + label);
  }

  async function assertLastRowFullyVisible(label) {
    assert(await composer.evaluate(form => {
      const dock = form.closest("#task-agent-dock");
      const strip = form.querySelector("[data-action-strip]");
      const rows = form.querySelectorAll("#task-upload-list li");
      const row = rows[rows.length - 1];
      const dockBounds = dock.getBoundingClientRect();
      const stripBounds = strip.getBoundingClientRect();
      const bottom = Math.min(innerHeight, dockBounds.bottom, stripBounds.top);
      const rect = row.getBoundingClientRect();
      return rect.top >= dockBounds.top - 1 && rect.bottom <= bottom + 1;
    }), "The last staged row must stay fully visible above the Send row with " + label);
  }

  await input.setInputFiles(names.slice(0, 2).map(name => ({ name, mimeType: "text/plain", buffer: Buffer.from("twelve bytes") })));
  await composer.locator("#task-upload-list li").nth(1).waitFor();
  await assertSendFullyVisible("two staged files");
  await assertLastRowFullyVisible("two staged files");

  await input.setInputFiles(names.slice(2).map(name => ({ name, mimeType: "text/plain", buffer: Buffer.from("twelve bytes") })));
  await composer.locator("#task-upload-list li").nth(4).waitFor();
  await assertSendFullyVisible("the file limit staged");
  await assertLastRowFullyVisible("the file limit staged");
}

async function check(browser, width) {
  const desktop = width >= 900;
  const vm = await fixture(target, path.resolve(source));
  const context = await browser.newContext({
    viewport: { width, height: desktop ? 900 : 844 }, colorScheme: "dark",
    isMobile: !desktop, hasTouch: !desktop, serviceWorkers: "block",
  });
  const external = process.env.ATTACHMENT_REFERENCE_ASSETS;
  await context.route("**/*", route => {
    const url = new URL(route.request().url());
    if (url.origin === vm.base) return route.continue();
    const file = path.posix.basename(url.pathname);
    if (external && original && url.hostname === "cdn.jsdelivr.net" &&
        ["mermaid.min.js", "marked.umd.js", "purify.min.js"].includes(file) &&
        fs.existsSync(path.join(external, file))) return route.fulfill({ path: path.join(external, file), contentType: "application/javascript" });
    return route.abort();
  });
  try {
    await vm.start();
    const key = await vm.create();
    await vm.completed(key);
    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const url = vm.base + "/ui#agent/" + key;
    await page.goto(url);
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    const button = name => page.getByRole("button", { name, exact: true });
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await button("Save").click();
    const box = page.locator(original ? "#prompt-input" : "#task-composer textarea");
    const composer = page.locator(original ? "#composer" : "#task-composer");
    await box.waitFor();
    const expand = button(desktop ? "Expand editor to panel height" : "Open full-screen editor");
    const expanded = desktop ? page.locator(original ? ".composer-full-height" : "#task-composer-slot[data-expanded]") :
      page.getByRole("dialog", { name: "Full-screen editor", exact: true });
    await box.fill("Editable draft");
    await box.evaluate(input => input.setSelectionRange(2, 8, "backward"));
    await expand.click();
    await expanded.waitFor();
    async function checkExpandedLayout() {
      const panel = await expanded.boundingBox();
      const field = await box.boundingBox();
      const send = await button("Send prompt").boundingBox();
      assert(field.height >= panel.height / 2, "The prompt field must fill at least half the expanded editor");
      assert(field.y + field.height <= send.y, "The prompt field overlaps Send");
      assert(send.y + send.height <= panel.y + panel.height, "Send is outside the expanded editor");
    }

    if (!original) await checkExpandedLayout();
    const selection = () => box.evaluate(input => [input.selectionStart, input.selectionEnd, input === document.activeElement]);
    assert.deepEqual(await selection(), [2, 8, true]);
    if (!desktop) {
      for (let index = 0; index < 14; index++) {
        await page.keyboard.press(index < 7 ? "Tab" : "Shift+Tab");
        assert(await expanded.evaluate(el => el.contains(document.activeElement)), "Focus escaped the modal");
      }
      await button("Close full-screen editor").click();
      await expanded.waitFor({ state: "hidden" });
      assert.deepEqual(await selection(), [2, 8, true]);
      await expand.click();
      if (!original) {
        await page.setViewportSize({ width: 320, height: 480 });
        await page.waitForFunction(() => document.getElementById("task-editor").clientHeight === 480);
        await checkExpandedLayout();
        await page.setViewportSize({ width, height: 844 });

        await box.fill("Scrollable draft\n".repeat(150));
        const viewport = { width: 372, height: 420, offsetTop: 37, offsetLeft: 8 };
        await page.evaluate(metrics => {
          for (const [name, value] of Object.entries(metrics)) {
            Object.defineProperty(window.visualViewport, name, { value, configurable: true });
          }
          window.visualViewport.dispatchEvent(new Event("resize"));
          window.visualViewport.dispatchEvent(new Event("scroll"));
        }, viewport);
        const bounds = await expanded.boundingBox();
        assert.deepEqual(bounds, { x: 8, y: 37, width: 372, height: 420 });
        await checkExpandedLayout();
        assert(await box.evaluate(input => {
          input.scrollTop = input.scrollHeight;
          return input.scrollTop > 0 && input.closest("dialog").scrollTop === 0;
        }));
        await page.evaluate(metrics => {
          for (const name of Object.keys(metrics)) delete window.visualViewport[name];
          window.visualViewport.dispatchEvent(new Event("resize"));
        }, viewport);
        await box.fill("Editable draft");
        await box.evaluate(input => input.setSelectionRange(2, 8, "backward"));
      }
    }
    await page.keyboard.press("Escape");
    await expanded.waitFor({ state: "hidden" });
    assert.equal(await box.inputValue(), "Editable draft");
    assert.deepEqual(await selection(), [2, 8, true]);

    await box.fill("Draft for reload");
    await box.evaluate(input => {
      input.setSelectionRange(1, 6, "backward");
      input.dispatchEvent(new Event("select"));
    });
    await expand.click();
    await expanded.waitFor();
    await page.waitForTimeout(550);
    await page.reload();
    await box.waitFor();
    assert.equal(await box.inputValue(), "Draft for reload");
    const reload = { expanded: await expanded.isVisible(), selection: await selection() };
    if (!original) {
      assert.equal(reload.expanded, true);
      assert.deepEqual(reload.selection, [1, 6, true]);
    }
    if (reload.expanded) await page.keyboard.press("Escape");

    if (!original) {
      await expand.click();
      await expanded.waitFor();
      await page.evaluate(() => { location.hash = "#projects"; });
      await expanded.waitFor({ state: "hidden" });
      await page.evaluate(hash => { location.hash = hash; }, "#agent/" + key);
      await box.waitFor();
      assert.equal(await box.inputValue(), "Draft for reload");
      assert.equal(await expanded.isVisible(), false);

      const messagePath = "**/agents/" + key + "/messages";
      await page.route(messagePath, route => route.fulfill({ status: 422,
        contentType: "application/json", body: JSON.stringify({ error: "Synthetic prompt rejection." }) }));
      await box.fill("Keep this rejected draft.");
      await box.evaluate(input => input.setSelectionRange(0, 8));
      await button("Send prompt").click();
      await page.getByRole("alert").getByText("Synthetic prompt rejection.", { exact: true }).waitFor();
      assert.equal(await box.inputValue(), "Keep this rejected draft.");
      assert.deepEqual(await selection(), [0, 8, true]);
      await page.unroute(messagePath);
    }

    await box.fill("First line");
    await box.press(desktop ? "Shift+Enter" : "Enter");
    await box.press("End");
    await page.keyboard.insertText("Second line");
    assert.equal(await box.inputValue(), "First line\nSecond line");
    const input = composer.locator('input[type="file"]');
    const dropped = { name: filenames[2], type: "application/octet-stream", bytes: packet };
    async function attachFiles() {
      await input.setInputFiles({ name: filenames[0], mimeType: "text/plain", buffer: Buffer.from("picker bytes") });
      await composer.getByText(filenames[0], { exact: true }).waitFor();
      assert(await transfer(box, "paste", [{ name: filenames[1], type: "text/plain", bytes: [...Buffer.from("clipboard bytes")] }]));
      await composer.getByText(filenames[1], { exact: true }).waitFor();
      assert(await transfer(box, "dragover", [dropped]));
      await composer.getByText("Drop files to attach", { exact: true }).waitFor();
      assert(await transfer(box, "drop", [dropped]));
      await composer.getByText(filenames[2], { exact: true }).waitFor();
    }
    await attachFiles();
    await transfer(box, "drop", [dropped]);
    assert.equal(await composer.getByText(filenames[2], { exact: true }).count(), 1);

    await input.setInputFiles({ name: "too-large.bin", mimeType: "application/octet-stream", buffer: Buffer.alloc(20 * 1024 * 1024 + 1) });
    await page.getByText(/Attachment skipped: too-large.bin/).first().waitFor();
    assert.equal(await composer.getByText("too-large.bin", { exact: true }).count(), 0);
    await input.setInputFiles({ name: "remove.txt", mimeType: "text/plain", buffer: Buffer.from("remove") });
    const remove = original ? composer.locator("[data-pending-attachment]").filter({ hasText: "remove.txt" })
      .getByRole("button", { name: "Remove attachment", exact: true }) :
      composer.getByRole("button", { name: "Remove remove.txt", exact: true });
    await remove.click();
    await composer.getByText("remove.txt", { exact: true }).waitFor({ state: "hidden" });

    if (!original) {
      const warning = composer.getByText(/Reload cleared 3 unsent files/);
      const draft = await page.evaluate(key => sessionStorage.getItem(window.TnextDraftAttachments.metadataKey("tycho-next.prompt-draft:", key)), key);
      assert.equal(JSON.parse(draft).file_count, 3);
      for (const name of filenames) assert(!draft.includes(name), "Session storage holds draft metadata");
      assert(!draft.includes(Buffer.from(packet).toString("base64")), "Session storage holds draft metadata");
      const other = await vm.create("Other draft", { start: false });
      await page.goto(vm.base + "/ui#agent/" + other);
      await page.locator(`[data-agent-result][data-title="Other draft"]`).waitFor();
      assert.equal(await box.inputValue(), "");
      assert.equal(await composer.locator("#task-upload-list li").count(), 0);
      await page.goto(url);
      await composer.getByText(filenames[0], { exact: true }).waitFor();
      assert.equal(await warning.count(), 0);
      for (const text of ["First line\nSecond line", "Keep editing the recovered draft."]) {
        await page.reload();
        await composer.getByText(filenames[0], { exact: true }).waitFor();
        assert.equal(await box.inputValue(), text);
        assert.deepEqual(await composer.locator("#task-upload-list li span").allTextContents(), [...filenames].reverse());
        assert.equal(await warning.count(), 0);
        await box.fill("Keep editing the recovered draft.");
      }
    }

    await box.fill("Read these composer files.");
    let sends = 0;
    const isMessage = request => request.method() === "POST" &&
      new URL(request.url()).pathname === "/agents/" + key + "/messages";
    page.on("request", request => { if (isMessage(request)) sends++; });
    await box.evaluate(input => input.dispatchEvent(new KeyboardEvent("keydown",
      { key: "Enter", code: "Enter", isComposing: true, bubbles: true, cancelable: true })));
    assert.equal(sends, 0);
    const accepted = page.waitForResponse(response => isMessage(response.request()));
    let releaseSend;
    const delayed = !original && page.waitForRequest(isMessage);
    const messagePath = "**/agents/" + key + "/messages";
    if (!original) {
      const gate = new Promise(resolve => { releaseSend = resolve; });
      await page.route(messagePath, async route => {
        await gate;
        await route.continue();
      });
    }
    await box.press(desktop ? "Enter" : "Control+Enter");
    if (!original) {
      try {
        await delayed;
        const pending = page.locator("#task-send-prompt");
        assert.equal(await pending.innerText(), "Sending…");
        assert(await pending.isDisabled());
        if (process.env.COMPOSER_CAPTURES) {
          await page.screenshot({ path: path.join(process.env.COMPOSER_CAPTURES, width + "-sending.png") });
        }
        await composer.evaluate(form => form.requestSubmit());
        assert.equal(sends, 1);
        await box.fill("Keep the next draft.");
      } finally {
        releaseSend();
      }
    }
    const reply = await accepted;
    if (!original) {
      await page.unroute(messagePath);
      assert.equal(await box.inputValue(), "Keep the next draft.");
    }
    assert(reply.ok(), await reply.text());
    const done = await vm.completed(key, 2, 0);
    assert.equal(done.summary, "Child recorded the composer filenames and bytes.");
    const received = JSON.parse(fs.readFileSync(path.join(vm.workspace, "fixture-composer-files.json"), "utf8"));
    assert.deepEqual(Object.keys(received).sort(), [...filenames].sort());
    assert.deepEqual(received[filenames[0]].bytes, [...Buffer.from("picker bytes")]);
    assert.deepEqual(received[filenames[1]].bytes, [...Buffer.from("clipboard bytes")]);
    assert.deepEqual(received[filenames[2]].bytes, packet);
    const conversation = await vm.json("/agents/" + key + "/conversation");
    const incoming = (Array.isArray(conversation.conversation) ? conversation.conversation : conversation.conversation?.blocks || []).filter(block =>
      block.role === "user" && block.content === "Read these composer files.");
    if (!original) {
      assert.equal(incoming.length, 1);
      assert.deepEqual(incoming[0].metadata.attachments.map(item => item.title), [...filenames].reverse());
      const message = page.locator(".task-message").filter({ hasText: "Read these composer files." });
      await message.waitFor();
      assert.equal(await message.count(), 1);
      for (const name of filenames) {
        await message.getByText(name, { exact: true }).waitFor();
        assert.equal(await message.getByText(name, { exact: true }).count(), 1);
      }
    }
    for (const name of filenames) {
      assert(path.isAbsolute(received[name].path) && path.normalize(received[name].path).startsWith(vm.root + path.sep));
      assert.equal(done.attachments.filter(item => item.title === name).length, 1);
    }
    if (!original) {
      await composer.locator("#task-upload-list").waitFor({ state: "hidden" });
      const uploads = composer.locator("#task-upload-status");
      assert.equal(await uploads.locator("li").count(), 0);
      assert.equal(await uploads.boundingBox(), null);
      if (process.env.COMPOSER_CAPTURES) {
        await page.screenshot({ path: path.join(process.env.COMPOSER_CAPTURES, width + "-sent.png") });
      }
      await page.reload();
      await box.waitFor();
      assert.equal(await box.inputValue(), "Keep the next draft.");
      assert.equal(await composer.locator("#task-upload-error").textContent(), "");
      assert.equal(await uploads.boundingBox(), null);
      await checkLegacyFileWarning(vm, page);
      await checkSendRowStaysVisible(vm, page);
    } else {
      await composer.getByText(filenames[0], { exact: true }).waitFor({ state: "hidden" });
    }
    assert.equal(sends, 1);
    assert.deepEqual(errors, []);
    return { width, expanded: desktop ? "panel" : "modal", reload, keyboard: desktop ? "Enter" : "Control+Enter",
      rejection: !original, visualViewport: !original && !desktop, recoveredFiles: !original,
      files: Object.fromEntries(filenames.map(name => [name, received[name].bytes])), submits: sends };
  } finally {
    await context.close();
    await vm.stop();
    await fs.promises.rm(vm.root, { recursive: true, force: true, maxRetries: 5 });
  }
}

(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  });
  try {
    for (const width of [1440, 390]) console.log(JSON.stringify(await check(browser, width)));
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
