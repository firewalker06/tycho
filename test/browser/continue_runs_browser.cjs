"use strict";

const { writeAgent, writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const { mkdir, mkdtemp, readFile, rename, rm, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { spawn } = require("node:child_process");
const { createInterface } = require("node:readline");
const { join } = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.TASK_PLAYWRIGHT || process.env.ENTRY_PLAYWRIGHT || "playwright");

const command = process.argv.slice(2).filter(arg => arg !== "--");
const capture = process.env.TASK_SCREENSHOTS;
const plan = [];
const observations = {};
const prompts = [
  "Start with the saved instruction.",
  "Continue with the second instruction.\nKeep the same Codex session.",
  "Hold this run until it is stopped.",
  "Hold this run and ignore TERM.",
];
const extraPrompts = ["Send this as the first instruction.", "Start through the HTTP route."];
const legacyFollowUp = "Continue the agent saved by the first-run host.";
const session = "53d09ab1-ffd2-48ec-9d0c-57011ca549e1";
const codexSource = `#!/usr/bin/env ruby
require "json"
$stdout.sync = true
prompt = STDIN.read.force_encoding(Encoding::UTF_8).split(/\\n\\n(?:Project:|Tycho managed-agent context|For this first prompt only, |Return agent_title_suggestion only if )/, 2).first
prompts = JSON.parse(${JSON.stringify(JSON.stringify([...prompts, ...extraPrompts, legacyFollowUp]))})
index = prompts.index(prompt)
abort "Unexpected prompt" unless index && ARGV.first == "exec" && ARGV.last(2) == ["--", "-"]
abort "Wrong workspace" unless Dir.pwd.end_with?("/atlas")
session = "${session}"
resume = ARGV[1] == "resume"
abort "Wrong native session or invocation" unless resume == ((1..3).cover?(index) || index == 6) && (!resume || ARGV[-3] == session)
trap("TERM") do
  File.write("term-#{index}", Process.pid.to_s)
  exit(143) unless index == 3
end
File.open("launches.jsonl", "a") do |log|
  log.puts JSON.generate("prompt" => prompt, "pid" => Process.pid, "resume" => resume,
                        "session" => resume ? ARGV[-3] : nil, "output" => ARGV.fetch(ARGV.index("-o") + 1))
end
puts JSON.generate("type" => "thread.started", "thread_id" => session)
puts JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => "Fixture working #{index + 1}." })
deadline = Time.now + 20
until File.exist?("release-#{index}")
  abort "Fixture release timed out" if Time.now >= deadline
  sleep 0.025
end
abort "Stopped run must never write a result" if (2..3).cover?(index)
result = "Result #{index + 1} — " + File.read("proof").chomp
proof_url = "https://example.com/run/#{index + 1}"
file = { "type" => "file", "title" => "Saved file #{index + 1}", "path" => "/fixture/run-#{index + 1}.md",
         "url" => nil, "description" => nil, "mime_type" => nil }
sections = [
  { "type" => "text", "text" => result, "url" => nil, "attachment" => nil },
  { "type" => "link", "text" => "Saved link #{index + 1}", "url" => proof_url, "attachment" => nil },
  { "type" => "attachment", "text" => nil, "url" => nil, "attachment" => file },
  { "type" => "text", "text" => "End of run #{index + 1}.", "url" => nil, "attachment" => nil },
]
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(
  "status" => "success", "summary" => result, "summary_sections" => sections, "attachments" => [file],
  "inquiry" => nil, "agent_title_suggestion" => nil
))
puts JSON.generate("type" => "turn.completed")
`;

function observe(label, metric, actual, expected) {
  const check = `${label}:${metric}`;
  plan.push({ check, samples: 1, op: "eq", expect: expected });
  observations[check] = [actual];
  assert.equal(actual, expected, check);
}

function alive(pid) {
  try { process.kill(pid, 0); return true; }
  catch (error) { if (error.code === "ESRCH") return false; throw error; }
}

async function until(label, read) {
  const due = Date.now() + 8000;
  while (Date.now() < due) {
    const result = await read();
    if (result) return result;
    await delay(40);
  }
  throw new Error(`Timed out waiting for ${label}`);
}

async function logs(workspace) {
  const input = await readFile(join(workspace, "launches.jsonl"), "utf8").catch(error => {
    if (error.code === "ENOENT") return "";
    throw error;
  });
  return input.trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
}

async function launch(state, codex, home, port = "0") {
  const [exe, ...args] = command;
  const env = {
    PATH: process.env.PATH, HOME: home, TMPDIR: home,
    TYCHO_STATE_DIR: state, TYCHO_CODEX: codex, TYCHO_PORT: port,
  };
  const child = spawn(exe, args, { env, stdio: ["ignore", "pipe", "inherit"] });
  const exit = once(child, "exit");
  const lines = createInterface({ input: child.stdout });
  try {
    const origin = await Promise.race([
      once(lines, "line").then(([line]) => line.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0]),
      exit.then(([code]) => { throw new Error(`Host exited (${code})`); }),
      delay(5000, null, { ref: false }),
    ]);
    assert(origin, "shipped host must start on loopback");
    return { origin, stop: async () => { child.kill(); await exit; } };
  } catch (error) {
    child.kill();
    throw error;
  } finally {
    lines.close();
  }
}

async function run(browser, label, viewport) {
  const root = await mkdtemp(join(tmpdir(), "tnext-continue-runs-"));
  const state = join(root, "state");
  const workspace = join(root, "atlas");
  const home = join(root, "home");
  const codex = join(root, "codex fixture");
  const token = randomUUID();
  const proof = randomUUID();
  await Promise.all([state, workspace, home].map(path => mkdir(path, { mode: 0o700 })));
  writeCatalog(join(state, "catalog.json"), JSON.stringify({ projects: [{ key: "atlas", name: "Atlas", path: workspace }] }));
  await writeFile(join(state, "remote-token"), token, { mode: 0o600 });
  await writeFile(join(workspace, "proof"), proof);
  await writeFile(codex, codexSource, { mode: 0o700 });

  // Saved by the first-run host before run history and run receipts existed.
  const legacyKey = "atlas-agent-000000000000000000000001";
  const legacyRun = "67add06f-3458-4d8b-8c83-b05a96c03c2a";
  const past = "2026-01-01T00:00:00Z";
  const legacyFile = { type: "file", title: "Legacy file", path: "/fixture/legacy.md" };
  await mkdir(join(state, "agent-runs"), { mode: 0o700 });
  writeAgent(join(state, "agent-runs", legacyKey + ".json"), JSON.stringify({
    key: legacyKey, project_key: "atlas", name: "Legacy Atlas task", agent: "codex",
    phase: "finished", result: "success", current_run_id: legacyRun, run_count: 1, revision: 3,
    created_at: past, started_at: past, finished_at: past, prompt: "Legacy prompt.",
    summary: "Legacy preview.", assistant: "Legacy preview.", workspace, session_id: session,
    result_details: {
      summary_sections: [{ type: "text", text: "Legacy ordered text." }, { type: "attachment", attachment: legacyFile }],
      attachments: [legacyFile],
    },
  }), { mode: 0o600 });

  let host;
  let context;
  try {
    host = await launch(state, codex, home);
    const { origin } = host;
    context = await browser.newContext({ viewport, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce" });
    const page = await context.newPage();
    page.setDefaultTimeout(15000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const submissions = [];
    let dropSend = false;
    let actionResponse;
    await context.route("**/*", async route => {
      const req = route.request();
      const url = new URL(req.url());
      if (url.origin !== origin) return route.abort();
      if (url.pathname.includes("/message-receipts/")) {
        return route.fulfill({ status: 404, json: { error: "Fixture withheld the receipt" } });
      }
      if (req.method() !== "POST" || !/\/(start|messages|stop)$/.test(url.pathname)) return route.continue();
      submissions.push([url.pathname.split("/").at(-1), req.postDataJSON()]);
      if (dropSend && url.pathname.endsWith("/messages")) {
        dropSend = false;
        actionResponse = await route.fetch();
        return route.abort();
      }
      return route.continue();
    });
    const headers = { Authorization: `Bearer ${token}` };
    const api = async (path, status = 200, body, authorized = true) => {
      const response = await context.request.fetch(origin + path, {
        headers: authorized ? headers : {}, method: body === undefined ? "GET" : "POST",
        ...(body === undefined ? {} : { data: body }),
      });
      assert.equal(response.status(), status, path);
      return response.json();
    };
    const restart = async () => {
      await host.stop();
      host = await launch(state, codex, home, new URL(origin).port);
      assert.equal(host.origin, origin);
    };

    await page.goto(origin + "/ui#agents");
    await page.getByLabel("Remote token").fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    const { projects } = await api("/projects");
    const atlas = projects.find(project => project.key === "atlas");
    assert.equal(atlas?.name, "Atlas");
    await page.locator(".project-sort summary").click();
    await page.getByRole("radio", { name: /Projects ascending/ }).check();
    await page.locator('.catalog-project-link[href="#project/atlas"]')
      .filter({ has: page.getByText(atlas.name, { exact: true }) }).click();
    await page.getByRole("link", { name: "New agent", exact: true }).click();
    await page.waitForURL(url => url.hash === "#project/atlas/agent/new");
    const form = page.locator("main #task-full-entry #task-form");
    await form.getByRole("textbox", { name: "Prompt" }).fill(prompts[0]);
    await form.getByRole("button", { name: "Options" }).click();
    await form.getByRole("textbox", { name: "Name (optional)" }).fill("Saved Atlas task");
    await form.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("heading", { name: "Saved Atlas task" }).waitFor();
    const conversationUrl = page.url();
    const hash = new URL(conversationUrl).hash;
    const path = "/agents/" + hash.slice("#agent/".length);
    const conversation = page.getByRole("region", { name: "Conversation" });
    const stop = page.getByRole("button", { name: "Stop", exact: true });
    const send = page.getByRole("button", { name: "Send prompt", exact: true });
    const composer = page.getByRole("form", { name: "Send an instruction" }).getByRole("textbox", { name: "Prompt", exact: true });
    const resultOne = `Result 1 — ${proof}`;
    const resultTwo = `Result 2 — ${proof}`;
    const shown = text => page.getByText(text, { exact: true }).first().waitFor();
    const working = index => page.getByText(`Fixture working ${index}.`, { exact: true }).first().waitFor({ state: "attached" });
    const summary = page.getByRole("region", { name: "Summary", exact: true });
    const resultShown = text => summary.getByText(text, { exact: true }).waitFor();
    const historyLink = id => conversation.locator(`a[href="${hash}/summary/${id}"]`);
    const checkRich = async (number, text) => {
      const sections = summary.locator(".task-summary-sections > div");
      assert.equal(await sections.count(), 4);
      assert.equal(await sections.nth(0).textContent(), text);
      assert.equal(await sections.nth(1).getByRole("link", { name: `Saved link ${number}`, exact: true }).getAttribute("href"), `https://example.com/run/${number}`);
      assert.equal(await sections.nth(2).getByText(`Saved file ${number}`, { exact: true }).count(), 1);
      assert.equal(await sections.nth(3).textContent(), `End of run ${number}.`);
      assert.equal(await summary.getByText(`Saved file ${number}`, { exact: true }).count(), 1);
    };
    observe(label, "saved:run-count", (await api(path)).agent.run_count, 0);
    await page.goto(origin + "/ui#project/atlas");
    await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    await page.goto(conversationUrl);
    await page.locator(".task-event-group:not([open]) > summary").filter({ hasText: "System context" }).waitFor();
    assert.equal(page.url(), conversationUrl);
    assert.equal(await stop.isVisible(), false);
    await api(path + "/start", 401, {}, false);

    // Tycho Next no longer shows a separate Start control: a created-but-unrun
    // agent's saved prompt is only reachable through the /start route directly, the same way
    // the CLI's "agent start" command and an external API client reach it. Exercise that route
    // the way "Direct Start fixture" below does, instead of a composer action.
    await rename(codex, codex + ".unavailable");
    const launchFailure = await api(path + "/start", 400, { client_request_id: randomUUID() });
    assert.equal(launchFailure.error, "Configure TYCHO_CODEX with the path to an executable Codex CLI");
    observe(label, "launch-failure:run-count", (await api(path)).agent.run_count, 0);
    await rename(codex + ".unavailable", codex);
    const startBody = { client_request_id: randomUUID() };
    await api(path + "/start", 200, startBody);
    await working(1);
    await stop.waitFor();
    const first = (await api(path)).agent;
    const firstFixture = (await logs(workspace))[0];
    observe(label, "start:owned-process", first.pid === firstFixture.pid && alive(first.pid), true);
    observe(label, "start:retry-run-id", (await api(path + "/start", 200, startBody)).agent.current_run_id, first.current_run_id);
    await writeFile(join(workspace, "release-0"), "");
    const completed = await until("first result saved", async () => {
      const { agent } = await api(path);
      return !agent.running && agent.finished_at && agent;
    });
    assert.equal(completed.status, "succeeded");
    const { run_summaries: completedSummaries } = await api(path + "/conversation");
    assert.equal(completedSummaries[0]?.content, resultOne, "The public conversation response includes the fixture result");
    await shown(resultOne);
    const firstLink = historyLink(first.current_run_id);
    await firstLink.click();
    await resultShown(resultOne);
    await checkRich(1, resultOne);
    const firstUrl = page.url();
    assert(firstUrl.endsWith("/summary/" + first.current_run_id));

    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await composer.fill(prompts[1]);
    dropSend = true;
    await send.click();
    const retry = page.getByRole("button", { name: "Retry action", exact: true });
    await retry.waitFor();
    observe(label, "send:lost-success-status", actionResponse.status(), 200);
    const accepted = await actionResponse.json();
    await page.reload();
    await retry.waitFor();
    assert.equal(await composer.inputValue(), prompts[1]);
    // Reload can show the accepted run before the Retry click sends its POST.
    const [retryResponse] = await Promise.all([
      page.waitForResponse(response => response.url() === origin + path + "/messages" &&
        response.request().method() === "POST"),
      retry.click(),
    ]);
    const sendBodies = submissions.filter(([action]) => action === "messages").map(([, body]) => body);
    assert.deepEqual(sendBodies, [sendBodies[0], sendBodies[0]]);
    assert.deepEqual(retryResponse.request().postDataJSON(), sendBodies[0]);
    observe(label, "send:retry-status", retryResponse.status(), 200);
    const replay = await retryResponse.json();
    observe(label, "send:retry-receipt", replay.accepted === true && replay.replayed === true, true);
    observe(label, "send:retry-request-id", replay.client_request_id, accepted.client_request_id);
    observe(label, "send:retry-response-run-id", replay.run_id, accepted.run_id);
    try {
      await working(2);
    } catch (error) {
      const { agent } = await api(path);
      const { conversation: blocks } = await api(path + "/conversation");
      const activity = blocks.slice(-6).map(({ kind, role, content }) => ({ kind, role, content }));
      const details = { body: (await page.locator("body").innerText()).slice(-450), status: agent.status, runCount: agent.run_count, launches: (await logs(workspace)).length,
        messageRequests: submissions.filter(([action]) => action === "messages").length, activity };
      throw new Error("The follow-up did not show its first worker message. " + JSON.stringify(details), { cause: error });
    }
    const second = (await api(path)).agent;
    observe(label, "send:retry-run-id", second.current_run_id, accepted.run_id);
    observe(label, "send:distinct-run-id", second.current_run_id !== first.current_run_id, true);
    const secondLaunches = (await logs(workspace)).filter(entry => entry.prompt === prompts[1]);
    assert.deepEqual(secondLaunches.map(entry => entry.pid), [second.pid]);
    observe(label, "send:follow-up-launch-count", secondLaunches.length, 1);
    await api(path + "/messages", 409, { ...sendBodies[0], prompt: "Conflicting receipt" });
    const busy = await api(path + "/messages", 202, { prompt: "Overlap", start: true, client_request_id: randomUUID() });
    observe(label, "send:busy-accepted", busy.accepted === true && busy.queued === true && !busy.run_id, true);
    const editPath = path + "/prompt-queue/" + busy.queue_entry.id;
    const deleted = await context.request.delete(origin + editPath, { headers });
    assert.equal(deleted.status(), 200);
    assert.equal((await deleted.json()).deleted.id, busy.queue_entry.id);
    const staleStop = await api(path + "/stop", 200, { run_id: first.current_run_id });
    observe(label, "stop:older-run-replay-safe", staleStop.agent.pid === second.pid && alive(second.pid), true);
    observe(label, "send:busy-composer-action", await page.getByRole("button", { name: "Queue", exact: true }).isEnabled(), true);
    await composer.fill("Draft while the run is active.");
    await page.waitForFunction(() => document.activeElement?.name === "prompt");
    await writeFile(join(workspace, "release-1"), "");
    await shown(resultTwo);
    observe(label, "send:draft-survives-refresh", await composer.inputValue(), "Draft while the run is active.");
    assert.equal(await composer.evaluate(el => el === document.activeElement), true);
    await page.getByRole("link", { name: "Summary", exact: true }).click();
    await resultShown(resultTwo);
    const secondUrl = page.url();

    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await composer.fill(prompts[2]);
    if (label === "desktop") await composer.press("Enter");
    else await send.click();
    await working(3);
    const third = (await api(path)).agent;
    const thirdFixture = (await logs(workspace))[2];
    assert.equal(third.pid, thirdFixture.pid);
    await restart();
    await page.reload();
    await stop.waitFor();
    observe(label, "stop:owned-after-host-restart", (await api(path)).agent.pid === third.pid && alive(third.pid), true);
    await stop.click();
    await conversation.getByText("Run stopped.", { exact: true }).first().waitFor();
    await until("fixture process exit", () => !alive(third.pid));
    observe(label, "stop:observed-term-pid", Number(await readFile(join(workspace, "term-2"), "utf8")), third.pid);
    const stopped = (await api(path)).agent;
    assert.deepEqual([stopped.status, stopped.last_exit_code, stopped.pid, stopped.session_id], ["stopped", 143, null, session]);
    await stop.waitFor({ state: "hidden" });
    await api(path + "/stop", 200, { run_id: third.current_run_id });

    await composer.fill(prompts[3]);
    await send.click();
    await working(4);
    const fourth = (await api(path)).agent;
    await stop.click();
    const killed = await until("TERM-resistant fixture stopped", async () => {
      const agent = (await api(path)).agent;
      return agent.status === "stopped" && agent;
    });
    observe(label, "stop:term-resistant-exit-code", killed.last_exit_code, 137);
    await until("TERM-resistant fixture process exit", () => !alive(fourth.pid));

    const seen = await logs(workspace);
    observe(label, "processes:launch-count", seen.length, prompts.length);
    assert.deepEqual(seen.map(item => [item.prompt, item.resume, item.session]), prompts.map((prompt, index) => [prompt, index > 0, index > 0 ? session : null]));
    observe(label, "processes:unique-result-files", new Set(seen.map(item => item.output)).size, prompts.length);
    const transcript = await api(path + "/conversation");
    assert.deepEqual(transcript.conversation.filter(item => item.role === "user").map(item => item.content), prompts);
    observe(label, "conversation:prompt-count", transcript.conversation.filter(item => item.role === "user").length, prompts.length);
    assert.deepEqual(transcript.run_summaries.map(item => item.content), [resultOne, resultTwo, "Run stopped.", "Run stopped."]);
    observe(label, "conversation:follow-up-summary-id", transcript.run_summaries[1].metadata.summary_id, replay.run_id);
    await restart();
    assert.deepEqual(await api(path + "/conversation"), transcript);
    observe(label, "restart:stopped", (await api(path)).agent.status, "stopped");
    await page.goto(conversationUrl);
    await historyLink(first.current_run_id).click();
    await resultShown(resultOne);
    await checkRich(1, resultOne);
    assert.equal(page.url(), firstUrl);
    assert.equal(await summary.getByText(resultTwo, { exact: true }).count(), 0);
    await page.getByRole("link", { name: "Next summary", exact: true }).click();
    await resultShown(resultTwo);
    await checkRich(2, resultTwo);
    assert.equal(page.url(), secondUrl);
    assert.equal(await summary.getByText(resultOne, { exact: true }).count(), 0);
    await page.reload();
    await resultShown(resultTwo);
    await page.goto(secondUrl.replace(/\/[^/]+$/, "/missing"));
    await shown("Summary not found.");
    assert.equal(await summary.getByText(resultTwo, { exact: true }).count(), 0);
    await page.goto(firstUrl);
    await resultShown(resultOne);
    observe(label, "restart:reopened-distinct-results", Number(page.url() === firstUrl) + Number(firstUrl !== secondUrl), 2);
    observe(label, "summary:horizontal-overflow-css-px", await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);

    const idle = (name, prompt) => api("/agents", 201, { name, prompt, project_key: "atlas", start: false });
    const firstSend = (await idle("Idle send fixture", "Saved text for this idle agent.")).agent;
    await page.goto(origin + "/ui#agent/" + firstSend.key);
    await composer.fill(extraPrompts[0]);
    await send.click();
    const sentPath = "/agents/" + firstSend.key;
    await working(5);
    await writeFile(join(workspace, "release-4"), "");
    await shown(`Result 5 — ${proof}`);
    const sent = await api(sentPath + "/conversation");
    assert.deepEqual(sent.conversation.filter(item => item.role === "user").map(item => item.content), [extraPrompts[0]]);
    observe(label, "idle-send:run-count", (await api(sentPath)).agent.run_count, 1);

    const direct = (await idle("Direct Start fixture", extraPrompts[1])).agent;
    const directPath = "/agents/" + direct.key;
    const response = await context.request.post(origin + directPath + "/start", { headers });
    observe(label, "direct-start:status", response.status(), 200);
    await writeFile(join(workspace, "release-5"), "");
    const terminal = await until("direct Start completion", async () => {
      const { agent } = await api(directPath);
      return agent.status === "succeeded" && agent;
    });
    assert.equal(terminal.summary, `Result 6 — ${proof}`);
    const extra = (await logs(workspace)).slice(prompts.length);
    assert.deepEqual(extra.map(item => [item.prompt, item.resume]), extraPrompts.map(prompt => [prompt, false]));

    const legacyUrl = origin + "/ui#agent/" + legacyKey;
    await page.goto(legacyUrl);
    const legacyContext = conversation.locator(".task-event-group").filter({ hasText: "Legacy prompt." });
    const legacyPrompt = legacyContext.locator('[data-message-role="user"]').getByText("Legacy prompt.", { exact: true });
    await legacyPrompt.waitFor({ state: "attached" });
    assert.equal(await legacyPrompt.isVisible(), false);
    await legacyContext.locator(":scope > summary").press("Enter");
    await legacyPrompt.waitFor();
    const legacySummary = conversation.locator(`a[href="#agent/${legacyKey}/summary/${legacyRun}"]`);
    await legacySummary.click();
    await resultShown("Legacy ordered text.");
    await resultShown("Legacy file");
    const legacySummaryUrl = page.url();
    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await composer.fill(legacyFollowUp);
    await send.click();
    await working(7);
    await writeFile(join(workspace, "release-6"), "");
    await shown(`Result 7 — ${proof}`);
    await legacySummary.click();
    await resultShown("Legacy ordered text.");
    await resultShown("Legacy file");
    observe(label, "legacy:preserved-summary-id", page.url() === legacySummaryUrl && page.url().endsWith("/summary/" + legacyRun), true);
    observe(label, "legacy:preserved-attachment-count", Number(await page.locator("#task-attachment-count").textContent()), 1);
    assert.deepEqual((await logs(workspace)).slice(-1).map(item => [item.prompt, item.resume, item.session]), [[legacyFollowUp, true, session]]);
    assert.deepEqual(errors, []);
    console.log(`${label} ${viewport.width}x${viewport.height}: saved Start, idle Send, direct Start, native resume, retry, owned TERM and KILL, two rich results reopened, legacy result preserved after resume`);
  } finally {
    await context?.close();
    await host?.stop();
    await Promise.all([...prompts, ...extraPrompts, legacyFollowUp].map((_, index) => writeFile(join(workspace, "release-" + index), "")));
    const started = await logs(workspace);
    await until("fixture cleanup", () => started.every(entry => !alive(entry.pid)));
    await rm(root, { recursive: true, force: true, maxRetries: 5 });
  }
}

(async () => {
  assert(command.length > 0, "Pass the shipped host command after --.");
  const browser = await chromium.launch({
    executablePath: process.env.TASK_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    headless: true,
  });
  try {
    console.log(`Chrome ${browser.version()}`);
    await run(browser, "desktop", { width: 1440, height: 900 });
    await run(browser, "narrow", { width: 390, height: 844 });
    if (capture) {
      await mkdir(capture, { recursive: true });
      await writeFile(join(capture, "plan.json"), JSON.stringify(plan, null, 2));
      await writeFile(join(capture, "observations.json"), JSON.stringify(observations, null, 2));
    }
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
