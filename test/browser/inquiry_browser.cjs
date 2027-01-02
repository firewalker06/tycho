"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { codexFixture } = require("../support/codex_fixture.cjs");

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const [target, input] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(target) && input,
  "Usage: inquiry_browser.cjs --original REPOSITORY | --ruby SERVER_RB | --binary EXECUTABLE");
const original = target === "--original";
const liveRefresh = process.argv.includes("--live-refresh");
assert(!liveRefresh || !original, "Use the integrated host for live refresh");
const product = path.resolve(input);
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gemPath = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
const question = "Which settings should the next run use?";
const cases = [[1440, 900], [390, 844]];
const attachmentName = "inquiry-note.txt";
const attachmentBytes = Buffer.from("Synthetic inquiry attachment proof.\n");

async function freePort() {
  const server = net.createServer().listen(0, "127.0.0.1");
  await once(server, "listening");
  const { port } = server.address();
  await new Promise(resolve => server.close(resolve));
  return port;
}

async function runTrial(browser, root, source, width, height) {
  const dir = path.join(root, String(width));
  const home = path.join(dir, "home");
  const state = path.join(dir, "state");
  const workspace = path.join(dir, "atlas");
  for (const name of [dir, home, state, workspace]) fs.mkdirSync(name, { mode: 0o700 });
  const token = randomUUID();
  const codex = path.join(dir, "codex");
  fs.copyFileSync(path.join(__dirname, "../fixtures/inquiry_codex.rb"), codex);
  fs.chmodSync(codex, 0o700);
  const projects = [{ key: "atlas", name: "Atlas", path: workspace, agent: "codex" }];
  const config = path.join(dir, "hq.yml");
  const schedules = path.join(dir, "schedules.yml");
  fs.writeFileSync(config, JSON.stringify({ projects }));
  fs.writeFileSync(schedules, "schedules: []\n");
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({ projects }));
  const port = await freePort();
  const origin = "http://127.0.0.1:" + port;
  const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json", Connection: "close" };
  async function request(route, body, key = token) {
    const auth = { ...headers, Authorization: "Bearer " + key };
    const method = body === undefined ? "GET" : "POST";
    const response = await fetch(origin + route, {
      method, headers: auth,
      body: body === undefined ? undefined : JSON.stringify(body), signal: AbortSignal.timeout(7000),
    }).catch(error => { throw Error(method + " " + route + " failed: " + (error.cause?.code || error.name)); });
    return [response.status, await response.json()];
  }
  const env = { HOME: home, TMPDIR: dir, PATH: toolPath };
  const command = original ? [ruby, path.join(source, "test/browser/project_creation_server.rb"),
    "serve", "--host", "127.0.0.1", "--port", String(port)] : target === "--ruby" ? [ruby, product] : [product];
  if (original) Object.assign(env, {
    TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_LOGS_ROOT: path.join(state, "logs"),
    TYCHO_CONFIG_PATH: config, TYCHO_SCHEDULES_PATH: schedules, TYCHO_REMOTE_TOKEN: token,
    TYCHO_CODEX_BIN: codex, TYCHO_GH_BIN: "/usr/bin/false", GEM_PATH: gemPath,
  });
  else Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: codex });
  const harness = original ? "codex" : codexFixture(state, ruby, codex, env);
  let child, closed;
  async function start() {
    const log = fs.openSync(path.join(dir, "server.log"), "a");
    try { child = spawn(command[0], command.slice(1), { cwd: source || dir, env, stdio: ["ignore", log, log] }); }
    finally { fs.closeSync(log); }
    closed = new Promise(resolve => child.once("close", resolve));
    for (let attempt = 0; attempt < 220; attempt++) {
      assert(child.exitCode === null && !child.signalCode, "Fixture host exited during startup");
      const reply = await request("/projects").catch(() => null);
      if (reply?.[0] === 200) {
        assert.deepEqual(reply[1].projects.map(project => project.path), [workspace]);
        return;
      }
      await delay(100);
    }
    throw Error("Fixture host did not start");
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 5000);
    try { await closed; } finally { clearTimeout(timer); child = null; }
  }
  async function waitFor(test, description) {
    for (let attempt = 0; attempt < 220; attempt++) {
      const value = await test();
      if (value) return value;
      await delay(100);
    }
    throw Error(description);
  }
  const launches = () => fs.readFileSync(path.join(workspace, "inquiry-launches.jsonl"), "utf8").trim().split("\n").map(JSON.parse);
  async function checkNoStart() {
    fs.rmSync(path.join(workspace, "hold-inquiry-resume"), { force: true });
    const before = fs.existsSync(path.join(workspace, "inquiry-launches.jsonl")) ? launches().length : 0;
    const [, extra] = await request("/agents", {
      project_key: "atlas", name: "Save only probe", prompt: "Ask the no-start fixture question",
      template_key: "custom", agent: harness, start: true, client_request_id: randomUUID(),
    });
    const target = "/agents/" + encodeURIComponent(extra.agent.key);
    const detail = async () => (await request(target))[1].agent;
    const initial = await waitFor(async () => {
      const data = await detail();
      return data.latest_inquiry && data.awaiting_input && data;
    }, "No-start worker did not produce an inquiry");
    await stop();
    await start();
    const waiting = await detail();
    assert.equal(waiting.awaiting_input, true);
    assert.equal(waiting.latest_inquiry.id, initial.latest_inquiry.id);
    assert.equal(waiting.current_run_id, initial.current_run_id);
    const queuedText = "Queued instruction saved with the answer.";
    assert.equal((await request(target + "/messages", {
      prompt: queuedText, delay: 0, start: false, client_request_id: randomUUID(),
    }))[0], 202);
    const queue = async () => (await request(target + "/prompt-queue"))[1].prompt_queue;
    const beforeQueue = await queue();
    const id = initial.latest_inquiry.id;
    const noStart = {
      answer: JSON.stringify({ title: "Atlas", count: 1, ratio: 0.5, allowed: false, city: "Tokyo", regions: ["Tokyo"] }),
      start: false, response_mode: "answer_receipt", client_request_id: randomUUID(),
      expected_server_id: original ? initial.delegation.server_id : initial.inquiry_server_id,
      intent_created_at: new Date().toISOString(),
    };
    const answer = target + "/inquiries/" + id + "/answer";
    const [saveStatus, saved] = await request(answer, noStart);
    const [replayStatus, replay] = await request(answer, noStart);
    const afterSave = await detail();
    const afterQueue = await queue();
    const afterSaveProcesses = launches().length - before;
    const [startStatus] = await request(target + "/start", { client_request_id: randomUUID() });
    const afterStart = await detail();
    const entryIds = afterQueue.entries.map(entry => entry.id);
    const batchId = afterQueue.queue_work.batch_id || afterQueue.queue_work.id;
    assert(batchId);
    await stop();
    await start();
    assert.equal((await detail()).current_run_id, initial.current_run_id);
    const restartedBatch = (await queue()).queue_work;
    assert.equal(restartedBatch.batch_id || restartedBatch.id, batchId);
    const [processStatus, processed] = await request(target + "/prompt-queue/process", {
      entry_ids: entryIds, expected_entry_ids: entryIds, client_request_id: randomUUID(),
    });
    assert.equal(saveStatus, 200);
    assert.equal(replayStatus, 200);
    assert.equal(saved.answer_receipt.start_result, "not_requested");
    assert.equal(replay.answer_receipt.replayed, true);
    assert.equal(replay.answer_receipt.client_request_id, saved.answer_receipt.client_request_id);
    assert.equal(afterSaveProcesses, 1);
    assert.equal(afterSave.run_count, 1);
    assert.equal(afterSave.current_run_id, initial.current_run_id);
    assert.equal(afterStart.run_count, 1);
    assert.deepEqual(entryIds, beforeQueue.entries.map(entry => entry.id));
    assert.equal(afterQueue.entries[0].state, "input_required");
    assert.equal(afterQueue.queue_work.state, "in_progress");
    if (!original) assert.equal(afterQueue.can_resume, false);
    assert.equal(processStatus, 200);
    const settled = await waitFor(async () => {
      const data = await detail();
      return launches().length === before + 2 && data.run_count === 2 && !data.running &&
        (data.summary || data.last_summary) === "Inquiry resume received." && data;
    }, "Process queued work did not resume the saved answer").catch(async error => {
      const agent = await detail();
      const attempts = fs.readFileSync(path.join(workspace, "inquiry-attempts.jsonl"), "utf8")
        .trim().split("\n").map(line => {
          const args = JSON.parse(line).args;
          return { command: args.slice(0, 2), selector: args.at(-1) === "-" ? "stdin" : "argv",
            hasJson: args.includes("--json"), expectedThread: args.includes("inquiry-proof-thread"),
            separator: args.indexOf("--") === args.length - 2 };
        });
      throw Error(error.message + " " + JSON.stringify({
        status: agent.status, queue: (await queue()).processing,
        processReply: { status: processed.status, summary: processed.agent?.summary, started: processed.agent?.running },
        summary: agent.summary || agent.last_summary, exitCode: agent.last_exit_code, attempts,
        inputError: fs.existsSync(path.join(workspace, "inquiry-input-error.txt")) ?
          fs.readFileSync(path.join(workspace, "inquiry-input-error.txt"), "utf8") : null,
      }), { cause: error });
    });
    const finalQueue = await queue();
    const history = (await request(target + "/conversation"))[1];
    const blocks = Array.isArray(history) ? history : history.conversation;
    const reads = blocks.filter(item => item.kind === "queue_read" || item.metadata?.queue_read);
    const outcomes = reads.map(read => read.metadata?.queue_work_dispositions || read.metadata?.prompt_queue_entries);
    console.log(JSON.stringify({ mode: "no-start proof", original, saveStatus, replayStatus, startStatus,
      processStatus, initial: initial.current_run_id, saved: afterSave.current_run_id, final: settled.current_run_id,
      status: afterSave.status, queue: afterQueue.queue_work?.state, readCount: reads.length, launches: launches().length - before,
      result: settled.summary || settled.last_summary, outcomes }));
    assert.equal(reads.length, 1);
    assert.equal(reads[0].metadata.queue_work_batch_id, batchId);
    const [lateStatus, late] = await request(answer, noStart);
    assert.equal(lateStatus, 200);
    assert.equal(late.answer_receipt.replayed, true);
    assert.equal(late.answer_receipt.start_result, "not_requested");
    assert.equal(late.answer_receipt.client_request_id, saved.answer_receipt.client_request_id);
    assert.notEqual(settled.current_run_id, initial.current_run_id);
    assert.equal(launches().length - before, 2);
    assert(launches().at(-1).input.includes(queuedText));
    assert.match(launches().at(-1).input, /"title":\s*"Atlas"/);
    assert.deepEqual(finalQueue.entries, []);
    assert.equal(Object.values(outcomes[0])[0].outcome, "completed");
    console.log(JSON.stringify({
      mode: "no-start", saveStatus, replayStatus, startStatus, processStatus, status: afterSave.status,
      counts: [initial.run_count, afterSave.run_count, afterStart.run_count, settled.run_count],
      processesOnSave: afterSaveProcesses, waitingRestart: true, stableRunOnSave: true,
      differentRunOnProcess: true, stableEntry: true,
      states: [beforeQueue.entries[0]?.state, afterQueue.entries[0]?.state], batchState: afterQueue.queue_work?.state,
      disposition: outcomes.map(items => Array.isArray(items) ? items.map(item => item.state) : Object.values(items || {}).map(item => item.outcome)),
    }));
  }

  async function checkLegacyNoStart() {
    const before = launches().length;
    const [, created] = await request("/agents", {
      project_key: "atlas", name: "Legacy save probe", agent: harness, prompt: "Ask the legacy fixture question", start: true,
      client_request_id: randomUUID(),
    });
    const target = "/agents/" + encodeURIComponent(created.agent.key);
    const detail = async () => (await request(target))[1].agent;
    const initial = await waitFor(async () => {
      const data = await detail();
      return data.latest_inquiry && data;
    }, "Legacy worker did not produce an inquiry");
    const input = "Legacy answer saved from the public endpoint.";
    const [savedStatus, saved] = await request(target + "/inquiries/" + initial.latest_inquiry.id + "/answer",
      { answer: input, start: false });
    assert.equal(savedStatus, 200);
    assert.equal(saved.answer_receipt, undefined);
    assert.equal(saved.agent.current_run_id, initial.current_run_id);
    assert.equal(saved.agent.run_count, 1);
    assert.equal(launches().length - before, 1);
    const [startStatus] = await request(target + "/start", { client_request_id: randomUUID() });
    assert.equal(startStatus, 200);
    const complete = await waitFor(async () => {
      const data = await detail();
      return launches().length === before + 2 && data.run_count === 2 && !data.running &&
        (data.summary || data.last_summary) === "Inquiry resume received." && data;
    }, "Legacy manual Start did not deliver the answer");
    assert.notEqual(complete.current_run_id, initial.current_run_id);
    assert(launches().at(-1).input.includes(input));
    console.log(JSON.stringify({ mode: "legacy no-start", savedStatus, startStatus,
      counts: [initial.run_count, saved.agent.run_count, complete.run_count], stableRunOnSave: true, resumes: 1 }));
  }

  async function checkImmediateStart() {
    const before = launches().length;
    const [, created] = await request("/agents", {
      project_key: "atlas", name: "Immediate answer probe", agent: harness, prompt: "Ask the immediate fixture question", start: true,
      client_request_id: randomUUID(),
    });
    const target = "/agents/" + encodeURIComponent(created.agent.key);
    const detail = async () => (await request(target))[1].agent;
    const initial = await waitFor(async () => {
      const agent = await detail();
      return agent.latest_inquiry && agent.awaiting_input && agent;
    }, "Immediate answer worker did not produce an inquiry");
    const answer = target + "/inquiries/" + initial.latest_inquiry.id + "/answer";
    const intent = {
      answer: JSON.stringify({ title: "Immediate", count: 0, ratio: 0, allowed: false, city: "Tokyo", regions: ["Tokyo"] }),
      start: true, response_mode: "answer_receipt", client_request_id: randomUUID(),
      expected_server_id: original ? initial.delegation.server_id : initial.inquiry_server_id,
      intent_created_at: new Date().toISOString(),
    };
    const [status, saved] = await request(answer, intent);
    assert.equal(status, 200);
    assert.equal(saved.answer_receipt.start_result, "started");
    const resumeId = original ? saved.agent.current_run_id : saved.answer_receipt.run_id;
    assert(resumeId && resumeId !== initial.current_run_id);
    const finished = await waitFor(async () => {
      const agent = await detail();
      return !agent.running && (agent.summary || agent.last_summary) === "Inquiry resume received." && agent;
    }, "The immediate answer did not produce its result");
    assert.equal(finished.run_count, 2);
    assert.equal(finished.current_run_id, resumeId);
    await stop();
    await start();
    const [replayStatus, replay] = await request(answer, intent);
    assert.equal(replayStatus, 200);
    assert.equal(replay.answer_receipt.replayed, true);
    assert.equal(replay.answer_receipt.client_request_id, intent.client_request_id);
    assert.equal(original ? replay.agent.current_run_id : replay.answer_receipt.run_id, resumeId);
    const calls = launches().slice(before);
    assert.deepEqual(calls.map(call => call.resume), [false, true]);
    assert.equal(calls[0].session, calls[1].session);
    assert.match(calls[1].input, /"title":\s*"Immediate"/);
    console.log(JSON.stringify({ mode: "immediate start", status, replayStatus, counts: [initial.run_count, finished.run_count],
      stableReceiptRunId: true, nativeResumes: 1 }));
  }

  if (!browser) {
    try { await start(); await checkNoStart(); await checkLegacyNoStart(); await checkImmediateStart(); }
    catch (error) {
      console.error(fs.readFileSync(path.join(dir, "server.log"), "utf8").slice(-3800));
      throw error;
    }
    finally { await stop(); }
    return;
  }
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", isMobile: width === 390, hasTouch: width === 390,
    serviceWorkers: "block" });
  await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
  context.setDefaultTimeout(15000);
  const page = await context.newPage();
  let liveFrames = 0;
  page.on("websocket", socket => {
    if (new URL(socket.url()).pathname === "/live") socket.on("framereceived", frame => {
      if (String(frame.payload).includes('action="tycho_state"')) liveFrames++;
    });
  });
  const pageErrors = [];
  page.on("pageerror", error => pageErrors.push(error.message));
  page.on("dialog", dialog => dialog.accept());
  const overflowByState = {};
  const capture = async name => {
    if (process.env.INQUIRY_EVIDENCE) {
      fs.mkdirSync(process.env.INQUIRY_EVIDENCE, { recursive: true });
      await page.screenshot({ path: path.join(process.env.INQUIRY_EVIDENCE, width + "-" + name + ".png") });
    }
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    overflowByState[name] = overflow;
    assert(overflow <= 1, name + " horizontal overflow: " + overflow);
  };

  try {
    await start();
    const openProtectedBatchFirst = !original && width === 390;
    const [created, response] = await request("/agents", {
      project_key: "atlas", name: "Inquiry check", prompt: "Ask the fixture questions",
      template_key: "custom", agent: harness, start: !openProtectedBatchFirst, client_request_id: randomUUID(),
    });
    assert([200, 201].includes(created), "Create returned " + created + " " + response.error);
    const agentPath = "/agents/" + encodeURIComponent(response.agent.key);
    const queuePath = agentPath + "/prompt-queue";
    const promptRequest = { prompt: "Synthetic queued instruction from the browser integration trial.",
      start: false, client_request_id: randomUUID() };
    let queueEntries, initialBatch, scheduled;
    const enqueue = (source, message, requestId) => JSON.parse(execFileSync(ruby, [
      "-r", path.resolve(__dirname, "../../app/agent_runs.rb"), "-e", `
        runs = TnextAgentRuns.new(ARGV[0], ARGV[1], JSON.parse(ARGV[2]))
        options = { prompt: ARGV[5], request_id: ARGV[6] }
        if ARGV[4] == "enqueue_scheduled"
          options[:schedule_key] = "inquiry-test-schedule"
        else
          options[:payload] = { "message" => "Recorded protected data" }
        end
        puts JSON.generate(runs.public_send(ARGV[4], ARGV[3], **options))
      `, state, codex, JSON.stringify(command), response.agent.key, source, message, requestId,
    ], { env, encoding: "utf8" }));
    const scheduleReceipt = () => enqueue("enqueue_scheduled", "Synthetic scheduled occurrence.", "inquiry-occurrence-1");
    async function queueInputs() {
      const [status, ordinary] = await request(agentPath + "/messages", promptRequest);
      assert.equal(status, 202);
      assert.equal(ordinary.queued, true);
      const protectedEntry = enqueue("enqueue_delegated_reply", "Synthetic protected report text.", "report-before-answer");
      scheduled = scheduleReceipt();
      assert.deepEqual([protectedEntry.queue_entry.source, scheduled.queue_entry.source], ["delegation_callback", "schedule"]);
      queueEntries = [ordinary.queue_entry.id, protectedEntry.queue_entry.id, scheduled.queue_entry.id];
    }
    if (openProtectedBatchFirst) {
      await queueInputs();
      const [started, selection] = await request(queuePath + "/process", {
        expected_entry_ids: queueEntries, entry_ids: queueEntries, client_request_id: randomUUID(),
      });
      assert.equal(started, 200);
      assert.deepEqual(selection.processed_entry_ids, queueEntries);
    }
    const detail = async () => {
      const [status, body] = await request(agentPath);
      assert.equal(status, 200);
      return body.agent || body;
    };
    const waiting = await waitFor(async () => {
      const agent = await detail();
      return agent.latest_inquiry && agent.awaiting_input && agent;
    }, "Worker did not produce a waiting inquiry");
    const id = waiting.latest_inquiry.id;
    const serverId = original ? waiting.delegation.server_id : waiting.inquiry_server_id;
    const answerPath = agentPath + "/inquiries/" + id + "/answer";
    const expected = {
      title: "Atlas", notes: "First line\nSecond line", ratio: 1.25, count: 0, allowed: false,
      city: "Tokyo", regions: ["Jakarta, Indonesia", "Tokyo"], user_feedback: "Keep the public labels.",
    };
    const intent = answer => ({ answer: JSON.stringify(answer), feedback: answer.user_feedback, start: true,
      response_mode: "answer_receipt", expected_server_id: serverId,
      client_request_id: randomUUID(), intent_created_at: new Date().toISOString(),
    });
    assert(id);
    assert.equal(waiting.latest_inquiry.message, question);
    assert.equal(launches().length, 1);
    assert.equal(launches()[0].resume, false);

    if (!original) {
      if (openProtectedBatchFirst) initialBatch = waiting.prompt_queue.queue_work;
      else await queueInputs();
      const [queueStatus, queue] = await request(queuePath);
      assert.equal(queueStatus, 200);
      assert.equal(queue.prompt_queue.processing.state, "inquiry");
      assert.deepEqual(queue.prompt_queue.entries.map(entry => entry.id), queueEntries);
      for (const action of ["/retry", "/discard", "/process"]) {
        const [blocked] = await request(queuePath + action, {
          expected_entry_ids: queueEntries, entry_ids: queueEntries, reason: "Fixture must not discard a protected batch",
        });
        assert.equal(blocked, 409);
      }
    }

    assert.equal(waiting.awaiting_input, true);
    await stop();
    await start();
    assert.equal((await detail()).latest_inquiry.id, id);
    await page.goto(origin + "/ui#now");
    if (original) {
      await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    } else {
      const script = await page.locator('script[src^="/ui-helpers.js?v="]').getAttribute("src");
      const asset = await fetch(origin + script);
      assert.equal(asset.status, 200);
      assert.equal(asset.headers.get("x-tycho-asset-version"), new URL(origin + script).searchParams.get("v"));
      assert.match(asset.headers.get("content-type"), /javascript/);
    }
    await page.getByLabel("Remote token", { exact: true }).fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    const answerNext = page.getByText("Answer next", { exact: true });
    await answerNext.waitFor();
    await capture("now");
    await answerNext.click();
    await page.waitForURL(/#agent\//);
    if (width === 390) {
      const disclosure = page.locator(original ? ".mobile-inquiry > summary" : "#inquiry-disclosure");
      await disclosure.waitFor();
      await capture("disclosure");
      await disclosure.focus();
      await page.keyboard.press("Enter");
    }
    const form = page.locator("#inquiry-form");
    const title = form.getByRole("textbox", { name: /^Project title/ });
    await title.waitFor();
    await form.getByText("Use the public project name.").waitFor();
    const formGeometry = () => form.evaluate(node => {
      const box = node.getBoundingClientRect();
      const dialog = node.closest("dialog[open], [aria-modal=true]");
      const viewport = dialog?.getBoundingClientRect();
      return { width: Math.round(box.width), height: Math.round(box.height), modal: Boolean(dialog),
        ...(viewport && { dialogBounds: [viewport.x, viewport.y, viewport.width, viewport.height].map(Math.round) }) };
    });
    const firstOpen = await formGeometry();
    await title.fill("Atlas");
    await capture("inline");
    if (!original && width === 1440) {
      const checkPanel = async kind => {
        await page.locator("#agent-pane-" + kind).waitFor();
        await page.locator("#agent-pane-conversation").waitFor();
        assert.equal(await title.inputValue(), "Atlas");
        const bounds = await form.evaluate(node => {
          const conversation = node.closest("#task-conversation").getBoundingClientRect();
          const panel = node.closest("[data-inquiry-editor]").getBoundingClientRect();
          const question = node.querySelector(".inquiry-banner").getBoundingClientRect();
          const send = node.querySelector("button[type=submit]").getBoundingClientRect();
          const pane = node.closest("[data-agent-pane]").getBoundingClientRect();
          return {
            left: Math.round(panel.left - conversation.left),
            right: Math.round(conversation.right - panel.right),
            questionVisible: question.top >= pane.top && question.bottom <= pane.bottom,
            sendVisible: send.top >= pane.top && send.bottom <= pane.bottom,
          };
        });
        assert.deepEqual(bounds, { left: 0, right: 0, questionVisible: true, sendVisible: true }, kind);
      };
      await page.setViewportSize({ width: 1360, height });
      await checkPanel("conversation");
      await page.locator("#task-summary-link").click();
      await checkPanel("summary");
      await capture("summary");
      await page.setViewportSize({ width: 900, height: 500 });
      await checkPanel("summary");
      await capture("short");
      await page.locator("#task-focus-toggle").click();
      await checkPanel("focus");
      await capture("focus");
      await page.setViewportSize({ width, height });
      await checkPanel("focus");
      await page.locator("#task-focus-toggle").click();
      await page.locator("#task-summary-link").click();
      await page.locator("#agent-pane-summary").waitFor({ state: "hidden" });
      await checkPanel("conversation");
    }
    const expand = page.getByRole("button", { name: /Open full-screen inquiry|Expand answer editor to panel height/ });
    await expand.focus();
    await page.keyboard.press("Enter");
    await page.getByRole("button", { name: /Close full-screen inquiry|Collapse answer editor/ }).waitFor();
    assert.equal(await title.inputValue(), "Atlas");
    if (width === 390) {
      await page.waitForFunction(() => document.activeElement.matches("#inquiry-form input[type=text]"));
      await page.keyboard.press("Tab");
      assert(await form.getByRole("textbox", { name: /^Extra notes/ }).evaluate(node => node === document.activeElement));
    }
    const expandedGeometry = await formGeometry();
    if (width === 390) {
      assert(expandedGeometry.modal && expandedGeometry.height >= height - 30);
      assert.deepEqual(expandedGeometry.dialogBounds, [0, 0, width, height]);
    }
    else assert(expandedGeometry.height > firstOpen.height, "Desktop expansion must add editor space");
    await capture("expanded");
    if (!original) {
      const group = form.getByRole("group", { name: /Regions/ });
      const boxes = group.getByRole("checkbox");
      assert.equal(await boxes.count(), 2);
      await group.evaluate(node => {
        const label = node.querySelector("label");
        const box = label.querySelector("input");
        if (getComputedStyle(node).flexWrap !== "wrap" || getComputedStyle(label).borderWidth !== "0px" ||
            label.offsetHeight < 44 || box.offsetWidth !== 20 || box.offsetHeight !== 20) {
          throw Error("Expected one wrapping field with 44px labels and 20px checkboxes");
        }
        const text = label.lastChild;
        const value = text.data;
        text.data = value.repeat(20);
        const fits = node.scrollWidth <= node.clientWidth;
        text.data = value;
        if (!fits) throw Error("Long option overflows the group");
      });
      await boxes.first().focus();
      await page.keyboard.press("Space");
      await page.keyboard.press("Tab");
      await page.keyboard.press("Space");
      assert(await boxes.first().isChecked() && await boxes.last().isChecked());
    }
    let liveEditor;
    if (liveRefresh) {
      await page.bringToFront();
      await waitFor(() => liveFrames > 0, "Protected stream did not deliver its first update");
      const notes = form.getByRole("textbox", { name: /^Extra notes/ });
      const value = "  Unsent answer across live refresh  ";
      await notes.fill(value);
      await notes.evaluate(node => {
        window.fixtureInquiryInput = node;
        node.setSelectionRange(4, 13);
      });
      const hash = new URL(page.url()).hash;
      const before = liveFrames;
      const rename = await fetch(origin + "/projects/atlas", {
        method: "PATCH", headers, body: JSON.stringify({ name: "Atlas live refreshed" }), signal: AbortSignal.timeout(6000),
      });
      assert.equal(rename.status, 200);
      await page.locator("#connection-text").filter({ hasText: "Atlas live refreshed" }).waitFor();
      assert.equal(await form.locator(".inquiry-choices input:checked").count(), 2);
      assert(liveFrames > before, "The inquiry refresh did not receive the protected stream update");
      liveEditor = await notes.evaluate(node => ({
        retained: node === window.fixtureInquiryInput,
        focused: node === document.activeElement,
        selection: [node.selectionStart, node.selectionEnd],
        value: node.value,
        expanded: matchMedia("(max-width: 640px)").matches ? node.closest("dialog")?.open === true :
          node.closest("[data-inquiry-editor]")?.dataset.expanded === "true",
      }));
      assert.deepEqual(liveEditor, { retained: true, focused: true, selection: [4, 13], value, expanded: true });
      liveEditor.route = new URL(page.url()).hash === hash;
      assert(liveEditor.route);
      const boxes = form.getByRole("group", { name: /Regions/ }).getByRole("checkbox");
      await boxes.first().focus();
      await page.keyboard.press("Tab");
      assert(await boxes.last().evaluate(box => box === document.activeElement));
    }
    if (width === 390) await page.keyboard.press("Escape");
    else await page.getByRole("button", { name: /Close full-screen inquiry|Collapse answer editor/ }).click();
    await expand.waitFor();
    if (!original && width === 390) assert(await expand.evaluate(node => node === document.activeElement));
    else await page.waitForFunction(() => document.activeElement.matches("#inquiry-form input[type=text]"));
    const collapsedGeometry = await formGeometry();
    assert.equal(collapsedGeometry.height, firstOpen.height);
    await capture("collapsed");
    const dismissResponse = page.waitForResponse(reply => reply.request().method() === "POST" && reply.url().endsWith("/dismiss"));
    await page.getByTitle("Inquiry actions", { exact: true }).click();
    await page.getByRole("menuitem", { name: "Dismiss inquiry" }).click();
    assert.equal((await dismissResponse).status(), 200);
    await waitFor(async () => (await detail()).suspended_inquiry?.id === id, "Dismiss did not retain the inquiry ID");
    await title.waitFor({ state: "hidden" });
    await capture("dismissed");
    const dismissedIntent = intent(expected);
    const dismissedAnswer = await request(answerPath, dismissedIntent);
    const dismissedReplay = await request(answerPath, dismissedIntent);
    const dismissalProtocol = { status: dismissedAnswer[0], bound: Boolean(dismissedAnswer[1].answer_rejection),
      error: dismissedAnswer[1].error, replayStatus: dismissedReplay[0] };
    assert.equal(dismissedAnswer[0], 200);
    assert.equal(dismissedAnswer[1].answer_rejection.client_request_id, dismissedIntent.client_request_id);
    assert.equal(dismissedReplay[0], 200);
    assert.deepEqual(dismissedReplay[1].answer_rejection, dismissedAnswer[1].answer_rejection);
    assert.equal((await request(answerPath, { answer: "Legacy reply", start: false }))[0], 409);
    if (!original) {
      await stop();
      await start();
      assert.equal((await detail()).suspended_inquiry.id, id);
      await page.goto(origin + "/ui#now");
      await page.waitForURL(/#now$/);
      await answerNext.waitFor({ state: "hidden" });
      await page.goto(origin + "/ui#agent/" + encodeURIComponent(response.agent.key));
      await page.getByTitle("Inquiry actions", { exact: true }).waitFor();
    }
    await page.getByTitle("Inquiry actions", { exact: true }).click();
    const restoreResponse = page.waitForResponse(reply => reply.request().method() === "POST" && reply.url().endsWith("/restore"));
    await page.getByRole("menuitem", { name: "Restore inquiry" }).click();
    assert.equal((await restoreResponse).status(), 200);
    await waitFor(async () => (await detail()).latest_inquiry?.id === id, "Restore did not retain the inquiry ID");
    if (width === 390) {
      const disclosure = page.locator(original ? ".mobile-inquiry > summary" : "#inquiry-disclosure");
      await disclosure.waitFor();
      if (!await title.isVisible()) await disclosure.click();
    }
    await title.waitFor();
    await capture("restored");
    const submit = form.getByRole("button", { name: "Send answer" });
    const count = form.getByRole("spinbutton", { name: /^Item count/ });
    async function fillAnswer() {
      await title.fill(expected.title);
      await form.getByRole("textbox", { name: /^Extra notes/ }).fill(expected.notes);
      await form.getByRole("spinbutton", { name: /^Ratio/ }).fill(String(expected.ratio));
      await form.getByRole("combobox", { name: /^Allowed/ }).selectOption({ label: "No" });
      await form.getByRole("combobox", { name: /^City/ }).selectOption({ label: expected.city });
      for (const region of expected.regions) await form.getByRole("checkbox", { name: region, exact: true }).check();
      await form.getByRole("textbox", { name: /^Leave feedback/ }).fill(expected.user_feedback);
      await count.fill("1.5");
      assert(await submit.isEnabled(), "A nonempty fractional integer enables Send");
      await count.fill("0");
      assert(await submit.isEnabled(), "False, zero and all valid choices must enable send");
    }
    assert(await submit.isDisabled(), "Required fields must block send");
    await fillAnswer();
    if (!original) {
      const regions = form.getByRole("group", { name: /Regions/ });
      const boxes = regions.getByRole("checkbox");
      await boxes.first().uncheck();
      await boxes.last().uncheck();
      assert(await submit.isDisabled(), "Regions requires at least one choice");
      await boxes.first().check();
      await boxes.last().check();
      assert(await submit.isEnabled());
    }
    const feedback = form.getByRole("textbox", { name: /^Leave feedback/ });
    const notes = form.getByRole("textbox", { name: /^Extra notes/ });
    await feedback.fill("");
    await notes.fill("");
    assert(await submit.isEnabled(), "Optional fields must allow an empty value");
    await feedback.fill(expected.user_feedback);
    await notes.fill(expected.notes);

    const locator = "**" + answerPath;
    const failures = [];
    await page.route(locator, async route => {
      const body = route.request().postDataJSON();
      failures.push(body);
      if (failures.length === 1) {
        await route.fulfill({ status: 403, json: { error: "Answer permission is required." } });
      } else {
        await route.fulfill({ json: { answer_receipt: { version: 1, accepted: true, agent_key: response.agent.key,
          inquiry_id: randomUUID(), server_id: serverId, client_request_id: body.client_request_id } } });
      }
    }, { times: 2 });
    const retry = page.getByRole("button", { name: "Retry", exact: true }).filter({ visible: true }).first();
    const remove = page.getByRole("button", { name: "Remove", exact: true }).filter({ visible: true }).first();
    const ensureInquiryOpen = async () => {
      if (width !== 390) return;
      const disclosure = page.locator(original ? ".mobile-inquiry > summary" : "#inquiry-disclosure");
      if (await disclosure.isVisible() && !await title.isVisible()) await disclosure.click();
    };
    await submit.click();
    await page.getByText("Failed to submit answer, retry or remove").first().waitFor({ state: "attached" });
    if (!original) await page.getByRole("alert").getByText("Answer permission is required.").waitFor();
    await ensureInquiryOpen();
    await retry.click();
    await waitFor(() => failures.length === 2, "The browser Retry did not replay the request");
    assert.deepEqual(failures[1], failures[0]);
    await page.getByText("Failed to submit answer, retry or remove").first().waitFor({ state: "attached" });
    await ensureInquiryOpen();
    await retry.waitFor();
    await remove.click();
    await ensureInquiryOpen();
    await submit.waitFor();
    await page.waitForFunction(() => document.querySelector("#inquiry-form input[type=text]")?.value === "");
    assert.equal(launches().length, 1);
    await fillAnswer();

    const invalid = intent({ ...expected, count: 1.5, regions: ["Not a choice"], allowed: "false" });
    if (!original) {
      assert.equal((await request(answerPath, intent(expected), "wrong-token"))[0], 401);
      assert.equal((await request(answerPath, { ...intent(expected), parent_agent_key: "atlas-parent" }))[0], 403);
      assert.equal((await request(answerPath, { ...intent(expected), expected_server_id: randomUUID() }))[0], 409);
      assert((await request(agentPath + "/inquiries/" + randomUUID() + "/answer", intent(expected)))[1].answer_rejection);
      assert.equal((await request(answerPath, { ...intent(expected), intent_created_at: "2026-01-01T00:00:00Z" }))[0], 409);
      const [status, rejected] = await request(answerPath, invalid);
      assert.equal(status, 200);
      assert.equal(rejected.answer_rejection.client_request_id, invalid.client_request_id);
      assert.deepEqual(Object.keys(rejected.field_errors).sort(), ["allowed", "count", "regions"]);
      assert.equal((await request(answerPath, invalid))[1].error, rejected.error);
      assert.equal((await request(answerPath, { ...invalid, answer: JSON.stringify(expected) }))[0], 409);
      assert.equal((await detail()).latest_inquiry.id, id);
      assert.equal(launches().length, 1);

      const storageKey = "tycho-next.inquiry:" + response.agent.key;
      await page.evaluate(key => localStorage.setItem(key, '{broken'), storageKey);
      await page.reload();
      await page.getByText("The saved answer cannot be read. Remove it to continue.").waitFor();
      await page.getByRole("button", { name: "Remove", exact: true }).click();
      if (width === 390) await page.locator("#inquiry-disclosure").click();
      await fillAnswer();

      let rejectedBody;
      await page.route(locator, async route => {
        rejectedBody = route.request().postDataJSON();
        const postData = { ...rejectedBody, answer: JSON.stringify({ ...expected, count: 1.5 }) };
        await route.fulfill({ response: await route.fetch({ postData }) });
      }, { times: 1 });
      await submit.click();
      await page.getByText("Correct the marked fields.", { exact: true }).waitFor();
      if (width === 390 && !await count.isVisible()) await page.locator("#inquiry-disclosure").click();
      await form.getByText("Enter a whole number.", { exact: true }).waitFor();
      await count.fill("1");
      await count.fill("0");
      assert(await submit.isEnabled(), "Corrected fields can create a new intent");
      assert.equal(launches().length, 1);
      await capture("corrected");
      assert(rejectedBody?.client_request_id);
    }

    const file = form.locator('input[type="file"]').first();
    await file.setInputFiles({ name: attachmentName, mimeType: "text/plain", buffer: attachmentBytes });
    if (original) await form.getByText(attachmentName, { exact: true }).first().waitFor();
    else await form.getByRole("button", { name: "Remove " + attachmentName, exact: true }).waitFor();
    const requests = [];
    const releaseWorker = () => fs.writeFileSync(path.join(workspace, "release-inquiry-resume"), "");
    fs.writeFileSync(path.join(workspace, "hold-inquiry-resume"), "");
    let release, accepted;
    const holdResponse = new Promise(resolve => { release = resolve; });
    const acceptedResponse = new Promise(resolve => { accepted = resolve; });
    // On phone, keep the last conversation snapshot until the operator retries.
    // Desktop exercises automatic recovery from the canonical answer instead.
    const retryAfterLoss = !original && width === 390;
    async function holdRefresh(key) {
      const refresh = Promise.withResolvers();
      await page.route(origin + "/ui/fragments/agents/" + encodeURIComponent(key) + "*", async route => {
        await refresh.promise;
        await route.continue();
      });
      return refresh.resolve;
    }
    async function assertAcceptedBeforeRefresh(key) {
      // A fresh conversation could otherwise clear a stale answer from storage.
      await page.waitForFunction(() => {
        const recovery = document.querySelector(".inquiry-recovery");
        return recovery && (recovery.hidden || recovery.getAttribute("aria-busy") === "false");
      });
      const saved = await page.evaluate(key => localStorage.getItem("tycho-next.inquiry:" + key), key);
      assert.equal(saved, null, "An accepted answer must clear the saved intent before refresh");
      assert(!await retry.isVisible());
      assert(!await page.locator("[data-inquiry-lifecycle-error]").isVisible());
      assert(!await form.isVisible());
      await capture("accepted-before-refresh");
    }
    const fragment = origin + "/ui/fragments" + agentPath;
    if (retryAfterLoss) {
      const snapshot = await context.request.get(fragment, { headers });
      assert(snapshot.ok());
      await page.route(fragment + "*", route => route.fulfill({ response: snapshot }));
    }
    await page.route("**" + answerPath, async route => {
      requests.push(route.request().postDataJSON());
      if (requests.length !== 1) { await route.continue(); return; }
      try {
        const [status, body] = await request(answerPath, requests[0]);
        accepted({ status, body });
      } catch (error) {
        accepted({ status: 0, body: { error: error.message } });
      }
      await holdResponse;
      await route.abort("connectionreset");
    });
    let releaseRefresh;
    try {
      await expand.click();
      if (width === 390) await page.getByRole("dialog", { name: "Full-screen inquiry" }).waitFor();
      await count.fill("1.5");
      assert(await submit.isEnabled(), "The fractional integer must enable the original Send action");
      const submitted = { ...expected, count: 1 };
      await submit.click();
      const { status, body } = await Promise.race([
        acceptedResponse, delay(23000, null, { ref: false }).then(() => { throw Error("Answer write did not reach the fixture"); }),
      ]);
      assert.equal(status, 200, body.error);
      assert.equal(body.answer_receipt.accepted, true);
      assert.equal(body.answer_receipt.start_result, "started");
      const resumedRunId = original ? body.agent.current_run_id : body.answer_receipt.run_id;
      assert(resumedRunId && resumedRunId !== id);
      assert.deepEqual(JSON.parse(requests[0].answer), submitted);
      assert.equal(requests[0].attachments.length, 1);
      assert.equal(requests[0].attachments[0].filename, attachmentName);
      assert.deepEqual(Buffer.from(requests[0].attachments[0].content_base64, "base64"), attachmentBytes);
      await form.waitFor({ state: "hidden" });
      await page.getByText(/Sending answer/).filter({ visible: true }).first().waitFor();
      if (!original) {
        await form.evaluate(node => node.requestSubmit());
        assert.equal(requests.length, 1);
      }
      await capture("pending");
      await waitFor(() => launches().length === 2, "Answer never reached the adapter");
      const savedResult = page.getByText("Inquiry resume received.", { exact: true }).filter({ visible: true }).first();
      assert(!await savedResult.isVisible());
      const checkAnswer = async () => {
        const card = page.locator("[data-answer-id]");
        await card.waitFor();
        assert.equal(await card.count(), 1);
        assert.deepEqual(await card.locator("dt").allTextContents(),
          ["Project title", "Extra notes", "Ratio", "Item count", "Allowed", "City", "Regions", "Feedback"]);
        assert.deepEqual(await card.locator("dd").allInnerTexts(),
          ["Atlas", submitted.notes, "1.25", "1", "No", "Tokyo", "Jakarta, Indonesia\nTokyo", submitted.user_feedback]);
        assert.deepEqual(await card.locator("dd li").allTextContents(), submitted.regions);
        assert.equal(await card.locator("[data-copy-text]").getAttribute("data-copy-text"), JSON.stringify(submitted, null, 2));
      };
      release();
      if (retryAfterLoss) {
        await retry.waitFor();
        await page.reload();
        await retry.waitFor();
        assert.equal(requests.length, 1, "Reload must not resubmit an uncertain answer");
        await page.unroute(fragment + "*");
        releaseRefresh = await holdRefresh(response.agent.key);
        const [reply] = await Promise.all([page.waitForResponse(origin + answerPath), retry.click()]);
        assert.equal(reply.status(), 200);
        const { answer_receipt: receipt } = await reply.json();
        assert.deepEqual(requests[1], requests[0], "Retry must preserve the request ID, answer and file");
        assert.equal(receipt.replayed, true);
        assert.equal(receipt.run_id, resumedRunId);
        await assertAcceptedBeforeRefresh(response.agent.key);
        releaseRefresh();
      }
      if (!original) {
        await checkAnswer();
        await capture("submitted");
      }
      if (original) {
        releaseWorker();
        await waitFor(async () => !(await detail()).running, "The original worker did not finish the delayed answer");
      }
      await stop();
      await start();
      const restarted = await detail();
      assert.equal(restarted.run_count, 2);
      assert.equal(restarted.current_run_id, resumedRunId);
      if (!original) {
        assert.equal(restarted.running, true);
        assert.equal(restarted.pid, launches()[1].pid);
        releaseWorker();
      }
      await page.reload();
      await savedResult.waitFor();
      if (!original) {
        await checkAnswer();
        const card = page.locator("[data-answer-id]");
        await card.evaluate(node => node.scrollIntoView({ block: "start" }));
        await capture("answer");
        if (width === 1440) {
          await page.setViewportSize({ width: 900, height });
          await page.waitForFunction(() => document.querySelector("[data-agent-workspace]")?.dataset.panelSlots === "2");
        }
        const positions = await card.locator("dt").evaluateAll(nodes => nodes.map(node => node.getBoundingClientRect().left));
        assert.equal(new Set(positions).size, 1, "Fields must stack in a narrow Conversation panel");
        if (width === 1440) {
          await page.setViewportSize({ width, height });
          await page.waitForFunction(() => document.querySelector("[data-agent-workspace]")?.dataset.panelSlots === "3");
        }
      }
      await retry.waitFor({ state: "hidden" });
      assert.equal(requests.length, retryAfterLoss ? 2 : 1, "Only explicit Retry may repeat a POST");
      const after = await detail();
      assert.equal(after.run_count, 2);
      assert.equal(after.latest_inquiry, null);
      assert.equal(launches().length, 2);
      assert.equal(launches()[1].resume, true);
      assert.equal(launches()[1].session, launches()[0].session);
      const payload = requests[0];
      const resumed = launches()[1].input;
      if (original) {
        for (const value of ["Atlas", "1.25", "false", "Jakarta, Indonesia", "Keep the public labels."]) assert(resumed.includes(value));
        assert.match(resumed, /"count":\s*1[,\s]/);
      } else {
        const [body, uploaded] = resumed.split("\n\n[INQUIRY FILE ATTACHMENTS]\n");
        assert.deepEqual(JSON.parse(body.split("\n\n[TYCHO QUEUE WORK CONTRACT]")[0]), submitted);
        const [files] = uploaded.split("\n\n", 1);
        const [attachment] = JSON.parse(files);
        assert.equal(attachment.title, attachmentName);
        assert.deepEqual(fs.readFileSync(attachment.path), attachmentBytes);
        const [initial, resume] = launches();
        assert(resume.input.includes("[TYCHO QUEUE WORK CONTRACT]"));
        assert.equal([initial, resume].filter(call => call.input.includes("Recorded protected data")).length, 1);
        assert.equal(resume.input.includes("Recorded protected data"), !openProtectedBatchFirst);
        assert.equal((await request(agentPath + "/message-receipts/" + promptRequest.client_request_id))[1].queue_entry.id, queueEntries[0]);
        assert.equal(scheduleReceipt().queue_entry.id, scheduled.queue_entry.id);
      }
      const [conversationStatus, conversationBody] = await request(agentPath + "/conversation");
      assert.equal(conversationStatus, 200);
      const [replayStatus, replay] = await request(answerPath, payload);
      assert.equal(replayStatus, 200);
      assert.equal(replay.answer_receipt.client_request_id, payload.client_request_id);
      assert.equal(replay.answer_receipt.replayed, true);
      assert.equal(original ? replay.agent.current_run_id : replay.answer_receipt.run_id, resumedRunId);
      assert.equal((await request(answerPath, { ...payload, answer: "{}" }))[0], 409);
      const stale = await request(answerPath, intent(expected));
      assert(stale[0] === 409 || stale[1].answer_rejection, "Closed inquiry must reject new answers");
      assert.equal(launches().length, 2);
      const conversation = Array.isArray(conversationBody) ? conversationBody : conversationBody.conversation;
      const answers = conversation.filter(block => block.role === "user" &&
        String(block.content).includes("Keep the public labels."));
      assert.equal(answers.length, 1);
      if (!original) {
        const [file] = answers[0].metadata.attachments;
        assert.deepEqual([file.type, file.title, file.size_bytes], ["file", attachmentName, attachmentBytes.length]);
        const blob = await fetch(origin + file.blob_path, { headers });
        assert.equal(blob.status, 200);
        assert.deepEqual(Buffer.from(await blob.arrayBuffer()), attachmentBytes);
        const attachments = page.getByRole("list", { name: "Answer attachments" });
        const download = page.waitForEvent("download");
        await attachments.getByRole("button", { name: "Download " + attachmentName }).click();
        const saved = await download;
        assert.equal(saved.suggestedFilename(), attachmentName);
        assert.deepEqual(fs.readFileSync(await saved.path()), attachmentBytes);

        const link = attachments.getByRole("link", { name: attachmentName });
        const directUrl = await link.evaluate(anchor => anchor.href);
        const previewRead = page.waitForResponse(response => {
          const url = new URL(response.url());
          return url.searchParams.get("attachment") === file.id && url.searchParams.get("embedded") === "1";
        });
        await link.click();
        assert.equal((await previewRead).status(), 200);
        const text = tab => tab.getByRole("region", { name: "Attachment preview" }).getByText(attachmentBytes.toString().trim());
        await text(page).waitFor();
        assert(await text(page).isVisible());

        const direct = await page.context().newPage();
        try {
          await direct.goto(directUrl);
          await text(direct).waitFor();
        } finally { await direct.close(); }
        console.log(JSON.stringify({ width, inlineAttachment: true, directAttachment: true, downloadedBytes: attachmentBytes.length }));
        const reads = conversation.filter(block => block.kind === "queue_read");
        assert.equal(reads.length, 1);
        assert.deepEqual(reads[0].metadata.prompt_queue_entries.map(entry => entry.id), queueEntries);
        if (initialBatch) assert.equal(reads[0].metadata.queue_work_batch_id, initialBatch.batch_id);
        const outcomes = queueEntries.map(id => reads[0].metadata.queue_work_dispositions[id].outcome);
        assert.deepEqual(outcomes, ["completed", "incorporated", "completed"]);
        assert.equal((await detail()).prompt_queue.pending_count, 0);
      }
      await capture("resolved");
      console.log(JSON.stringify({ width, dismissalProtocol, fractionalInput: "1.5",
        acceptedCount: JSON.parse(payload.answer).count, answerStatus: status, startResult: body.answer_receipt.start_result,
        replyLost: true, replayStatus, stableReceiptRunId: true,
        browserReplay: requests.length > 1 }));
    } finally {
      releaseRefresh?.();
      release();
      releaseWorker();
    }

    assert.deepEqual(pageErrors, []);
    console.log(JSON.stringify({ width, height, waiting: true, answerNext: true, expanded: true,
      dismissalAndRestore: true, typedControls: 7, delayedAndLostResponse: true, restartReplay: true,
      nativeLaunches: launches().length, nativeResumes: 1, liveWorkerRestart: !original,
      httpAndBrowserRejection: !original, browserReplay: requests.length > 1, attachmentSent: true,
      controls: { firstOpen, expanded: expandedGeometry, collapsed: collapsedGeometry },
      queueCase: original ? "reference answer" : openProtectedBatchFirst ? "existing protected batch" : "eligible mixed queue",
      overflowByState, liveEditor }));
    if (width === 1440) {
      const releasePath = path.join(workspace, "release-inquiry-resume");
      fs.rmSync(releasePath);
      const [createdStatus, created] = await request("/agents", {
        project_key: "atlas", name: "Delayed desktop result", prompt: "Ask the next settings question",
        template_key: "custom", agent: harness, start: true, client_request_id: randomUUID(),
      });
      assert(createdStatus >= 200 && createdStatus < 300);
      let releaseRefresh;
      try {
        await page.goto(origin + "/ui#agent/" + encodeURIComponent(created.agent.key));
        await title.waitFor();
        await expand.click();
        await fillAnswer();
        if (!original) releaseRefresh = await holdRefresh(created.agent.key);
        const delivered = page.waitForResponse(reply => reply.request().method() === "POST" && reply.url().endsWith("/answer"));
        await submit.click();
        assert.equal((await delivered).status(), 200);
        if (!original) {
          await assertAcceptedBeforeRefresh(created.agent.key);
          releaseRefresh();
          await page.locator('[data-agent-result][data-running="true"]').waitFor();
        }
        await waitFor(() => launches().length === 4, "The delayed result fixture did not resume");
        const result = page.getByText("Inquiry resume received.", { exact: true }).filter({ visible: true }).first();
        assert(!await result.isVisible());
        const conversationUrl = page.url();
        fs.writeFileSync(releasePath, "");
        if (original) await page.getByRole("button", { name: /^Load \d+ new messages?$/ }).click();
        await result.waitFor();
        assert.equal(page.url(), conversationUrl);
        const [detailStatus, active] = await request("/agents/" + encodeURIComponent(created.agent.key));
        assert.equal(detailStatus, 200);
        assert.equal(active.agent.run_count, 2);
        await capture("delayed-result");
        console.log(JSON.stringify({ width, delayedResultBeforeReload: true, original,
          loadNewMessages: original, runCount: active.agent.run_count }));
      } finally {
        releaseRefresh?.();
        fs.writeFileSync(releasePath, "");
      }
    }
    if (!original) {
      const [, created] = await request("/agents", {
        project_key: "atlas", name: "Saved answer with delayed prompts", prompt: "Ask before selecting",
        template_key: "custom", agent: harness, start: true, client_request_id: randomUUID(),
      });
      const path = "/agents/" + encodeURIComponent(created.agent.key);
      const agent = async () => (await request(path))[1].agent;
      const inquiry = await waitFor(async () => (await agent()).latest_inquiry, "Expected a new inquiry");
      const prompts = ["Apply the saved settings", "Keep this prompt queued"];
      for (const prompt of prompts) {
        assert.equal((await request(path + "/messages", { prompt, start: false, delay: 3600, client_request_id: randomUUID() }))[0], 202);
      }
      const answer = { ...intent(expected), start: false };
      assert.equal((await request(path + "/inquiries/" + inquiry.id + "/answer", answer))[0], 200);
      const queue = (await agent()).prompt_queue;
      assert.equal(queue.queue_work, null);
      assert.equal(queue.can_resume, false);
      await page.goto(origin + "/ui#agent/" + created.agent.key);
      const panel = page.locator("[data-task-queue]");
      await panel.locator("#queue-summary").click();
      await panel.locator("#queue-tools").click();
      await panel.locator("[data-queue-select]").first().check();
      const processSelection = panel.locator("#queue-process-selected");
      assert(await processSelection.isEnabled());
      await capture("saved-answer-selection");
      await processSelection.click();
      const completed = await waitFor(async () => {
        const current = await agent();
        return current.run_count === 2 && !current.running && current;
      }, "The saved answer and selected prompt did not run");
      assert.equal(completed.status, "succeeded");
      assert.deepEqual(completed.prompt_queue.entries.map(entry => entry.prompt), [prompts[1]]);
      const input = launches().at(-1).input;
      assert.match(input, /"title":\s*"Atlas"/);
      assert(input.includes(prompts[0]) && !input.includes(prompts[1]));
    }

  } catch (error) {
    if (process.env.INQUIRY_EVIDENCE) {
      fs.mkdirSync(process.env.INQUIRY_EVIDENCE, { recursive: true });
      await page.screenshot({ path: path.join(process.env.INQUIRY_EVIDENCE, width + "-failed.png") }).catch(() => {});
    }
    throw error;
  } finally {
    await context.close();
    await stop();
  }
}

async function main() {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-inquiries-")));
  let browser;
  try {
    let source;
    if (original) {
      source = path.join(root, "reference");
      fs.mkdirSync(source);
      const archive = path.join(root, "reference.tar");
      execFileSync("git", ["-C", product, "archive", "-o", archive, pin, "bin", "lib", "config",
        "test/browser/project_creation_server.rb", "test/support/test_environment.rb", "Gemfile", "Gemfile.lock"]);
      execFileSync("tar", ["-xf", archive, "-C", source]);
    }
    if (process.env.INQUIRY_HTTP_ONLY === "1") {
      await runTrial(null, root, source, 1440, 900);
      return;
    }
    browser = await chromium.launch({
      executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      env: { HOME: root, TMPDIR: root, PATH: toolPath },
    });
    console.log("Chrome " + browser.version());
    const failures = [];
    for (const [width, height] of cases) {
      try { await runTrial(browser, root, source, width, height); }
      catch (error) {
        failures.push(width + " × " + height + ": " + error.stack);
        console.error(fs.readFileSync(path.join(root, String(width), "server.log"), "utf8").slice(-3000));
      }
    }
    if (failures.length) throw Error(failures.join("\n"));
  } finally {
    try { await browser?.close(); } finally { fs.rmSync(root, { recursive: true, force: true }); }
  }
}
main().catch(error => { console.error(error.stack); process.exitCode = 1; });
