"use strict";

const { writeCatalog, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { createHash, randomUUID } = require("node:crypto");
const { EventEmitter, once } = require("node:events");
const { mkdir, mkdtemp, readFile, realpath, rename, rm, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { execFileSync, spawn } = require("node:child_process");
const { createInterface } = require("node:readline");
const { join } = require("node:path");

const invocation = process.argv.slice(2).filter(arg => arg !== "--");
const [file, ...args] = invocation.length ? invocation : [process.execPath, "--help"];
const pricedModel = "gpt-6.2-sol";
const fixturePrompt = "Seed the real worker transcript.";
const windows = process.platform === "win32";
const harness = windows ? "fixture-codex" : "codex";
const worker = `#!/usr/bin/env ruby
require "json"
require "time"
require "net/http"
$stdout.sync = true
prompt = STDIN.read.force_encoding("UTF-8")
purpose = prompt.lines.first.to_s.strip
session = "synthetic-conversation-thread"
resume = prompt.include?("Resume this fixture")
abort "wrong invocation" unless ARGV[0] == "exec" && (ARGV[1] == "resume") == resume
abort "wrong workspace" unless File.basename(Dir.pwd) == "atlas"
abort "wrong resume session" if resume && ARGV[-3] != session
File.open("launches.jsonl", "a") { |out| out.puts(JSON.generate({ "pid" => Process.pid, "resume" => resume, "session" => ARGV[-3] })) }
handoff = prompt.include?("Continue from a fresh context.")
abort "synthetic replacement launch failure" if handoff && prompt.include?("Context result for startup-failure")
if handoff && prompt.include?("Context result for interrupt")
  bridge = JSON.parse(File.read("context-bridge.json"))
  source = prompt[/from managed agent ([a-z0-9-]+)[.]/, 1]
  uri = URI(bridge.fetch("origin") + "/agents/" + source + "/messages")
  request = Net::HTTP::Post.new(uri)
  request["Authorization"] = "Bearer " + bridge.fetch("token")
  request["Content-Type"] = "application/json"
  request.body = JSON.generate("prompt" => "Queued during replacement", "delay" => 3600, "start" => false)
  response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }
  abort "fixture could not queue work against the source" unless response.code == "202"
end
def emit(text, id, type = "agent_message")
  item = { "type" => type, "id" => id }
  if type == "agent_message"
    item["text"] = text
  else
    item["command"] = "printf synthetic"
    item["aggregated_output"] = text
  end
  puts JSON.generate("type" => "item.completed", "item" => item)
end

def wait_for(path)
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 45
  until File.exist?(path)
    abort "fixture release timeout" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    sleep 0.025
  end
end

if handoff && prompt.include?("Context result for success")
  session = "synthetic-handoff-thread"
  wait_for("release-handoff-start")
end
File.binwrite("handoff-input", prompt) if handoff
puts JSON.generate("type" => "thread.started", "thread_id" => session)

if handoff || purpose.start_with?("Context exercise ")
  if handoff
    wait_for("release-interrupt") if prompt.include?("Context result for interrupt")
    wait_for("release-handoff-summary") if session == "synthetic-handoff-thread"
    summary = "Fresh handoff completed"
  else
    kind = purpose.split.last
    summary = "Context result for #{kind}"
    if kind == "unmeasured"
      puts JSON.generate("type" => "session_compact")
    else
      puts JSON.generate("type" => "token_count", "info" => { "context_tokens" => 955, "context_window" => 1000 })
    end
    puts JSON.generate("type" => "circuit_breaker_recovery", "content" => "Recovery notice", "metadata" => {
      "delay_seconds" => 30, "instruction" => "Continue after synthetic circuit breaker recovery." })
    wait_for("release-pressure") if kind == "active"
  end
  puts JSON.generate("type" => "turn.completed")
elsif purpose == "Show unpriced usage" || purpose == "Show measured zero cost"
  usage = { "type" => "turn.completed", "usage" => { "input_tokens" => 8, "output_tokens" => 0 } }
  if purpose == "Show measured zero cost"
    usage["model"] = "gpt-6.2-sol"
    usage["usage"] = { "input_tokens" => 0, "cached_input_tokens" => 0, "output_tokens" => 0 }
  end
  puts JSON.generate(usage)
  summary = purpose
elsif resume
  wait_for("emit-resume") if File.exist?("hold-resume-output")
  emit("Resumed native output", "resumed")
  wait_for("release-resume")
  puts JSON.generate("type" => "turn.completed", "usage" => { "input_tokens" => 10, "output_tokens" => 0 })
  summary = "Saved resumed result"
else
  180.times do |index|
    # The live tail starts inside this group and moves one event on reconnect.
    grouped_end = File.exist?("grouped-output") ? 179 : 139
    type = (130..grouped_end).cover?(index) ? "command_execution" : "agent_message"
    emit("Tail message #{index}. Readable **history**.", "message-#{index}", type)
  end
  if File.exist?("grouped-output")
    3.times { |index| emit("Seed grouped output #{index}", "seed-group-#{index}", "command_execution") }
  else
    puts JSON.generate("type" => "validation_retry", "content" => "Malformed response from the fixture", "metadata" => {
      "will_retry" => true, "next_correction_attempt" => 1, "correction_limit" => 2,
      "errors" => [{ "path" => "$.summary", "code" => "missing_field" }] })
    emit("x" * 5700 + " END OF FULL TOOL OUTPUT", "tool", "command_execution")
    puts JSON.generate("type" => "rate_limit_event", "rate_limit_info" => {
      "status" => "allowed_warning", "message" => "Synthetic provider event", "resetsAt" => "2026-12-10T09:00:00Z" })
  end
  wait_for("next-output")
  count = [File.read("next-output").to_i, 1].max
  grouped = File.exist?("grouped-output")
  group_break = File.exist?("group-break")
  count.times do |index|
    # With 101 new events, this message begins the newest 50-block page.
    if group_break && index == 51
      emit("Message between tool groups", "latest-#{index}")
    else
      emit(index == count - 1 ? "Latest live output" : "Live output #{index}", "latest-#{index}", grouped ? "command_execution" : "agent_message")
    end
  end
  wait_for("release-first")
  summary = "Saved first result"
  puts JSON.generate("type" => "item.completed", "item" => { "type" => "collab_tool_call", "tool" => "spawn_agent",
    "status" => "completed", "receiver_thread_ids" => ["synthetic-reviewer-thread"] })
  puts JSON.generate("type" => "turn.completed", "model" => "gpt-6.2-sol", "usage" => {
    "input_tokens" => 1200, "cached_input_tokens" => 200, "output_tokens" => 25 })
end
result = {
  "status" => "success", "summary" => summary,
  "summary_sections" => [{ "type" => "text", "url" => nil, "attachment" => nil, "text" => "## #{summary}\\n\\n| Result | Source |\\n| --- | --- |\\n| Ready | [Fixture reference](https://example.test/report) |\\n\\n~~~text\\nexact code\\n~~~" }] }
if summary == "Saved first result"
  filename = "saved-history.md"
  File.binwrite(filename, "Saved History fixture bytes.\\n")
  result["attachments"] = [{ "type" => "file", "title" => filename, "path" => File.expand_path(filename),
    "mime_type" => "text/markdown", "url" => nil, "description" => nil }]
end
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
`;

async function launch(state, home, fake, executable = file, commandArgs = args) {
  const child = spawn(executable, commandArgs, { stdio: ["ignore", "pipe", "inherit"], env: {
    PATH: process.env.PATH, HOME: home, TMPDIR: home,
    ...(windows ? { SystemRoot: process.env.SystemRoot, USERPROFILE: home, TEMP: home, TMP: home } : {}),
    TYCHO_STATE_DIR: state, TYCHO_CODEX: fake, TYCHO_PORT: "0",
  } });
  const exited = once(child, "exit");
  const lines = createInterface({ input: child.stdout });
  try {
    const origin = await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error("Host startup timeout")), 10000);
      child.once("exit", code => { clearTimeout(timer); reject(new Error(`Host exited with ${code}`)); });
      lines.on("line", line => {
        const origin = line.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0];
        if (origin) { clearTimeout(timer); resolve(origin); }
      });
    });
    return { origin, close: async () => { child.kill(); await exited; } };
  } catch (error) {
    child.kill();
    throw error;
  } finally {
    lines.close();
    child.stdout.resume();
  }
}

async function assertSummaryCost(summary, runId, expected) {
  const selection = summary.locator(`[data-selected-run=${JSON.stringify(runId)}]`);
  await selection.waitFor();
  const estimate = summary.locator("dl.task-metrics > div").filter({ hasText: "Est. total cost" }).locator("dd");
  await estimate.waitFor();
  const actual = await estimate.innerText();
  assert.equal(actual, expected, `Rendered cost for run ${runId}: ${actual}`);
  assert.equal(await estimate.locator("abbr").count(), expected.startsWith("~") ? 1 : 0);
  return actual;
}

async function seedSavedCosts(api, workspace) {
  await Promise.all(["next-output", "release-first", "release-resume"].map(name => writeFile(join(workspace, name), "")));
  async function settled(key, priorId = null) {
    const deadline = Date.now() + 10000;
    while (Date.now() < deadline) {
      const { agent } = await api(`/agents/${key}`);
      if (agent.current_run_id !== priorId && agent.finished_at && !agent.running) {
        assert.equal(agent.status, "succeeded", agent.summary);
        return agent;
      }
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    throw new Error("Timed out waiting for the saved fixture run");
  }
  const create = async model => {
    const { agent } = await api("/agents", { project_key: "atlas", agent: harness, start: true, model, prompt: fixturePrompt });
    return settled(agent.key);
  };
  const unpriced = await create("fixture-model");
  const priced = await create(pricedModel);
  await api(`/agents/${priced.key}/messages`, { prompt: "Resume this fixture.", start: true, client_request_id: randomUUID() });
  const resumed = await settled(priced.key, priced.current_run_id);
  assert.equal(resumed.session_id, priced.session_id);
  return [[unpriced, "Saved first result", "Unavailable", true], [priced, "Saved first result", "~$0.0023", true],
    [resumed, "Saved resumed result", "$0.0023+", false]];
}

async function readSavedCosts(context, origin, token, rows, host) {
  const page = await context.newPage();
  try {
    await page.goto(`${origin}/ui#agent/${rows[0][0].key}`);
    await page.getByLabel("Remote token").fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await page.getByText("Tail message 179.", { exact: false }).waitFor();
    for (const [agent, title, expected, native] of rows) {
      const path = `/agents/${agent.key}`;
      const response = await context.request.get(origin + path + "/conversation", { headers: { Authorization: "Bearer " + token } });
      assert(response.ok());
      const { run_summaries: summaries } = await response.json();
      const metadata = summaries.find(block => block.metadata.run_id === agent.current_run_id).metadata;
      assert.equal(metadata.native_subagents_detected, native);
      assert.equal(metadata.cost_snapshot.amount_usd ?? null, expected === "Unavailable" ? null : 0.00227);
      await page.goto(`${origin}/ui#agent/${agent.key}/summary/${agent.current_run_id}`);
      await page.getByRole("heading", { name: title, exact: true }).waitFor();
      const actual = await assertSummaryCost(page.getByRole("region", { name: "Summary" }), agent.current_run_id, expected);
      console.log(JSON.stringify({ host, run_id: agent.current_run_id, model: agent.model, amount: actual, native_subagents: native }));
    }
  } finally {
    await page.close();
  }
}

function historySelection(link) {
  return link.evaluate(node => {
    const pane = node.closest(".task-conversation-scroll");
    const card = node.closest("li");
    return {
      focused: document.activeElement === node && node.matches(":focus-visible"),
      text: getSelection().toString().trim(),
      top: pane.scrollTop,
      offset: card.getBoundingClientRect().top - pane.getBoundingClientRect().top,
    };
  });
}

async function focusSavedSummary(page, link, width) {
  const prompt = page.getByRole("form", { name: "Send an instruction" }).getByRole("textbox", { name: "Prompt" });
  await prompt.focus();
  for (let step = 0; step < 60; step++) {
    await page.keyboard.press("Shift+Tab");
    if (await link.evaluate(node => node === document.activeElement)) break;
  }
  const bounds = await link.evaluate(node => {
    const rect = node.getBoundingClientRect();
    const pane = node.closest(".task-conversation-scroll");
    const panel = pane.closest("[data-panel-scroll]");
    const clip = { top: 0, left: 0, bottom: innerHeight, right: innerWidth };
    for (const element of [pane, panel].filter(Boolean)) {
      const bounds = element.getBoundingClientRect();
      const top = bounds.top + element.clientTop;
      const left = bounds.left + element.clientLeft;
      clip.top = Math.max(clip.top, top);
      clip.left = Math.max(clip.left, left);
      clip.bottom = Math.min(clip.bottom, top + element.clientHeight);
      clip.right = Math.min(clip.right, left + element.clientWidth);
    }
    const style = getComputedStyle(node);
    const extent = Math.max(0, parseFloat(style.outlineOffset) + parseFloat(style.outlineWidth));
    const x = rect.x + rect.width / 2;
    const y = rect.y + rect.height / 2;
    const hit = (x, y) => node.contains(document.elementFromPoint(x, y));
    return {
      focused: node === document.activeElement && node.matches(":focus-visible"),
      outline: { style: style.outlineStyle, width: style.outlineWidth, offset: style.outlineOffset },
      rect: rect.toJSON(), clip,
      clearance: [rect.top - clip.top, clip.right - rect.right, clip.bottom - rect.bottom, rect.left - clip.left]
        .map(gap => gap - extent),
      hits: [hit(x, y), hit(x, rect.top + 0.5), hit(rect.right - 0.5, y),
        hit(x, rect.bottom - 0.5), hit(rect.left + 0.5, y)],
    };
  });
  console.log(JSON.stringify({ event: "history.keyboard-summary", width, ...bounds }));
  assert(bounds.focused, "Shift+Tab from Prompt reaches the saved Summary link with visible focus");
  assert.equal(bounds.outline.style, "solid");
  assert(parseFloat(bounds.outline.width) > 0);
  assert(bounds.clearance.every(gap => gap >= 0), "all four sides of the focused Summary outline fit in the pane");
  assert(bounds.hits.every(Boolean), "the focused Summary link receives center and edge hits");
}

async function checkFocusedReading(link) {
  const { before, afterScroll, afterResize } = await link.evaluate(async node => {
    const pane = node.closest(".task-conversation-scroll");
    const list = node.closest("#task-messages");
    const card = node.closest("li");
    const catchUp = pane.parentElement.querySelector("[data-catch-up]");
    const focus = document.activeElement;
    const scrollTop = pane.scrollTop;
    const padding = list.style.paddingBottom;
    const selection = getSelection();
    const read = () => ({
      focused: document.activeElement === node,
      text: selection.toString().trim(),
      top: pane.scrollTop,
      offset: card.getBoundingClientRect().top - pane.getBoundingClientRect().top,
      visible: !catchUp.hidden,
    });
    const onScroll = () => pane.dispatchEvent(new Event("scroll"));
    try {
      pane.scrollTop = pane.scrollHeight / 2;
      onScroll();
      const buttonHeight = catchUp.getBoundingClientRect().height;
      node.focus({ preventScroll: true });
      const range = document.createRange();
      range.selectNodeContents(card.querySelector(".task-message-content"));
      selection.removeAllRanges();
      selection.addRange(range);
      pane.scrollTop = pane.scrollHeight - pane.clientHeight - Math.floor(buttonHeight / 2);
      const before = read();
      onScroll();
      const afterScroll = read();
      await new Promise(resolve => {
        const resize = new ResizeObserver(() => {
          resize.disconnect();
          resolve();
        });
        resize.observe(list);
        list.style.paddingBottom = `calc(${getComputedStyle(list).paddingBottom} + 1px)`;
      });
      return { before, afterScroll, afterResize: read() };
    } finally {
      list.style.paddingBottom = padding;
      selection.removeAllRanges();
      focus.focus({ preventScroll: true });
      pane.scrollTop = scrollTop;
      onScroll();
    }
  });
  assert.equal(before.visible, true, "the operator starts with Go to recent visible");
  assert.equal(before.focused, true);
  assert.equal(before.text, "Saved first result");
  assert.deepEqual({ afterScroll, afterResize }, { afterScroll: { ...before, visible: false }, afterResize: { ...before, visible: false } },
    "focused reading near the end keeps the scroll position and selection when the recent button hides");
  console.log(JSON.stringify({ event: "history.focused-reading", before, afterScroll, afterResize }));
}

async function savedHistory(context, origin, headers, path, runId, summary) {
  const history = await context.request.get(origin + path + "/conversation", { headers });
  assert(history.ok());
  const run = (await history.json()).run_summaries.find(block => block.metadata.run_id === runId);
  assert.equal(run.content, "Saved first result");
  const file = run.metadata.attachments.find(item => item.title === "saved-history.md");
  const row = summary.locator("#task-result").getByRole("link", { name: file.title, exact: true });
  const download = await context.request.get(origin + file.blob_path, { headers });
  assert(download.ok());
  const bytes = await download.body();
  assert.equal(bytes.toString(), "Saved History fixture bytes.\n");
  const reference = summary.getByRole("link", { name: "Fixture reference", exact: true });
  return {
    run, filename: file.title, fileLink: await row.getAttribute("href"), reference: await reference.getAttribute("href"),
    sourceHash: createHash("sha256").update(bytes).digest("hex"),
  };
}

async function run(browser, width, contextOnly = false) {
  const root = await realpath(await mkdtemp(join(tmpdir(), "tnext-conversation-history-")));
  const state = join(root, "state");
  const home = join(root, "home");
  const workspace = join(root, "atlas");
  const fake = join(root, "codex-fixture");
  let server;
  let context;
  try {
    for (const folder of [state, home, workspace]) await mkdir(folder, { mode: 0o700 });
    const grouped = process.env.TYCHO_HISTORY_GROUPED === "1";
    if (grouped) await writeFile(join(workspace, "grouped-output"), "");
    const groupBreak = process.env.TYCHO_HISTORY_GROUP_BREAK === "1";
    if (groupBreak) await writeFile(join(workspace, "group-break"), "");
    const token = randomUUID();
    await writeFile(join(state, "remote-token"), token + "\n", { mode: 0o600 });
    writeCatalog(join(state, "catalog.json"), JSON.stringify({ projects: [{ key: "atlas", name: "Atlas", path: workspace }] }));
    await writeFile(fake, worker, { mode: 0o700 });
    if (windows) {
      // Windows cannot launch the worker by its shebang.
      const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
      writeSetting(join(state, "harnesses.json"), JSON.stringify({
        custom_harnesses: [{ key: harness, adapter: "codex", execution_command: [ruby, fake] }],
      }));
    }
    server = await launch(state, home, fake);
    const origin = server.origin;
    if (!browser) return await probeContextAPI(origin, workspace, token);
    context = await browser.newContext({ viewport: { width, height: width === 320 ? 740 : width === 390 ? 844 : 900 },
      deviceScaleFactor: 1, isMobile: width === 390, hasTouch: width === 390, reducedMotion: "reduce", colorScheme: "dark",
      serviceWorkers: "block" });
    context.setDefaultTimeout(15000);
    await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin });
    const headers = { Authorization: "Bearer " + token };
    const api = async (path, data) => {
      const request = await context.request.fetch(server.origin + path, { headers, method: data ? "POST" : "GET", data });
      assert(request.ok(), `${request.status()} ${path}`);
      return request.json();
    };
    if (process.env.TYCHO_HISTORY_CASE === "prices") {
      await context.route("**/*", route => new URL(route.request().url()).origin === server.origin ? route.continue() : route.abort());
      const rows = await seedSavedCosts(api, workspace);
      await readSavedCosts(context, origin, token, rows, "seed host");
      const comparisonBinary = process.env.TYCHO_HISTORY_COMPARE_BINARY;
      if (comparisonBinary) {
        await server.close();
        server = await launch(state, home, fake, comparisonBinary, []);
        await readSavedCosts(context, server.origin, token, rows, "comparison binary");
      }
      return;
    }
    if (contextOnly) {
      const result = await probeContext(context, origin, workspace, token, api);
      await server.close();
      server = await launch(state, home, fake);
      await verifyContextRestart(api, result);
      return;
    }
    const { agent } = await api("/agents", { name: "Archived History Check", project_key: "atlas", agent: harness, model: pricedModel, reasoning_effort: "high", start: true, prompt: fixturePrompt });
    const path = `/agents/${agent.key}`;
    // Wait until the seed is complete before opening the initial tail window.
    const seedDeadline = Date.now() + 15000;
    while ((await api(path + "/conversation")).conversation_block_count < 185) {
      assert(Date.now() < seedDeadline, "seed history reached the host");
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const live = new EventEmitter();
    const nextStream = () => once(live, "connected", { signal: AbortSignal.timeout(15000) });
    await page.routeWebSocket("**/live", socket => {
      const upstream = socket.connectToServer();
      let ready = false;
      upstream.onMessage(data => {
        if (!ready && String(data).includes('action="tycho_state"')) {
          ready = true;
          live.emit("connected", socket);
        }
        socket.send(data);
      });
    });
    const olderRequests = [];
    page.on("request", request => {
      const url = new URL(request.url());
      if (url.searchParams.has("before")) olderRequests.push(url.searchParams.get("before"));
    });
    await context.route("**/*", route => route.request().url().startsWith(origin + "/") ? route.continue() : route.abort());
    await page.goto(`${origin}/ui#agent/${agent.key}`);
    await page.getByLabel("Remote token").fill(token);
    const [[stream]] = await Promise.all([
      nextStream(), page.getByRole("button", { name: "Save", exact: true }).click(),
    ]);
    const pane = page.locator(".task-conversation-scroll");
    const messages = page.locator("#task-messages");
    await pane.getByText("Tail message 179.", { exact: false }).waitFor({ state: grouped ? "attached" : "visible" });
    assert((await messages.locator(":scope > li").count()) <= 50);
    if (!grouped) {
      const tabIcon = await page.locator('#task-conversation-link svg path').getAttribute('d');
      const cardIcon = await messages.locator('[data-message-role="assistant"] .task-message-role svg path').first().getAttribute('d');
      assert.equal(cardIcon, tabIcon, "assistant cards use the Conversation icon");
    }
    assert.equal(olderRequests.length, 0);
    await page.waitForFunction(() => {
      const pane = document.querySelector(".task-conversation-scroll");
      return pane.scrollHeight - pane.scrollTop - pane.clientHeight <= 1;
    }).catch(async error => {
      console.error("initial conversation position", await pane.evaluate(node => ({
        top: node.scrollTop, height: node.scrollHeight, viewport: node.clientHeight,
        follow: document.querySelector("[data-catch-up]").textContent,
      })), errors);
      throw error;
    });
    if (!grouped) {
      const button = page.locator("[data-catch-up]");
      for (const distance of [81, 80, 81]) {
        await pane.evaluate((node, distance) => { node.scrollTop = node.scrollHeight - node.clientHeight - distance; }, distance);
        await button.waitFor({ state: distance > 80 ? "visible" : "hidden" });
        assert.equal(await pane.evaluate(node => node.scrollHeight - node.clientHeight - node.scrollTop), distance,
          "button visibility preserves the distance from the end");
      }
      const bounds = await button.boundingBox();
      if (width <= 640) assert(bounds.height >= 44, "the phone button has a 44 px touch target");
      const port = await pane.boundingBox();
      assert(Math.abs(bounds.x + bounds.width / 2 - port.x - port.width / 2) <= 1, "button centers on the Conversation");
      await button.press("Enter");
      assert.equal(await pane.evaluate(node => node.scrollHeight - node.clientHeight - node.scrollTop), 0);
      assert(await pane.evaluate(node => node === document.activeElement));
    }
    const anchor = await messages.locator(":scope > li").first().getAttribute("data-block");
    const anchorItem = messages.locator(`:scope > [data-block="${anchor}"]`);
    const originalGroup = await anchorItem.elementHandle();
    assert.equal(await anchorItem.locator(".task-message-group > li").count(), grouped ? 50 : 7);
    if (grouped) await anchorItem.locator(".task-event-group > summary").click();
    const older = page.getByRole("button", { name: "Load older messages" });
    const noOlder = process.env.TYCHO_HISTORY_NO_OLDER === "1";
    let delta;
    if (!noOlder) {
      const oldWindow = Number(await messages.getAttribute("data-first"));
      await page.evaluate(() => { document.querySelector(".task-conversation-scroll").scrollTop = 0; });
      await page.waitForFunction(first => Number(document.querySelector("#task-messages").dataset.first) === first - 50, oldWindow);
      delta = await anchorItem.evaluate(node => node.getBoundingClientRect().top - node.closest(".task-conversation-scroll").getBoundingClientRect().top);
      assert(delta >= 0 && delta <= 70, `old first card stays on screen after prepend, ${delta}px`);
      assert.equal(olderRequests.length, 1);
      const count = await messages.locator(":scope > li").count();
      await older.focus();
      await older.press("Enter");
      await page.waitForFunction(expected => document.querySelector("#task-messages").children.length === expected, count + 50);
      const sequence = await messages.locator(":scope > li").evaluateAll(nodes => nodes.map(node => [Number(node.dataset.block), Number(node.dataset.blockEnd)]));
      assert(sequence.every((item, index) => !index || sequence[index - 1][1] === item[0]), "all loaded pages join without gaps or duplicates");
      assert.deepEqual(olderRequests, [String(oldWindow), String(oldWindow - 50)]);
      console.log(`${width}px paging and scroll anchor passed (${delta}px from pane top after prepend)`);
    }

    const recent = page.getByRole("button", { name: "Go to recent" });
    if (!noOlder) await recent.click();
    else if (grouped) await pane.evaluate(node => { node.scrollTop = node.scrollHeight; });
    assert(await pane.evaluate(node => node.scrollHeight - node.clientHeight - node.scrollTop <= 1));
    await pane.evaluate(node => { node.scrollTop = Math.round(node.scrollHeight / 3); });
    await recent.waitFor();
    const scrollTop = await pane.evaluate(node => node.scrollTop);
    const firstLoaded = Number(await messages.getAttribute("data-first"));
    const loadedEnd = Number(await messages.getAttribute("data-end"));
    await context.setOffline(true);
    await stream.close();
    const newCount = Number(process.env.TYCHO_HISTORY_NEW_COUNT || 1);
    // The worker reads the count as soon as the trigger file appears.
    const stagedOutput = join(workspace, "next-output.pending");
    await writeFile(stagedOutput, String(newCount));
    await rename(stagedOutput, join(workspace, "next-output"));
    const deadline = Date.now() + 10000;
    while (true) {
      const response = await fetch(origin + path + "/conversation", { headers });
      assert(response.ok);
      const payload = await response.json();
      if (JSON.stringify(payload.conversation).includes("Latest live output")) {
        assert.equal(payload.conversation_block_count - loadedEnd, newCount, "the worker emitted the requested number of messages");
        break;
      }
      assert(Date.now() < deadline, "new output reached the host while the browser was offline");
      await new Promise(resolve => setTimeout(resolve, 50));
    }
    await Promise.all([nextStream(), context.setOffline(false)]);
    const loadNew = page.getByRole("button", { name: `Load ${newCount} new message${newCount === 1 ? "" : "s"}` });
    await loadNew.waitFor({ timeout: 30000 });
    assert.equal(await pane.evaluate(node => node.scrollTop), scrollTop);
    assert.equal(await pane.getByText("Latest live output").count(), 0);
    await pane.evaluate(node => { node.scrollTop = node.scrollHeight; });
    assert(await loadNew.isVisible(), "pending output keeps priority at the bottom");
    const loadedPane = await pane.boundingBox();
    const pendingButton = await loadNew.boundingBox();
    assert(loadedPane.y + loadedPane.height <= pendingButton.y + 1, "pending control clears the full message viewport");
    if (newCount === 51) {
      const beforeFailure = await messages.innerHTML();
      await page.route("**/*?before=**", async route => {
        await route.fulfill({ status: 503, body: "History temporarily unavailable" });
      }, { times: 1 });
      await loadNew.press("Enter");
      await page.locator("[data-conversation-feedback]").getByText(/unavailable|error|failed/i).waitFor();
      assert.equal(await messages.innerHTML(), beforeFailure, "a failed catch-up keeps the loaded list");
      assert.equal(await loadNew.isEnabled(), true, "catch-up can be retried");
    }
    await loadNew.press("Enter");
    await pane.getByText("Latest live output").waitFor({ state: grouped ? "attached" : "visible" });
    const blocks = await messages.evaluate(list => Array.from(list.querySelectorAll("li[data-block]"))
      .filter(item => !item.querySelector(".task-message-group")).map(item => Number(item.dataset.block)));
    const first = Number(await messages.getAttribute("data-first"));
    const end = Number(await messages.getAttribute("data-end"));
    assert.equal(first, firstLoaded, "catch-up preserves the loaded history without manual paging");
    const storedBlocks = (await api(path + "/conversation?limit=2000")).conversation;
    const visibleIndexes = storedBlocks.slice(first, end).flatMap((block, index) =>
      block.kind === "agent_usage" ? [] : [first + index]);
    assert.deepEqual(blocks, visibleIndexes, "catch-up and older pages keep visible events in order exactly once");
    const groups = messages.locator(".task-event-group");
    if (grouped) {
      const sizes = await groups.evaluateAll(nodes => nodes.map(node => node.querySelector(".task-message-group").childElementCount));
      assert.deepEqual(sizes, groupBreak ? [101, 49] : [50 + newCount], "only a message between tool events starts a new group");
      assert.equal(await anchorItem.locator("details.task-event-group").getAttribute("open"), "", "the continued group stays expanded");
      if (groupBreak) {
        const separator = messages.locator(":scope > li").nth(1);
        await separator.getByText("Message between tool groups", { exact: true }).waitFor();
        assert.equal(Number(await separator.getAttribute("data-block")), loadedEnd + 51);
      }
    }
    if (newCount === 1) {
      if (!grouped) {
        assert(await originalGroup.evaluate(group => group.isConnected), "the unchanged group stays mounted");
        assert.match(await anchorItem.locator(".task-event-group > summary").textContent(), /Tool activity.*7 events/s);
      }
      assert.equal(await pane.evaluate(node => document.activeElement === node), true);
    }
    assert(await pane.evaluate(node => node.scrollHeight - node.clientHeight - node.scrollTop <= 1),
      "catch-up goes to the newest message, as Tycho does");
    assert.equal(await recent.isHidden(), true, "Go to recent is hidden at the newest message");
    await pane.evaluate(node => { node.scrollTop = Math.round(node.scrollHeight / 3); });
    await recent.waitFor();
    assert(await pane.evaluate(node => node.scrollHeight - node.clientHeight - node.scrollTop > 80),
      "Go to recent is shown when reading older messages after catch-up");
    await recent.click();
    console.log(`${width}px reconnect and explicit catch-up passed (${newCount} new, ${blocks.length} visible blocks)`);
    if (noOlder) {
      await page.getByLabel("Conversation actions", { exact: true }).first().click();
      const refreshed = page.waitForResponse(response => response.url().includes("/ui/fragments" + path) && response.ok());
      await page.getByRole("menuitem", { name: "Refresh conversation" }).click();
      await refreshed;
      await page.waitForTimeout(250);
      assert.equal(await page.locator("[data-catch-up]").isHidden(), true, "an unchanged refresh does not offer catch-up");
      if (grouped) {
        assert.equal(await groups.count(), groupBreak ? 2 : 1, "refresh preserves the group boundaries");
        assert.equal(await anchorItem.locator("details.task-event-group").getAttribute("open"), "", "refresh keeps the group expanded");
      }
      await older.click();
      await page.waitForFunction(first => Number(document.querySelector("#task-messages").dataset.first) < first, firstLoaded);
      assert.equal(await page.locator("[data-conversation-feedback]").textContent(), "");
      console.log(`${width}px unchanged refresh and older page passed`);
      return;
    }

    if (newCount > 1) return;

    if (process.env.TYCHO_HISTORY_CASE === "stop") {
      const stop = page.getByRole("button", { name: "Stop", exact: true });
      const [response] = await Promise.all([page.waitForResponse(origin + path + "/stop"), stop.click()]);
      assert(response.ok());
      assert.equal(response.request().postDataJSON().run_id, agent.current_run_id);
      const { agent: accepted } = await response.json();
      assert(accepted.stopping || accepted.status === "stopped");
      await page.locator("[data-agent-result][data-status=stopped]").waitFor();
      await stop.waitFor({ state: "hidden" });
      const { agent: final } = await api(path);
      assert.deepEqual([final.current_run_id, final.status, final.running, final.stopping, final.stoppable, final.pid],
        [agent.current_run_id, "stopped", false, false, false, null]);
      assert.equal(final.summary, "Run stopped.");
      assert.deepEqual(errors, []);
      console.log(`${width}px stopped the reconnected run and confirmed its final state`);
      return;
    }

    await pane.locator(".task-event-group > summary").filter({ hasText: /Tool activity.*1 event/s }).press("Enter");
    const tool = pane.locator(".task-message-group .task-message").filter({ has: page.locator("[data-copy-block]") });
    assert.equal(await tool.getByText("END OF FULL TOOL OUTPUT").count(), 0);
    await tool.getByRole("button", { name: /Show full/ }).press("Enter");
    await tool.getByText(/END OF FULL TOOL OUTPUT/).waitFor();
    await pane.getByText("Structured output failed · Retrying 1 of 2", { exact: true }).press("Enter");
    await pane.getByText("Required field is missing", { exact: false }).waitFor();
    await tool.getByLabel("Message actions").press("Enter");
    await tool.getByRole("button", { name: "Copy text" }).press("Enter");
    await page.locator("#action-announcement").filter({ hasText: "Copied to clipboard" }).waitFor();
    assert.match(await page.evaluate(() => navigator.clipboard.readText()), /END OF FULL TOOL OUTPUT$/);
    assert.equal(await tool.getByLabel("Message actions").evaluate(node => node === document.activeElement), true);

    console.log(`${width}px expanded content and clipboard passed`);
    const header = page.getByLabel("Conversation actions", { exact: true }).first();
    await header.press("ArrowDown");
    assert.equal(await page.getByRole("menuitem", { name: "Refresh conversation" }).evaluate(node => node === document.activeElement), true);
    await page.getByRole("menuitem", { name: "Conversation settings" }).press("Enter");
    const settings = page.getByRole("region", { name: "Conversation settings" });
    await settings.getByText(`${pricedModel} / high`, { exact: true }).waitFor();
    await settings.getByText("synthetic-conversation-thread", { exact: false }).waitFor();
    await settings.getByText(agent.current_run_id, { exact: true }).waitFor();
    const startedAt = await settings.locator("time").getAttribute("datetime");
    assert.equal(Number.isNaN(Date.parse(startedAt)), false);
    await settings.getByRole("button", { name: "Copy Session ID", exact: true }).press("Enter");
    await page.locator("#action-announcement").filter({ hasText: "Copied to clipboard" }).waitFor();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), "synthetic-conversation-thread");
    await settings.getByRole("button", { name: "Close", exact: true }).click();
    await page.locator("#task-copy-session").press("Enter");
    await page.locator("#action-announcement").filter({ hasText: "Session ID copied" }).waitFor();
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), agent.key);

    await pane.evaluate(node => { node.scrollTop = node.scrollHeight; });
    await page.evaluate(() => document.activeElement.blur());
    await writeFile(join(workspace, "release-first"), "");
    const pending = page.getByRole("button", { name: /Load .*new message/ });
    const link = pane.getByRole("link", { name: "Open full summary" }).first();
    await Promise.race([link.waitFor(), pending.waitFor()]);
    if (await pending.isVisible()) await pending.click();
    await link.waitFor();
    const firstSavedBlock = await messages.getAttribute("data-first");
    await focusSavedSummary(page, link, width);
    await page.keyboard.press("Enter");
    await page.waitForURL(`**/summary/${agent.current_run_id}`);
    await page.getByRole("heading", { name: "Saved first result" }).waitFor();
    const summary = page.getByRole("region", { name: "Summary" });
    assert.equal(await summary.locator("[data-selected-run]").getAttribute("data-selected-run"), agent.current_run_id);
    assert.equal(await summary.getByRole("link", { name: "Fixture reference" }).getAttribute("href"), "https://example.test/report");
    assert.equal(await summary.locator("table tbody td").first().textContent(), "Ready");
    assert.equal((await summary.locator("pre code").textContent()).trim(), "exact code");
    await assertSummaryCost(summary, agent.current_run_id, "~$0.0023");
    const savedBefore = await savedHistory(context, origin, headers, path, agent.current_run_id, summary);

    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await link.waitFor();
    assert.equal(await messages.getAttribute("data-first"), firstSavedBlock, "the prior Conversation window survives opening its Summary");
    const usageBlocks = (await api(path + "/conversation?limit=2000")).conversation;
    const usageIndex = usageBlocks.findIndex(block => block.kind === "agent_usage" && block.metadata.run_id === agent.current_run_id);
    assert(usageIndex >= Number(firstSavedBlock));
    assert.equal(await messages.locator(`[data-block="${usageIndex}"]`).count(), 0);
    const metrics = await api("/metrics?agent=" + agent.key);
    assert.equal(metrics.runs.find(run => run.run_id === agent.current_run_id).tokens.input_tokens, 1200);
    const retained = await link.elementHandle();
    const sourceHash = new URL(page.url()).hash;
    assert.equal(sourceHash, `#agent/${agent.key}`);
    await checkFocusedReading(link);
    await writeFile(join(workspace, "hold-resume-output"), "");
    const composer = page.getByRole("form", { name: "Send an instruction" });
    await composer.getByRole("textbox", { name: "Prompt" }).fill("Resume this fixture.");
    await composer.getByRole("button", { name: "Send prompt" }).click();
    await page.locator("[data-agent-result][data-running=true]").waitFor();
    await page.keyboard.press("Tab");
    await link.focus();
    await link.evaluate(node => {
      const range = document.createRange();
      range.selectNodeContents(node.closest("li").querySelector(".task-message-content"));
      getSelection().removeAllRanges();
      getSelection().addRange(range);
    });
    const reading = await historySelection(link);
    assert.equal(reading.focused, true);
    assert.equal(reading.text, "Saved first result");
    assert(reading.top > 0, "the Conversation has scrolled to the prior Summary");
    const pendingBefore = await pending.isVisible() ? await pending.textContent() : "";
    const resumedResponse = page.waitForResponse(async response =>
      new URL(response.url()).pathname === "/ui/fragments" + path && response.ok() &&
        (await response.text().catch(() => "")).includes("Resumed native output"));
    await writeFile(join(workspace, "emit-resume"), "");
    await resumedResponse;
    await page.waitForFunction(before => {
      const control = document.querySelector("[data-catch-up]");
      return !control.hidden && control.textContent !== before && control.textContent !== "Go to recent";
    }, pendingBefore);
    assert.equal(new URL(page.url()).hash, sourceHash);
    assert.deepEqual(await historySelection(link), reading,
      "the live update preserves focus, selected text and scroll in the open Conversation");
    const resumed = pane.getByText("Resumed native output", { exact: true });
    assert.equal(await resumed.count(), 0, "live output waits while the operator is reading");
    await pending.press("Enter");
    await resumed.waitFor();
    const linkState = await retained.evaluate(node => {
      const href = node.getAttribute("href");
      const sameLink = Array.from(document.querySelectorAll("#task-messages a")).find(link => link.getAttribute("href") === href);
      return { connected: node.isConnected, sameNode: sameLink === node, savedLinkStillPresent: Boolean(sameLink) };
    });
    if (!linkState.sameNode) console.log("Saved Summary link during resume", JSON.stringify(linkState));
    assert.deepEqual((await readFile(join(workspace, "launches.jsonl"), "utf8")).trim().split("\n").map(line => {
      const child = JSON.parse(line);
      assert(child.pid > 0);
      return child.resume ? child.session : child.resume;
    }), [false, "synthetic-conversation-thread"]);
    await writeFile(join(workspace, "release-resume"), "");
    const latest = pane.getByRole("link", { name: "Open full summary" }).last();
    const resumedSummary = pane.getByRole("link", { name: "Open full summary" }).nth(1);
    await Promise.race([resumedSummary.waitFor(), pending.waitFor()]);
    if (await pending.isVisible()) await pending.press("Enter");
    await resumedSummary.waitFor();
    assert.equal(await pane.locator("[data-usage-run]").count(), 0);
    await latest.click();
    await page.getByRole("heading", { name: "Saved resumed result" }).waitFor();
    const resumedRun = new URL(page.url()).hash.split("/").pop();
    assert.notEqual(resumedRun, agent.current_run_id);
    await assertSummaryCost(summary, resumedRun, "$0.0023+");
    const old = summary.getByRole("link", { name: "Previous summary" });
    await old.press("Enter");
    await page.waitForURL(`**/summary/${agent.current_run_id}`);
    await assertSummaryCost(summary, agent.current_run_id, "~$0.0023");
    await page.reload();
    await page.getByRole("heading", { name: "Saved first result" }).waitFor();
    await assertSummaryCost(summary, agent.current_run_id, "~$0.0023");
    assert.deepEqual(await savedHistory(context, origin, headers, path, agent.current_run_id, summary), savedBefore);
    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await page.reload();
    await resumedSummary.waitFor();
    const reloadedFirst = Number(await messages.getAttribute("data-first"));
    await older.click();
    await page.waitForFunction(before => Number(document.querySelector("#task-messages").dataset.first) < before, reloadedFirst);
    assert.equal(await pane.locator("[data-usage-run]").count(), 0);
    assert.equal(await pane.getByRole("link", { name: "Open full summary" }).count(), 2);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
    assert.deepEqual(errors, []);
    assert.deepEqual(linkState, { connected: true, sameNode: true, savedLinkStillPresent: true },
      "The original Summary link node should remain mounted during resume");
    console.log(`${width}px initial windows <=50, older requests ${olderRequests.slice(0, 2).join("/")}, anchor ${delta}px, no scroll drift, focus and text selection retained, saved link and source bytes retained, native resume confirmed, cost historical and current`);
  } finally {
    await context?.close();
    await server?.close();
    await rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 80 });
  }
}

async function probeContextAPI(origin, workspace, token) {
  await writeFile(join(workspace, "context-bridge.json"), JSON.stringify({ origin, token }), { mode: 0o600 });
  const api = async (path, body, code = 200) => {
    const response = await fetch(origin + path, { method: body ? "POST" : "GET", body: body && JSON.stringify(body),
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" } });
    assert.equal(response.status, code, path);
    return response.json();
  };
  async function until(path, check) {
    const deadline = Date.now() + 12000;
    let agent;
    while (Date.now() < deadline) {
      ({ agent } = await api(path));
      if (check(agent)) return agent;
      await new Promise(resolve => setTimeout(resolve, 60));
    }
    throw Error(`Timed out checking disposable agent state (${agent?.status}: ${agent?.summary})`);
  }
  const seeded = (await api("/agents", { project_key: "atlas", agent: harness, start: true, model: pricedModel, prompt: fixturePrompt }, 201)).agent;
  const seededPath = `/agents/${seeded.key}`;
  const resources = await api("/resources");
  assert(resources.agents.some(agent => agent.key === seeded.key && agent.project_key === "atlas"));
  assert.equal((await api(seededPath + "/focus")).focus.revision, 0);
  await until(seededPath, agent => agent.running && agent.session_id === "synthetic-conversation-thread");
  const base = `/ui/fragments${seededPath}`;
  const html = async (fragment, code = 200) => {
    const response = await fetch(origin + fragment, { headers: { Authorization: "Bearer " + token } });
    assert.equal(response.status, code);
    return response.text();
  };
  let window;
  const deadline = Date.now() + 12000;
  while (Date.now() < deadline) {
    const content = await html(base);
    const match = /data-first="(\d+)" data-end="(\d+)" data-first-version="([a-f0-9]+)"/.exec(content);
    if (match && Number(match[2]) === 185) { window = match; break; }
    await new Promise(resolve => setTimeout(resolve, 60));
  }
  assert(window, "expected a window over 185 logical blocks from a real worker");
  assert.deepEqual(window.slice(1, 3), ["135", "185"]);
  assert.match(await html(base + `?before=135&version=${window[3]}`), /data-first="85" data-end="135"/);
  await html(base + "?before=135&version=stale", 409);
  const full = await api(seededPath + "/conversation/blocks/183");
  assert.match(full.block.content, /END OF FULL TOOL OUTPUT$/);
  assert.match(full.content_html, /END OF FULL TOOL OUTPUT<\/pre>/);
  await api(seededPath + "/conversation/blocks/183?version=stale", undefined, 409);
  await writeFile(join(workspace, "next-output"), "");
  await writeFile(join(workspace, "release-first"), "");
  await until(seededPath, agent => agent.status === "succeeded");
  const selected = await html(base + "?summary=" + seeded.current_run_id);
  assert(selected.includes("Saved first result") && selected.includes("~$0.0023"));
  const stored = await api(seededPath + "/conversation");
  assert(stored.conversation.some(block => block.kind === "agent_usage" && block.metadata.run_id === seeded.current_run_id));
  assert.equal(stored.run_summaries[0].metadata.native_subagents_detected, true);
  await api(seededPath + "/messages", { prompt: "Resume this fixture.", start: true, client_request_id: randomUUID() });
  await until(seededPath, agent => agent.running && agent.current_run_id !== seeded.current_run_id && agent.pid);
  await writeFile(join(workspace, "release-resume"), "");
  const resumed = await until(seededPath, agent => agent.status === "succeeded" && agent.current_run_id !== seeded.current_run_id);
  const launches = (await readFile(join(workspace, "launches.jsonl"), "utf8")).trim().split("\n").map(JSON.parse);
  assert.deepEqual(launches.map(child => child.resume), [false, true]);
  assert.equal(launches[1].session, "synthetic-conversation-thread");
  assert(launches[1].pid > 0 && launches[1].pid !== launches[0].pid);
  const resumedSummary = await html(base + "?summary=" + resumed.current_run_id);
  assert(resumedSummary.includes("Saved resumed result") && resumedSummary.includes("$0.0023+"));
  assert((await html(base + "?summary=" + seeded.current_run_id)).includes("~$0.0023"));
  for (const [prompt, estimate] of [["Show unpriced usage", "Unavailable"], ["Show measured zero cost", "$0.0000"]]) {
    const model = prompt === "Show measured zero cost" ? pricedModel : "fixture-model";
    const { agent } = await api("/agents", { project_key: "atlas", agent: harness, start: true, model, prompt }, 201);
    const current = `/agents/${agent.key}`;
    await until(current, record => record.status === "succeeded");
    const report = await html(`/ui/fragments${current}?summary=${agent.current_run_id}`);
    assert(report.includes(`<dt>Est. total cost</dt><dd>${estimate}</dd>`));
  }
  console.log("HTTP history: 50 of 185 records, older 85–134, stale reads rejected, full tool text, native resume, historical and partial estimates, unavailable price and measured zero");

  const open = async kind => (await api("/agents", { project_key: "atlas", agent: harness, start: true, prompt: "Context exercise " + kind }, 201)).agent;
  const source = await open("interrupt");
  const path = `/agents/${source.key}`;
  const settled = await until(path, agent => agent.status === "succeeded");
  assert.equal(settled.context_pressure.utilization, 0.955);
  await api(path + "/context-pressure/acknowledge", { signal_id: "foreign" }, 409);
  const ack = await api(path + "/context-pressure/acknowledge", { signal_id: settled.context_pressure.signal_id });
  assert.equal(ack.agent.context_pressure.acknowledged, true);
  const body = { archive_source: true, context_handoff: true, start: true, client_request_id: randomUUID() };
  const replacement = (await api(path + "/clone", body, 201)).agent;
  const target = `/agents/${replacement.key}`;
  const recovery = await until(target, agent => Boolean(agent.context_replacement_recovery));
  assert.equal(recovery.running, true);
  assert.equal(recovery.context_replacement_recovery.source_agent_key, source.key);
  await api(target + "/context-replacement-recovery/clear", {}, 409);
  const stopped = (await api(target + "/context-replacement-recovery/retry", {})).agent;
  assert.deepEqual([stopped.status, stopped.context_replacement_recovery], ["stopped", undefined]);
  assert.equal((await api(path + "/clone", body, 201)).agent.key, stopped.key);
  const retained = (await api(path)).agent;
  assert.equal(retained.archived, false);
  assert.equal(retained.prompt_queue.pending_count, 1);
  assert.equal((await api(path + "/conversation")).run_summaries[0].metadata.summary_id, source.current_run_id);
  const failedSource = await open("startup-failure");
  const failedPath = `/agents/${failedSource.key}`;
  await until(failedPath, agent => agent.status === "succeeded");
  const failed = (await api(failedPath + "/clone", { ...body, client_request_id: randomUUID() }, 201)).agent;
  const failedTarget = `/agents/${failed.key}`;
  await until(failedTarget, agent => agent.context_replacement_recovery && agent.status === "failed");
  const cleared = await api(failedTarget + "/context-replacement-recovery/clear", {});
  assert.equal(cleared.agent.context_replacement_recovery, undefined);
  assert.equal((await api(failedPath)).agent.archived, false);
  assert((await api(failedTarget + "/conversation")).conversation.some(block => block.kind === "context_replacement_notice"));
  console.log("HTTP context: 95.5%, stale acknowledgement rejected, source kept queued work, retry stopped candidate, clone receipt replayed, clear after launch failure preserved the notice");
}

async function probeContext(context, origin, workspace, token, api) {
  await writeFile(join(workspace, "context-bridge.json"), JSON.stringify({ origin, token }), { mode: 0o600 });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  await context.route("**/*", route => route.request().url().startsWith(origin + "/") ? route.continue() : route.abort());
  let signedIn = false;
  async function open(kind) {
    const { agent } = await api("/agents", { name: "Context " + kind, project_key: "atlas", agent: harness, start: true, prompt: "Context exercise " + kind });
    await page.goto(`${origin}/ui#agent/${agent.key}`);
    if (!signedIn) {
      await page.getByLabel("Remote token").fill(token);
      await page.getByRole("button", { name: "Save", exact: true }).click();
      signedIn = true;
    }
    await page.locator(`[data-agent-result][data-run-id="${agent.current_run_id}"]`).waitFor();
    return agent;
  }
  const warning = page.getByRole("alert", { name: "Context pressure" });
  const menu = warning.getByLabel("More context pressure actions");
  const recovery = page.getByRole("alert", { name: "Context replacement recovery" });
  const saved = page.getByRole("link", { name: "Open full summary" });
  const openMore = async () => {
    await menu.press("Enter");
    await action("Start with Handoff").waitFor();
  };
  const action = name => warning.getByRole("button", { name, exact: true });
  async function assertWarningBounds() {
    await action("Dismiss compaction warning").focus();
    const overlap = await warning.evaluate(panel => {
      const dismiss = panel.querySelector("[data-context-action=dismiss]");
      const edge = dismiss.getBoundingClientRect();
      const style = getComputedStyle(dismiss);
      const gap = parseFloat(style.outlineWidth) + parseFloat(style.outlineOffset);
      const walker = document.createTreeWalker(panel.querySelector(".task-context-copy"), NodeFilter.SHOW_TEXT);
      const clipped = [];
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        for (const match of node.textContent.matchAll(/\S/gu)) {
          const range = document.createRange();
          range.setStart(node, match.index);
          range.setEnd(node, match.index + match[0].length);
          for (const bounds of range.getClientRects()) {
            if (bounds.right > edge.left - gap && bounds.left < edge.right + gap &&
                bounds.bottom > edge.top - gap && bounds.top < edge.bottom + gap) clipped.push(match[0]);
          }
        }
      }
      return clipped;
    });
    assert.deepEqual(overlap, [], "Dismiss and its focus outline leave the full warning text visible");
  }

  const active = await open("active");
  await warning.getByText("The harness reported 95.5% active-context usage.").waitFor();
  await assertWarningBounds();
  await openMore();
  assert.equal(await action("Archive").isDisabled(), true);
  await action("Keep Going").press("Enter");
  await warning.waitFor({ state: "hidden" });
  assert.equal((await api(`/agents/${active.key}`)).agent.context_pressure.acknowledged, true);
  await writeFile(join(workspace, "release-pressure"), "");
  await saved.waitFor();
  await page.reload();
  await saved.waitFor();
  const group = page.locator(".task-event-group").filter({ hasText: "Context exercise active" });
  const originalPrompt = group.locator('[data-message-role="user"]').getByText("Context exercise active", { exact: true });
  await originalPrompt.waitFor({ state: "attached" });
  assert.equal(await originalPrompt.isVisible(), false);
  const systemContext = group.locator(":scope > summary");
  await systemContext.press("Enter");
  await originalPrompt.waitFor();
  await systemContext.press("Space");
  await originalPrompt.waitFor({ state: "hidden" });
  assert.equal(await page.getByText("Tycho managed-agent context", { exact: false }).count(), 0);
  assert.equal(await page.getByText("Project:", { exact: false }).filter({ visible: true }).count(), 0);
  assert.equal(await warning.count(), 0);
  await page.getByText(/Recovered from circuit breaker/).press("Enter");
  await page.getByText("Continue after synthetic circuit breaker recovery.").waitFor();

  const dismissed = await open("unmeasured");
  await warning.getByText("The harness compacted this session", { exact: true }).waitFor();
  await warning.getByText("No context percentage is available for this event.", { exact: true }).waitFor();
  await assertWarningBounds();
  await action("Dismiss compaction warning").press("Enter");
  await warning.waitFor({ state: "hidden" });
  assert.equal((await api(`/agents/${dismissed.key}`)).agent.context_pressure.dismissed, true);

  const archive = await open("archive");
  await saved.waitFor();
  await openMore();
  let archiveRequests = 0;
  page.on("request", request => {
    if (request.method() === "DELETE" && request.url().endsWith("/agents/" + archive.key)) archiveRequests++;
  });
  const confirmation = page.getByRole("dialog", { name: "Archive this agent?" });
  const cancel = confirmation.getByRole("button", { name: "Cancel" });
  for (const reload of [false, true]) {
    if (reload) {
      await page.reload();
      await openMore();
    }
    await action("Archive").click();
    await cancel.click();
    await confirmation.waitFor({ state: "hidden" });
    assert(await action("Archive").isVisible());
    assert(await action("Archive").evaluate(button => button === document.activeElement));
    assert.equal(archiveRequests, 0);
  }
  await action("Archive").click();
  await cancel.waitFor({ timeout: 3000 });
  assert(await cancel.evaluate(button => button === document.activeElement));
  await page.keyboard.press("Escape");
  await confirmation.waitFor({ state: "hidden" });
  assert(await action("Archive").evaluate(button => button === document.activeElement));
  assert.equal(archiveRequests, 0);
  assert.equal((await api(`/agents/${archive.key}`)).agent.archived, false);
  await action("Archive").click();
  await confirmation.getByRole("button", { name: "Archive agent" }).click();
  await page.getByText("Archived session.").waitFor();
  assert.equal(archiveRequests, 1);
  assert.equal((await api(`/agents/${archive.key}`)).agent.archived, true);
  await saved.press("Enter");
  await page.getByRole("heading", { name: "Summary", exact: true }).waitFor();
  await page.waitForURL(`**/summary/${archive.current_run_id}`);
  await page.getByText("Unavailable", { exact: true }).waitFor();

  const fresh = await open("fresh");
  await saved.waitFor();
  await api(`/agents/${fresh.key}/messages`, { prompt: "Keep this work", delay: 3600, start: false });
  await page.reload();
  await warning.getByText("The source agent keeps its work and schedule.").waitFor();
  await action("Start New").press("Enter");
  await page.waitForURL(url => /^#agent\//.test(url.hash) && !url.hash.includes(fresh.key));
  const freshKey = new URL(page.url()).hash.split("/")[1];
  const newAgent = (await api(`/agents/${freshKey}`)).agent;
  assert.deepEqual([newAgent.status, newAgent.run_count, newAgent.session_id], ["idle", 0, null]);
  const kept = (await api(`/agents/${fresh.key}`)).agent;
  assert.equal(kept.archived, false);
  assert.equal(kept.prompt_queue.entries[0].prompt, "Keep this work");

  const successful = await open("success");
  await saved.waitFor();
  await openMore();
  const sourcePath = `/agents/${successful.key}`;
  const cloneResponse = page.waitForResponse(response =>
    response.url() === origin + sourcePath + "/clone" && response.request().method() === "POST");
  await action("Start with Handoff").press("Enter");
  const response = await cloneResponse;
  assert.equal(response.status(), 201);
  const { agent: replacement, archived } = await response.json();
  assert.equal(archived, false);
  assert.equal(replacement.context_replacement_pending, true);
  assert.equal((await api(sourcePath)).agent.archived, false);
  await writeFile(join(workspace, "release-handoff-start"), "");

  // Check the public source record before the fixture can save the replacement Summary.
  const deadline = Date.now() + 12000;
  let source;
  do {
    ({ agent: source } = await api(sourcePath));
    if (source.archived) break;
    await new Promise(resolve => setTimeout(resolve, 60));
  } while (Date.now() < deadline);
  assert.equal(source.archived, true, "the source archives after native startup while the replacement is still running");
  const { agent: running } = await api(`/agents/${replacement.key}`);
  assert.deepEqual([running.running, running.session_id, running.context_replacement_pending], [true, "synthetic-handoff-thread", false]);
  assert.match(await readFile(join(workspace, "handoff-input"), "utf8"), /Previous summary:\nContext result for success/);
  await writeFile(join(workspace, "release-handoff-summary"), "");
  await page.waitForURL(url => url.hash === `#agent/${replacement.key}`);
  const summaryHash = `#agent/${replacement.key}/summary/${replacement.current_run_id}`;
  await saved.and(page.locator(`a[href="${summaryHash}"]`)).press("Enter");
  await page.waitForURL(url => url.hash === summaryHash);
  await page.getByRole("heading", { name: "Fresh handoff completed", exact: true }).waitFor();

  await page.setViewportSize({ width: 320, height: 740 });
  const interrupted = await open("interrupt");
  await saved.waitFor();
  await assertWarningBounds();
  await openMore();
  const menuBounds = await warning.evaluate(panel => {
    const { left, right } = panel.getBoundingClientRect();
    const actions = [...panel.querySelectorAll(".task-context-menu button")];
    return actions.map(button => {
      const bounds = button.getBoundingClientRect();
      const hit = document.elementFromPoint(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
      return bounds.left >= left && bounds.right <= right && button.contains(hit);
    });
  });
  assert.deepEqual(menuBounds, [true, true], "both 320px menu actions fit and receive pointer input");
  await action("Start with Handoff").focus();
  await page.keyboard.press("Escape");
  assert(await menu.evaluate(control => !control.parentElement.open && control === document.activeElement));
  await openMore();
  await warning.locator("strong").click();
  assert(await menu.evaluate(control => !control.parentElement.open));
  await openMore();
  await action("Start with Handoff").press("Enter");
  await recovery.waitFor();
  const interruptedKey = new URL(page.url()).hash.split("/")[1];
  const rejectedInstruction = "Do not continue this replacement.";
  for (const viewport of [{ width: 1440, height: 900 }, { width: 390, height: 844 }]) {
    await page.setViewportSize(viewport);
    await page.reload();
    await recovery.waitFor();
    const visibleText = await page.locator("body").innerText();
    assert(!visibleText.includes(rejectedInstruction),
      "the closed recovery details must hide the generated instruction");
    await page.getByText("Recovery details", { exact: true }).click();
    await page.getByText(rejectedInstruction, { exact: false }).filter({ visible: true }).waitFor();
    await page.getByText("Recovery details", { exact: true }).click();
  }
  const interruptedSource = (await api(`/agents/${interrupted.key}`)).agent;
  assert.equal(interruptedSource.archived, false);
  assert.equal(interruptedSource.prompt_queue.pending_count, 1);
  await page.waitForFunction(async key => {
    const response = await fetch("/agents/" + key);
    return response.ok && (await response.json()).agent.status === "stopped";
  }, interruptedKey);
  await recovery.getByRole("button", { name: "Retry recovery" }).press("Enter");
  await recovery.waitFor({ state: "hidden" });
  const stopped = (await api(`/agents/${interruptedKey}`)).agent;
  assert.deepEqual([stopped.status, stopped.running, stopped.context_replacement_recovery], ["stopped", false, undefined]);
  const stoppedHistory = await api(`/agents/${interruptedKey}/conversation`);
  assert(!stoppedHistory.conversation.some(block => block.kind === "turn_completed"));
  await page.getByRole("link", { name: "Open source conversation" }).last().click();
  await page.waitForURL(url => url.hash === `#agent/${interrupted.key}`);
  await saved.waitFor();
  const missing = await context.request.get(origin + "/ui/fragments/agents/missing", { headers: { Authorization: "Bearer " + token } });
  assert.equal(missing.status(), 404);
  assert.deepEqual(errors, []);
  console.log("Context 390px and 320px: warning text and menu bounds, handoff, interruption, and retry passed");
  return { successful, replacement, interrupted, interruptedKey };
}

async function verifyContextRestart(api, { successful, replacement, interrupted, interruptedKey }) {
  const agents = [
    [successful, "Context result for success", true, 0],
    [replacement, "Fresh handoff completed", false, 0],
    [interrupted, "Context result for interrupt", false, 1],
  ];
  for (const [prior, summary, archived, pending] of agents) {
    const path = `/agents/${prior.key}`;
    const { agent } = await api(path);
    assert.deepEqual([agent.archived, agent.current_run_id, agent.prompt_queue.pending_count], [archived, prior.current_run_id, pending]);
    const { run_summaries: runs } = await api(path + "/conversation");
    assert.equal(runs.find(run => run.metadata.run_id === prior.current_run_id)?.content, summary);
  }
  const path = `/agents/${interruptedKey}`;
  const { agent } = await api(path);
  assert.deepEqual([agent.status, agent.context_replacement_recovery], ["stopped", undefined]);
  const { conversation } = await api(path + "/conversation");
  assert(conversation.some(block => block.kind === "context_replacement_notice"));
  console.log("After host restart: both handoff Summaries and the archived source retained their run IDs, the interrupted source kept its queued prompt and Summary, and the stopped candidate kept its notice");
}

(async () => {
  assert(invocation.length, "Usage: node test/browser/conversation_history_browser.cjs -- /absolute/host [args]");
  if (process.env.TYCHO_HISTORY_CASE === "api") return run(null, 0);
  const { chromium } = require(process.env.TASK_PLAYWRIGHT || "playwright");
  const launchBrowser = () => chromium.launch({ headless: true, executablePath: process.env.TASK_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  let browser = await launchBrowser();
  try {
    console.log(`Chrome ${browser.version()}`);
    if (process.env.TYCHO_HISTORY_CASE === "prices") return await run(browser, 390);
    if (process.env.TYCHO_HISTORY_CASE !== "context") {
      const widths = process.env.TYCHO_HISTORY_WIDTH ? [Number(process.env.TYCHO_HISTORY_WIDTH)] : [390, 900, 1440];
      for (const width of widths) {
        await run(browser, width);
        await browser.close();
        browser = await launchBrowser();
      }
    }
    if (!["history", "stop"].includes(process.env.TYCHO_HISTORY_CASE)) {
      await run(browser, 390, true);
    }
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
