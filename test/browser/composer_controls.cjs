"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { createHash, randomUUID } = require("node:crypto");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture } = require("../support/attachment_fixture.cjs");

const [target, source] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && source);
const original = target === "--reference";
const nativeMarker = ".tycho-owned.json";

function write(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
}

function installRecognition() {
  const harness = window.speechFixture = { starts: 0, stops: 0, aborts: 0 };
  const Recognition = class {
    start() { harness.starts++; harness.active = this; }
    stop() { harness.stops++; this.onend?.(); }
    abort() { harness.aborts++; this.onend?.(); }
  };
  harness.restore = () => { window.SpeechRecognition = Recognition; };
  harness.restore();
  harness.result = (...entries) => {
    const results = entries.map(([transcript, isFinal]) => Object.assign([{ transcript }], { isFinal }));
    harness.active.onresult({ results });
  };
  harness.error = error => harness.active.onerror({ error });
}

async function check(browser) {
  let home, workspace, sourcePath;
  const vm = await fixture(target, path.resolve(source), { configure(config) {
    ({ home, workspace } = config);
    config.env.TYCHO_SKILLS_HOME = home;
    sourcePath = path.join(config.root, "skill-source.json");
    config.env.TYCHO_SKILL_SOURCE_MANIFEST = sourcePath;
    const content = "---\nname: tycho\ndescription: Disposable source.\n---\nFixture skill bytes.\n";
    write(sourcePath, JSON.stringify({ name: "tycho", content, source: "Composer test source", version: "2",
      sha256: createHash("sha256").update(content).digest("hex") }));
  } });
  const contexts = [];
  async function openContext(init) {
    const context = await browser.newContext({ viewport: { width: 1320, height: 850 }, serviceWorkers: "block" });
    contexts.push(context);
    await context.route("**/*", route => new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
    if (init) await context.addInitScript(init);
    const page = await context.newPage();
    page.setDefaultTimeout(16000);
    await page.goto(vm.base + "/ui");
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    return page;
  }
  const codexRoot = path.join(home, ".agents", "skills");
  const marker = path.join(codexRoot, "tycho", nativeMarker);
  const skillFile = path.join(codexRoot, "tycho", "SKILL.md");
  const errorRoot = path.join(home, ".pi", "agent", "skills", "tycho");
  write(path.join(workspace, ".agents", "skills", "workspace-check", "SKILL.md"), "# Workspace check\n");
  write(path.join(workspace, ".claude", "skills", "claude-check", "SKILL.md"), "# Claude-only check\n");
  write(path.join(home, ".claude", "skills", "tycho", "SKILL.md"), "# Unowned Claude skill\n");
  write(path.join(errorRoot, "SKILL.md"), "# Inaccessible Pi skill\n");
  write(path.join(errorRoot, nativeMarker), "{}");
  fs.chmodSync(errorRoot, 0o000);
  try {
    await vm.start();
    const native = await openContext();
    const recognition = await native.evaluate(() => ({
      standard: typeof window.SpeechRecognition === "function",
      prefixed: typeof window.webkitSpeechRecognition === "function",
      secure: window.isSecureContext,
    }));
    await native.context().close();

    const key = await vm.create("Disposable composer");
    await vm.completed(key);
    const page = await openContext(installRecognition);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const getRow = key => page.locator('[data-skill-installation-harness="' + key + '"]');
    const button = name => page.getByRole("button", { name, exact: true });
    const goto = hash => page.goto(vm.base + "/ui" + hash);
    const skillInventory = async () => (await vm.json("/skills")).skill_installation.harnesses;
    async function assertRow(harness, state, label) {
      await getRow(harness).getByText(label, { exact: true }).waitFor();
      const row = (await skillInventory()).find(item => item.harness === harness);
      assert.equal(row.status, state);
      return row;
    }
    const confirmChange = async verb => {
      await getRow("codex").getByRole("button", { name: verb, exact: true }).click();
      const dialog = page.getByRole("dialog", { name: verb + " Tycho skills for codex?", exact: true });
      await dialog.waitFor();
      assert((await dialog.innerText()).includes(codexRoot));
      assert((await dialog.innerText()).includes("tycho"));
      return dialog;
    };

    await goto("#settings");
    await button("Skills").click();
    assert.equal((await assertRow("codex", "missing", "Missing")).target_path, codexRoot);
    await assertRow("claude", "conflict", "Blocked");
    await assertRow("pi", "error", "Error");
    await vm.json("/skills/codex/install", 400, { method: "POST", data: {} });
    const cancelled = await confirmChange("Install");
    await cancelled.getByRole("button", { name: "Cancel", exact: true }).click();
    await cancelled.waitFor({ state: "hidden" });
    assert(!fs.existsSync(skillFile));

    const install = await confirmChange("Install");
    await install.getByRole("button", { name: "Install skills", exact: true }).click();
    const installed = await assertRow("codex", "installed", "Installed");
    assert.deepEqual(installed.skills.map(skill => skill.name), ["tycho"]);
    assert.equal(JSON.parse(fs.readFileSync(marker, "utf8")).owner, "tycho");
    const content = fs.readFileSync(skillFile);
    if (!original) assert.equal(content.toString(), JSON.parse(fs.readFileSync(sourcePath)).content);
    const changedMarker = { ...JSON.parse(fs.readFileSync(marker, "utf8")), version: "fixture-old" };
    fs.writeFileSync(marker, JSON.stringify(changedMarker));
    await page.reload();
    await button("Skills").click();
    await assertRow("codex", "outdated", "Outdated");
    await vm.json("/skills/codex/install", 409, { method: "POST", data: { confirmed: true } });
    const update = await confirmChange("Update");
    await update.getByRole("button", { name: "Update skills", exact: true }).click();
    await assertRow("codex", "installed", "Installed");
    assert.deepEqual(fs.readFileSync(skillFile), content);
    assert.notEqual(JSON.parse(fs.readFileSync(marker, "utf8")).version, changedMarker.version);

    const checkDiscovery = async (harness, expected, trigger) => {
      const description = await vm.json("/projects/atlas/skills/" + harness);
      assert.equal(description.trigger, trigger);
      assert.deepEqual(description.skills.map(skill => skill.name).sort(), expected);
    };
    await checkDiscovery("codex", ["tycho", "workspace-check"], "$");
    await checkDiscovery("claude", ["claude-check", "tycho"], "/");
    await checkDiscovery("opencode", ["claude-check", "tycho", "workspace-check"], "$");
    await checkDiscovery("dsh", [], "$");

    await goto("#agent/" + key);
    const prompt = page.locator(original ? "#prompt-input" : "#task-turn-prompt");
    const speechButton = page.locator(original ? "[data-toggle-speech-mode]" : "#task-speech");
    const speechStatus = page.locator(original ? "[data-speech-mode-status]" : "#task-speech-status");
    await prompt.waitFor();
    await button("Insert skill").click();
    const picker = page.locator(original ? "[data-skill-flyout]:not(.hidden)" : "#task-skill-picker");
    if (original) {
      await picker.getByRole("button", { name: "$tycho", exact: true }).click();
    } else {
      assert.equal(await picker.getByRole("searchbox").count(), 0);
      await page.reload();
      const option = picker.getByRole("option", { name: "$tycho", exact: true });
      await option.waitFor();
      assert.equal((await option.boundingBox()).height, 36);
      await option.press("Enter");
    }
    assert.equal((await prompt.inputValue()).trim(), "$tycho");
    await prompt.fill(original ? "Check $wor" : "Check $work");
    if (original) {
      await prompt.press("k");
      await page.getByRole("option", { name: /workspace-check/ }).waitFor();
    } else await picker.getByRole("option", { name: "$workspace-check", exact: true }).waitFor();
    await prompt.press("Tab");
    assert.equal((await prompt.inputValue()).trim(), "Check $workspace-check");
    if (!original) {
      const dsh = await vm.create("Empty skills", { agent: "dsh", start: false });
      await goto("#agent/" + dsh);
      await button("Insert skill").click();
      await picker.getByText("No skills discovered for this workspace.", { exact: true }).waitFor();
      await page.keyboard.press("Escape");
      const claude = await vm.create("Claude skills", { agent: "claude", start: false });
      await goto("#agent/" + claude);
      await prompt.fill("/claude");
      await picker.getByRole("option", { name: "/claude-check", exact: true }).click();
      assert.equal((await prompt.inputValue()).trim(), "/claude-check");
      const endpoint = "**/agents/" + claude + "/skills";
      await page.route(endpoint, route => route.fulfill({ status: 503, contentType: "application/json",
        body: JSON.stringify({ error: "Fixture skill directory is unavailable." }) }));
      await button("Insert skill").click();
      await picker.getByText(/Skills unavailable.*Fixture skill directory/).waitFor();
      await page.keyboard.press("Escape");
      assert(await button("Insert skill").evaluate(element => element === document.activeElement));
      await page.unroute(endpoint);
      await goto("#agent/" + key);
      await prompt.waitFor();
      assert.equal(await page.locator("#task-linked-agents").isVisible(), false);
      const names = Array.from({ length: 80 }, (_, i) => ({ name: "skill-" + String(i).padStart(2, "0") }));
      const longList = "**/agents/" + key + "/skills";
      await page.route(longList, route => route.fulfill({ json: { skills: names, trigger: "$" } }));
      await prompt.fill("Check this report");
      await prompt.evaluate(input => input.setSelectionRange(6, 10));
      const send = page.locator("#task-send-prompt");
      const position = await send.boundingBox();
      await button("Insert skill").click();
      const options = picker.getByRole("listbox");
      await options.getByRole("option").first().waitFor();
      await button("Insert skill").press("ArrowDown");
      assert(await options.getByRole("option").first().evaluate(node => node === document.activeElement));
      await page.keyboard.press("Enter");
      assert.equal(await prompt.inputValue(), "Check $skill-00  report");
      await prompt.fill("Check this report");
      await prompt.evaluate(input => input.setSelectionRange(6, 10));
      await button("Insert skill").click();
      await options.getByRole("option").last().scrollIntoViewIfNeeded();
      assert(await options.evaluate(list => list.scrollTop > 0));
      assert.deepEqual(await send.boundingBox(), position);
      await options.getByRole("option").last().click();
      assert.equal(await prompt.inputValue(), "Check $skill-79  report");
      assert(await prompt.evaluate(input => input === document.activeElement));
      await page.unroute(longList);
    }

    const before = "Write [replace] here.";
    await prompt.fill(before);
    await prompt.evaluate(input => input.setSelectionRange(6, 15, "backward"));
    await speechButton.click();
    const count = () => page.evaluate(() => window.speechFixture.starts);
    assert.equal(await count(), 1);
    await page.evaluate(() => window.speechFixture.result(["first words", true], ["preview", false]));
    assert.equal(await prompt.inputValue(), "Write first words preview here.");
    assert.match(await speechStatus.innerText(), /preview/);
    await prompt.press("Escape");
    assert.equal(await prompt.inputValue(), before);
    assert.equal(await page.evaluate(() => window.speechFixture.aborts), 1);
    assert(await prompt.evaluate(input => input === document.activeElement));

    await prompt.press("Meta+Shift+Period");
    assert.equal(await count(), 2);
    await page.evaluate(() => window.speechFixture.result(["final words", true]));
    await speechButton.click();
    assert.equal(await prompt.inputValue(), "Write final words here.");
    assert.equal(await page.evaluate(() => window.speechFixture.stops), 1);
    const focusAfterApply = await prompt.evaluate(input => input === document.activeElement);
    if (!original) assert.equal(focusAfterApply, true);

    await prompt.press("Meta+Shift+Period");
    assert.equal(await count(), 3);
    await page.evaluate(() => window.speechFixture.error("not-allowed"));
    assert.match(await speechStatus.innerText(), /permission denied/i);
    const shortcut = flags => prompt.evaluate((input, options) => !input.dispatchEvent(new KeyboardEvent("keydown", {
      key: ">", code: "Period", metaKey: true, shiftKey: true, bubbles: true, cancelable: true, ...options,
    })), flags);
    await shortcut({ isComposing: true });
    assert.equal(await count(), 3);
    await page.evaluate(() => {
      delete window.SpeechRecognition;
      Object.defineProperty(window, "webkitSpeechRecognition", { value: undefined, configurable: true });
    });
    const unsupportedPrevented = await shortcut({});
    if (!original) assert.equal(unsupportedPrevented, false);
    assert.equal(await count(), 3);
    await page.evaluate(() => window.speechFixture.restore());
    await goto("#settings");
    await button("Skills").waitFor();
    await page.keyboard.press("Meta+Shift+Period");
    assert.equal(await count(), 3);
    const inactive = ["hidden"];
    if (!original) {
      const blocked = await vm.create("Blocked fixture", { prompt: "Report a blocked fixture." });
      await vm.completed(blocked, 1, 0);
      await goto("#agent/" + blocked);
      await speechButton.waitFor();
      assert(await speechButton.isDisabled());
      assert.equal(await shortcut({}), false);
      assert.equal(await count(), 3);
      inactive.push("blocked");

      const waiting = await vm.create("Inquiry fixture", { prompt: "Ask before continuing." });
      await vm.completed(waiting, 1, 0);
      await goto("#agent/" + waiting);
      await page.getByLabel("Agent inquiry", { exact: true })
        .getByText("Which fixture item should I check?", { exact: true }).waitFor();
      await speechButton.waitFor({ state: "hidden" });
      await page.keyboard.press("Meta+Shift+Period");
      assert.equal(await count(), 3);
      inactive.push("inquiry");

      vm.write("hold-initial", "");
      const busy = await vm.create("Busy fixture");
      await goto("#agent/" + busy);
      await button("Queue").waitFor();
      assert(await speechButton.isEnabled());
      await speechButton.click();
      assert.equal(await count(), 4);
      await page.keyboard.press("Escape");
      vm.write("release-initial", "");
      await vm.completed(busy);

      await goto("#agent/" + key);
      await prompt.fill(before);
      const keyboard = await page.context().newCDPSession(page);
      await keyboard.send("Input.imeSetComposition", { text: "pending", selectionStart: 0, selectionEnd: 7 });
      const beforeNavigation = await count();
      await page.keyboard.press("Meta+Shift+Period");
      assert.equal(await count(), beforeNavigation);

      await page.evaluate(() => { location.hash = "#settings"; });
      await speechButton.waitFor({ state: "hidden" });
      await page.evaluate(agentKey => { location.hash = "#agent/" + agentKey; }, busy);
      await page.waitForFunction(() => {
        const control = document.querySelector("#task-speech");
        return control?.getClientRects().length && !control.disabled;
      });
      await prompt.fill(before);
      await page.keyboard.press("Meta+Shift+Period");
      assert.equal(await count(), beforeNavigation + 1);
      await page.keyboard.press("Escape");
      assert.equal(await prompt.inputValue(), before);
      assert(await prompt.evaluate(input => input === document.activeElement));
      await keyboard.detach();

      await page.setViewportSize({ width: 320, height: 480 });
      await goto("#agent/" + key);
      const selectDraft = async () => {
        await prompt.fill(before);
        await prompt.evaluate(input => input.setSelectionRange(6, 15, "backward"));
      };
      const insideDock = () => speechStatus.evaluate(status => {
        const dock = status.closest("#task-agent-dock");
        const bounds = status.getBoundingClientRect();
        const viewportBottom = window.visualViewport?.height || window.innerHeight;
        return bounds.height > 0 && bounds.top >= dock.getBoundingClientRect().top &&
          bounds.bottom <= Math.min(dock.getBoundingClientRect().bottom, viewportBottom);
      });
      for (const activate of [() => page.keyboard.press("Meta+Shift+Period"), () => speechButton.click()]) {
        await selectDraft();
        const previousStarts = await count();
        await activate();
        assert.equal(await count(), previousStarts + 1);
        assert.match(await speechStatus.innerText(), /Listening/);
        assert(await insideDock());
        await page.evaluate(() => window.speechFixture.error("not-allowed"));
        assert.match(await speechStatus.innerText(), /permission denied/i);
        assert(await insideDock());
        assert.equal(await prompt.inputValue(), before);
        assert.deepEqual(await prompt.evaluate(input => [
          input === document.activeElement, input.selectionStart, input.selectionEnd, input.selectionDirection
        ]), [true, 6, 15, "backward"]);
      }
      await page.keyboard.press("Meta+Shift+Period");
      const headerMenu = page.locator("#task-conversation-actions > summary");
      await headerMenu.focus();
      await page.evaluate(() => window.speechFixture.error("network"));
      assert(await headerMenu.evaluate(menu => menu === document.activeElement));
      assert(await insideDock());

      await page.setViewportSize({ width: 320, height: 521 });
      await goto("#agent/" + key);
      await selectDraft();
      await speechButton.click();
      assert(await insideDock());
      await page.evaluate(() => window.speechFixture.error("not-allowed"));
      assert(await insideDock());

      await page.keyboard.press("Meta+Shift+Period");
      await page.keyboard.press("Escape");
      assert.equal(await speechStatus.textContent(), "");
      await page.setViewportSize({ width: 568, height: 320 });
      await goto("#agent/" + key);
      await selectDraft();
      const dockOffset = () => prompt.evaluate(input => input.closest("#task-agent-dock").scrollTop);
      const originalOffset = await dockOffset();
      await page.keyboard.press("Meta+Shift+Period");
      assert(await insideDock());
      assert(await dockOffset() > originalOffset);
      await page.keyboard.press("Escape");
      assert.equal(await dockOffset(), originalOffset);
      assert.equal(await prompt.inputValue(), before);

      const pageOffset = () => page.evaluate(() => window.scrollY);
      const speechPad = () => speechStatus.evaluate(status =>
        status.closest("#task-agent-dock").style.getPropertyValue("--speech-clipped-bottom"));
      const pageBefore = await pageOffset();
      await selectDraft();
      const started = await count();
      await page.keyboard.press("Meta+Shift+Period");
      const lineHeight = await speechStatus.evaluate(status => status.getBoundingClientRect().height);
      await page.evaluate(() => window.speechFixture.result([
        "This short synthetic transcript tests how speech feedback wraps onto additional lines in the compact landscape composer without recording any sound.", false
      ]));
      assert(await speechStatus.evaluate(status => status.getBoundingClientRect().height) >= lineHeight * 1.9);
      assert(await insideDock());
      assert.equal(await count(), started + 1);
      assert(await prompt.evaluate(input => input === document.activeElement));
      assert.equal(await pageOffset(), pageBefore);

      await page.setViewportSize({ width: 390, height: 844 });
      await page.waitForFunction(() => !document.getElementById("task-agent-dock").style.getPropertyValue("--speech-clipped-bottom"));
      assert(await insideDock());
      assert.equal(await speechPad(), "");
      await page.keyboard.press("Escape");
      assert.equal(await prompt.inputValue(), before);
      assert.deepEqual(await prompt.evaluate(input => [input.selectionStart, input.selectionEnd, input.selectionDirection]),
        [6, 15, "backward"]);

      await page.keyboard.press("Meta+Shift+Period");
      await page.setViewportSize({ width: 320, height: 480 });
      await speechStatus.waitFor();
      assert(await insideDock());
      const compactOffset = await dockOffset();
      const statusBounds = await speechStatus.boundingBox();
      await speechStatus.evaluate(status => {
        const dock = status.closest("#task-agent-dock");
        dock.addEventListener("wheel", event => {
          requestAnimationFrame(() => requestAnimationFrame(() => {
            window.speechFixture.boundaryWheel = [event.isTrusted, dock.scrollTop];
          }));
        }, { once: true, passive: true });
      });
      await page.mouse.move(statusBounds.x + statusBounds.width / 2, statusBounds.y + statusBounds.height / 2);
      await page.mouse.wheel(0, -120);
      await page.waitForFunction(() => window.speechFixture.boundaryWheel);
      assert.deepEqual(await page.evaluate(() => window.speechFixture.boundaryWheel), [true, compactOffset]);
      await page.setViewportSize({ width: 568, height: 320 });
      await page.waitForFunction(() => {
        const status = document.getElementById("task-speech-status");
        const bounds = status.getBoundingClientRect();
        return bounds.height > 0 && bounds.bottom <= window.innerHeight;
      });
      assert(await insideDock());
      assert.equal(await count(), started + 2);
      assert(await prompt.evaluate(input => input === document.activeElement));
      assert.equal(await pageOffset(), pageBefore);
      await page.keyboard.press("Escape");
      assert.equal(await speechPad(), "");
    }
    assert.deepEqual(errors, []);

    console.log(JSON.stringify({ native: recognition, nativeDictation: "not started", skillStates: ["Missing", "Installed",
      "Outdated", "Blocked", "Error"], adapter: "codex", skill: "tycho", root: ".agents/skills", workspacePicker: true, emptyAndUnavailable: !original,
      speech: { preview: true, cancel: true, applied: true, focusAfterApply, permission: true, ime: true, unsupportedPrevented, inactive } }));
  } finally {
    for (const context of contexts) await context.close();
    await vm.stop();
    fs.chmodSync(errorRoot, 0o700);
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
}

// Record each distinct composer layout from the start of the document. Sample in each animation frame
// and again in a task posted from it, which normally runs after paint.
function recordComposerFrames() {
  const frames = window.composerFrames = [];
  const box = node => {
    const { left, top, right, bottom } = node.getBoundingClientRect();
    return { left, top, right, bottom };
  };
  const read = () => {
    const boot = document.getElementById("boot");
    if (!boot?.hidden) return;
    const form = document.getElementById("task-composer");
    const visible = Boolean(form?.getClientRects().length);
    const controls = visible ? Array.from(form.querySelectorAll("button, summary, textarea"))
      .filter(node => node.getClientRects().length).map(node => {
        const rect = box(node);
        const target = document.elementFromPoint((rect.left + rect.right) / 2, (rect.top + rect.bottom) / 2);
        return { name: node.id || node.getAttribute("aria-label"), enabled: !node.disabled, rect, hit: node.contains(target) };
      }) : [];
    const frame = { viewport: { width: innerWidth, height: innerHeight }, composer: visible ? box(form) : null, controls };
    const text = JSON.stringify(frame);
    if (frames.at(-1)?.text !== text) frames.push({ at: Math.round(performance.now()), text });
  };
  const painted = new MessageChannel();
  painted.port1.onmessage = read;
  const tick = () => {
    read();
    painted.port2.postMessage(0);
    requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
}

async function checkFirstFrame(browser) {
  const evidence = process.env.COMPOSER_FRAME_EVIDENCE;
  const vm = await fixture(target, path.resolve(source));
  const results = [];
  try {
    await vm.start();
    const key = await vm.create("Cold phone composer");
    await vm.completed(key);
    const url = vm.base + "/ui#agent/" + key;
    for (const [width, height] of [[390, 844], [320, 740]]) {
      for (const inset of [0, 34]) {
        for (const restored of [false, true]) {
          const context = await browser.newContext({ viewport: { width, height }, isMobile: true, hasTouch: true,
            colorScheme: "dark", reducedMotion: "reduce", serviceWorkers: "block" });
          try {
            await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
            await context.addInitScript(recordComposerFrames);
            const page = await context.newPage();
            page.setDefaultTimeout(16000);
            const session = await context.newCDPSession(page);
            await session.send("Emulation.setSafeAreaInsetsOverride", { insets: { bottom: inset } });
            const prompt = page.locator("#task-turn-prompt");
            const pending = page.locator("#task-composer").getByText("pending.txt", { exact: true }).first();
            if (restored) {
              // A draft belongs to its tab. Save it here, leave the app, then load the conversation again.
              await page.goto(url);
              await prompt.fill("Restored phone draft");
              await page.locator("#task-composer input[type=file]")
                .setInputFiles({ name: "pending.txt", mimeType: "text/plain", buffer: Buffer.from("Pending file") });
              await pending.waitFor({ state: "attached" });
              await page.locator("#task-send-prompt:enabled").waitFor();
              await page.goto("about:blank");
            }
            const pageErrors = [];
            page.on("pageerror", error => pageErrors.push(error.message));
            await page.goto(url);
            await page.locator("#task-send-prompt:enabled").waitFor();
            if (restored) await pending.waitFor({ state: "attached" });
            await page.evaluate(() => new Promise(resolve => setTimeout(resolve, 500)));
            assert.equal(await prompt.inputValue(), restored ? "Restored phone draft" : "");
            assert.equal(await page.evaluate(() => {
              const probe = document.body.appendChild(document.createElement("div"));
              probe.style.height = "env(safe-area-inset-bottom)";
              const value = probe.getBoundingClientRect().height;
              probe.remove();
              return value;
            }), inset);

            const frames = (await page.evaluate(() => window.composerFrames)).map(({ at, text }) => ({ at, ...JSON.parse(text) }));
            if (evidence) {
              fs.mkdirSync(evidence, { recursive: true });
              const name = `next-${width}x${height}-inset-${inset}-${restored ? "draft" : "empty"}`;
              await page.screenshot({ path: path.join(evidence, name + ".png") });
              fs.writeFileSync(path.join(evidence, name + ".json"), JSON.stringify({ inset, frames }, null, 2) + "\n");
            }
            // The cover lifts before the conversation loads. Once the composer shows, it must stay.
            const firstShown = frames.findIndex(frame => frame.composer);
            const shown = firstShown < 0 ? [] : frames.slice(firstShown);
            const id = `${width}x${height} inset ${inset} ${restored ? "restored draft" : "empty"}`;
            assert(shown.length > 0, id + " never showed the composer");
            for (const frame of shown) {
              const detail = id + " " + JSON.stringify(frame);
              assert(frame.composer, "Composer disappeared: " + detail);
              const limit = frame.viewport.height - inset;
              const inside = rect => rect.left >= 0 && rect.top >= 0 && rect.right <= frame.viewport.width && rect.bottom <= limit;
              assert.deepEqual(frame.viewport, { width, height }, detail);
              assert(inside(frame.composer), "Composer outside the safe viewport: " + detail);
              for (const name of ["task-send-prompt", "task-upload"]) {
                assert(frame.controls.some(control => control.name === name), "Missing " + name + ": " + detail);
              }
              // The action row scrolls sideways at 320 px, so its last control can cross the right edge.
              assert(frame.controls.every(({ rect, hit }) => hit && rect.top >= 0 && rect.bottom <= limit), "Unreachable control: " + detail);
            }
            assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
            for (const name of ["task-send-prompt", "task-upload"]) {
              assert(shown.at(-1).controls.find(control => control.name === name).enabled, name + " stayed disabled: " + id);
            }
            assert.deepEqual(pageErrors, [], id);
            const send = shown.at(-1).controls.find(control => control.name === "task-send-prompt").rect;
            results.push({ id, revealAt: frames[0].at, composerAt: shown[0].at, layouts: shown.length,
              first: shown[0].composer, settled: shown.at(-1).composer, sendPastEdge: Math.max(0, Math.round(send.right - width)) });
          } finally {
            await context.close();
          }
        }
      }
    }
  } finally {
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
  for (const result of results) console.log(JSON.stringify(result));
}

(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  });
  try {
    if (!original) await checkFirstFrame(browser);
    await check(browser);
  }
  finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
