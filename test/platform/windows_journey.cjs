"use strict";

const { writeCatalog, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { createHash, randomUUID } = require("node:crypto");
const fs = require("node:fs/promises");
const { tmpdir } = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [mode, input] = process.argv.slice(2);
assert(process.argv.length === 4 && input && ["--binary", "--ruby"].includes(mode),
  "Usage: node test/platform/windows_journey.cjs --binary EXE | --ruby RUBY");
const target = path.resolve(input);
const repo = path.resolve(__dirname, "../..");
const ruby = execFileSync(mode === "--ruby" ? target : process.env.TYCHO_JOURNEY_RUBY || "ruby",
  ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const command = mode === "--ruby" ? [ruby, path.join(repo, "app", "server.rb")] : [target];
const projectKey = "release-workbench";
const projectName = "Release Workbench";
const agentName = "Local release check";
const harnessKey = "journey-fixture";
const scheduleKey = "release-fixture-check";
const scheduleName = "Release fixture schedule";
const scheduleCron = "0 9 1 1 *";
const token = randomUUID();
const invalidToken = randomUUID();
const proof = randomUUID();
const prompt = "Read the local fixture " + randomUUID();
const summary = "Workspace result " + proof;

function productEnvironment(root, home, state, port) {
  const unavailable = path.join(root, "unavailable.exe");
  const env = {
    HOME: home, USERPROFILE: home, APPDATA: home, LOCALAPPDATA: home, CODEX_HOME: home,
    TEMP: root, TMP: root, TMPDIR: root, TZ: "UTC",
    TYCHO_STATE_DIR: state, TYCHO_TOKEN_FILE: path.join(state, "remote-token"), TYCHO_PORT: String(port),
  };
  for (const tool of ["CODEX", "CLAUDE", "OPENCODE", "PI", "AGY", "DSH", "TAILSCALE", "GH"]) {
    env["TYCHO_" + tool] = unavailable;
  }
  const directories = [path.dirname(ruby), "/usr/bin", "/bin"];
  if (process.platform === "win32") {
    assert(process.env.SystemRoot, "SystemRoot is required");
    env.SystemRoot = process.env.SystemRoot;
    directories.splice(1, 2, path.join(env.SystemRoot, "System32"), env.SystemRoot);
  }
  env.PATH = directories.join(path.delimiter);
  return env;
}

function startHost(root, home, state, port) {
  const [program, ...args] = command;
  const child = spawn(program, args, {
    cwd: root, env: productEnvironment(root, home, state, port), windowsHide: true,
    stdio: ["ignore", "pipe", "pipe"],
  });
  const closed = new Promise(resolve => child.once("close", resolve));
  let stdout = "";
  let stderr = "";
  child.stderr.on("data", chunk => { stderr = (stderr + chunk).slice(-2000); });
  const ready = new Promise((resolve, reject) => {
    child.once("error", reject);
    child.stdout.on("data", chunk => {
      stdout = (stdout + chunk).slice(-2000);
      const origin = stdout.match(/^Tycho Next listening on (http:\/\/127\.0\.0\.1:\d+)\r?$/m)?.[1];
      if (origin && /^Access: token required\r?$/m.test(stdout)) resolve(origin);
    });
    closed.then(code => reject(Error(`Host exited during startup (${code})\n${stdout}${stderr}`)));
  });
  async function stop() {
    child.kill();
    const force = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await closed; } finally { clearTimeout(force); }
  }
  return { pid: child.pid, ready, stop, diagnostics: () => stderr };
}

function samePath(actual, expected, label) {
  assert.equal(path.relative(expected, actual), "", label);
}

async function main() {
  const root = await fs.realpath(await fs.mkdtemp(path.join(tmpdir(), "tnext-journey-")));
  const home = path.join(root, "fixture home");
  const state = path.join(root, "state");
  const fixture = path.join(root, "local provider.rb");
  const stage = name => console.log(JSON.stringify({ check: name }));
  let browser, context, host, origin, page, releaseHold;
  let stopProcesses;
  let phase = "prepare";
  const errors = [];
  const ui = hash => origin + "/ui" + hash;
  const post = (page, route, action) => Promise.all([
    page.waitForResponse(response => response.url() === origin + route && response.request().method() === "POST"),
    action(),
  ]).then(([response]) => response);
  async function api(route, body, expected = 200) {
    const headers = { Authorization: "Bearer " + token, Connection: "close" };
    const options = { headers, redirect: "error", signal: AbortSignal.timeout(4000) };
    if (body) {
      headers["Content-Type"] = "application/json";
      options.method = "POST";
      options.body = JSON.stringify(body);
    }
    const response = await fetch(origin + route, options);
    const result = await response.text();
    assert.equal(response.status, expected, `${options.method || "GET"} ${route}: ${result}`);
    return JSON.parse(result);
  }
  async function until(label, check) {
    const deadline = Date.now() + 12000;
    do {
      const result = await check();
      if (result) return result;
      await delay(100);
    } while (Date.now() < deadline);
    throw Error("Timed out waiting for " + label);
  }
  function alive(pid) {
    try { process.kill(pid, 0); return true; }
    catch (error) {
      if (error.code !== "ESRCH") throw error;
      return false;
    }
  }
  function redact(text) {
    return text.replaceAll(token, "[redacted]").replaceAll(invalidToken, "[redacted]")
      .replaceAll(prompt, "[fixture prompt]").replaceAll(proof, "[fixture proof]")
      .replace(/\bBearer\s+[A-Za-z0-9._~+\/-]+=*/gi, "Bearer [redacted]")
      .replace(/\b(?:token|api[_ -]?key|secret|password)["']?\s*[:=]\s*["']?[^\s"',;}]+/gi, "[redacted]");
  }
  async function readTail(file, limit = 4096) {
    try {
      const handle = await fs.open(file, "r");
      try {
        const { size } = await handle.stat();
        const offset = Math.max(0, size - limit);
        const buffer = Buffer.alloc(size - offset);
        const { bytesRead } = await handle.read(buffer, 0, buffer.length, offset);
        const text = buffer.subarray(0, bytesRead).toString("utf8");
        return { bytes: size, tail: redact(text) };
      } finally {
        await handle.close();
      }
    } catch (error) {
      return { error: error.code || error.name };
    }
  }
  function processState(pid) {
    if (!Number.isInteger(pid) || pid <= 0) return null;
    try { return { pid, alive: alive(pid) }; }
    catch (error) { return { pid, error: error.code || error.name }; }
  }
  async function failureSnapshot() {
    const workspace = path.join(home, "tycho-projects", projectKey);
    const runs = path.join(state, "agent-runs");
    const receipt = await fs.stat(path.join(workspace, "launches.jsonl")).then(
      ({ size }) => ({ exists: true, bytes: size }),
      error => error.code === "ENOENT" ? { exists: false } : { error: error.code || error.name },
    );
    const child = await readTail(path.join(workspace, "hold-child.pid"), 32);
    const records = [];
    const keys = await fs.readdir(runs).catch(error => {
      if (error.code !== "ENOENT") throw error;
      return [];
    });
    for (const name of keys.filter(name => /^release-workbench-agent-[0-9a-f]{24}\.json$/.test(name))) {
      const raw = JSON.parse(await fs.readFile(path.join(runs, name), "utf8"));
      const record = Object.fromEntries(["key", "phase", "result", "current_run_id", "pid", "run_count", "run_attempt",
        "revision", "started_at", "attempt_output_started_at", "finished_at", "last_exit_code", "stop_requested_at"]
        .map(key => [key, raw[key]]));
      const directory = path.join(runs, name.slice(0, -5));
      const snapshot = { record, provider: processState(record.pid),
        workerLog: await readTail(path.join(directory, "worker.log")) };
      if (/^[0-9a-f-]{36}$/i.test(record.current_run_id)) {
        const attempt = record.run_attempt > 0 ? record.run_attempt + "-" : "";
        const turn = path.join(directory, record.current_run_id);
        snapshot.stderr = await readTail(path.join(turn, attempt + "stderr.log"));
        const events = await readTail(path.join(turn, attempt + "events.jsonl"));
        snapshot.events = events.tail === undefined ? events : { bytes: events.bytes, tail: events.tail.trim().split(/\r?\n/)
          .slice(-12).flatMap(line => {
            try {
              const event = JSON.parse(line);
              return [{ type: event.type, itemType: event.item?.type, error: event.error?.message }];
            } catch {
              return [];
            }
          }) };
      }
      records.push(snapshot);
    }
    return { phase, state, workspace, host: processState(host?.pid), launches: receipt,
      fixtureChild: processState(Number(child.tail)),
      stopProcesses: stopProcesses?.map(processState), records };
  }
  async function start(port) {
    host = startHost(root, home, state, port);
    const timeout = delay(12000, undefined, { ref: false }).then(() => { throw Error("No protected loopback startup message"); });
    return Promise.race([host.ready, timeout]);
  }
  async function freshPage() {
    context = await browser.newContext({ viewport: { width: 1440, height: 1000 }, serviceWorkers: "block" });
    await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
    context.setDefaultTimeout(12000);
    const page = await context.newPage();
    page.on("pageerror", error => errors.push(error.message));
    return page;
  }
  async function signIn(page, invalidFirst) {
    const input = page.getByLabel("Remote token", { exact: true });
    const save = page.getByRole("button", { name: "Save", exact: true });
    await input.waitFor();
    assert.equal(await input.getAttribute("type"), "password");
    assert.equal(await input.inputValue(), "");
    const submit = async (value, status) => {
      await input.fill(value);
      const [response] = await Promise.all([
        page.waitForResponse(reply => new URL(reply.url()).pathname === "/projects" &&
          reply.request().headers().authorization === "Bearer " + value),
        save.click(),
      ]);
      assert.equal(response.status(), status);
    };
    if (invalidFirst) {
      await submit(invalidToken, 401);
      await input.waitFor();
    }
    await submit(token, 200);
    await input.waitFor({ state: "hidden" });
  }
  const visibleText = (page, region, value) => page.getByRole("region", { name: region, exact: true })
    .getByText(value, { exact: true }).filter({ visible: true }).first();
  const onceOnly = async (key, workspace, runId, schedule = false) => {
    const { agents } = await api("/agents");
    assert.deepEqual(agents.map(agent => agent.key), [key]);
    const { agent } = await api("/agents/" + key);
    assert.deepEqual([agent.project_key, agent.current_run_id, agent.run_count, agent.running, agent.last_exit_code],
      [projectKey, runId, 1, false, 0]);
    const launches = (await fs.readFile(path.join(workspace, "launches.jsonl"), "utf8")).trim().split(/\r?\n/).map(JSON.parse);
    assert.equal(launches.length, 1);
    assert.equal(launches[0].prompt, prompt);
    if (schedule) {
      const row = (await api("/schedules/" + scheduleKey)).schedule;
      assert.deepEqual([row.name, row.project_key, row.cron, row.timezone, row.message],
        [scheduleName, projectKey, scheduleCron, "UTC", "Synthetic schedule message."]);
    }
  };

  try {
    await fs.mkdir(home, { mode: 0o700 });
    await fs.mkdir(state, { mode: 0o700 });
    await fs.copyFile(path.join(__dirname, "../fixtures/daily_codex.rb"), fixture);
    await fs.writeFile(path.join(state, "remote-token"), token, { mode: 0o600 });
    writeCatalog(path.join(state, "catalog.json"), '{"projects":[]}\n');
    writeSetting(path.join(state, "harnesses.json"), JSON.stringify({
      custom_harnesses: [{ key: harnessKey, adapter: "codex", execution_command: [ruby, fixture] }],
    }));
    const artifact = { mode, platform: process.platform, arch: process.arch };
    if (mode === "--binary") artifact.sha256 = createHash("sha256").update(await fs.readFile(target)).digest("hex");
    phase = "startup";
    origin = await start(0);
    const options = process.env.CHROME_PATH ? { executablePath: path.resolve(process.env.CHROME_PATH) } : { channel: "chrome" };
    browser = await chromium.launch(options);
    console.log(JSON.stringify({ ...artifact, chrome: browser.version(), node: process.versions.node }));

    phase = "sign-in and empty onboarding";
    page = await freshPage();
    await page.goto(ui("#now"));
    assert.equal((await fetch(origin + "/projects", { signal: AbortSignal.timeout(4000) })).status, 401);
    await signIn(page, true);
    await page.reload();
    const onboarding = page.locator("#onboarding");
    await onboarding.getByRole("heading", { name: "Coding agent orchestrations using your own harness", exact: true }).waitFor();
    await onboarding.getByRole("button", { name: "Create Welcome Sandbox", exact: true }).waitFor();
    assert.deepEqual((await api("/projects")).projects, []);
    const setup = (await api("/setup/project-creation")).project_creation;
    samePath(setup.home, home, "Fixture home mismatch");
    samePath(setup.starter_directory, path.join(home, "tycho-projects"), "Fixture starter directory mismatch");
    stage(phase);

    phase = "create project";
    await onboarding.getByRole("link", { name: "New project", exact: true }).click();
    await page.getByLabel("Project Name", { exact: true }).fill(projectName);
    const created = await post(page, "/projects", () => page.getByRole("button", { name: "Create project", exact: true }).click());
    assert.equal(created.status(), 201, "POST /projects");
    const { project } = await created.json();
    assert.deepEqual([project.key, project.name], [projectKey, projectName]);
    const workspace = path.join(home, "tycho-projects", projectKey);
    samePath(await fs.realpath(project.path), workspace, "Created workspace mismatch");
    await page.getByRole("dialog", { name: "Project created" }).getByRole("button", { name: "Okay" }).click();
    await page.waitForURL(ui("#project/" + projectKey));
    await page.getByRole("heading", { name: projectName, exact: true }).waitFor();
    stage(phase);

    phase = "start real local worker and open summary";
    await fs.writeFile(path.join(workspace, "expected-prompt"), prompt);
    await fs.writeFile(path.join(workspace, "proof"), proof);
    await page.getByRole("link", { name: "New agent", exact: true }).click();
    await page.waitForURL(ui("#project/" + projectKey + "/agent/new"));
    const form = page.locator("#task-full-entry form");
    await form.getByRole("button", { name: "Options", exact: true }).click();
    await form.locator("#task-advanced > summary").click();
    await form.getByRole("combobox", { name: "Harness", exact: true }).selectOption(harnessKey);
    await form.getByRole("textbox", { name: "Name (optional)" }).fill(agentName);
    await form.getByRole("textbox", { name: "Prompt", exact: true }).fill(prompt);
    const started = await post(page, "/agents", () => form.getByRole("button", { name: /^Create and run$/i }).click());
    assert.equal(started.status(), 201, "POST /agents");
    const request = started.request().postDataJSON();
    assert.deepEqual([request.project_key, request.agent, request.start], [projectKey, harnessKey, true]);
    const { agent } = await started.json();
    const key = encodeURIComponent(agent.key);
    const conversation = "#agent/" + key;
    await page.waitForURL(ui(conversation));
    let detail;
    const deadline = Date.now() + 20000;
    do {
      detail = (await api("/agents/" + key)).agent;
      if (!detail.running && detail.last_exit_code != null) break;
      await delay(150);
    } while (Date.now() < deadline);
    assert.equal(detail.last_exit_code, 0, "Local worker exit code");
    assert(detail.current_run_id, "Run ID missing");
    const saved = conversation + "/summary/" + encodeURIComponent(detail.current_run_id);
    await page.reload();
    await visibleText(page, "Conversation", summary).waitFor();
    await page.getByRole("link", { name: "Summary", exact: true }).click();
    await page.waitForURL(ui(saved));
    await visibleText(page, "Summary", summary).waitFor();
    await onceOnly(key, workspace, detail.current_run_id);
    stage(phase);

    phase = "create schedule";
    await page.getByRole("link", { name: "Schedules", exact: true }).click();
    await page.getByRole("link", { name: "Create schedule", exact: true }).click();
    const schedule = page.locator("#schedule-form");
    await schedule.getByLabel("Key", { exact: true }).fill(scheduleKey);
    await schedule.getByLabel("Name", { exact: true }).fill(scheduleName);
    await schedule.getByLabel("Project", { exact: true }).selectOption(projectKey);
    await schedule.getByLabel("Cron", { exact: true }).fill(scheduleCron);
    await schedule.getByLabel("Timezone", { exact: true }).selectOption("UTC");
    await schedule.getByLabel("Harness", { exact: true }).selectOption(harnessKey);
    await schedule.getByLabel("Run message", { exact: true }).fill("Synthetic schedule message.");
    const submitted = await post(page, "/schedules", () => schedule.getByRole("button", { name: "Create schedule", exact: true }).click());
    assert.equal(submitted.status(), 201, "POST /schedules");
    const row = page.locator(`[data-live-row="schedule:${scheduleKey}"]`).getByText(scheduleName, { exact: true });
    await row.waitFor();
    await onceOnly(key, workspace, detail.current_run_id, true);
    stage(phase);

    phase = "real restart and saved summary, conversation and schedule";
    await context.close();
    context = undefined;
    const oldPid = host.pid;
    await host.stop();
    host = undefined;
    assert.equal(await start(Number(new URL(origin).port)), origin);
    assert.notEqual(host.pid, oldPid);
    page = await freshPage();
    await page.goto(ui(saved));
    await signIn(page, false);
    await visibleText(page, "Summary", summary).waitFor();
    assert.equal(page.url(), ui(saved));
    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await visibleText(page, "Conversation", prompt).waitFor();
    await visibleText(page, "Conversation", summary).waitFor();
    await page.getByRole("link", { name: "Schedules", exact: true }).click();
    await page.getByText(scheduleName, { exact: true }).filter({ visible: true }).waitFor();
    await onceOnly(key, workspace, detail.current_run_id, true);
    assert.deepEqual(errors, [], "Browser page errors");
    console.log(JSON.stringify({ check: phase, oldPid, newPid: host.pid, runs: 1, runId: detail.current_run_id }));

    phase = "stop an agent and its child process";
    releaseHold = path.join(workspace, "release");
    await fs.writeFile(path.join(workspace, "hold"), "");
    await fs.writeFile(path.join(workspace, "hold-child"), "");
    const held = (await api("/agents", {
      project_key: projectKey, name: "Stop fixture", agent: harnessKey, prompt, start: true,
      client_request_id: randomUUID(),
    }, 201)).agent;
    const heldRoute = "/agents/" + encodeURIComponent(held.key);
    const heldPid = await until("running provider", async () => {
      const current = (await api(heldRoute)).agent;
      assert(current.running, current.summary);
      return current.stoppable && current.pid;
    });
    const childPid = await until("provider child PID", async () => {
      const receipt = await fs.readFile(path.join(workspace, "hold-child.pid"), "utf8").catch(error => {
        if (error.code !== "ENOENT") throw error;
        return "";
      });
      return Number(receipt) || false;
    });
    const workerPid = Number(await fs.readFile(path.join(workspace, "hold-worker.pid"), "utf8"));
    stopProcesses = [workerPid, heldPid, childPid];
    assert.equal(new Set([host.pid, ...stopProcesses]).size, 4, "The host and run processes must be distinct");
    assert(stopProcesses.every(pid => Number.isInteger(pid) && pid > 0 && alive(pid)),
      "The worker, provider and child must be active before Stop");
    await api(heldRoute + "/stop", { run_id: randomUUID() }, 409);
    assert(stopProcesses.every(alive), "A Stop for an unknown run must leave the active run alone");
    await api(heldRoute + "/stop", { run_id: held.current_run_id });
    await until("saved stopped run", async () => {
      const current = (await api(heldRoute)).agent;
      if (current.running) return false;
      assert.deepEqual([current.status, current.summary, current.pid], ["stopped", "Run stopped.", null]);
      return current;
    });
    await until("worker and provider tree exited", () => stopProcesses.every(pid => !alive(pid)));
    assert(alive(host.pid), "Stop must leave the host running");
    console.log(JSON.stringify({ check: phase, workerPid, providerPid: heldPid, childPid, exited: true }));

    phase = "start and stop the schedule daemon";
    const daemon = await api("/schedules/daemon/start", { interval: 1, dry_run: true }, 202);
    try {
      await until("daemon heartbeat", async () => (await api("/schedules")).daemon.status === "running");
      assert(daemon.pid > 0 && daemon.pid !== host.pid && alive(daemon.pid));
    } finally {
      await api("/schedules/daemon/stop", {}, 202);
    }
    await until("daemon exit", () => !alive(daemon.pid));
    assert.equal((await api("/schedules")).daemon.status, "stopped");
    console.log(JSON.stringify({ check: phase, PID: daemon.pid, exited: true }));

    phase = "archive a disposable project with the deletion worker";
    const disposable = (await api("/projects", { name: "Delete fixture", key: "delete-fixture",
      creation_request_id: randomUUID() }, 201)).project;
    const deletion = "/projects/delete-fixture/deletion";
    await api(deletion, { confirmation: disposable.key, request_id: randomUUID(), remove_data: false }, 202);
    await until("project deletion completion", async () => {
      const job = (await api(deletion)).deletion;
      assert.notEqual(job.status, "failed", job.error);
      return job.status === "completed";
    });
    assert.deepEqual((await api("/projects")).projects.map(project => project.key), [projectKey]);
    assert((await fs.stat(disposable.path)).isDirectory(), "Deletion must keep the workspace");
    console.log(JSON.stringify({ check: phase, status: "completed", workspaceRetained: true }));
  } catch (error) {
    const snapshot = await failureSnapshot().catch(failure => ({ error: failure.code || failure.name }));
    console.error("Disposable fixture failure snapshot " + JSON.stringify(snapshot));
    const view = page && !page.isClosed() ? await page.locator("body").ariaSnapshot({ timeout: 1500 }).catch(() => "") : "";
    throw Error(`${phase}: ${error.message}\n${view.slice(0, 2400)}\n${host?.diagnostics() || ""}`
      .replaceAll(token, "[redacted]").replaceAll(invalidToken, "[redacted]"));
  } finally {
    try { await browser?.close(); } finally {
      if (releaseHold) await fs.writeFile(releaseHold, "");
      await host?.stop();
      await fs.rm(root, { recursive: true, force: true, maxRetries: 5 });
    }
  }
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
