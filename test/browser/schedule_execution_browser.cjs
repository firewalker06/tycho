"use strict";

const { readCatalog, writeCatalog, writeDocument, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const { mkdir, mkdtemp, readFile, rename, rm, unlink, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { createInterface } = require("node:readline");
const { setTimeout: delay } = require("node:timers/promises");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [executable, ...args] = process.argv.slice(2);
const chrome = process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const selectedWidth = process.env.SCHEDULE_EXECUTION_WIDTH;
const widths = [1440, 390].filter(width => !selectedWidth || String(width) === selectedWidth);
if (widths.length === 0) throw Error("Set SCHEDULE_EXECUTION_WIDTH to 1440 or 390");
const plan = [];
const observations = {};

const codex = `#!/usr/bin/env ruby
require "json"
require "securerandom"
$stdout.sync = true
abort "Unexpected launch" unless ARGV.first == "exec" && ARGV.last(2) == ["--", "-"] && Dir.pwd.end_with?("/atlas")
prompt = STDIN.read.split(/\\n\\n(?:Project:|Tycho managed-agent context|For this first prompt only, |Return agent_title_suggestion only if )/, 2).first
resume = ARGV[1] == "resume"
session = resume ? ARGV[-3] : SecureRandom.uuid
count = File.exist?("launches.jsonl") ? File.readlines("launches.jsonl").length + 1 : 1
File.open("launches.jsonl", "a") do |log|
  log.puts JSON.generate("prompt" => prompt, "pid" => Process.pid, "resume" => resume, "session" => session)
end
puts JSON.generate("type" => "thread.started", "thread_id" => session)
deadline = Time.now + 75
if prompt.include?("Hold fixture.") || (count == 3 && prompt == "Retry fixture.")
  until File.exist?("release") || File.exist?("release-#{Process.pid}")
    abort "Fixture release timed out" if Time.now >= deadline
    sleep 0.025
  end
end
status = prompt.include?("Fail fixture.") ? "failed" : "success"
inquiry = nil
summary = "Fixture result #{count} (#{status})."
if prompt.include?("[ask-operator]") && !File.exist?("inquiry-issued")
  File.write("inquiry-issued", "")
  status = "input_required"
  summary = "Fixture needs an answer."
  inquiry = { "message" => "Which fixture option?", "fields" => [{ "key" => "answer", "label" => "Fixture option",
    "input_type" => "text", "required" => true, "description" => nil, "options" => nil }] }
elsif prompt.include?("[block-operator]") && !File.exist?("blocked-issued")
  File.write("blocked-issued", "")
  status = "blocked"
  summary = "Fixture cannot continue."
end
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(
  "status" => status, "summary" => summary,
  "summary_sections" => nil, "attachments" => nil, "inquiry" => inquiry
))
puts JSON.generate("type" => "turn.completed")
`;

function check(width, name, actual, expected) {
  const id = `${width}:${name}`;
  const value = value => typeof value === "object" ? JSON.stringify(value) : value;
  plan.push({ check: id, samples: 1, op: "eq", expect: value(expected) });
  observations[id] = [value(actual)];
  assert.deepEqual(actual, expected, id);
}

async function host(root, port = 0) {
  const child = spawn(executable, args, {
    cwd: root, env: { PATH: process.env.PATH, HOME: root, TMPDIR: root, TZ: "UTC",
      TYCHO_STATE_DIR: root, TYCHO_PORT: String(port), TYCHO_CODEX: join(root, "fixture-codex"),
      TYCHO_SCHEDULE_CLOCK_FILE: join(root, "clock") },
    stdio: ["ignore", "pipe", "inherit"],
  });
  const exit = once(child, "close");
  const lines = createInterface({ input: child.stdout });
  const stop = async () => {
    child.kill();
    const timer = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await exit; } finally { clearTimeout(timer); }
  };
  try {
    const [line] = await Promise.race([
      once(lines, "line", { signal: AbortSignal.timeout(8000) }),
      exit.then(status => { throw Error("Host exited at startup: " + status.join(" ")); }),
    ]);
    const [origin] = line.match(/http:\/\/127\.0\.0\.1:\d+/) || [];
    assert(origin, "Host must report its loopback URL");
    return { origin, pid: child.pid, stop };
  } catch (error) {
    await stop();
    throw error;
  } finally {
    lines.close();
    child.stdout.resume();
  }
}

async function until(label, read, timeout = 30000) {
  const deadline = Date.now() + timeout;
  do {
    const result = await read();
    if (result) return result;
    await delay(40);
  } while (Date.now() < deadline);
  throw Error("Timed out waiting for " + label);
}

async function clock(root, time) {
  await writeFile(join(root, "clock-next"), time + "\n");
  await rename(join(root, "clock-next"), join(root, "clock"));
}

async function operatorHolds({ width, page, root, api, schedule, log, open, runNow, base, setDaemonPid }) {
  for (const current of (await api("/schedules")).schedules) {
    if (current.status === "scheduled") await api(`/schedules/${current.key}/pause`, "POST");
  }
  let minute = Date.parse("2031-03-10T10:00:00Z");
  await clock(root, new Date(minute).toISOString());
  const skipError = "Schedule did not start: skipped";
  const agentStatus = async key => (await api(`/agents/${key}`)).agent;
  const queued = async key => (await api(`/agents/${key}/prompt-queue`)).prompt_queue.entries;
  const finished = (key, status) => until(status, async () => {
    const agent = await agentStatus(key);
    return !agent.running && agent.status === status && agent;
  });
  const start = async (key, prompt, terminal) => {
    await api("/schedules", "POST", { ...base, key, name: key, cron: "* * * * *", message: prompt }, 201);
    await open("#schedules");
    await runNow(key, key);
    const agent = await until("linked schedule session", async () => (await schedule(key)).last_target_key);
    await finished(agent, terminal);
    return agent;
  };
  const due = async key => {
    minute += 60_000;
    await clock(root, new Date(minute).toISOString());
    const { pid } = await api("/schedules/daemon/start", "POST", { interval: 60 }, 202);
    setDaemonPid(pid);
    const tick = await until(`first daemon tick for ${key}`, async () => {
      const { daemon } = await api("/schedules");
      return daemon.pid === pid && daemon.last_result;
    });
    await api("/schedules/daemon/stop", "POST", undefined, 202);
    setDaemonPid(null);
    return tick;
  };
  const stamp = async (key, agent, offset) => {
    const current = await schedule(key);
    return [current.status, current.last_status, current.last_error, current.stopped_reason, current.last_resume_reason,
      current.run_count, current.skip_count, (await queued(agent)).length, (await log()).length - offset];
  };
  const tickCounts = tick => [tick.started, tick.skipped, tick.queued];
  const send = async (agent, prompt) => {
    await open(`#agent/${agent}`);
    const form = page.getByRole("form", { name: "Send an instruction" });
    await form.getByRole("textbox", { name: "Prompt" }).fill(prompt);
    const reply = page.waitForResponse(response => response.url().endsWith(`/agents/${agent}/messages`) &&
      response.request().method() === "POST");
    await form.getByRole("button", { name: "Send prompt" }).click();
    const response = await reply;
    assert.equal(response.status(), 200, await response.text());
    const body = await response.json();
    await finished(agent, "succeeded");
    return body.resumed_schedules.map(item => item.key);
  };

  for (const [key, prompt, terminal, summary] of [
    ["operator-inquiry", "[ask-operator]", "awaiting-input", "Fixture needs an answer."],
    ["operator-blocked", "[block-operator]", "blocked", "Fixture cannot continue."],
  ]) {
    const before = (await log()).length;
    const agent = await start(key, prompt, terminal);
    const initial = (await log())[before];
    const held = ["stopped", terminal, summary, "awaiting_input", null, 1, 0, 0, 1];
    check(width, `${terminal} completion stops the schedule and keeps the queue empty`,
      [tickCounts(await due(key)), await stamp(key, agent, before)], [[0, 0, 0], held]);
    for (const action of ["run", "resume-and-run"]) {
      const reply = await api(`/schedules/${key}/${action}`, "POST", { client_request_id: randomUUID() }, 409);
      check(width, `${terminal} ${action} returns the pinned hold`, [reply.error, await stamp(key, agent, before)], [skipError, held]);
    }
    await api(`/schedules/${key}/resume`, "POST");
    check(width, `${terminal} due tick after Resume holds without incrementing the overlap counter`,
      [tickCounts(await due(key)), await stamp(key, agent, before)], [[0, 1, 0], held]);

    let resumed;
    if (terminal === "awaiting-input") {
      await open(`#agent/${agent}`);
        const form = page.locator("#inquiry-form");
      await form.waitFor({ state: "attached" });
      if (width === 390 && !(await form.isVisible())) await page.locator("#inquiry-disclosure").click();
      await form.getByRole("textbox", { name: "Fixture option" }).fill("Fixture answer");
      const reply = page.waitForResponse(response => /\/inquiries\/[^/]+\/answer$/.test(response.url()) &&
        response.request().method() === "POST");
      await form.getByRole("button", { name: "Send answer" }).click();
      const response = await reply;
      assert.equal(response.status(), 200, await response.text());
      const body = await response.json();
      resumed = body.resumed_schedules.map(item => item.key);
      await finished(agent, "succeeded");
      const replay = await api(new URL(response.url()).pathname, "POST", response.request().postDataJSON());
      check(width, "replaying an accepted answer returns the same run and schedule resumption",
        [replay.answer_receipt.replayed, replay.answer_receipt.run_id, replay.resumed_schedules, (await log()).length - before],
        [true, body.answer_receipt.run_id, body.resumed_schedules, 2]);
    } else {
      resumed = await send(agent, "Continue after block");
    }
    const responseRun = (await log())[before + 1];
    check(width, `${terminal} reply resumes the schedule and runs once in its native session`,
      [resumed, responseRun.session, responseRun.resume, await stamp(key, agent, before)],
      [[key], initial.session, true, ["scheduled", terminal, summary, null, "user_message", 1, 0, 0, 2]]);

    const next = await due(key);
    if (terminal === "blocked" && next.skipped) {
      assert.deepEqual([tickCounts(next), await stamp(key, agent, before)],
        [[0, 1, 0], ["stopped", "skipped", "interactive", "interactive", null, 1, 1, 0, 2]]);
      await api(`/schedules/${key}/resume`, "POST");
      check(width, "the schedule can run after the blocked reply", tickCounts(await due(key)), [1, 0, 0]);
    } else {
      check(width, terminal === "blocked" ? "the schedule can run after the blocked reply" :
        "a structured answer allows the next due occurrence", tickCounts(next), [1, 0, 0]);
    }
    await finished(agent, "succeeded");
    check(width, `${terminal} resumed due occurrence uses the original native session`,
      [(await schedule(key)).run_count, (await log()).length - before, (await log())[before + 2].session, (await queued(agent)).length],
      [2, 3, initial.session, 0]);
    await api(`/schedules/${key}/pause`, "POST");
  }

  const key = "operator-interactive";
  const before = (await log()).length;
  const agent = await start(key, "Periodic fixture", "succeeded");
  check(width, "ordinary Send does not resume a schedule already enabled", await send(agent, "First manual instruction"), []);
  const busy = await api(`/schedules/${key}/run`, "POST", { client_request_id: randomUUID() }, 409);
  check(width, "ordinary instruction stops a manual occurrence as interactive", [busy.error, await stamp(key, agent, before)],
    [skipError, ["stopped", "skipped", "interactive", "interactive", null, 1, 1, 0, 2]]);
  await api(`/schedules/${key}/resume-and-run`, "POST");
  await finished(agent, "succeeded");
  await send(agent, "Second manual instruction");
  check(width, "ordinary instruction stops a due occurrence as interactive",
    [tickCounts(await due(key)), await stamp(key, agent, before)],
    [[0, 1, 0], ["stopped", "skipped", "interactive", "interactive", null, 2, 2, 0, 4]]);
  await api(`/schedules/${key}/resume`, "POST");
  check(width, "Resume after interaction allows the next due run", tickCounts(await due(key)), [1, 0, 0]);
  await finished(agent, "succeeded");
  const turns = (await log()).slice(before);
  check(width, "manual, interactive, and due actions use one native session",
    [(await schedule(key)).run_count, turns.length, turns.slice(1).every(turn => turn.resume && turn.session === turns[0].session)],
    [3, 5, true]);
}

async function exercise(width) {
  const root = await mkdtemp(join(tmpdir(), "tnext-schedule-execution-"));
  const workspace = join(root, "atlas");
  const token = randomUUID();
  const errors = [];
  const reading = new Map();
  let server, browser, page, origin, daemonPid;
  const open = hash => page.goto(origin + "/ui" + hash);
  const row = key => page.locator(`[data-live-row="schedule:${key}"]:visible`);
  const button = (target, name) => target.getByRole("button", { name, exact: true });
  const menuItem = (target, name) => target.getByRole("menuitem", { name, exact: true });
  const scheduleConfirmation = () => page.locator("#schedule-confirmation");
  const agentScheduleMenu = () => page.locator("header [data-local-schedule-control] summary");
  const menu = (target, name) => target.locator(`summary[aria-label="${name}"]`);
  const api = async (path, method = "GET", body, expected = 200) => {
    const response = await fetch(origin + path, { method,
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body) });
    const data = await response.json();
    assert.equal(response.status, expected, JSON.stringify(data));
    return data;
  };
  const log = async () => {
    const input = await readFile(join(workspace, "launches.jsonl"), "utf8").catch(error => {
      if (error.code === "ENOENT") return "";
      throw error;
    });
    return input.trim().split("\n").filter(Boolean).map(line => JSON.parse(line));
  };
  const connect = async hash => {
    browser = await chromium.launch({ executablePath: chrome,
      env: fixtureChromeEnvironment(root, process.env.PATH) });
    const context = await browser.newContext({ viewport: { width, height: width === 390 ? 844 : 1000 },
      deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce", timezoneId: "UTC",
      serviceWorkers: "block", isMobile: width < 500, hasTouch: width < 500 });
    await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
    page = await context.newPage();
    page.setDefaultTimeout(10000);
    page.on("pageerror", error => errors.push(error.message));
    page.on("request", request => {
      const path = new URL(request.url()).pathname;
      if (request.method() === "PUT" && path.endsWith("/reading")) {
        reading.set(request, { path, runId: request.postDataJSON()?.run_id, status: null });
      }
    });
    page.on("response", response => {
      const receipt = reading.get(response.request());
      if (receipt) receipt.status = response.status();
    });
    await open(hash);
    await page.getByLabel("Remote token").fill(token);
    await button(page, "Save").click();
    await page.getByLabel("Remote token").waitFor({ state: "hidden" });
  };
  const base = { project_key: "atlas", cron: "0 9 * * *", timezone: "UTC", agent: "codex" };
  try {
    await mkdir(workspace);
    await mkdir(join(root, "schedules"));
    await writeFile(join(root, "schedules", "daily.md"), "Initial fixture.");
    await writeFile(join(root, "remote-token"), token + "\n", { mode: 0o600 });
    await writeFile(join(root, "fixture-codex"), codex, { mode: 0o700 });
    writeCatalog(join(root, "catalog.json"), JSON.stringify({ projects: [{ key: "atlas", name: "Atlas", path: workspace }] }));
    await clock(root, "2031-03-10T08:00:00Z");
    server = await host(root);
    origin = server.origin;
    await api("/schedules", "POST", { ...base, key: "daily", name: "Daily fixture", agent_name: "Fixture session",
      message_file: "schedules/daily.md", system_message: "Fixture schedule context." }, 201);
    const schedule = async (key = "daily") => (await api("/schedules/" + key)).schedule;
    const result = async text => page.getByText(text, { exact: true }).first().waitFor();
    const runNow = async key => {
      const target = row(key);
      await menu(target, "Schedule actions").click();
      await menuItem(target, "Run now").click();
    };
    await connect("#schedule/daily/message");
    await page.getByRole("textbox", { name: "Message sent each run", exact: true }).fill("Hold fixture.");
    await button(page, "Save message").click();
    await row("daily").waitFor();
    await runNow("daily", "Daily fixture");
    await until("fixture process launch", async () => (await log()).length === 1);
    const firstRun = (await log())[0];
    check(width, "saved file and system message delivered once", firstRun.prompt, "Fixture schedule context.\n\nHold fixture.");
    check(width, "fresh process", firstRun.resume, false);
    const firstKey = (await schedule()).last_target_key;
    await row("daily").getByRole("link", { name: "Open scheduled session" }).click();
    await page.waitForURL("**/ui#agent/" + firstKey);
    await page.locator("[data-conversation-marker=running]").waitFor();
    await writeFile(join(workspace, "release"), "");
    await result("Fixture result 1 (success).");
    await agentScheduleMenu().click();
    await menuItem(page, "Pause").click();
    await until("header pause", async () => (await schedule()).status === "paused");
    await open("#schedules");
    await row("daily").getByText("Paused", { exact: true }).waitFor();
    await api("/schedules/daily/message", "PUT", { content: "Fail fixture." });
    await runNow("daily", "Daily fixture");
    await until("failed scheduled result", async () => (await schedule()).last_status === "failed");
    await row("daily").getByText("Stopped", { exact: true }).waitFor();
    await api("/schedules/daily/message", "PUT", { content: "Retry fixture." });
    await unlink(join(workspace, "release"));
    await row("daily").getByRole("link", { name: "Open scheduled session" }).click();
    await agentScheduleMenu().click();
    await menuItem(page, "Resume and run now").click();
    await page.locator("[data-conversation-marker=running]").waitFor();
    await page.getByRole("link", { name: "Summary", exact: true }).click();
    const summary = page.locator("#task-summary");
    await summary.getByText("Fixture result 2 (failed).", { exact: true }).waitFor();
    const olderRun = await summary.locator("[data-selected-run]").getAttribute("data-selected-run");
    const agentPath = "/agents/" + firstKey;
    const agent = async () => (await api(agentPath)).agent;
    await writeFile(join(workspace, "release"), "");
    const completed = await until("third scheduled result", async () => {
      const current = await agent();
      return current.run_count === 3 && !current.running && current;
    });
    const latestReceipts = () => Array.from(reading.values()).filter(receipt =>
      receipt.path === agentPath + "/reading" && receipt.runId === completed.current_run_id);
    const sample = async stage => {
      const view = await page.evaluate(() => {
        const pane = document.querySelector(".task-conversation-scroll");
        const messages = document.querySelector("#task-messages");
        const result = document.querySelector("[data-agent-result]");
        return { hash: location.hash, visibility: document.visibilityState, focused: document.hasFocus(),
          panes: Array.from(document.querySelectorAll("[data-agent-pane]:not([hidden])"), el => el.dataset.agentPane),
          latestMessage: messages?.lastElementChild?.querySelector(".task-message-content")?.textContent.trim(),
          shownRun: result?.dataset.runId, unreadRun: result?.dataset.unreadRun, recentGap: pane &&
            pane.scrollHeight - pane.clientHeight - pane.scrollTop };
      });
      console.log(width + "px " + stage, JSON.stringify({ ...view, currentRun: completed.current_run_id,
        unread: (await agent()).unread, reading: latestReceipts() }));
    };
    const nextSummary = summary.getByRole("link", { name: "Next summary", exact: true });
    await nextSummary.waitFor();
    await delay(1400);
    await sample("older Summary");
    check(width, "older Summary stays on its run without acknowledging the latest", [
      await summary.locator("[data-selected-run]").getAttribute("data-selected-run"), (await agent()).unread, latestReceipts().length
    ], [olderRun, true, 0]);
    await api(agentPath + "/reading", "PUT", { run_id: olderRun }, 409);
    check(width, "stale run ID keeps the latest run unread", (await agent()).unread, true);
    await nextSummary.click();
    await summary.getByText("Fixture result 3 (success).", { exact: true }).waitFor();
    const summaryHash = new URL(page.url()).hash;
    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await page.waitForURL("**/ui#agent/" + firstKey);
    const messages = page.getByRole("region", { name: "Conversation", exact: true });
    await messages.waitFor();
    const recent = messages.getByRole("button", { name: /^(Go to recent|Load conversation update|Load \d+ new messages?)$/ });
    const latestMessage = messages.locator("#task-messages > li:last-child")
      .getByText("Fixture result 3 (success).", { exact: true });
    await until("latest result at the end of Conversation", async () => {
      if (await recent.isVisible()) await recent.click();
      return await latestMessage.isVisible() && !(await recent.isVisible());
    });
    check(width, "foreground Conversation shows the latest run", [
      await page.evaluate(() => [document.visibilityState, document.hasFocus()]),
      await latestMessage.evaluate(node => node.closest("[data-block]").dataset.runId)
    ], [["visible", true], completed.current_run_id]);
    try {
      await until("scheduled Conversation read acknowledgement", async () =>
        !(await agent()).unread && latestReceipts().some(receipt => receipt.status === 200));
      check(width, "latest result has one successful reading response", latestReceipts().map(receipt => receipt.status), [200]);
    } finally {
      await sample("latest Conversation");
    }
    const launches = await log();
    check(width, "all three launches use one native session", launches.map(entry => entry.session), Array(3).fill(firstRun.session));
    check(width, "later prompts and native resume order", launches.slice(1).map(entry => [entry.prompt, entry.resume]),
      [["Fail fixture.", true], ["Retry fixture.", true]]);
    check(width, "same durable Tycho session link", (await schedule()).last_target_key, firstKey);
    await open("#schedules");
    await button(row("daily"), "Pause schedule").click();
    await button(row("daily"), "Resume schedule").click();
    await row("daily").getByText("Scheduled", { exact: true }).waitFor();
    check(width, "resume does not launch a fourth turn", (await log()).length, 3);

    const previousPid = server.pid;
    await browser.close();
    browser = null;
    const port = new URL(origin).port;
    await server.stop();
    server = await host(root, port);
    check(width, "fresh host", server.pid !== previousPid, true);
    await connect("#schedules");
    await row("daily").getByText("3 runs", { exact: true }).waitFor();
    await row("daily").getByRole("link", { name: "Open scheduled session" }).click();
    await page.waitForURL("**/ui#agent/" + firstKey);
    await result("Fixture result 3 (success).");
    await result("Fixture result 1 (success).");
    check(width, "Conversation read state persisted after restart", (await api("/agents/" + firstKey)).agent.unread, false);
    const history = (await api("/agents/" + firstKey + "/conversation")).run_summaries;
    check(width, "restarted host retained all scheduled outcomes", history.map(entry => entry.metadata.status),
      ["success", "failed", "success"]);
    await open(summaryHash);
    await page.locator("#task-summary").getByText("Fixture result 3 (success).", { exact: true }).waitFor();
    check(width, "saved Summary deep link reopened after restart", new URL(page.url()).hash, summaryHash);
    if (process.env.SCHEDULE_DAILY_ONLY !== "1") {
      await api("/schedules", "POST", { ...base, key: "cutoff", name: "Cutoff fixture",
        cron: "* * * * *", ends_at: "2031-03-10T08:59:00Z", message: "Cutoff must never dispatch." }, 201);
      await api("/schedules", "POST", { ...base, key: "paused", name: "Paused fixture", message: "Paused must never dispatch." }, 201);
      await api("/schedules/paused/pause", "POST");
      await clock(root, "2031-03-10T08:58:00Z");
      check(width, "due time before cutoff", (await schedule("cutoff")).next_due_at, "2031-03-10T08:01:00Z");
      await clock(root, "2031-03-10T09:01:00Z");
      await api("/settings/display-time-zone", "PATCH", { time_zone: "Pacific/Honolulu" });
      await open("#schedules");
      await page.reload();
      const daemon = async () => (await api("/schedules")).daemon;
      const daemonIs = expected => page.locator(`[data-daemon-status]:text-is("${expected}")`).waitFor({ state: "attached" });
      const daemonButton = async (label, confirmation) => {
        if (!await menuItem(page, label).isVisible()) await menu(page, "Schedules actions").click();
        await menuItem(page, label).click();
        if (confirmation) {
          await button(scheduleConfirmation(), confirmation === "dismiss" ? "Cancel" : label).click();
        }
      };
      await daemonIs("stopped");
      check(width, "past due remains dormant with daemon stopped", (await log()).length, 3);
      await row("cutoff").getByText("Stopped", { exact: true }).waitFor();
      const cutoff = "2031-03-10T08:59:00Z";
      const cardTime = await row("cutoff").locator(`time[datetime="${cutoff}"]`).innerText();
      check(width, "selected zone moves cutoff to previous day", cardTime, "2031-03-09 22:59");
      const expired = page.locator("#schedule-command-error");
      await button(row("cutoff"), "Resume schedule").click();
      await expired.waitFor();
      check(width, "resume error matches cutoff card", await expired.innerText(), `Schedule "cutoff" ended at ${cardTime}`);
      check(width, "expiry instant preserved", await expired.locator("time").getAttribute("datetime"), cutoff);
      const refresh = await api("/schedules/cutoff/refresh-session", "POST", {}, 409);
      check(width, "refresh retains raw expiry message", refresh.error, `Schedule "cutoff" ended at ${cutoff}`);
      check(width, "refresh supplies expiry instant", refresh.details.ends_at, cutoff);
      await runNow("cutoff", "Cutoff fixture");
      await result(`Schedule "cutoff" ended at ${cardTime}`);
      await api("/settings/display-time-zone", "PATCH", { time_zone: null });
      await page.reload();
      await daemonIs("stopped");
      const startResponse = page.waitForResponse(response => response.url() === origin + "/schedules/daemon/start" &&
        response.request().method() === "POST");
      await daemonButton("Start daemon");
      const started = await startResponse;
      assert.equal(started.status(), 202, await started.text());
      await daemonIs("running");
      daemonPid = (await daemon()).pid;
      check(width, "scheduler is a separate real process", daemonPid > 0 && daemonPid !== server.pid, true);
      process.kill(daemonPid, 0);
      await until("automatic run completed", async () => (await schedule()).run_count === 4 && (await schedule()).last_status === "succeeded");
      check(width, "scheduled time dispatches one existing-session process", (await log()).map(entry => entry.prompt),
        ["Fixture schedule context.\n\nHold fixture.", "Fail fixture.", "Retry fixture.", "Retry fixture."]);
      check(width, "next due advanced one day", (await schedule()).next_due_at, "2031-03-11T09:00:00Z");
      check(width, "expired and paused remain without sessions", [await schedule("cutoff"), await schedule("paused")]
        .map(item => [item.status, item.run_count, item.last_target_key || null]), [["stopped", 0, null], ["paused", 0, null]]);
      await api("/schedules/daemon/start", "POST", undefined, 409);
      await daemonButton("Stop daemon", "dismiss");
      check(width, "cancel stop preserves daemon PID", (await daemon()).pid, daemonPid);
      await daemonButton("Stop daemon", "accept");
      await daemonIs("stopped");
      await until("daemon exits after stop", () => {
        try { process.kill(daemonPid, 0); return false; }
        catch (error) { if (error.code === "ESRCH") return true; throw error; }
      });
      daemonPid = (await api("/schedules/daemon/start", "POST", { interval: 1 }, 202)).pid;
      await daemonIs("running");
      process.kill(daemonPid, "SIGSTOP");
      await daemonIs("stale");
      check(width, "held process has a stale heartbeat", (await daemon()).status, "stale");
      process.kill(daemonPid, "SIGCONT");
      await daemonIs("running");
      const stalePid = daemonPid;
      const restartReply = page.waitForResponse(response => response.url() === origin + "/schedules/daemon/restart" &&
        response.request().method() === "POST", { timeout: 15000 });
      await daemonButton("Restart daemon", "accept");
      const restarted = await restartReply;
      assert.equal(restarted.status(), 202, await restarted.text());
      daemonPid = await until("new daemon PID", async () => {
        const current = await daemon();
        return current.status === "running" && current.pid !== stalePid && current.pid;
      });
      check(width, "restart preserves interval", (await daemon()).interval, 1);
      await page.reload();
      await daemonIs("running");
      await row("daily").getByText("4 runs", { exact: true }).waitFor();
      const catalog = join(root, "catalog.json");
      const savedCatalog = readCatalog(catalog);
      writeDocument(root, "settings", "catalog", "{invalid catalog");
      await page.getByText("The project catalog is unavailable.").waitFor();
      check(width, "catalog failure is visible while daemon remains running", [(await daemon()).status, (await daemon()).last_error],
        ["running", "The project catalog is unavailable."]);
      await daemonButton("Stop daemon", "accept");
      await daemonIs("stopped");
      daemonPid = null;
      writeCatalog(catalog, savedCatalog);

      if (process.env.SCHEDULE_DAEMON_ONLY !== "1") {
        const list = () => open("#schedules");
        const currentKey = async key => (await schedule(key)).last_target_key || null;
        const mainRow = row("daily");
        const rowAction = async (key, label) => {
          const target = row(key);
          await menu(target, "Schedule actions").click();
          await menuItem(target, label).click();
        };
        await rowAction("daily", "Refresh session");
        await page.locator("#action-announcement").filter({ hasText: "Schedule updated." }).waitFor();
        assert.equal(await page.locator("#schedule-command-status").boundingBox(), null);
        await until("fresh session first result", async () => (await schedule()).last_status === "succeeded");
        const fresh = await currentKey("daily");
        const fifth = (await log())[4];
        check(width, "refresh creates a new Tycho and native session", [fresh !== firstKey, fifth.resume, fifth.session !== firstRun.session],
          [true, false, true]);
        await rowAction("daily", "Edit schedule");
        await page.getByRole("link", { name: "Previous session", exact: true }).click();
        await page.waitForURL("**/ui#agent/" + firstKey);
        await result("Archived session.");
        await result("Fixture result 4 (success).");
        check(width, "prior session is read-only", await page.getByRole("form", { name: "Send an instruction" }).count(), 0);
        await api("/agents/" + firstKey + "/messages", "POST", { prompt: "Reject archive write." }, 409);

        // A missing configured file must stop Refresh before it retires the session.
        const messagePath = join(root, "schedules", "daily.md");
        await rename(messagePath, messagePath + ".missing");
        await list();
        await rowAction("daily", "Refresh session");
        await result('Schedule "daily" message_file does not exist: schedules/daily.md');
        check(width, "missing refresh file kept the current session and definition",
          [(await schedule()).previous_target_key, await currentKey("daily"), (await schedule()).status], [firstKey, fresh, "scheduled"]);
        await rename(messagePath + ".missing", messagePath);
        await api("/schedules/daily/message", "PUT", { content: "Hold fixture." });
        await unlink(join(workspace, "release"));
        await runNow("daily", "Daily fixture");
        await until("scheduled run ready for archive", async () => (await log()).length === 6);
        const active = await currentKey("daily");
        check(width, "archiving definition guards the live run",
          (await api("/schedules/daily/archive", "POST", undefined, 409)).error,
          "The scheduled session is running. Stop it before archiving this schedule.");
        await button(mainRow, "Archive Daily fixture session").click();
        await button(scheduleConfirmation(), "Cancel").click();
        check(width, "cancel archive retains the current session", await currentKey("daily"), active);
        await button(mainRow, "Archive Daily fixture session").click();
        await button(scheduleConfirmation(), "Archive session").click();
        await page.locator("#action-announcement").filter({ hasText: "Schedule updated." }).waitFor();
        assert.equal(await page.locator("#schedule-command-status").boundingBox(), null);
        check(width, "archive resets active link and run count", [await currentKey("daily"), (await schedule()).run_count], [null, 0]);
        const archived = await api("/agents/" + active);
        check(width, "archive stops and keeps the active run", [archived.agent.status, archived.agent.archived], ["stopped", true]);

        await api("/schedules/daily/message", "PUT", { content: "Hold fixture. Continue after removal." });
        await runNow("daily", "Daily fixture");
        await until("replacement fixture process launched", async () => (await log()).length === 7);
        const detached = await currentKey("daily");
        await mainRow.getByRole("link", { name: "Open scheduled session" }).click();
        await agentScheduleMenu().click();
        await menuItem(page, "Remove schedule").click();
        await button(scheduleConfirmation(), "Remove schedule").click();
        await page.locator("#action-announcement").filter({ hasText: "Schedule updated." }).waitFor();
        assert.equal(await page.locator("#schedule-command-status").boundingBox(), null);
        check(width, "removal leaves the active process running", (await api("/agents/" + detached)).agent.running, true);
        await writeFile(join(workspace, "release"), "");
        await result("Fixture result 7 (success).");
        await agentScheduleMenu().waitFor({ state: "hidden" });
        check(width, "detached conversation is editable", await page.getByRole("form", { name: "Send an instruction" }).isVisible(), true);
        await api("/schedules/daily", "GET", undefined, 404);
        check(width, "removal retained the Markdown input file", await readFile(messagePath, "utf8"), "Hold fixture. Continue after removal.");
        await list();
        await row("daily").waitFor({ state: "hidden" });

        await api("/schedules", "POST", { ...base, key: "bulk", name: "Bulk fixture", message: "Bulk archive." }, 201);
        await runNow("bulk", "Bulk fixture");
        await until("bulk session finished", async () => (await schedule("bulk")).last_status === "succeeded");
        await daemonButton("Archive all sessions", "accept");
        await page.locator("#schedule-command-status").filter({ hasText: "2 skipped" }).waitFor();
        check(width, "archive all retains all three active definitions", (await api("/schedules")).schedules.length, 3);
        await rowAction("bulk", "Delete schedule");
        await button(scheduleConfirmation(), "Delete schedule").click();
        await page.locator("#action-announcement").filter({ hasText: "Schedule updated." }).waitFor();
        assert.equal(await page.locator("#schedule-command-status").boundingBox(), null);
        await row("bulk").waitFor({ state: "hidden" });
        await api("/schedules/paused/archive", "POST");
        await row("paused").waitFor({ state: "hidden" });
        const records = (await api("/schedules?include_archived=true")).schedules;
        check(width, "definition archive remains available through archived API", records.find(item => item.key === "paused").status, "archived");

        const attached = await api("/agents", "POST", { project_key: "atlas", name: "Loop target", prompt: "Start fixture.", start: true }, 201);
        const loopKey = attached.agent.key;
        await open("#agent/" + loopKey);
        await result("Fixture result 9 (success).");
        const loop = async () => {
          await page.locator("#task-conversation-actions > summary").click();
          await page.getByRole("menuitem", { name: "Loop session", exact: true }).click();
          await page.getByRole("heading", { name: "Loop session", exact: true }).waitFor();
        };
        await loop();
        check(width, "loop screen defaults", [
          await page.getByRole("spinbutton", { name: "Run every" }).inputValue(),
          await page.locator("#schedule-ends-at").inputValue(),
        ], ["10", "2031-03-10T23:59"]);
        await page.getByRole("link", { name: "Cancel", exact: true }).click();
        writeSetting(join(root, "loop-settings.json"), JSON.stringify({ interval_minutes: 2, end_time: "09:06", prompt_templates: [
          { key: "check", name: "Use fixture check", prompt: "Reusable loop fixture." },
        ] }));
        await loop();
        const loopPrompt = page.getByRole("textbox", { name: "Prompt sent on every run" });
        await page.getByLabel("Prompt template").selectOption("check");
        check(width, "configured loop interval, cutoff, and reusable prompt", [
          await page.getByRole("spinbutton", { name: "Run every" }).inputValue(),
          await page.locator("#schedule-ends-at").inputValue(), await loopPrompt.inputValue(),
        ], ["2", "2031-03-10T09:06", "Reusable loop fixture."]);
        await button(page, "Start loop now").click();
        await page.waitForURL("**/ui#agent/" + loopKey).catch(async error => {
          const formError = await page.locator("#schedule-loop-form [role=alert]").allTextContents();
          throw Error("Loop submit stayed on " + page.url() + ": " + formError.join(" ") + "\n" + error.message);
        });
        await result("Fixture result 10 (success).");
        daemonPid = (await daemon()).pid;
        const linkedLoop = (await api("/schedules")).schedules.find(item => item.last_target_key === loopKey);
        const loopLaunches = (await log()).slice(8, 10);
        check(width, "loop creates same-session run and starts daemon",
          [linkedLoop.cron, linkedLoop.session_run_count, loopLaunches[1].session === loopLaunches[0].session, loopLaunches[1].resume,
            loopLaunches[1].prompt.endsWith("\n\nReusable loop fixture."), daemonPid > 0],
          ["*/2 * * * *", 2, true, true, true, true]);
        const loopPost = { schedule_key: "second-loop", interval_minutes: 1, ends_at: "2031-03-10T09:20:00Z", message: "No duplicate loop." };
        await api("/agents/" + loopKey + "/loop-schedule", "POST", loopPost, 409);
        await open("#agent/" + loopKey + "/loop");
        await result("Already in a schedule");

        await unlink(join(workspace, "release"));
        const running = (await api("/agents", "POST", { project_key: "atlas", name: "Running target", prompt: "Hold fixture.", start: true }, 201)).agent;
        await until("running fixture process", async () => (await log()).length === 11);
        await api("/agents/" + running.key + "/loop-schedule", "POST", loopPost, 409);
        await open("#agent/" + running.key + "/loop");
        await result("Stop before looping");
        await writeFile(join(workspace, "release"), "");
        await clock(root, "2031-03-10T09:02:00Z");
        await until("automatic loop turn", async () => (await schedule(linkedLoop.key)).run_count === 2);
        await until("automatic loop process captured", async () => (await log()).length === 12);
        await clock(root, "2031-03-10T09:06:00Z");
        await list();
        await row(linkedLoop.key).getByText("Stopped", { exact: true }).waitFor();
        check(width, "loop cutoff prevented another launch",
          [(await schedule(linkedLoop.key)).last_status, (await log()).length], ["expired", 12]);
        await daemonButton("Stop daemon", "accept");
        await daemonIs("stopped");
        daemonPid = null;
      }
    }
    if (process.env.SCHEDULE_DAILY_ONLY !== "1" && process.env.SCHEDULE_DAEMON_ONLY !== "1") {
      const launchOffset = (await log()).length;
      const key = "overlap-daily";
      const path = "/schedules/" + key;
      const runPath = path + "/run";
      const title = "Overlap fixture";
      const skipError = "Schedule did not start: skipped";
      await clock(root, "2031-03-10T09:10:00Z");
      await unlink(join(workspace, "release"));
      await api("/schedules", "POST", { ...base, key, name: title, cron: "*/2 * * * *",
        message: "Hold fixture. Schedule target." }, 201);
      await open("#schedules");
      await runNow(key, title);
      await until("held schedule process", async () => (await log()).length === launchOffset + 1);
      const held = (await log())[launchOffset];
      const agent = (await schedule(key)).last_target_key;
      const agentPath = "/agents/" + agent;
      const queued = async () => (await api(agentPath + "/prompt-queue")).prompt_queue.entries;
      const state = async () => {
        const current = await schedule(key);
        return [current.status, current.last_status, current.last_error, current.run_count, current.skip_count,
          (await queued()).length, (await log()).length - launchOffset];
      };
      await row(key).getByRole("link", { name: "Open scheduled session" }).click();
      await page.locator("[data-conversation-marker=running]").waitFor();
      check(width, "initial occurrence starts one native process", await state(),
        ["scheduled", "started", null, 1, 0, 0, 1]);

      const commandBodies = [];
      let firstResponse;
      let replayResponse;
      await page.route(origin + runPath, async route => {
        commandBodies.push(route.request().postDataJSON());
        const upstream = await route.fetch();
        const receipt = { status: upstream.status(), body: await upstream.json() };
        if (!firstResponse) {
          firstResponse = receipt;
          return route.abort();
        }
        replayResponse = receipt;
        return route.fulfill({ response: upstream });
      });
      const runFromConversation = async () => {
        await agentScheduleMenu().click();
        await menuItem(page, "Run now").click();
      };
      await runFromConversation();
      await page.locator("#schedule-command-error").waitFor();
      check(width, "busy Run now returns the Original overlap response", firstResponse,
        { status: 409, body: { error: skipError } });
      check(width, "busy Run now skips without queueing or launching", await state(),
        ["scheduled", "skipped", "overlap", 1, 1, 0, 1]);

      const oldPid = server.pid;
      await server.stop();
      server = await host(root, new URL(origin).port);
      await page.reload();
      await page.locator("[data-conversation-marker=running]").waitFor();
      await runFromConversation();
      await result(skipError);
      check(width, "browser retried the same request after a host restart",
        [server.pid !== oldPid, commandBodies.length, commandBodies[0].client_request_id === commandBodies[1].client_request_id],
        [true, 2, true]);
      check(width, "overlap replay returns the same rejection and counts once",
        [replayResponse, (await schedule(key)).skip_count], [firstResponse, 1]);
      await api(path + "/resume-and-run", "POST", commandBodies[0], 409);
      await api(path + "/pause", "POST");
      const stopped = await api(path + "/resume-and-run", "POST", { client_request_id: randomUUID() }, 409);
      check(width, "busy Resume and run resumes the schedule and skips the occurrence", [stopped.error, await state()],
        [skipError, ["scheduled", "skipped", "overlap", 1, 2, 0, 1]]);

      const scheduleMenu = agentScheduleMenu();
      await scheduleMenu.click();
      const pendingPrompt = "Pending on scheduled session";
      const queuedFragment = page.waitForResponse(async response =>
        new URL(response.url()).pathname === "/ui/fragments/agents/" + agent && response.ok() &&
        (await response.text()).includes(pendingPrompt));
      const pending = await api(agentPath + "/messages", "POST", { prompt: pendingPrompt, delay: 3600,
        client_request_id: randomUUID() }, 202);
      const queue = page.locator("[data-task-queue]");
      await queuedFragment;
      check(width, "refresh keeps schedule actions open when the queue changes",
        await scheduleMenu.evaluate(node => node.closest("details").open), true);
      await scheduleMenu.click();
      await queue.waitFor();
      if (!(await queue.evaluate(element => element.open))) await queue.getByLabel("Queued messages", { exact: true }).click();
      await queue.locator(".task-queue-prompt").getByText(pendingPrompt, { exact: true }).waitFor();
      await api(path + "/refresh-session", "POST", undefined, 409);
      const busyPending = await api(runPath, "POST", { client_request_id: randomUUID() }, 409);
      check(width, "manual overlap preserves the existing pending prompt",
        [busyPending.error, await state(), (await queued()).map(entry => entry.id)],
        [skipError, ["scheduled", "skipped", "overlap", 1, 3, 1, 1], [pending.queue_entry.id]]);
      check(width, "the original process stays active", (await api(agentPath)).agent.pid, held.pid);

      await clock(root, "2031-03-10T09:12:00Z");
      daemonPid = (await api("/schedules/daemon/start", "POST", { interval: 1 }, 202)).pid;
      await until("daemon recorded the busy occurrence", async () => (await schedule(key)).skip_count === 4);
      await delay(2200);
      check(width, "due overlap skips once and advances the time", [(await schedule(key)).next_due_at, await state()],
        ["2031-03-10T09:14:00Z", ["scheduled", "skipped", "overlap", 1, 4, 1, 1]]);

      await api("/schedules", "POST", { ...base, key: "overlap-sibling", name: "Sibling fixture",
        message: "Hold fixture. Sibling target." }, 201);
      const sibling = await api("/schedules/overlap-sibling/run", "POST", {});
      await until("sibling also reached its fixture", async () => (await log()).length === launchOffset + 2);
      check(width, "separate schedule starts a different process in the same workspace",
        [sibling.started, sibling.agent.key !== agent, (await api("/agents/" + sibling.agent.key)).agent.running,
          (await log()).length - launchOffset], [true, true, true, 2]);
      await writeFile(join(workspace, "release-" + held.pid), "");
      await until("the original occurrence finished", async () => !(await api(agentPath)).agent.running);
      check(width, "the completion leaves the overlap result in place", (await schedule(key)).last_status, "skipped");

      const requestBody = { client_request_id: randomUUID() };
      const idleRun = await api(runPath, "POST", requestBody);
      await until("manual idle-target process", async () => (await log()).length === launchOffset + 3);
      const manual = (await log())[launchOffset + 2];
      check(width, "an idle target starts despite its pending prompt and busy sibling",
        [idleRun.started, idleRun.queued, manual.session === held.session,
          (await queued()).map(entry => entry.id), (await api("/agents/" + sibling.agent.key)).agent.running],
        [true, false, true, [pending.queue_entry.id], true]);
      await writeFile(join(workspace, "release-" + manual.pid), "");
      await until("manual idle-target result settled", async () => (await schedule(key)).last_status === "succeeded");
      const settled = await api(runPath, "POST", requestBody);
      check(width, "successful replay retains the first native run and occurrence",
        [settled.occurrence_id, settled.run_id, settled.replayed, (await log()).length - launchOffset],
        [idleRun.occurrence_id, idleRun.run_id, true, 3]);

      await clock(root, "2031-03-10T09:14:00Z");
      await until("automatic idle-target process", async () => (await log()).length === launchOffset + 4);
      check(width, "due run starts when only the sibling is active", await state(),
        ["scheduled", "started", null, 3, 4, 1, 4]);
      check(width, "the due run preserves the pending receipt and native session",
        [(await queued()).map(entry => entry.id), (await log())[launchOffset + 3].session],
        [[pending.queue_entry.id], held.session]);
      await api("/schedules/daemon/stop", "POST", undefined, 202);
      daemonPid = null;
      await writeFile(join(workspace, "release"), "");
      await until("both schedule processes finish", async () =>
        !(await api(agentPath)).agent.running && !(await api("/agents/" + sibling.agent.key)).agent.running, 30000);
      await operatorHolds({ width, page, root, api, schedule, log, open, runNow, base, setDaemonPid: pid => { daemonPid = pid; } });
    }
    check(width, "browser exceptions", errors, []);
    console.log(`${width}px Chrome ${browser.version()}: daily session ${firstKey} retained its real runs`);
  } finally {
    if (browser) await browser.close();
    if (daemonPid && server) {
      try { process.kill(daemonPid, "SIGCONT"); } catch (error) { if (error.code !== "ESRCH") throw error; }
      await api("/schedules/daemon/stop", "POST", undefined, 202).catch(() => {
        try { process.kill(daemonPid, "SIGTERM"); } catch (error) { if (error.code !== "ESRCH") throw error; }
      });
    }
    await writeFile(join(workspace, "release"), "").catch(error => { if (error.code !== "ENOENT") throw error; });
    if (server) await server.stop();
    await rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 80 });
  }
}

(async () => {
  try {
    for (const width of widths) await exercise(width);
  } finally {
    const output = process.env.SCHEDULE_EXECUTION_EVIDENCE;
    if (output) {
      await mkdir(output, { recursive: true });
      await writeFile(join(output, "plan.json"), JSON.stringify(plan, null, 2) + "\n");
      await writeFile(join(output, "observations.json"), JSON.stringify(observations, null, 2) + "\n");
    }
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
