"use strict";

const { documentKeys, readAgent, readSchedules, writeAgent, writeCatalog, writeSchedules } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");

const [command, ...args] = process.argv.slice(2);
const original = command === "--original";
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
const chrome = process.env.TASK_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";

const worker = `#!/usr/bin/env ruby
require "json"
require "securerandom"
exit(puts("codex-fixture 1.0")) if ARGV.include?("--version")
abort unless ARGV.first == "exec"
$stdout.sync = true
prompt = STDIN.read.force_encoding("UTF-8")
resume = ARGV[1] == "resume"
session = resume ? ARGV[-3] : SecureRandom.uuid
handoff = prompt.include?("Continue from a fresh context.")
File.open("launches", "a") do |log|
  log.puts JSON.generate("handoff" => handoff, "prompt" => prompt, "resume" => resume, "session" => session)
end
def gate(file)
  deadline = Time.now + 30
  sleep 0.03 until File.exist?(file) || Time.now >= deadline
  abort "fixture timeout" unless File.exist?(file)
end
if handoff
  abort "fixture startup failed" if File.exist?("fail-start")
  gate("allow-session") if File.exist?("gate-handoff")
end
puts JSON.generate("type" => "thread.started", "thread_id" => session)
puts JSON.generate("type" => "turn.started")
puts JSON.generate("type" => "token_count", "info" => { "context_tokens" => 960, "context_window" => 1000 })
gate("finish-source") if prompt.include?("Hold source")
gate("finish-handoff") if handoff && File.exist?("gate-finish")
summary = handoff ? "Handoff fixture result" : "Scheduled fixture result"
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
result = schema.fetch("required").to_h { |key| [key, nil] }
result.merge!("status" => "success", "summary" => summary)
if prompt.include?("Ask fixture")
  result.merge!("status" => "input_required", "summary" => "Fixture needs an answer", "inquiry" => {
    "message" => "Which fixture option?", "fields" => [{ "key" => "answer", "label" => "Fixture answer",
      "required" => true, "input_type" => "text", "description" => nil, "options" => nil }] })
end
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate("type" => "item.completed", "item" => { "type" => "agent_message", "text" => JSON.generate(result) })
puts JSON.generate("type" => "turn.completed", "usage" => {})
`;

async function until(label, read) {
  const deadline = Date.now() + 16000;
  do {
    try {
      const value = await read();
      if (value) return value;
    } catch (error) {
      if (!(error instanceof TypeError && error.message === "fetch failed")) throw error;
    }
    await delay(60);
  } while (Date.now() < deadline);
  assert.fail(label);
}

async function portNumber() {
  const listener = net.createServer();
  listener.listen(0, "127.0.0.1");
  await once(listener, "listening");
  const { port } = listener.address();
  await new Promise(resolve => listener.close(resolve));
  return port;
}

async function fixture(hooks) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-scheduled-context-"));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const workspace = path.join(root, "atlas");
  for (const directory of [home, state, workspace]) fs.mkdirSync(directory, { mode: 0o700 });
  fs.writeFileSync(path.join(root, "codex"), worker, { mode: 0o700 });
  const token = randomUUID();
  const port = await portNumber();
  const origin = "http://127.0.0.1:" + port;
  const catalog = { projects: [{ key: "atlas", name: "Atlas", path: workspace, agent: "codex" }] };
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify(catalog));
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  fs.writeFileSync(path.join(root, "hq.yml"), JSON.stringify(catalog));
  fs.writeFileSync(path.join(root, "schedules.yml"), "schedules: []\n");
  const env = { HOME: home, TMPDIR: root, PATH: toolPath, TZ: "UTC" };
  if (hooks) {
    env.TYCHO_HOOKS_PATH = path.join(root, "hooks.yml");
    env.TYCHO_CONFIG_PATH = path.join(root, "hq.yml");
    fs.writeFileSync(path.join(root, "events.rb"), `
      require "json"
      payload = JSON.parse(STDIN.read)
      event = ENV.fetch("TYCHO_EVENT")
      sleep 0.25 if event == "agent.run.finished"
      File.open("hook-events", "a") { |file| file.puts JSON.generate([event, payload, File.executable?(ENV.fetch("TYCHO_BIN"))]) }
    `);
    const yaml = Object.entries(hooks).map(([event, handlers]) =>
      "  " + event + ":\n" + handlers.map(handler => "    - " + JSON.stringify(handler)).join("\n")).join("\n");
    fs.writeFileSync(env.TYCHO_HOOKS_PATH, "hooks:\n" + yaml + "\n");
  }
  if (original) {
    Object.assign(env, {
      GEM_PATH: execFileSync(ruby, ["-e", 'puts Gem.path.join(":")'], { encoding: "utf8" }).trim(),
      TYCHO_HOME: state, TYCHO_PROJECT_TEST_HOME: home, TYCHO_CONFIG_PATH: path.join(root, "hq.yml"),
      TYCHO_LOGS_ROOT: path.join(state, "logs"), TYCHO_SCHEDULES_PATH: path.join(root, "schedules.yml"),
      TYCHO_REMOTE_TOKEN: token, TYCHO_CODEX_BIN: path.join(root, "codex"), TYCHO_GH_BIN: "/usr/bin/false",
      TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION: "1", TYCHO_PROCESS_NAME_BOOTSTRAPPED: "1",
    });
  } else {
    Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: path.join(root, "codex") });
  }

  const api = async (route, body, expected = 200, method = body ? "POST" : "GET") => {
    const response = await fetch(origin + route, {
      method, headers: { Authorization: "Bearer " + token, "Content-Type": "application/json", Origin: origin },
      body: body ? JSON.stringify(body) : undefined,
    }).catch(error => {
      if (route !== "/projects") console.error("Fixture HTTP error", route, fs.readFileSync(path.join(root, "host.log"), "utf8"));
      throw error;
    });
    const json = await response.json();
    assert.equal(response.status, expected, route + " " + JSON.stringify(json));
    return json;
  };
  let child, exit;
  async function start() {
    const host = original ? ruby : command;
    const hostArgs = original ? ["test/browser/project_creation_server.rb", "serve", "--host", "127.0.0.1", "--port", String(port)] : args;
    const log = fs.openSync(path.join(root, "host.log"), "a");
    child = spawn(host, hostArgs, { env, cwd: original ? args[0] : root, stdio: ["ignore", log, log] });
    fs.closeSync(log);
    exit = once(child, "exit");
    await until("fixture host available", async () => {
      if (child.exitCode !== null) throw Error(fs.readFileSync(path.join(root, "host.log"), "utf8"));
      return await api("/projects");
    });
  }
  async function stop(signal = "SIGTERM") {
    if (child) {
      child.kill(signal);
      await exit;
      child = null;
    }
  }
  const touch = name => fs.writeFileSync(path.join(workspace, name), "");
  const launches = () => {
    const file = path.join(workspace, "launches");
    return fs.existsSync(file) ? fs.readFileSync(file, "utf8").trim().split("\n").map(JSON.parse) : [];
  };
  const agent = async key => (await api("/agents/" + key)).agent;
  const schedule = async key => (await api("/schedules/" + key)).schedule;
  const settled = async (key, status = "succeeded") => until(key + " finished as " + status, async () => {
    const value = await agent(key);
    return !value.running && value.status === status && value;
  });
  const seed = async (key, message = "Recurring fixture", wait = true) => {
    await api("/schedules", { key, name: key, project_key: "atlas", agent: "codex", cron: "0 9 * * *",
      timezone: "UTC", message, system_message: "Custom schedule contract." }, 201);
    const reply = await api("/schedules/" + key + "/run", { client_request_id: "client-seed-" + key });
    if (wait) await settled(reply.agent.key);
    return reply.agent.key;
  };
  const close = async () => {
    for (const gate of ["finish-source", "allow-session", "finish-handoff"]) touch(gate);
    await stop();
    if (process.env.TYCHO_CONTEXT_KEEP_FIXTURE) console.error("Fixture retained at", root);
    else fs.rmSync(root, { force: true, recursive: true });
  };
  try { await start(); } catch (error) { await close(); throw error; }
  return { api, origin, token, state, root, touch, launches, agent, schedule, settled, seed, start, stop, close,
    reloadHooks: () => child.kill("SIGHUP") };
}

async function lifecycleHooks() {
  const observer = [{ command: "ruby events.rb" }];
  const f = await fixture({ "agent.*": observer, "config.*": observer, "project.*": observer });
  const events = () => {
    const file = path.join(f.root, "hook-events");
    return fs.existsSync(file) ? fs.readFileSync(file, "utf8").trim().split("\n").filter(Boolean).map(JSON.parse) : [];
  };
  const event = (name, key) => until(name, () => events().find(([type, data]) =>
    type === name && (!key || data.agent_key === key || data.project_key === key))?.[1]);
  try {
    const config = await event("config.loaded");
    assert.equal(config.project_count, 1);
    assert.equal(config.path, path.join(f.state, "catalog.json"));
    assert.equal((await event("project.loaded", "atlas")).project_path, path.join(f.root, "atlas"));
    const agent = (await f.api("/agents", { project_key: "atlas", name: "Hook test", prompt: "Test hooks", start: true }, 201)).agent;
    await f.settled(agent.key);
    assert.equal((await event("agent.created", agent.key)).name, agent.name);
    assert.equal((await event("agent.run.started", agent.key)).workspace, path.join(f.root, "atlas"));
    assert.equal((await event("agent.run.finished", agent.key)).exit_code, 0);
    assert.equal((await event("agent.session.captured", agent.key)).session_id, (await f.agent(agent.key)).session_id);
    assert.equal((await event("agent.message.assistant_added", agent.key)).content, "Scheduled fixture result");
    assert.equal((await event("agent.run.finalized", agent.key)).status, "success");
    assert.equal((await event("agent.memory.captured", agent.key)).status, "success");
    const seen = events().filter(([, payload]) => payload.agent_key === agent.key);
    assert(seen.every(([, , executable]) => executable), "TYCHO_BIN must be an executable");
    assert(seen.findIndex(([name]) => name === "agent.run.finished") >= 0 &&
      seen.findIndex(([name]) => name === "agent.run.finished") < seen.findIndex(([name]) => name === "agent.run.finalized"),
      "the handler receives finished before finalized");
    const clone = (await f.api("/agents/" + agent.key + "/clone", { name: "Copied hook agent" })).agent;
    assert.equal((await event("agent.cloned", clone.key)).source_agent_key, agent.key);
    await f.api("/agents/" + clone.key + "/messages", { prompt: "Hook note", start: false }, 202);
    const note = await event("agent.message.user_added", clone.key);
    assert.equal(note.content, "Hook note");
    assert.equal(note.attachment_count, 0);
    await f.api("/agents/" + agent.key + "/archive", {});
    const deleted = await event("agent.deleted", agent.key);
    assert.equal(deleted.name, agent.name);
    assert.equal(deleted.project_key, "atlas");
    const workspace = path.join(f.root, "home", "new-project");
    fs.mkdirSync(workspace);
    const project = { key: "new-project", name: "New", path: workspace, creation_request_id: randomUUID() };
    await f.api("/projects", project, 201);
    await f.api("/projects", project, 201);
    assert.equal((await event("project.added", project.key)).project_path, fs.realpathSync(workspace));
    await f.api("/projects/new-project", { name: "Renamed" }, 200, "PATCH");
    assert.deepEqual((await event("project.updated", project.key)).fields, ["name"]);
    await f.api("/projects/new-project/deletion", { confirmation: project.key, request_id: randomUUID() }, 202);
    await event("project.archived", project.key);
    await until("configuration reload", () => events().some(([type, data]) => type === "config.reloaded" && data.project_count === 1));
    assert.equal(events().filter(([type]) => type === "project.added").length, 1);
    assert.equal(events().filter(([type]) => type === "agent.deleted").length, 1);
    const projectHook = { command: "ruby events.rb" };
    fs.writeFileSync(path.join(f.root, "hq.yml"), JSON.stringify({ projects: [
      { key: "atlas", path: path.join(f.root, "atlas"), hooks: { "agent.updated": [projectHook] } }
    ] }));
    fs.writeFileSync(path.join(f.root, "hooks.yml"), "hooks: {}\n");
    if (process.platform !== "win32") f.reloadHooks();
    const copy = (await f.api("/agents", { project_key: "atlas", prompt: "Check reloaded hook" }, 201)).agent;
    await f.api("/agents/" + copy.key, { name: "Reloaded hook" }, 200, "PATCH");
    assert.equal((await event("agent.updated", copy.key)).name, "Reloaded hook");
    assert.equal(events().filter(([name, data]) => name === "agent.created" && data.agent_key === copy.key).length, 0);
  } finally { await f.close(); }
}

async function slowFinalizedHook() {
  const f = await fixture({ "agent.run.finalized": [{ command: "ruby wait-for-release.rb", timeout: 40 }] });
  const release = path.join(f.root, "release-finalized");
  let key;
  try {
    fs.writeFileSync(path.join(f.root, "wait-for-release.rb"), `
      File.write("finalized-started", "")
      sleep 0.03 until File.exist?("release-finalized")
    `);
    key = (await f.api("/agents", { project_key: "atlas", prompt: "First hook run", start: true }, 201)).agent.key;
    await until("finalized hook started", () => fs.existsSync(path.join(f.root, "finalized-started")));
    await f.api("/agents/" + key + "/messages", { prompt: "Next hook run", start: true });
    await until("next provider starts while finalized hook is waiting", async () => {
      await f.agent(key);
      return f.launches().some(row => row.resume && row.prompt.includes("Next hook run"));
    });
  } finally {
    fs.writeFileSync(release, "");
    if (key) {
      await f.settled(key);
      await until("finalized hooks drained", () =>
        fs.readdirSync(path.join(f.state, "agent-runs", key)).every(name => !name.endsWith("-worker.log")));
    }
    await f.close();
  }
}

async function hookCases() {
  const handlers = ["valid", "invalid", "failure", "timeout", "race"].map(mode => ({
    command: "ruby handler.rb", env: { MODE: mode }, blocking: true, timeout: mode === "race" ? 10 : 1
  }));
  const observer = [{ command: "ruby events.rb" }];
  const f = await fixture({ "agent.inquiry.available": handlers, "agent.inquiry.answered": observer, "agent.message.user_added": observer });
  try {
    fs.writeFileSync(path.join(f.root, "handler.rb"), `
      require "json"
      data = JSON.parse(STDIN.read)
      abort unless data["agent_key"] == ENV["TYCHO_AGENT_KEY"] && ENV["TYCHO_EVENT"] == "agent.inquiry.available"
      mode = ENV["MODE"]
      exit if File.read("mode") != mode
      File.write("handled", mode)
      sleep 8 if mode == "timeout"
      sleep 0.03 until File.exist?("release-answer") if mode == "race"
      puts(mode == "invalid" ? "invalid" : JSON.generate("answer" => "Continue"))
      exit 1 if mode == "failure"
    `);
    const directory = path.join(f.root, "home", ".claude", "hq-hooks");
    fs.mkdirSync(directory, { recursive: true });
    fs.writeFileSync(path.join(directory, "first.rb"), `
      HQ::Hooks.on("agent.inquiry.available") { raise "Test a failed handler" if File.read("mode") == "ruby" }
    `);
    const projectDirectory = path.join(f.root, "atlas", ".hq", "hooks");
    fs.mkdirSync(projectDirectory, { recursive: true });
    fs.writeFileSync(path.join(projectDirectory, "answer.rb"), `
      HQ::Hooks.on("agent.inquiry.available") do |payload|
        next unless File.read("mode") == "ruby"
        File.write("handled", "ruby")
        { "answer" => "Ruby choice" }
      end
    `);
    for (const mode of ["failure", "invalid", "timeout", "valid", "ruby", "race"]) {
      fs.writeFileSync(path.join(f.root, "mode"), mode);
      const key = await f.seed(mode, "Ask fixture", false);
      await until(mode, () => fs.existsSync(path.join(f.root, "handled")) && fs.readFileSync(path.join(f.root, "handled"), "utf8") === mode);
      if (mode === "valid" || mode === "ruby" || mode === "race") {
        const answer = { valid: "Continue", ruby: "Ruby choice", race: "Human choice" }[mode];
        if (mode === "race") {
          const inquiry = (await f.agent(key)).latest_inquiry;
          await f.api("/agents/" + key + "/inquiries/" + inquiry.id + "/answer",
            { answer: JSON.stringify({ answer }), start: true });
          fs.writeFileSync(path.join(f.root, "release-answer"), "");
        }
        const resumes = () => f.launches().filter(row => row.resume && row.prompt.includes(answer));
        await until("hook answer", async () => (await f.agent(key)).run_count === 2 && resumes().length === 1);
        await until("answer events", () => {
          const file = path.join(f.root, "hook-events");
          if (!fs.existsSync(file)) return false;
          const events = fs.readFileSync(file, "utf8").trim().split("\n").filter(Boolean).map(JSON.parse)
            .filter(([, data]) => data.agent_key === key);
          const answers = events.filter(([type]) => type === "agent.inquiry.answered");
          const messages = events.filter(([type]) => type === "agent.message.user_added");
          if (!answers.length || !messages.length) return false;
          assert.equal(answers.length, 1);
          assert.equal(messages.length, 1);
          assert.equal(messages[0][1].attachment_count, 0);
          assert.equal(messages[0][1].content, answers[0][1].answer);
          assert.equal(JSON.parse(answers[0][1].answer).answer, answer);
          return true;
        });
        await f.settled(key);
      } else {
        await delay(1200);
        const agent = await f.agent(key);
        assert.equal(agent.run_count, 1);
        assert.equal(agent.latest_inquiry.message, "Which fixture option?");
      }
      await until("hook worker drained", () =>
        fs.readdirSync(path.join(f.state, "agent-runs", key)).every(name => !name.endsWith("-worker.log")));
    }
    const log = fs.readdirSync(f.state).find(name => /^hooks-.*\.log$/.test(name));
    assert(log, "hook diagnostics");
    const diagnostics = fs.readFileSync(path.join(f.state, log), "utf8");
    assert.match(diagnostics, /Timed out/);
    assert.match(diagnostics, /Test a failed handler/);
  } finally { await f.close(); }
}

async function schedulePromptAfterArchive() {
  const f = await fixture();
  try {
    const message = "Review the fixture change.";
    const guidance = "attach its canonical GitHub pull request URL and state the outcome";
    const schedule = "/schedules/review";
    await f.api("/schedules", { key: "review", name: "Review", project_key: "atlas", agent: "codex",
      cron: "0 9 * * *", timezone: "UTC", message }, 201);
    const run = async () => {
      const { agent } = await f.api(schedule + "/run", { client_request_id: randomUUID() });
      await f.settled(agent.key);
      return agent.key;
    };
    const source = await run();
    assert(f.launches().at(-1).prompt.includes(guidance));
    assert.equal(await run(), source);
    assert(!f.launches().at(-1).prompt.includes(guidance));
    await f.api("/agents/" + source + "/archive", {});
    await f.schedule("review");
    const replacement = await run();
    assert.notEqual(replacement, source);
    const prompt = f.launches().at(-1).prompt;
    assert(prompt.includes(guidance), "the fresh schedule target must receive the default review instructions");
    assert.equal(prompt.split(message).length - 1, 1);
    const custom = "Use the team's review checklist.";
    await f.api(schedule, { system_message: custom }, 200, "PATCH");
    await f.api("/agents/" + replacement + "/archive", {});
    await f.schedule("review");
    assert.notEqual(await run(), replacement);
    const customPrompt = f.launches().at(-1).prompt;
    assert.equal(customPrompt.split(custom).length - 1, 1);
    assert(!customPrompt.includes(guidance));
  } finally { await f.close(); }
}

function cloneRequest(key, handoff) {
  return { archive_source: true, context_handoff: handoff, start: handoff, replace_schedule_target: true,
    expected_schedule_key: key, client_request_id: randomUUID() };
}

async function archivedHistory(f, key) {
  assert.equal((await f.agent(key)).archived, true);
  const data = await f.api("/agents/" + key + "/conversation");
  assert(JSON.stringify(data).includes("Scheduled fixture result"));
  return data.run_summaries?.[0]?.metadata?.summary_id || data.run_summaries?.[0]?.id;
}

async function browserCase(browser, width, handoff) {
  const f = await fixture();
  const context = await browser.newContext({ viewport: { width, height: width === 390 ? 844 : 900 }, deviceScaleFactor: 1,
    isMobile: width === 390, hasTouch: width === 390, reducedMotion: "reduce", colorScheme: "dark", serviceWorkers: "block" });
  const errors = [];
  try {
    const name = handoff ? "handoff" : "fresh";
    const source = await f.seed(name);
    await f.api("/schedules/" + name + "/pause", {});
    const before = await f.schedule(name);
    const sourceAgent = await f.agent(source);
    const count = f.launches().length;
    const page = await context.newPage();
    page.on("pageerror", error => errors.push(error.message));
    await context.route("**/*", route => new URL(route.request().url()).origin === f.origin ? route.continue() : route.abort());
    await page.goto(f.origin + "/ui#agent/" + source);
    await page.getByLabel("Remote token").fill(f.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    if (handoff) await page.getByLabel("More context pressure actions", { exact: true }).click();
    const action = page.getByText(handoff ? "Start with Handoff" : "Start New", { exact: true });
    await action.waitFor({ timeout: 15000 });
    const selector = original ? (handoff ? "[data-context-pressure-handoff]" : "[data-context-pressure-clone]") :
      (handoff ? '[data-context-action="handoff"]' : '[data-context-action="new"]');
    await page.waitForFunction(selector => {
      const node = document.querySelector(selector);
      if (!node || !node.getClientRects().length) return false;
      node.scrollIntoView({ block: "nearest" });
      const rect = node.getBoundingClientRect();
      return node.contains(document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2));
    }, selector);
    const result = page.waitForResponse(response => response.url().endsWith("/agents/" + source + "/clone") && response.status() === 201);
    await action.click();
    const response = await result;
    const request = response.request().postDataJSON();
    assert.equal(request.expected_schedule_key, name);
    assert.equal(request.replace_schedule_target, true);
    assert.equal(request.archive_source, true);
    assert.equal(request.context_handoff, handoff);
    assert.equal(request.start, handoff);
    const candidate = (await response.json()).agent.key;
    assert.notEqual(candidate, source);
    await page.waitForURL(url => url.hash.endsWith(candidate));
    const switched = await until("schedule target switched", async () => {
      const row = await f.schedule(name);
      return row.last_target_key === candidate && row;
    });
    if (!original) assert.equal(switched.previous_target_key, source);
    for (const field of ["status", "run_count", "skip_count", "next_due_at"]) assert.equal(switched[field], before[field], field);
    if (handoff) {
      await f.settled(candidate);
      const launch = f.launches().at(-1);
      assert.equal(launch.resume, false);
      assert.equal(launch.handoff, true);
      assert(launch.prompt.includes("Scheduled fixture result"), launch.prompt);
      if (!original) assert.match(launch.prompt, /- queued work: none\n- unresolved inquiry: none\n- replaced schedule: handoff/);
      assert(launch.prompt.includes("Custom schedule contract."), launch.prompt);
    } else {
      assert.equal((await f.agent(candidate)).run_count, 0);
      assert.equal(f.launches().length, count);
    }
    await archivedHistory(f, source);
    await f.api("/agents/" + source + "/clone", cloneRequest(name, false), 409);
    const scheduled = await f.api("/schedules/" + name + "/resume-and-run", {});
    assert.equal(scheduled.agent.key, candidate);
    const final = await f.settled(candidate);
    const launch = f.launches().at(-1);
    assert.equal(launch.resume, handoff);
    assert.equal(launch.handoff, false);
    assert.notEqual(final.session_id, sourceAgent.session_id);
    assert.equal((await f.schedule(name)).run_count, before.run_count + 1);
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ case: name, width, clone: 201, history: "archived and readable", timingAndCounts: "preserved",
      plannedWorkerLaunches: f.launches().length, nextRun: handoff ? "resumed handoff session" : "started fresh session", pageErrors: errors.length }));
  } finally {
    await context.close();
    await f.close();
  }
}

async function keepPendingSource(browser, width, inquiry, queued = true) {
  const f = await fixture();
  const context = await browser.newContext({ viewport: { width, height: width === 390 ? 844 : 900 },
    isMobile: width === 390, hasTouch: width === 390, colorScheme: "dark", reducedMotion: "reduce" });
  try {
    const key = inquiry ? "question" : "queued";
    const source = await f.seed(key, inquiry ? "Ask fixture" : "Recurring fixture", false);
    await f.settled(source, inquiry ? "awaiting-input" : "succeeded");
    if (queued) await f.api("/agents/" + source + "/messages", { prompt: "Pending work", delay: 3600 }, 202);
    const page = await context.newPage();
    await page.goto(f.origin + "/ui#agent/" + source);
    await page.getByLabel("Remote token").fill(f.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    const action = page.getByText(inquiry ? "Start with Handoff" : "Start New", { exact: true });
    await page.getByText("Start New", { exact: true }).waitFor();
    assert.equal(await page.locator(".task-conversation-scroll [data-context-pressure]").count(), 1);
    await page.reload();
    if (inquiry) await page.getByLabel("More context pressure actions").click();
    await action.waitFor();
    const response = page.waitForResponse(r => r.url().endsWith("/agents/" + source + "/clone"));
    await action.click();
    const result = await response;
    const request = result.request().postDataJSON();
    assert.equal(request.archive_source, false);
    assert.notEqual(request.replace_schedule_target, true);
    assert.equal(result.status(), 201);
    const candidate = (await result.json()).agent.key;
    await page.waitForURL(url => url.hash.endsWith(candidate));
    await page.reload();
    const saved = await f.agent(source);
    assert.equal(saved.archived, false);
    assert.equal((await f.schedule(key)).last_target_key, source);
    assert.equal((await f.api("/agents")).agents.length, 2);
    if (inquiry) {
      assert.equal(saved.latest_inquiry.message, "Which fixture option?");
      await f.settled(candidate);
      const input = f.launches().at(-1).prompt;
      assert(input.includes(`- queued work: ${queued ? 1 : 0}\n- unresolved inquiry: yes\n- schedule: question`));
    }
    assert.deepEqual(saved.prompt_queue.entries.map(entry => entry.prompt), queued ? ["Pending work"] : []);
  } finally {
    await context.close();
    await f.close();
  }
}

async function refusalCases() {
  const f = await fixture();
  try {
    const key = "refusal";
    const source = await f.seed(key, "Hold source", false);
    await until("worker is active", () => f.launches().length === 1);
    const clone = (body, response = 409) => f.api("/agents/" + source + "/clone", body, response);
    const body = cloneRequest(key, false);
    const running = await clone(body);
    assert.match(running.error, /running/i);
    const missing = await clone({ ...body, expected_schedule_key: "" });
    assert.match(missing.error, /expected schedule key/i);
    const mismatch = await clone({ ...body, expected_schedule_key: "another-schedule" });
    assert.match(mismatch.error, /schedule/i);
    const queued = await f.api("/agents/" + source + "/messages", { prompt: "Pending fixture prompt", delay: 3600, start: false }, 202);
    f.touch("finish-source");
    await f.settled(source);
    assert.match((await clone(body)).error, /queued/i);
    assert.equal((await f.schedule(key)).last_target_key, source);
    const question = await f.seed("inquiry", "Ask fixture", false);
    await f.settled(question, "awaiting-input");
    const inquiry = await f.api("/agents/" + question + "/clone", cloneRequest("inquiry", false), 409);
    assert.match(inquiry.error, /inquiry/i);
    assert.equal((await f.schedule("inquiry")).last_target_key, question);
    assert.equal((await f.api("/agents")).agents.length, 2);
    console.log(JSON.stringify({ case: "refusals", missingExpectedSchedule: 409, wrongSchedule: 409, running: 409, queued: 409, inquiry: 409,
      queuedAccepted: Boolean(queued), activeAgents: 2 }));
  } finally { await f.close(); }
}

async function rebuildRecovery(lateWork, failStart = false) {
  const f = await fixture();
  let socket;
  try {
    const key = "recover";
    const source = await f.seed(key);
    const initial = await f.agent(source);
    await f.api("/schedules/" + key, { agent_key: source }, 200, "PATCH");
    const originalSchedule = await f.schedule(key);
    assert.equal(originalSchedule.agent_key, source, "explicit configured target before replacement");
    const sourcePath = "/agents/" + source;
    const clonePath = sourcePath + "/clone";
    const body = cloneRequest(key, true);
    if (failStart) f.touch("fail-start");
    else f.touch("gate-handoff");
    if (lateWork) f.touch("gate-finish");
    const pending = await f.api(clonePath, body, 201);
    const candidate = pending.agent.key;
    await until("one replacement process started", () => f.launches().length === 2);
    if (!failStart) {
      assert.equal((await f.schedule(key)).last_target_key, source);
      assert.equal((await f.api(clonePath, body, 201)).agent.key, candidate);
      await f.api(clonePath, cloneRequest(key, false), 409);
      await f.api(sourcePath, {}, 409, "DELETE");
      await f.api("/agents/" + candidate, {}, 409, "DELETE");
      await f.api("/schedules/" + key + "/run", { client_request_id: "client-new-dispatch" }, 409);
      const oldDispatch = await f.api("/schedules/" + key + "/run", { client_request_id: "client-seed-" + key });
      assert.equal(oldDispatch.agent.key, source);
      assert.equal(oldDispatch.run_id, initial.current_run_id);
    }
    if (lateWork) {
      await f.api("/agents/" + source + "/messages", { prompt: "Late source work", delay: 3600, start: false }, 202);
    }
    const scheduleFile = path.join(f.state, "schedules.json");
    const agentFile = path.join(f.state, "agent-runs", candidate + ".json");
    const pendingSchedules = readSchedules(scheduleFile, "utf8");
    const pendingAgent = JSON.parse(readAgent(agentFile, "utf8"));
    await f.stop("SIGKILL");
    await f.start();
    assert.equal((await f.api(clonePath, body, 201)).agent.key, candidate);
    const revisions = [];
    let priorRevision;
    if (!lateWork && !failStart && process.env.TYCHO_SCHEDULED_CONTEXT_LIVE === "1") {
      const { ticket } = await f.api("/live/ticket", {});
      socket = new WebSocket(f.origin.replace("http:", "ws:") + "/live", {
        protocols: ["tycho-streams", "ticket." + ticket], headers: { Origin: f.origin },
      });
      socket.addEventListener("message", event => {
        const payload = event.data.match(/<template>(.*?)<\/template>/)?.[1];
        if (payload) revisions.push(JSON.parse(payload).schedules);
      });
      priorRevision = await until("live schedule revision before cutover", () => revisions.at(-1));
    }
    f.touch("allow-session");
    if (lateWork || failStart) {
      await until("replacement requires recovery", async () => (await f.agent(candidate)).context_replacement_recovery);
      const retry = "/agents/" + candidate + "/context-replacement-recovery";
      if (lateWork) await f.settled(candidate, "stopped");
      await f.api(retry + "/retry", {});
      assert.equal((await f.agent(candidate)).running, false);
      assert.equal((await f.agent(candidate)).context_replacement_recovery, undefined);
      const restored = await f.schedule(key);
      assert.equal(restored.last_target_key, source);
      assert.equal(restored.agent_key, source);
      const preserved = await f.agent(source);
      assert.equal(preserved.current_run_id, initial.current_run_id);
      assert.equal(preserved.archived, false);
      if (lateWork) assert.equal(preserved.prompt_queue.entries[0].prompt, "Late source work");
    } else {
      await f.settled(candidate);
      await until("schedule switched after restart", async () => (await f.schedule(key)).last_target_key === candidate);
      if (socket) {
        await until("live schedule revision after cutover", () => revisions.some(revision => revision !== priorRevision));
        socket.close();
      }
      assert.equal(await archivedHistory(f, source), initial.current_run_id);
      const originalDispatch = await f.api("/schedules/" + key + "/run", { client_request_id: "client-seed-" + key });
      assert.equal(originalDispatch.run_id, initial.current_run_id);
      assert.equal(originalDispatch.agent.key, source);
      assert.equal((await f.schedule(key)).agent_key, candidate);

      // Reopen the state from the write boundary after source archive and
      // before publishing the new target. Both records come from this trial.
      await f.stop("SIGKILL");
      writeSchedules(scheduleFile, pendingSchedules);
      const finished = JSON.parse(readAgent(agentFile, "utf8"));
      delete finished.context_schedule_result;
      finished.context_pending_at = pendingAgent.context_pending_at;
      writeAgent(agentFile, JSON.stringify(finished));
      await f.start();
      const recovered = await f.schedule(key);
      assert.equal(recovered.last_target_key, candidate);
      assert.equal(recovered.agent_key, candidate);
      assert.equal(recovered.previous_target_key, source);
      assert.equal(recovered.run_count, originalSchedule.run_count);
      assert.equal(await archivedHistory(f, source), initial.current_run_id);
      const archived = await f.agent(source);
      assert.equal(f.launches().length, 2);
      assert.equal((await f.api("/agents")).agents.length, 1);
      assert(!readSchedules(scheduleFile, "utf8").includes("pending_context_replacement"));

      await f.stop();
      await f.start();
      assert.deepEqual(await f.schedule(key), recovered);
      assert.equal((await f.agent(source)).state_revision, archived.state_revision);
      assert.equal(await archivedHistory(f, source), initial.current_run_id);
    }
    const replay = await f.api(clonePath, body, 201);
    assert.equal(replay.agent.key, candidate);
    assert.equal(replay.archived, !lateWork && !failStart);
    assert.equal(f.launches().length, 2);
    if (!lateWork && !failStart) {
      const dispatchPath = "/schedules/" + key + "/run";
      const dispatch = { client_request_id: "client-new-dispatch" };
      const next = await f.api(dispatchPath, dispatch);
      assert.equal(next.agent.key, candidate);
      await f.settled(candidate);
      assert.equal((await f.api(dispatchPath, dispatch)).run_id, next.run_id);
      assert.equal((await f.schedule(key)).run_count, originalSchedule.run_count + 1);
      assert.equal(f.launches().length, 3);
      assert.equal(f.launches().at(-1).resume, true);
      assert.equal(await archivedHistory(f, source), initial.current_run_id);
    }
    console.log(JSON.stringify({ case: failStart ? "failed startup" : lateWork ? "late work" : "interrupted handoff",
      hostRestart: "SIGKILL", archiveWriteBoundary: !lateWork && !failStart ? "reopened" : null,
      secondRestart: !lateWork && !failStart ? "schedule and source revision unchanged" : null,
      nextOccurrence: !lateWork && !failStart ? "ran once on the recovered target" : null,
      liveScheduleUpdate: socket ? "received" : null,
      configuredTarget: "consistent", oldResult: "retained", nativeLaunchCount: f.launches().length,
      target: lateWork || failStart ? "source" : "replacement", retry: lateWork || failStart ? "cleared safely" : "same candidate" }));
  } finally {
    if (socket && socket.readyState !== WebSocket.CLOSED) socket.close();
    await f.close();
  }
}

async function cloneArchiveHold() {
  const f = await fixture();
  try {
    const key = "clone-archive-hold";
    const source = await f.seed(key);
    const sourcePath = "/agents/" + source;
    await f.api("/schedules/" + key, { agent_key: source }, 200, "PATCH");
    const sourceBefore = await f.agent(source);
    const scheduleBefore = await f.schedule(key);
    const replacement = cloneRequest(key, true);
    f.touch("gate-handoff");
    const pending = (await f.api(sourcePath + "/clone", replacement, 201)).agent;
    await until("fixture replacement is waiting before session start", () => f.launches().length === 2);
    assert.equal(pending.context_replacement_pending, true);

    const scheduleFile = path.join(f.state, "schedules.json");
    const recordsPath = path.join(f.state, "agent-runs");
    const readRecord = key => JSON.parse(readAgent(path.join(recordsPath, key + ".json")));
    const scheduleContents = () => readSchedules(scheduleFile, "utf8");
    const records = () => documentKeys(f.state, "agent");
    const schedulePending = scheduleContents();
    assert.equal(JSON.parse(schedulePending).schedules[0].pending_context_replacement.request_id, replacement.client_request_id);
    assert.notEqual(readRecord(source).archived, true);
    const blockedRequest = { archive_source: true, client_request_id: randomUUID() };
    async function assertHeld() {
      const before = records();
      const beforeSource = readRecord(source);
      const beforePending = readRecord(pending.key);
      for (const target of [source, pending.key]) {
        const url = "/agents/" + target + "/clone";
        for (const archive_source of [true, "true", "YES", "on", "1", 1]) {
          const result = await f.api(url, { ...blockedRequest, archive_source }, 409);
          assert.match(result.error, /pending context replacement/);
        }
        const context = await f.api(url, { ...blockedRequest, context_handoff: false }, 409);
        assert.match(context.error, /pending context replacement/);
        assert.notEqual(readRecord(target).archived, true);
      }
      assert.deepEqual(records(), before, "denials saved no clone records");
      assert.deepEqual(readRecord(source), beforeSource);
      assert.deepEqual(readRecord(pending.key), beforePending);
      assert.equal(scheduleContents(), schedulePending, "denials made no schedule writes");
      assert.equal(f.launches().length, 2, "denials made no provider launches");
    }

    await assertHeld();
    await f.stop();
    await f.start();
    await assertHeld();

    const copies = [];
    const cloneOnlyOptions = [
      {}, { archive_source: false }, { archive_source: "false" }, { archive_source: 0 },
      { archive_source: false, context_handoff: false }, { archive_source: "true", context_handoff: false }
    ];
    for (const target of [source, pending.key]) {
      for (const want of cloneOnlyOptions) {
        const body = { client_request_id: randomUUID(), ...want };
        const status = "context_handoff" in want ? 201 : 200;
        const url = "/agents/" + target + "/clone";
        const isolated = await f.api(url, body, status);
        const retry = await f.api(url, body, status);
        assert.equal(retry.agent.key, isolated.agent.key);
        assert.equal(isolated.archived, false);
        assert.equal(isolated.agent.run_count, 0);
        copies.push(isolated.agent.key);
      }
    }
    assert.equal(new Set(copies).size, copies.length);
    assert.equal(scheduleContents(), schedulePending, "clone-only retries left the pending operation intact");
    assert.equal(readRecord(pending.key).context_pending_at, pending.created_at);
    assert.equal((await f.api(sourcePath + "/clone", replacement, 201)).agent.key, pending.key);

    f.touch("allow-session");
    await f.settled(pending.key);
    await until("schedule has cut over to the original pending target", async () => (await f.schedule(key)).agent_key === pending.key);
    const resolved = await f.schedule(key);
    assert.equal(resolved.last_target_key, pending.key);
    assert.equal(resolved.previous_target_key, source);
    assert.equal(resolved.run_count, scheduleBefore.run_count);
    assert(!JSON.parse(scheduleContents()).schedules[0].pending_context_replacement);
    assert.equal(await archivedHistory(f, source), sourceBefore.current_run_id);
    assert.equal((await f.api(sourcePath + "/clone", replacement, 201)).agent.key, pending.key);
    assert.equal(f.launches().length, 2, "scheduled retry reused the original replacement");

    // The same refused intent can retire the replacement after the hold clears.
    const newPath = "/agents/" + pending.key + "/clone";
    const resolvedScheduleContents = scheduleContents();
    const accepted = await f.api(newPath, blockedRequest);
    assert.equal(accepted.archived, true);
    assert.equal(scheduleContents(), resolvedScheduleContents, "ordinary archive wrote no schedule state");
    assert.equal((await f.api(newPath, blockedRequest)).agent.key, accepted.agent.key);
    await f.stop();
    await f.start();
    assert.equal((await f.api(newPath, blockedRequest)).agent.key, accepted.agent.key);
    assert.equal((await f.agent(pending.key)).archived, true);
    assert.equal(records().length, 3 + copies.length);
    console.log(JSON.stringify({ case: "pending schedule clone archive hold", testedArchiveFlags: 6,
      guardedRecords: ["old source", "pending replacement"], holdAcrossRestart: true,
      contextRoute: "guarded", cloneOnlyCases: copies.length, schedulePreserved: true,
      cutover: "same replacement", archiveRetry: "same clone after restart" }));
  } finally { await f.close(); }
}

(async () => {
  assert(command, "Supply an absolute server command or --original with an exported checkout");
  const only = process.env.TYCHO_SCHEDULED_CONTEXT_CASE;
  if (!original && (!only || only === "schedule-prompt")) await schedulePromptAfterArchive();
  if (!original && (!only || only === "events")) await lifecycleHooks();
  if (!original && (!only || only === "async-hook")) await slowFinalizedHook();
  if (!original && (!only || only === "hooks")) await hookCases();
  if (!only || only === "browser" || only === "pending") {
    const { chromium } = require(process.env.TASK_PLAYWRIGHT || "playwright");
    const browser = await chromium.launch({ executablePath: chrome });
    try {
      console.log(JSON.stringify({ chrome: browser.version() }));
      if (only !== "pending") {
        await browserCase(browser, 1440, false);
        await browserCase(browser, 390, true);
      }
      if (!original) {
        for (const width of [390, 1440]) {
          await keepPendingSource(browser, width, true, false);
          await keepPendingSource(browser, width, false);
        }
        await keepPendingSource(browser, 390, true);
      }
    } finally { await browser.close(); }
  }
  if (!original && (!only || only === "archive-hold")) await cloneArchiveHold();
  if (!only || only === "refusals") await refusalCases();
  if (!original && (!only || only === "recovery")) {
    await rebuildRecovery(false);
    await rebuildRecovery(true);
    await rebuildRecovery(false, true);
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
