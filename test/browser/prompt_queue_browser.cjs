"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const { mkdir, mkdtemp, readFile, rename, rm, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { spawn, execFileSync } = require("node:child_process");
const { createInterface } = require("node:readline");
const { join, resolve } = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.TASK_PLAYWRIGHT || "playwright");

const boundsOnly = process.argv.includes("--bounds-only");
const command = process.argv.slice(2).filter(arg => arg !== "--" && arg !== "--bounds-only");
const capture = process.env.TASK_SCREENSHOTS;
const session = "queue-fixture-native-session";
const plan = [];
const observations = {};
const fixture = `#!/usr/bin/env ruby
require "json"
$stdout.sync = true
prompt = STDIN.read.force_encoding(Encoding::UTF_8).split(/\\n\\n(?:Project:|Tycho managed-agent context|For this first prompt only, |Return agent_title_suggestion only if )/, 2).first
if prompt.start_with?("[TYCHO QUEUE WORK CONTRACT]")
  ids = JSON.parse(prompt.lines.fetch(1)).fetch("entry_ids")
  separator = "\\nREQUIRED INSTRUCTION [#{ids.first}]\\n"
  prompt = prompt.split(separator, 2).last if ids.one?
end
resume = ARGV[1] == "resume"
abort "Wrong fixture workspace" unless File.exist?("fixture-root")
abort "Wrong Codex command" unless ARGV.first == "exec" && ARGV.last(2) == ["--", "-"]
abort "Wrong native session" unless resume == (!["Initial turn", "Manual first"].include?(prompt)) && (!resume || ARGV[-3] == "${session}")
File.open("launches.jsonl", "a") do |file|
  file.puts JSON.generate(prompt: prompt, pid: Process.pid, worker: Process.ppid, session: resume ? ARGV[-3] : nil)
end
puts JSON.generate(type: "thread.started", thread_id: "${session}")
puts JSON.generate(type: "turn.started")
if ["Initial turn", "Hold for worker loss", "Hold for explicit read", "Hold for protected batch"].include?(prompt)
  cutoff = Time.now + 90
  until File.exist?("release-#{prompt}")
    abort "Fixture release timed out" if Time.now > cutoff
    sleep 0.03
  end
end
if prompt.include?("Review the changes")
  cutoff = Time.now + 90
  while File.exist?("hold-selection")
    abort "Fixture selection timed out" if Time.now > cutoff
    sleep 0.03
  end
end
if prompt.include?("Blocked report")
  File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(status: "blocked", summary: "Blocked by fixture"))
  puts JSON.generate(type: "turn.completed")
  exit
end
if prompt.include?("Protected fixture reply") && !File.exist?("protected-ready")
  puts JSON.generate(type: "turn.failed", error: { message: "Fixture rejected delivery" })
  exit 7
end
name = if prompt.include?("Partial fixture")
         "Partial fixture"
       elsif prompt.include?("Second edited")
         "two due instructions"
       else
         prompt
       end
result = { status: name == "Partial fixture" ? "partial" : "success", summary: "Result for #{name}" }
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate(type: "turn.completed")
`;

function observe(label, metric, actual, expected) {
  const check = `${label}:${metric}`;
  plan.push({ check, samples: 1, op: "eq", expect: expected });
  observations[check] = [actual];
  assert.equal(actual, expected, check);
}

async function until(label, read, timeout = 15000) {
  const cutoff = Date.now() + timeout;
  while (Date.now() < cutoff) {
    const result = await read();
    if (result) return result;
    await delay(40);
  }
  throw new Error(`Timed out waiting for ${label}`);
}

async function launches(workspace) {
  const content = await readFile(join(workspace, "launches.jsonl"), "utf8").catch(error => {
    if (error.code === "ENOENT") return "";
    throw error;
  });
  return content.trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
}

function readingPosition(page) {
  return page.locator(".task-conversation-scroll").evaluate(pane => {
    const { top } = pane.getBoundingClientRect();
    const first = Array.from(pane.querySelectorAll("#task-messages > [data-block]"))
      .find(block => block.getBoundingClientRect().bottom > top);
    const { scrollTop, scrollHeight, clientHeight } = pane;
    return { scrollTop, scrollHeight, clientHeight, distance: scrollHeight - clientHeight - scrollTop,
      firstBlock: first?.dataset.block, offset: first ? first.getBoundingClientRect().top - top : null };
  });
}

function mixedReadBlock(page) {
  return page.locator("[data-queue-read]", { hasText: "Structured mixed fixture report" });
}

async function assertMixedRead(page, ids) {
  const block = mixedReadBlock(page);
  await block.waitFor();
  const rows = block.locator("[data-read-entry]");
  assert.equal(await rows.count(), 2);
  assert.deepEqual(await rows.evaluateAll(entries => entries.map(entry => entry.dataset.readEntry)), ids);
}

function queueEditorFits(form) {
  const clip = form.closest(".task-queue-list").getBoundingClientRect();
  return [...form.querySelectorAll("textarea, button")].every(control => {
    const bounds = control.getBoundingClientRect();
    return bounds.width > 0 && bounds.height > 0 &&
      bounds.left >= clip.left - 1 && bounds.right <= clip.right + 1 &&
      bounds.top >= clip.top - 1 && bounds.bottom <= clip.bottom + 1 &&
      control.contains(document.elementFromPoint(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2));
  });
}

function queueFocusOutlineFits(control) {
  if (control !== document.activeElement || !control.matches(":focus-visible")) return false;

  const style = getComputedStyle(control);
  const width = parseFloat(style.outlineWidth);
  if (style.outlineStyle === "none" || !(width > 0)) return false;

  const outset = width + parseFloat(style.outlineOffset);
  const { left, top, right, bottom } = control.getBoundingClientRect();
  const viewport = window.visualViewport;
  let clipLeft = viewport.offsetLeft;
  let clipTop = viewport.offsetTop;
  let clipRight = clipLeft + viewport.width;
  let clipBottom = clipTop + viewport.height;
  for (let parent = control.parentElement; parent; parent = parent.parentElement) {
    const { overflowX, overflowY } = getComputedStyle(parent);
    const bounds = parent.getBoundingClientRect();
    const x = bounds.left + parent.clientLeft;
    const y = bounds.top + parent.clientTop;
    if (overflowX !== "visible") {
      clipLeft = Math.max(clipLeft, x);
      clipRight = Math.min(clipRight, x + parent.clientWidth);
    }
    if (overflowY !== "visible") {
      clipTop = Math.max(clipTop, y);
      clipBottom = Math.min(clipBottom, y + parent.clientHeight);
    }
  }
  const tolerance = 0.6;
  return left - outset >= clipLeft - tolerance && right + outset <= clipRight + tolerance &&
    top - outset >= clipTop - tolerance && bottom + outset <= clipBottom + tolerance;
}

function queueEditorSettled(form) {
  const list = form.closest(".task-queue-list");
  const textarea = form.querySelector("textarea");
  const started = performance.now();
  let lastMovement = started;
  let listTop = list.scrollTop;
  let textareaTop = textarea.scrollTop;
  return new Promise(resolve => {
    function sample(now) {
      if (list.scrollTop !== listTop || textarea.scrollTop !== textareaTop) {
        lastMovement = now;
        listTop = list.scrollTop;
        textareaTop = textarea.scrollTop;
      }
      if (now - started >= 450 && now - lastMovement >= 100) resolve(true);
      else if (now - started >= 1500) resolve(false);
      else requestAnimationFrame(sample);
    }
    requestAnimationFrame(sample);
  });
}

async function checkQueueBounds(page, label, origin, token, create, api) {
  const agent = await create("Queue bounds", false);
  const messages = "/agents/" + agent.key + "/messages";
  const enqueue = async prompt => (await api(messages, 202, { prompt, start: false })).queue_entry.id;
  await enqueue("Short queued prompt");
  for (let index = 0; index < 10; index++) await enqueue("Earlier queued prompt " + index);
  const prompt = "Tall queued prompt\n" + "Wrap this queued prompt in the editor.\n".repeat(20).trimEnd();
  const lastId = await enqueue(prompt);

  await page.goto(origin + "/ui#agent/" + agent.key);
  const tokenField = page.getByLabel("Remote token");
  if (await tokenField.isVisible()) {
    await tokenField.fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
  }
  const pane = page.locator("[data-task-queue]").filter({
    has: page.locator('[data-queue-entry="' + lastId + '"]')
  });
  const disclosure = pane.getByLabel("Queued messages", { exact: true });
  await disclosure.focus();
  await page.keyboard.press("Enter");
  const list = pane.locator(".task-queue-list");
  await list.waitFor();
  const layout = await list.evaluate(list => {
    const dock = list.closest("#task-agent-dock");
    const pane = list.closest("[data-task-queue]").getBoundingClientRect();
    const dockBox = dock.getBoundingClientRect();
    return {
      composerFits: pane.bottom < dock.querySelector("#task-turn-prompt").getBoundingClientRect().top &&
        dock.querySelector("#task-composer").getBoundingClientRect().bottom <= dockBox.bottom + 1,
      paneFits: pane.left >= dockBox.left - 1 && pane.right <= dockBox.right + 1 &&
        pane.top >= dockBox.top - 1 && pane.bottom <= dockBox.bottom + 1,
      listScrolls: list.scrollHeight > list.clientHeight && getComputedStyle(list).overflowY === "auto",
      dockTop: dock.scrollTop
    };
  });
  observe(label, "queue:composer-visible-below-list", layout.composerFits, true);
  observe(label, "queue:pane-fits-dock", layout.paneFits, true);
  observe(label, "queue:list-scrolls-independently", layout.listScrolls, true);
  await list.focus();
  await page.keyboard.press("PageDown");
  await until("keyboard scrolls the queue list", () => list.evaluate(list => list.scrollTop > 0));
  observe(label, "queue:keyboard-does-not-scroll-dock",
    await list.evaluate(list => list.closest("#task-agent-dock").scrollTop), layout.dockTop);

  const row = list.locator('[data-queue-entry="' + lastId + '"]');
  const edit = row.locator("[data-queue-edit] > summary");
  const form = row.locator("[data-queue-edit-form]");
  const input = form.getByRole("textbox");
  const save = form.getByRole("button", { name: "Save", exact: true });
  const cancel = form.getByRole("button", { name: "Cancel", exact: true });
  await pane.locator("#queue-tools").click();
  const disclosureRow = row.locator("[data-queue-row] > summary");
  await disclosureRow.focus();
  await page.keyboard.press("Shift+Tab");
  observe(label, "queue:row-checkbox-outline-fits", await row.getByRole("checkbox").evaluate(queueFocusOutlineFits), true);
  await page.keyboard.press("Tab");
  await page.keyboard.press("Enter");
  await edit.focus();
  await page.keyboard.press("Enter");
  observe(label, "queue:full-editor-fits-on-open", await form.evaluate(queueEditorFits), true);
  observe(label, "queue:expanded-edit-outline-fits", await edit.evaluate(queueFocusOutlineFits), true);
  await page.keyboard.press("Tab");
  observe(label, "queue:textarea-outline-fits", await input.evaluate(queueFocusOutlineFits), true);
  await input.fill("Unsaved text\n" + prompt);
  await page.keyboard.press("Tab");
  observe(label, "queue:save-follows-editor-in-tab-order", await save.evaluate(node => node === document.activeElement), true);
  observe(label, "queue:save-outline-fits", await save.evaluate(queueFocusOutlineFits), true);
  const newest = await enqueue("New row accepted during edit");
  await list.locator('[data-queue-entry="' + newest + '"]').waitFor();
  const state = await form.evaluate(form => {
    return {
      focusedRow: document.activeElement.closest("[data-queue-entry]")?.dataset.queueEntry,
      focusOnSave: document.activeElement === form.querySelector('button[type="submit"]')
    };
  });
  observe(label, "queue:full-editor-reachable-after-refresh", await form.evaluate(queueEditorFits), true);
  observe(label, "queue:focused-row-after-refresh", state.focusedRow === lastId, true);
  observe(label, "queue:save-focus-retained", state.focusOnSave, true);
  observe(label, "queue:unsaved-draft-retained", await input.inputValue(), "Unsaved text\n" + prompt);
  if (await page.evaluate(() => /Mac/.test(navigator.platform))) {
    await page.keyboard.press("Shift+Tab");
    observe(label, "queue:focus-before-home", await input.evaluate(node => node === document.activeElement), true);
    const listTop = await list.evaluate(node => node.scrollTop);
    observe(label, "queue:list-is-scrolled-before-home", listTop > 0, true);
    const caret = await input.evaluate(node => {
      const offset = Math.floor(node.value.length / 3);
      node.setSelectionRange(offset, offset);
      node.scrollTop = Math.floor((node.scrollHeight - node.clientHeight) / 2);
      return offset;
    });
    observe(label, "queue:textarea-is-scrolled-before-home", await input.evaluate(node => node.scrollTop > 0), true);
    await page.keyboard.press("Home");
    observe(label, "queue:home-keeps-editor-in-view", await form.evaluate(queueEditorFits), true);
    observe(label, "queue:home-scroll-settles", await form.evaluate(queueEditorSettled), true);
    observe(label, "queue:home-keeps-list-position", await list.evaluate(node => node.scrollTop), listTop);
    observe(label, "queue:home-reveals-first-part-of-text", await input.evaluate(node => node.scrollTop), 0);
    observe(label, "queue:home-keeps-textarea-focus", await input.evaluate(node => node === document.activeElement), true);
    observe(label, "queue:editor-remains-reachable-after-home", await form.evaluate(queueEditorFits), true);
    await page.keyboard.press("PageDown");
    observe(label, "queue:page-down-scroll-settles", await form.evaluate(queueEditorSettled), true);
    observe(label, "queue:page-down-scrolls-text", await input.evaluate(node => node.scrollTop > 0), true);
    observe(label, "queue:page-down-keeps-list-position", await list.evaluate(node => node.scrollTop), listTop);
    observe(label, "queue:page-down-keeps-textarea-focus", await input.evaluate(node => node === document.activeElement), true);
    observe(label, "queue:page-down-keeps-editor-in-view", await form.evaluate(queueEditorFits), true);
    await page.keyboard.press("x");
    const draft = "Unsaved text\n" + prompt;
    observe(label, "queue:typing-edits-the-same-draft", await input.inputValue(), draft.slice(0, caret) + "x" + draft.slice(caret));
    await page.keyboard.press("ArrowLeft");
    observe(label, "queue:arrow-moves-the-caret-in-the-same-draft",
      await input.evaluate((node, offset) => node === document.activeElement &&
        node.selectionStart === offset && node.selectionEnd === offset, caret), true);
    await page.keyboard.press("End");
    observe(label, "queue:end-scroll-settles", await form.evaluate(queueEditorSettled), true);
    observe(label, "queue:end-reveals-last-part-of-text",
      await input.evaluate(node => node.scrollHeight - node.clientHeight - node.scrollTop <= 1), true);
    await page.keyboard.press("PageDown");
    observe(label, "queue:page-down-at-limit-settles", await form.evaluate(queueEditorSettled), true);
    observe(label, "queue:page-down-at-limit-keeps-list-position", await list.evaluate(node => node.scrollTop), listTop);
    observe(label, "queue:page-down-at-limit-keeps-editor-in-view", await form.evaluate(queueEditorFits), true);
    observe(label, "queue:page-down-at-limit-keeps-textarea-focus", await input.evaluate(node => node === document.activeElement), true);
    await page.keyboard.press("Home");
    await page.keyboard.press("PageDown");
    await page.keyboard.press("Tab");
    observe(label, "queue:home-page-down-tab-retains-row", await save.evaluate(node => node === document.activeElement), true);
    observe(label, "queue:home-page-down-tab-reveals-actions", await form.evaluate(queueEditorFits), true);
    observe(label, "queue:home-page-down-tab-scroll-settles", await form.evaluate(queueEditorSettled), true);
    observe(label, "queue:save-focus-remains-after-scroll", await save.evaluate(node => node === document.activeElement), true);
    observe(label, "queue:save-remains-reachable-after-scroll", await form.evaluate(queueEditorFits), true);
  }
  await page.keyboard.press("Tab");
  observe(label, "queue:cancel-follows-save-in-tab-order", await cancel.evaluate(node => node === document.activeElement), true);
  observe(label, "queue:cancel-outline-fits", await cancel.evaluate(queueFocusOutlineFits), true);
  await page.keyboard.press("Enter");
  await input.waitFor({ state: "hidden" });
  observe(label, "queue:cancel-returns-focus-to-edit", await edit.evaluate(node => node === document.activeElement), true);
}

async function launch(state, codex, home, port = "0") {
  const [program, ...args] = command;
  const env = { PATH: process.env.PATH, HOME: home, TMPDIR: home, TYCHO_STATE_DIR: state, TYCHO_CODEX: codex, TYCHO_PORT: port };
  const child = spawn(program, args, { env, stdio: ["ignore", "pipe", "inherit"] });
  const exit = once(child, "exit");
  const lines = createInterface({ input: child.stdout });
  try {
    const origin = await Promise.race([
      once(lines, "line").then(([line]) => line.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0]),
      exit.then(([code]) => { throw new Error(`Host exited (${code})`); }),
      delay(5000, null, { ref: false }),
    ]);
    assert(origin);
    return { origin, stop: async () => { child.kill(); await exit; } };
  } catch (error) {
    child.kill();
    throw error;
  } finally {
    lines.close();
  }
}

async function checkComposer(page) {
  const layout = await page.locator("#task-composer").evaluate(form => {
    const box = selector => form.querySelector(selector).getBoundingClientRect();
    const prompt = box("textarea");
    const tools = ["#task-upload", "#task-skill-button"].map(selector => {
      const button = box(selector);
      const icon = box(selector + " svg");
      return [icon.left - prompt.left, icon.width, button.width >= 36 && button.height >= 42];
    });
    const fields = ["#task-editor-open", "#task-speech"].map(selector => {
      const button = box(selector);
      if (!button.width) return null;
      const icon = box(selector + " svg");
      return [prompt.right - icon.right, icon.top - prompt.top, icon.width, button.width >= 38 && button.height >= 40];
    });
    return { tools, fields };
  });
  assert.deepEqual(layout.tools, [[8, 20, true], [52, 20, true]]);
  assert.deepEqual(layout.fields, [await page.locator("#task-editor").isVisible() ? null : [15, 15, 18, true], [15, 57, 18, true]]);
}

async function run(browser, label, options) {
  const root = await mkdtemp(join(tmpdir(), "tnext-prompt-queue-"));
  const state = join(root, "state");
  const workspace = join(root, "atlas");
  const home = join(root, "home");
  const codex = join(root, "codex");
  const token = randomUUID();
  await Promise.all([state, workspace, home].map(path => mkdir(path, { mode: 0o700 })));
  writeCatalog(join(state, "catalog.json"), JSON.stringify({ projects: [{ key: "atlas", name: "Atlas", path: workspace }] }));
  await writeFile(join(state, "remote-token"), token, { mode: 0o600 });
  await writeFile(join(workspace, "fixture-root"), "");
  await writeFile(codex, fixture, { mode: 0o700 });

  let host;
  let context;
  try {
    host = await launch(state, codex, home);
    const { origin } = host;
    const restart = async () => {
      await host.stop();
      host = await launch(state, codex, home, new URL(origin).port);
      assert.equal(host.origin, origin);
    };
    context = await browser.newContext({ ...options, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce" });
    const page = await context.newPage();
    page.setDefaultTimeout(9000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.on("dialog", dialog => void dialog.accept());
    let mutations = 0;
    page.on("request", request => {
      if (request.method() === "DELETE" || /\/prompt-queue\/(remove|discard)$/.test(request.url())) mutations++;
    });
    async function confirmQueue(trigger, name, cancel = false) {
      const before = mutations;
      await trigger.click();
      const dialog = page.locator("dialog:modal");
      const cancelButton = dialog.getByRole("button", { name: "Cancel" });
      const accept = dialog.getByRole("button", { name, exact: true });
      await accept.waitFor();
      assert(await cancelButton.evaluate(button => button === document.activeElement));
      if (cancel) {
        await cancelButton.click();
        await dialog.waitFor({ state: "hidden" });
        assert(await trigger.evaluate(button => button === document.activeElement));
        assert.equal(mutations, before);
      } else {
        await accept.click();
        await until("one queue mutation", () => mutations === before + 1);
      }
    }
    let accepted;
    let firstBody;
    let retryBody;
    let dropMessage = false;
    let rejectBeforeAcceptance = false;
    let blockReceipt = false;
    let heldMessage;
    let releaseMessage;
    let dropEdit = false;
    let firstEdit;
    let retryEdit;
    let holdRemove = false;
    let releaseRemove;
    await context.route("**/*", async route => {
      const req = route.request();
      const endpoint = new URL(req.url());
      if (endpoint.origin !== origin) return route.abort();
      if (blockReceipt && endpoint.pathname.includes("/message-receipts/")) {
        return route.fulfill({ status: 404, json: { error: "Fixture withheld the receipt" } });
      }
      if (req.method() === "POST" && endpoint.pathname.endsWith("/messages") && req.postDataJSON()?.prompt === "Late accepted reply") {
        const response = await route.fetch();
        assert.equal(response.status(), 202);
        heldMessage = await response.json();
        await new Promise(resolve => { releaseMessage = resolve; });
        return route.fulfill({ status: 503, json: { error: "Fixture late response failure" } });
      }
      if (rejectBeforeAcceptance && req.method() === "POST" && endpoint.pathname.endsWith("/messages")) {
        rejectBeforeAcceptance = false;
        return route.abort();
      }
      if (dropMessage && req.method() === "POST" && endpoint.pathname.endsWith("/messages")) {
        dropMessage = false;
        firstBody = req.postDataJSON();
        const response = await route.fetch();
        assert.equal(response.status(), 202);
        accepted = await response.json();
        return route.abort();
      }
      if (firstBody && req.method() === "POST" && endpoint.pathname.endsWith("/messages") &&
          req.postDataJSON()?.client_request_id === firstBody.client_request_id) retryBody = req.postDataJSON();
      if (req.method() === "PATCH" && endpoint.pathname.includes("/prompt-queue/")) {
        if (dropEdit) {
          dropEdit = false;
          firstEdit = req.postDataJSON();
          const response = await route.fetch();
          assert.equal(response.status(), 200);
          return route.abort();
        }
        if (firstEdit?.client_request_id === req.postDataJSON()?.client_request_id) retryEdit = req.postDataJSON();
      }
      if (holdRemove && req.method() === "POST" && endpoint.pathname.endsWith("/prompt-queue/remove")) {
        holdRemove = false;
        const response = await route.fetch();
        assert.equal(response.status(), 200);
        await new Promise(resolve => { releaseRemove = resolve; });
        return route.fulfill({ response });
      }
      return route.continue();
    });
    const headers = { Authorization: `Bearer ${token}` };
    const api = async (path, status = 200, body, method = body === undefined ? "GET" : "POST", auth = true) => {
      const response = await context.request.fetch(origin + path, {
        headers: auth ? headers : {}, method, ...(body === undefined ? {} : { data: body })
      });
      const result = await response.json();
      assert.equal(response.status(), status, `${method} ${path} ${result.error || ""}`);
      return result;
    };
    const create = async (name, start) => (await api("/agents", 201, {
      name, project_key: "atlas", start, prompt: "Initial turn"
    })).agent;
    // Exercise the public Ruby hooks while the shipped host uses the same state.
    const enqueueHook = (agent, name, prompt, requestId, payload = null) => JSON.parse(execFileSync(
      process.env.TASK_RUBY || "/usr/bin/ruby",
      ["-r", resolve("app/agent_runs.rb"), "-r", "json", "-e", `
        runs = TnextAgentRuns.new(ARGV[0], ARGV[1], [ARGV[2]] + JSON.parse(ARGV[3]))
        options = { prompt: ARGV[6], request_id: ARGV[7] }
        options[:schedule_key] = "demo-schedule" if ARGV[5] == "enqueue_scheduled"
        options[:payload] = JSON.parse(ARGV[8]) if ARGV[5] == "enqueue_delegated_reply"
        puts JSON.generate(runs.public_send(ARGV[5], ARGV[4], **options))
      `, state, codex, command[0], JSON.stringify(command.slice(1)), agent.key, name, prompt, requestId, JSON.stringify(payload)], {
        env: { PATH: process.env.PATH, HOME: home, TMPDIR: home, TYCHO_STATE_DIR: state, TYCHO_CODEX: codex }
      }
    ));
    async function checkLayout() {
      const agent = await create("Queue layout", false);
      await api("/agents/" + agent.key + "/messages", 202, {
        prompt: "Continue the release review. Verify the integration and both CI checks\nbefore opening the combined PR.", start: false
      });
      enqueueHook(agent, "enqueue_delegated_reply", "Delegated report", "layout-report", {
        type: "delegated_agent_reports", reports: [{ agent: { name: "Fixture child" }, summary: "Review complete." }]
      });
      await page.goto(origin + "/ui#agent/" + agent.key);
      const tokenField = page.getByLabel("Remote token");
      if (process.env.TASK_QUEUE_LAYOUT) {
        await tokenField.fill(token);
        await page.getByRole("button", { name: "Save", exact: true }).click();
      }
      const pane = page.locator("[data-task-queue]");
      await pane.locator("#queue-summary").click();
      await pane.locator("#queue-resume").waitFor();
      if (capture) await pane.screenshot({ path: join(capture, label + "-queue.png") });
      const rows = pane.locator("[data-queue-row]");
      assert(await rows.first().evaluate(node => node.open));
      assert(!await rows.last().evaluate(node => node.open));
      const first = rows.first();
      const box = async node => node.boundingBox();
      assert(await first.locator(":scope > summary").evaluate(node =>
        getComputedStyle(node).backgroundColor !== "rgba(0, 0, 0, 0)"));
      const highlight = await box(first.locator(":scope > summary"));
      const edit = await box(first.locator("[data-queue-edit] > summary"));
      const remove = await box(first.getByRole("button", { name: "Delete" }));
      const toolbarEnd = await box(pane.locator("#queue-remove-all"));
      assert(Math.abs(edit.y - highlight.y - highlight.height - 12) < 1);
      assert(Math.abs(remove.x - edit.x - edit.width - 8) < 1 && Math.abs(remove.y - edit.y) < 1);
      assert(Math.abs(toolbarEnd.x + toolbarEnd.width - remove.x - remove.width) < 1);
      const toggle = pane.locator("#queue-tools");
      const icons = () => pane.locator("[data-queue-selection] button:visible svg").evaluateAll(
        nodes => nodes.map(node => node.dataset.icon));
      assert.deepEqual(await icons(), ["play", "list-todo", "trash"]);
      assert(await pane.locator("#queue-remove-all").isDisabled());
      const checks = pane.locator("[data-queue-select]");
      assert(await checks.first().isHidden());
      if (options.hasTouch) await toggle.tap();
      else await toggle.press("Enter");
      assert.deepEqual(await icons(), ["list-todo", "list-check", "list-x-corner"]);
      assert.equal(await toggle.getAttribute("aria-pressed"), "true");
      const processSelection = pane.locator("#queue-process-selected");
      const deleteSelection = pane.locator("#queue-remove-selected");
      assert(await processSelection.isDisabled() && await deleteSelection.isDisabled());
      const hit = pane.locator("[data-queue-entry] > label").first();
      const checkbox = await box(checks.first());
      const prompt = await box(first.locator(".task-queue-prompt"));
      assert(checkbox.x + checkbox.width < prompt.x);
      assert(Math.abs(checkbox.y + checkbox.height / 2 - prompt.y - prompt.height / 2) < 3);
      const tint = () => hit.evaluate(label => getComputedStyle(label.parentElement).backgroundColor);
      const before = await tint();
      if (options.hasTouch) await hit.tap();
      else await checks.first().press("Space");
      assert.notEqual(await tint(), before);
      assert.equal(await pane.locator("[data-queue-count]").textContent(), "1 selected");
      assert(await processSelection.isEnabled() && await deleteSelection.isEnabled());
      if (capture) await pane.screenshot({ path: join(capture, label + "-selection.png") });
      await page.reload();
      assert(await checks.first().isChecked());
      assert.notEqual(await tint(), before);
      // The caret discloses the row. Every line of the prompt selects it.
      const disclosure = first.locator(":scope > summary");
      const activate = position => options.hasTouch ? disclosure.tap({ position }) : disclosure.click({ position });
      const caret = { x: (await disclosure.boundingBox()).width - 16, y: 20 };
      const text = disclosure.locator(".task-queue-prompt");
      const checkTextEdge = async () => {
        const summaryBox = await disclosure.boundingBox();
        const textBox = await text.boundingBox();
        assert(textBox.x + textBox.width <= summaryBox.x + summaryBox.width - 44,
          "the prompt must end before the caret target");
      };
      await checkTextEdge();
      await activate(caret);
      await checkTextEdge();
      const edge = await text.evaluate(node => {
        const range = document.createRange();
        range.selectNodeContents(node);
        const line = [...range.getClientRects()].sort((a, b) => b.right - a.right)[0];
        const box = node.closest("summary").getBoundingClientRect();
        return { x: line.right - box.left - 2, y: line.top - box.top + line.height / 2 };
      });
      await activate(edge);
      assert(!await checks.first().isChecked());
      assert(await disclosure.evaluate(node => node.parentElement.open));
      await activate(edge);
      assert(await checks.first().isChecked());
      const lowerLine = { x: 52, y: (await disclosure.boundingBox()).height - 16 };
      assert(lowerLine.y > 46, "fixture must wrap beyond the first line");
      await activate(lowerLine);
      assert.equal(await checks.first().isChecked(), false);
      assert(await first.evaluate(node => node.open));
      await activate(lowerLine);
      assert(await checks.first().isChecked());
      assert(await first.evaluate(node => node.open));
      if (capture) await pane.screenshot({ path: join(capture, label + "-wrapped.png") });
      await activate(caret);
      assert(!await first.evaluate(node => node.open));
      await checks.last().check();
      assert(await deleteSelection.isDisabled());
      await toggle.click();
      await toggle.click();
      assert.equal(await pane.locator("[data-queue-select]:checked").count(), 0);
      await toggle.click();
      // Replace the rows in the same browser task, before native toggle events run.
      const keptOpen = await pane.evaluate(panel => {
        const target = panel.parentElement.cloneNode(true);
        const snapshot = target.querySelector("[data-task-queue]");
        snapshot.remove();
        const queue = window.mountPromptQueue({ target, fallbackFocus() {} });
        queue.setKey("layout-refresh-fixture");
        queue.render(snapshot);
        const next = snapshot.cloneNode(true);
        next.dataset.revision = String(Number(next.dataset.revision) + 1);
        snapshot.querySelector("[data-queue-entry]:last-child summary").click();
        queue.render(next);
        return next.querySelector("[data-queue-entry]:last-child details").open;
      });
      assert(keptOpen, "synchronous refresh preserves the last row toggle");
      const report = rows.last().locator(":scope > summary");
      if (options.hasTouch) await report.tap();
      else await report.press("Enter");
      await rows.last().getByText("Protected delegated report").waitFor();
      assert.equal(await rows.last().locator("[data-queue-operation], [data-queue-edit]").count(), 0);
      await page.reload();
      await rows.last().getByText("Protected delegated report").waitFor();
    }
    if (process.env.TASK_QUEUE_LAYOUT) {
      await checkLayout();
      return;
    }
    if (boundsOnly) {
      await checkQueueBounds(page, label, origin, token, create, api);
      return;
    }
    const agent = await create("Queue fixture", true);
    const hook = (...args) => enqueueHook(agent, ...args);
    const other = await create("Other draft", false);
    const path = "/agents/" + agent.key;
    const queuePath = path + "/prompt-queue";
    const getQueue = async () => (await api(queuePath)).prompt_queue;
    const enqueue = (prompt, extra = {}) => api(path + "/messages", 202, {
      prompt, start: false, client_request_id: randomUUID(), ...extra
    });
    const settled = async (text, timeout) => until(text, async () => {
      const { agent } = await api(path);
      return !agent.running && agent.summary === text && agent;
    }, timeout);
    const url = origin + "/ui#agent/" + agent.key;
    const text = page.getByRole("textbox", { name: "Prompt", exact: true });
    const panel = page.getByLabel("Queued messages", { exact: true });
    const list = page.locator("[data-task-queue]");
    const button = name => page.getByRole("button", { name, exact: true });
    await page.goto(url);
    await page.getByLabel("Remote token").fill(token);
    await button("Save").click();
    await button("Queue").waitFor();
    assert.equal(await list.count(), 0);
    await checkComposer(page);
    const initial = await until("initial fixture process", async () => (await launches(workspace))[0]);

    // Test an open editor, selection, and an independent tab and route before sending.
    await text.fill("draft main");
    await text.evaluate(control => { control.setSelectionRange(1, 5); control.dispatchEvent(new Event("select")); });
    const desktop = options.viewport.width >= 900;
    await button(desktop ? "Expand editor to panel height" : "Open full-screen editor").click();
    const editor = desktop ? page.locator("#task-composer-slot[data-expanded]") :
      page.getByRole("dialog", { name: "Full-screen editor" });
    await editor.waitFor();
    await page.keyboard.press("Tab");
    observe(label, "editor:tab-stays-in-editor", await editor.evaluate(el => el.contains(document.activeElement)), true);
    await page.reload();
    await editor.waitFor();
    assert.equal(await text.inputValue(), "draft main");
    await checkComposer(page);
    observe(label, "editor:selection-after-reload", (await text.evaluate(control => [control.selectionStart, control.selectionEnd])).join(","), "1,5");
    await page.keyboard.press("Escape");
    await editor.waitFor({ state: "hidden" });

    const tab = await context.newPage();
    await tab.goto(url);
    const tabText = tab.getByRole("textbox", { name: "Prompt", exact: true });
    await tabText.fill("draft from another tab");
    await page.goto(origin + "/ui#agent/" + other.key);
    await text.fill("draft from another agent");
    await page.goto(url);
    await button("Queue").waitFor();
    observe(label, "draft:agent-and-tab-isolation", await text.inputValue() === "draft main" &&
      await tabText.inputValue() === "draft from another tab", true);
    await text.fill("Late accepted reply");
    await button("Queue").click();
    const releaseOldReply = await until("the server accepted the hidden reply", () => releaseMessage);
    await until("receipt proof frees the composer", () => button("Queue").isEnabled());
    assert.equal(await text.inputValue(), "");
    await text.fill("Keep an unconfirmed draft");
    rejectBeforeAcceptance = true;
    await button("Queue").click();
    await button("Retry action").waitFor();
    releaseOldReply();
    const crossTabButton = name => tab.getByRole("button", { name, exact: true });
    tab.on("dialog", dialog => void dialog.accept());
    await tab.reload();
    await crossTabButton("Remove unconfirmed submission").click();
    await button("Retry action").waitFor({ state: "hidden" });
    observe(label, "outbox:dismiss-keeps-draft", await text.inputValue(), "Keep an unconfirmed draft");
    observe(label, "outbox:late-failure-keeps-other-tab-draft", await tabText.inputValue(), "draft from another tab");
    assert.equal((await getQueue()).pending_count, 1);
    await list.locator("[data-queue-entry]").waitFor({ state: "attached" });
    assert.equal(await list.locator("[data-queue-entry]").count(), 1);
    await api(queuePath + "/" + heldMessage.queue_entry.id, 200, undefined, "DELETE");

    const future = await enqueue("Future entry kept", { delay: 3600 });
    await api(queuePath, 401, undefined, "GET", false);
    await api(path + "/messages", 400, { prompt: "Bad delay", delay: -1 });
    await text.fill("First waiting");
    dropMessage = true;
    blockReceipt = true;
    if (options.hasTouch) {
      await text.press("Enter");
      observe(label, "composer:touch-enter-inserts-line", (await text.inputValue()).endsWith("\n"), true);
      await text.press("Control+Enter");
    } else {
      await text.press("Shift+Enter");
      observe(label, "composer:shift-enter-inserts-line", (await text.inputValue()).endsWith("\n"), true);
      await text.press("Enter");
    }
    await button("Retry action").waitFor();
    assert(accepted?.queue_entry?.id);
    await page.reload();
    await button("Retry action").waitFor();
    await tab.reload();
    await crossTabButton("Retry action").click();
    await until("exact message retry in another tab", () => retryBody);
    assert.deepEqual(retryBody, firstBody);
    const receiptReplay = await api(path + "/messages", 202, firstBody);
    observe(label, "lost-message:one-receipt", receiptReplay.queue_entry.id === accepted.queue_entry.id, true);
    await api(path + "/messages", 409, { ...firstBody, prompt: "Change the exact request" });
    await until("draft clears after confirmed retry in another tab", async () => await text.inputValue() === "");
    assert.equal(await tabText.inputValue(), "draft from another tab");
    await tab.close();
    blockReceipt = false;
    await text.fill("Second waiting");
    await button("Queue").click();
    await until("two due and one delayed queued message", async () => (await getQueue()).entries.length === 3);
    assert.deepEqual((await getQueue()).entries.map(entry => entry.prompt), ["Future entry kept", firstBody.prompt, "Second waiting"]);
    assert.equal((await api(queuePath + "/notice")).queue_notice.pending_count, 3);
    observe(label, "busy:one-process", (await launches(workspace)).length, 1);

    await panel.click();
    const second = list.locator("li", { hasText: "Second waiting" });
    await second.locator("[data-queue-row] > summary").click();
    await second.getByText("Edit", { exact: true }).click();
    const edit = second.getByRole("textbox");
    await edit.fill("Second edited");
    dropEdit = true;
    await second.getByRole("button", { name: "Save", exact: true }).click();
    await button("Retry queue action").waitFor();
    await page.reload();
    await button("Retry queue action").click();
    await list.locator(".task-queue-prompt").getByText("Second edited", { exact: true }).waitFor();
    assert.deepEqual(firstEdit, retryEdit);
    observe(label, "lost-edit:once", (await getQueue()).entries.filter(entry => entry.prompt === "Second edited").length, 1);
    await checkComposer(page);
    if (capture) await page.screenshot({ path: join(capture, `${label}-busy-queue.png`), fullPage: true });

    await restart();
    assert.equal((await api(path)).agent.pid, initial.pid);
    await writeFile(join(workspace, "release-Initial turn"), "");
    await settled("Result for two due instructions");
    const dueLaunches = await launches(workspace);
    assert.equal(dueLaunches.length, 2);
    assert(dueLaunches[1].prompt.indexOf(firstBody.prompt) < dueLaunches[1].prompt.indexOf("Second edited"));
    assert.equal((await getQueue()).entries[0].id, future.queue_entry.id);
    const delayed = await enqueue("Delayed last", { delay: 5 });
    await restart();
    await settled("Result for Delayed last");
    assert((await api(path + "/messages", 202, { prompt: "Delayed last", start: false, delay: 5,
      client_request_id: delayed.client_request_id })).run_id);
    await api(queuePath + "/" + future.queue_entry.id, 200, undefined, "DELETE");
    const primaryLaunches = await launches(workspace);
    observe(label, "host-restart:ordered-native-resumes", primaryLaunches.slice(1).every(item => item.session === session) && primaryLaunches.length === 3, true);
    const transcript = await api(path + "/conversation");
    assert.deepEqual(transcript.conversation.filter(item => item.kind === "queue_read").map(item =>
      item.metadata.prompt_queue_entries.map(entry => entry.prompt)), [[firstBody.prompt, "Second edited"], ["Delayed last"]]);
    await page.getByText("Read queue", { exact: true }).first().waitFor();

    const hold = await api(path + "/messages", 200, { prompt: "Hold for worker loss", start: true, client_request_id: randomUUID() });
    const workerTurn = await until("native process intact", async () =>
      (await launches(workspace)).find(entry => entry.prompt === "Hold for worker loss"));
    const scheduled = hook("enqueue_scheduled", "Scheduled after worker loss", "demo/occurrence");
    assert.equal(scheduled.queue_entry.source_key, "demo-schedule");
    assert.equal(hook("enqueue_scheduled", "Scheduled after worker loss", "demo/occurrence").queue_entry.id, scheduled.queue_entry.id);
    const scheduledRow = list.locator(`[data-queue-entry="${scheduled.queue_entry.id}"] details[data-queue-row]`);
    if (!await scheduledRow.evaluate(node => node.open)) await scheduledRow.locator(":scope > summary").click();
    await scheduledRow.getByText("Schedule demo-schedule", { exact: true }).waitFor();
    await until("worker saved native PID", async () => (await api(path)).agent.pid === workerTurn.pid);
    process.kill(workerTurn.worker, "SIGKILL");
    await restart();
    const still = (await api(path)).agent;
    observe(label, "worker-loss:native-lock-survives", still.current_run_id === hold.run_id && still.pid === workerTurn.pid && still.running, true);
    await writeFile(join(workspace, "release-Hold for worker loss"), "");
    await settled("Result for Scheduled after worker loss");
    observe(label, "worker-loss:scheduled-delivery-once", (await launches(workspace)).filter(entry =>
      entry.prompt === "Scheduled after worker loss").length, 1);
    assert((await api(path + "/conversation")).run_summaries.some(item => item.content === "Result for Hold for worker loss"));

    await rename(workspace, workspace + ".unavailable");
    try {
      const unavailable = await enqueue("Workspace restored", { start: true });
      const withheld = await getQueue();
      assert.equal(withheld.processing.message, "Queue workspace is unavailable");
      await api(queuePath + "/process", 409, {
        expected_entry_ids: [unavailable.queue_entry.id], entry_ids: [unavailable.queue_entry.id]
      });
      observe(label, "ineligible:workspace-holds-without-launch", (await api(path)).agent.running, false);
    } finally {
      await rename(workspace + ".unavailable", workspace);
    }
    await settled("Result for Workspace restored");

    // Read a real mixed batch while the agent is active, as in the pinned original.
    const readRun = await api(path + "/messages", 200, { prompt: "Hold for explicit read", start: true });
    const readMessage = await enqueue("User instruction in mixed read");
    const report = { type: "delegated_agent_reports", reports: [
      { agent: { name: "Fixture child" }, summary: "Structured mixed fixture report", extra: { exact: [false, null, "café"] } }
    ] };
    const mixedReport = hook("enqueue_delegated_reply", "Read fixture reply", "mixed-report", report);
    const readIds = [readMessage.queue_entry.id, mixedReport.queue_entry.id];
    const older = await context.newPage();
    older.setDefaultTimeout(9000);
    older.on("pageerror", error => errors.push(error.message));
    const natural = await readingPosition(page);
    await Promise.all([page.reload(), older.goto(url)]);
    for (const reader of [page, older]) {
      await reader.locator("#task-messages").getByText("Hold for explicit read", { exact: true }).waitFor();
      await until("Conversation opens at the end", async () => (await readingPosition(reader)).distance <= 1, 9000);
    }
    const olderAtEnd = await readingPosition(older);
    await older.locator(".task-conversation-scroll").evaluate(pane => {
      pane.scrollTop = pane.scrollHeight - pane.clientHeight - 191;
    });
    const catchUp = older.locator("[data-catch-up]");
    await older.getByRole("button", { name: "Go to recent", exact: true }).waitFor();
    const before = { end: await readingPosition(page), older: await readingPosition(older) };
    assert(before.end.distance <= 1 && before.older.distance > 80);

    // Hold the readers' updates until the host has replayed the Read receipt.
    const fragment = origin + "/ui/fragments" + path;
    const updates = Promise.withResolvers();
    const holdUpdate = async route => {
      await updates.promise;
      await route.fallback();
    };
    await Promise.all([page.route(fragment, holdUpdate), older.route(fragment, holdUpdate)]);
    let readBatch, afterRestart;
    try {
      readBatch = await api(queuePath + "/read", 200, {});
      assert.equal(readBatch.consumed_count, 2);
      assert.deepEqual(readBatch.entries.map(entry => entry.id), readIds);
      assert.deepEqual(readBatch.entries[1].structured_payload, report);
      assert.equal(readBatch.delegated_reply_count, 1);
      await restart();
      const replay = await api(queuePath + "/read", 200, {});
      observe(label, "mixed-read:stable-id-after-restart", replay.read_id === readBatch.read_id && replay.idempotent, true);
      assert.deepEqual(replay.entries.map(entry => entry.id), readIds);
      assert.equal(replay.entries[0].run_id, readRun.run_id);
      afterRestart = { end: await readingPosition(page), older: await readingPosition(older) };
      assert(afterRestart.end.distance <= 1 && afterRestart.older.distance > 80);
      assert.equal(afterRestart.older.firstBlock, before.older.firstBlock);
      assert(Math.abs(afterRestart.older.offset - before.older.offset) <= 1);
      assert.equal(await mixedReadBlock(page).count(), 0);
      assert.equal(await mixedReadBlock(older).count(), 0);
    } finally {
      updates.resolve();
    }
    await assertMixedRead(page, readIds);
    assert.equal(await page.locator("[data-catch-up]").isVisible(), false);
    await older.getByRole("button", { name: /^Load (?:\d+ new messages?|conversation update)$/ }).waitFor();
    assert.equal(await mixedReadBlock(older).count(), 0);
    const pending = await readingPosition(older);
    assert.equal(pending.firstBlock, before.older.firstBlock);
    assert(Math.abs(pending.offset - before.older.offset) <= 1);
    observe(label, "mixed-read:older-history-keeps-report-pending", pending.distance > 80, true);
    const pendingLabel = await catchUp.textContent();
    await catchUp.click();
    await assertMixedRead(older, readIds);
    const caughtUp = await readingPosition(older);
    assert(caughtUp.distance <= 1);
    assert.equal(await catchUp.isVisible(), false);
    if (capture) await writeFile(join(capture, `${label}-mixed-reading.json`),
      JSON.stringify({ natural, olderAtEnd, before, afterRestart, pending, pendingLabel, caughtUp }, null, 2));
    await older.close();
    await page.unroute(fragment, holdUpdate);
    const completionPath = path + "/queue-work/" + readBatch.batch.batch_id + "/complete";
    const declined = { entry_id: readMessage.queue_entry.id, outcome: "declined_with_reason", reason: "Fixture declined" };
    const explicit = await api(completionPath, 200, { dispositions: [declined] });
    assert.deepEqual(explicit.unresolved_entry_ids, [mixedReport.queue_entry.id]);
    assert.equal((await api(completionPath, 200, { dispositions: [declined] })).idempotent, true);
    await writeFile(join(workspace, "release-Hold for explicit read"), "");
    await settled("Result for Hold for explicit read");
    observe(label, "mixed-read:held-native-turn-once", (await launches(workspace))
      .filter(entry => entry.prompt === "Hold for explicit read").length, 1);
    const mixedTranscript = (await api(path + "/conversation")).conversation.filter(block => block.metadata?.read_id === readBatch.read_id);
    assert.equal(mixedTranscript.length, 1);
    observe(label, "mixed-read:per-entry-outcomes", Object.values(mixedTranscript[0].metadata.queue_work_dispositions)
      .map(item => item.outcome).join(","), "declined_with_reason,incorporated");
    const reportReplay = hook("enqueue_delegated_reply", "Read fixture reply", "mixed-report", report);
    assert.equal(reportReplay.queue_entry.id, mixedReport.queue_entry.id);

    // A failed mixed native batch retains every unresolved entry and restarts the same session.
    await api(path + "/messages", 200, { prompt: "Hold for protected batch", start: true });
    const protectedAccepted = hook("enqueue_delegated_reply", "Protected fixture reply", "report-1", report);
    const failedOccurrence = hook("enqueue_scheduled", "Partial fixture", "demo/mixed-retry");
    await writeFile(join(workspace, "release-Hold for protected batch"), "");
    await until("failed mixed batch", async () => (await getQueue()).processing.state === "failed");
    const failedBatch = (await getQueue()).queue_work;
    const protectedEntry = failedBatch.entries.find(entry => entry.id === protectedAccepted.queue_entry.id);
    assert.equal(failedBatch.entries.length, 2);
    const firstOccurrence = hook("enqueue_scheduled", "Partial fixture", "demo/mixed-retry");
    assert.equal(firstOccurrence.run_id, (await api(path)).agent.current_run_id);
    assert.equal(firstOccurrence.queue_entry.id, failedOccurrence.queue_entry.id);
    const runsBeforeRetry = (await api(path)).agent.run_count;
    await api(queuePath + "/" + protectedEntry.id, 409, { prompt: "Changed" }, "PATCH");
    await api(queuePath + "/" + protectedEntry.id, 409, undefined, "DELETE");
    await api(queuePath + "/discard", 409, { reason: "Discard protected" });
    await restart();
    await page.reload();
    await list.waitFor();
    if (!(await list.evaluate(detail => detail.open))) await panel.click();
    const failure = list.getByRole("alert");
    await failure.waitFor();
    assert.equal(await failure.textContent(), "Could not process the queue.");
    assert.equal((await api(path)).agent.summary, "Fixture rejected delivery");
    observe(label, "protected:discard-disabled", await button("Discard").isDisabled(), true);
    assert.equal((await api(path)).agent.run_count, runsBeforeRetry);
    await writeFile(join(workspace, "protected-ready"), "");
    const retryReply = page.waitForResponse(response => response.url() === origin + queuePath + "/retry" &&
      response.request().method() === "POST");
    await button("Retry").click();
    const retryResult = await retryReply;
    assert.equal(retryResult.status(), 200, await retryResult.text());
    const retried = await settled("Result for Partial fixture", 35000).catch(async error => {
      const { agent } = await api(path);
      throw Error(`${error.message}. Agent status ${agent.status}. Queue state ${(await getQueue()).processing.state}.`);
    });
    const replayOccurrence = hook("enqueue_scheduled", "Partial fixture", "demo/mixed-retry");
    observe(label, "schedule:occurrence-keeps-first-run-on-retry", replayOccurrence.run_id === firstOccurrence.run_id &&
      replayOccurrence.queue_entry.run_id === retried.current_run_id && replayOccurrence.run_id !== retried.current_run_id, true);
    const completedProtected = await api(path + "/queue-work/" + protectedEntry.batch_id + "/complete", 200, {
      dispositions: [{ entry_id: protectedEntry.id, outcome: "incorporated" }]
    });
    assert.equal(completedProtected.idempotent, true);
    const nativeReports = (await launches(workspace)).filter(entry => entry.prompt.includes("Structured mixed fixture report"));
    observe(label, "protected:structured-native-payload-once", nativeReports.length, 1);
    assert(nativeReports[0].prompt.includes("Protected fixture reply"));
    const failedBatchBlocks = (await api(path + "/conversation")).conversation.filter(block =>
      block.metadata?.queue_work_batch_id === protectedEntry.batch_id);
    assert.equal(failedBatchBlocks.length, 1);
    observe(label, "partial:queue-settled", (await getQueue()).pending_count, 0);

    // Exercise manual selection, a stale snapshot, cancellation, and delivery failure.
    const idlePath = "/agents/" + other.key + "/prompt-queue";
    const idleMessage = async prompt => (await api("/agents/" + other.key + "/messages", 202, {
      prompt, start: false, client_request_id: randomUUID()
    })).queue_entry;
    const manual = await idleMessage("Manual selection");
    await idleMessage("Cancel me");
    const processIds = { entry_ids: [manual.id], expected_entry_ids: [manual.id] };
    await api(idlePath + "/process", 409, processIds);
    await page.goto(origin + "/ui#agent/" + other.key);
    await panel.click();
    await list.locator("#queue-tools").click();
    await page.getByRole("checkbox", { name: "Select entry 2", exact: true }).check();
    await confirmQueue(button("Delete selected"), "Delete selected", true);
    assert.equal((await api(idlePath)).prompt_queue.pending_count, 2);
    await confirmQueue(button("Delete selected"), "Delete selected");
    await until("selected removed", async () => (await api(idlePath)).prompt_queue.pending_count === 1);
    assert.equal((await api(idlePath)).prompt_queue.entries[0].id, manual.id);
    const read = await api(idlePath + "/read", 200, {});
    const again = await api(idlePath + "/read", 200, {});
    assert.equal(read.read_id, again.read_id);
    assert.equal(again.idempotent, true);
    await rename(codex, codex + ".absent");
    await button("Resume").click();
    await until("configured executable unavailable", async () => (await api(idlePath)).prompt_queue.processing.state === "failed");
    await rename(codex + ".absent", codex);
    await confirmQueue(button("Discard"), "Discard batch");
    await until("failed ordinary batch discarded", async () => (await api(idlePath)).prompt_queue.pending_count === 0);
    assert(!(await launches(workspace)).some(entry => entry.prompt === "Cancel me" || entry.prompt === "Manual selection"));
    const finalDraft = await text.inputValue();
    observe(label, "manual:independent-draft-retained", finalDraft, "draft from another agent");

    const selection = await create("Manual controls", false);
    const selectionPath = "/agents/" + selection.key;
    await api(selectionPath + "/messages", 202, { prompt: "Manual first", start: false });
    await api(selectionPath + "/messages", 202, { prompt: "Manual second", delay: "60", start: false });
    await page.goto(origin + "/ui#agent/" + selection.key);
    await panel.click();
    await list.locator("#queue-tools").click();
    await page.getByRole("checkbox", { name: "Select entry 1", exact: true }).check();
    await button("Resume selected").click();
    await until("only selected work settles", async () => {
      const current = (await api(selectionPath)).agent;
      return current.summary === "Result for Manual first" && current.prompt_queue.pending_count === 1 &&
        current.prompt_queue.processing.state === "stopped";
    });
    await page.getByRole("checkbox", { name: "Select entry 1", exact: true }).check();
    await button("Resume selected").click();
    await until("all selected work settles", async () => (await api(selectionPath + "/prompt-queue")).prompt_queue.pending_count === 0);
    observe(label, "manual:selection-and-all-ordered", (await launches(workspace)).slice(-2).map(entry => entry.prompt).join(","),
      "Manual first,Manual second");

    for (const mode of ["automatic", "explicit", "mixed"]) {
      // A protected batch holds the report while six new prompts wait for selection.
      const blocked = await create("Blocked queue " + mode, true);
      const blockedPath = "/agents/" + blocked.key;
      const blockedQueue = blockedPath + "/prompt-queue";
      const current = async () => (await api(blockedPath)).agent;
      await until("successful seed", async () => (await current()).status === "succeeded");
      const waiting = [];
      for (const prompt of ["Review the changes", "Check the tests", "Update the notes", "Check the build", "Review the PR", "Summarize results"]) {
        const entry = await api(blockedPath + "/messages", 202, { prompt, start: false, delay: 3600 });
        waiting.push(entry.queue_entry.id);
      }
      await page.goto(origin + "/ui#agent/" + blocked.key);
      await panel.click();
      const toolbar = list.locator("[data-queue-selection]");
      const tools = list.locator("#queue-tools");
      const checks = list.locator("[data-queue-select]");
      const resumeSelected = list.locator("#queue-process-selected");
      await tools.click();
      await checks.first().check();
      assert(await resumeSelected.isEnabled());
      const icons = () => toolbar.locator("button:visible svg").evaluateAll(nodes => nodes.map(node => node.dataset.icon));
      const successIcons = await icons();
      if (capture && mode === "automatic") await page.screenshot({ path: join(capture, label + "-success.png") });

      const reportEntry = enqueueHook(blocked, "enqueue_delegated_reply", "Blocked report", "blocked-report", report).queue_entry;
      const held = await until("blocked protected report", async () => {
        const agent = await current();
        return agent.status === "blocked" && agent.prompt_queue;
      });
      assert.equal(held.processing.state, "failed");
      assert.equal(held.can_resume, false);
      assert.equal(held.queue_work.protected, true);
      assert.deepEqual(held.queue_work.unresolved_entry_ids, [reportEntry.id]);
      await page.reload();
      await list.getByText("Could not process the queue.").waitFor();
      const sendBounds = await page.locator("#task-send-prompt").evaluate(send => {
        const box = send.getBoundingClientRect();
        const dock = send.closest("#task-agent-dock").getBoundingClientRect();
        return box.width > 0 && box.height > 0 && box.top >= dock.top && box.left >= 0 &&
          box.right <= innerWidth && box.bottom <= Math.min(dock.bottom, innerHeight);
      });
      assert(sendBounds, "The full Send prompt button must fit below the blocked queue after reload");
      if (capture && mode === "automatic") await page.screenshot({ path: join(capture, label + "-blocked.png") });
      assert.equal(await checks.count(), 6);
      assert(await checks.first().isChecked());
      assert.deepEqual(await icons(), successIcons);
      assert(await resumeSelected.isEnabled());
      assert(await list.locator("#queue-discard").isDisabled());
      const processPath = blockedQueue + "/process";
      const hold = join(workspace, "hold-selection");
      if (mode !== "automatic") await writeFile(hold, "");
      const selected = page.waitForResponse(response => response.url() === origin + processPath &&
        response.request().method() === "POST");
      await resumeSelected.click();
      const reply = await selected;
      assert.equal(reply.status(), 200);
      const payload = reply.request().postDataJSON();
      assert.deepEqual(payload.entry_ids, [waiting[0]]);
      assert.equal(payload.continue_batch, held.queue_work.batch_id);
      assert.deepEqual((await reply.json()).processed_entry_ids, [waiting[0], reportEntry.id]);
      if (mode !== "automatic") {
        // Settle entries before the worker returns success, as an agent can do with queue-work complete.
        await until("selection in progress", async () => (await current()).prompt_queue.queue_work?.state === "in_progress");
        const dispositions = [{ entry_id: waiting[0], outcome: mode === "mixed" ? "needs_input" : "completed" }];
        if (mode === "explicit") dispositions.push({ entry_id: reportEntry.id, outcome: "incorporated" });
        const result = await api(blockedPath + "/queue-work/" + held.queue_work.batch_id + "/complete", 200, { dispositions });
        assert.equal(result.accepted, true);
        assert.deepEqual(result.unresolved_entry_ids, mode === "mixed" ? [reportEntry.id] : []);
        await rm(hold);
      }
      const done = await until("single selected run", async () => {
        const agent = await current();
        return !agent.running && agent.status === "succeeded" && agent;
      });
      assert.deepEqual(done.prompt_queue.entries.map(entry => entry.id), waiting.slice(1));
      assert.equal((await api(processPath, 200, payload)).replayed, true);
      await page.reload();
      await list.getByText("5 queued").waitFor();
      const reason = mode === "mixed" ? "A queue entry needs input" : "The remaining prompts are paused after manual selection.";
      assert.equal(done.prompt_queue.pause_reason, reason);
      assert.equal(done.prompt_queue.processing.state, "stopped");
      await list.getByText(reason, { exact: true }).waitFor();
      assert.doesNotMatch(await list.innerText(), /The last run ended with status blocked/);
      assert.equal(await checks.count(), 5);
      assert.equal(await list.locator("[data-queue-select]:checked").count(), 0);
      assert.equal((await current()).run_count, 3);
      const deliveries = (await launches(workspace)).filter(turn => turn.prompt.includes(waiting[0]));
      assert.equal(deliveries.length, 1);
      assert(!deliveries[0].prompt.includes("Structured mixed fixture report"));
      const reads = (await api(blockedPath + "/conversation")).conversation.filter(block =>
        block.metadata?.queue_work_batch_id === held.queue_work.batch_id);
      assert.equal(reads.length, 1);
      const outcomes = reads[0].metadata.queue_work_dispositions;
      assert.equal(outcomes[reportEntry.id].outcome, "incorporated");
      assert.equal(outcomes[waiting[0]].outcome, mode === "mixed" ? "needs_input" : "completed");
      console.log(label + ": " + mode + " completion left five prompts paused with the correct reason");
      if (capture) await page.screenshot({ path: join(capture, label + "-" + mode + "-remaining.png") });
    }

    const paused = await create("Resume queue", false);
    const pausedPath = "/agents/" + paused.key;
    const queued = await api(pausedPath + "/messages", 202, { prompt: "Wait until due", start: false, delay: 600 });
    await page.goto(origin + "/ui#agent/" + paused.key);
    await panel.click();
    await button("Resume").waitFor();
    await page.reload();
    await list.waitFor();
    if (!(await list.evaluate(detail => detail.open))) await panel.click();
    await button("Resume").waitFor();
    if (capture) await page.screenshot({ path: join(capture, `${label}-queue-paused.png`) });
    const resumePath = pausedPath + "/prompt-queue/resume";
    let releaseResume;
    const gate = new Promise(resolve => { releaseResume = resolve; });
    await page.route(origin + resumePath, async route => {
      const response = await route.fetch();
      await gate;
      await route.fulfill({ response });
    });
    const confirmed = page.waitForResponse(response => response.url() === origin + resumePath &&
      response.request().method() === "POST");
    await button("Resume").click();
    await until("resumed queue keeps its due time", async () =>
      (await api(pausedPath + "/prompt-queue")).prompt_queue.processing.state === "delayed");
    const attemptKey = "tycho-next.queue.attempt:" + paused.key;
    assert(await page.evaluate(key => sessionStorage.getItem(key), attemptKey));
    releaseResume();
    const response = await confirmed;
    assert.equal(response.status(), 200);
    assert.equal((await response.json()).resumed, true);
    await page.waitForFunction(key => sessionStorage.getItem(key) === null, attemptKey);
    await page.reload();
    await page.getByText("Waiting for the scheduled queue time", { exact: true }).first().waitFor();
    assert(await list.locator("#queue-resume").isDisabled());
    if (!(await list.evaluate(detail => detail.open))) await panel.click();
    assert.deepEqual(await list.locator("[data-queue-entry]").evaluateAll(rows => rows.map(row => row.dataset.queueEntry)),
      [queued.queue_entry.id]);
    assert.equal(await page.locator("[data-queue-error]").textContent(), "");
    assert(await button("Retry queue action").isHidden());
    assert(await button("Dismiss queue action").isHidden());
    if (capture) await page.screenshot({ path: join(capture, `${label}-queue-resumed.png`) });

    const cancellation = await create("Cancel controls", false);
    const cancellationPath = "/agents/" + cancellation.key;
    const stageCancellation = prompt => api(cancellationPath + "/messages", 202, { prompt, start: false });
    await stageCancellation("Delete one");
    await stageCancellation("Remove all A");
    await stageCancellation("Remove all B");
    await page.goto(origin + "/ui#agent/" + cancellation.key);
    await panel.click();
    const single = list.locator("li", { hasText: "Delete one" });
    await single.getByText("Edit", { exact: true }).click();
    await single.getByRole("textbox").fill("Unsaved queue edit");
    await single.getByRole("button", { name: "Cancel", exact: true }).click();
    assert.equal((await api(cancellationPath + "/prompt-queue")).prompt_queue.entries[0].prompt, "Delete one");
    await confirmQueue(single.getByRole("button", { name: "Delete", exact: true }), "Delete message");
    await single.waitFor({ state: "detached" });
    await confirmQueue(button("Delete all"), "Delete all", true);
    assert.equal((await api(cancellationPath + "/prompt-queue")).prompt_queue.pending_count, 2);
    holdRemove = true;
    await confirmQueue(button("Delete all"), "Delete all");
    const resumeReply = await until("older remove reply held", () => releaseRemove);
    try {
      await stageCancellation("Accepted after remove");
      await list.locator(".task-queue-prompt").filter({ hasText: "Accepted after remove" }).waitFor();
    } finally {
      resumeReply();
    }
    await until("controls refreshed after old remove reply", () => button("Delete all").isEnabled());
    const remaining = (await api(cancellationPath + "/prompt-queue")).prompt_queue.entries;
    observe(label, "stale-reply:newer-queue-unchanged", remaining.map(entry => entry.prompt).join(","), "Accepted after remove");
    observe(label, "layout:overflow-css-px", await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
    await checkQueueBounds(page, label, origin, token, create, api);
    await checkLayout();
    assert.deepEqual(errors, []);
    console.log(`${label}: drafts, FIFO, delay, lost message and edit response, host and worker loss, scheduled source, protected retry, partial result and manual discard passed`);
  } finally {
    await rm(join(workspace, "hold-selection"), { force: true });
    await context?.close();
    await host?.stop();
    await writeFile(join(workspace, "release-Initial turn"), "");
    for (const turn of ["Hold for worker loss", "Hold for explicit read", "Hold for protected batch"]) {
      await writeFile(join(workspace, "release-" + turn), "");
    }
    await until("fixture cleanup", async () => (await launches(workspace)).every(entry => {
      try { process.kill(entry.pid, 0); return false; }
      catch (error) { if (error.code === "ESRCH") return true; throw error; }
    }));
    await rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  }
}

(async () => {
  assert(command.length > 0, "Pass the shipped host command after --.");
  if (capture) await mkdir(capture, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.TASK_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    headless: true
  });
  try {
    console.log(`Chrome ${browser.version()}`);
    if (boundsOnly) {
      await run(browser, "queue-bounds-320", { viewport: { width: 320, height: 844 }, isMobile: true, hasTouch: true });
      console.log("Queue bounds and editor focus passed at 320 CSS px.");
    } else {
      await run(browser, "desktop", { viewport: { width: process.env.TASK_QUEUE_LAYOUT ? 652 : 1440, height: 900 } });
      await run(browser, "phone-viewport", { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    }
  } finally {
    if (capture) {
      await writeFile(join(capture, "verification-plan.json"), JSON.stringify(plan, null, 2));
      await writeFile(join(capture, "observations.json"), JSON.stringify(observations, null, 2));
    }
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
