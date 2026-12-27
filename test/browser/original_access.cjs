const { writeCatalog } = require("../support/local_state.cjs");
// Compare the same browser actions on the reference, Ruby app and native app.
const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT ||
  require.resolve("playwright", { paths: [process.cwd()] }));
const PIN = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const VIEWPORTS = [[1440, 1000], [390, 844], [320, 844]];
const RUBY = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const TOOL_PATH = [path.dirname(RUBY), "/usr/bin", "/bin"].join(path.delimiter);

async function browserContext(browser, base, width, height, options = {}) {
  const context = await browser.newContext({
    viewport: { width, height }, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce",
    isMobile: width < 400, hasTouch: width < 400, serviceWorkers: "block", ...options,
  });
  await context.route("**/*", route => new URL(route.request().url()).origin === base
    ? route.continue() : route.abort());
  return context;
}

async function checkAccess(browser, fixture, width, height) {
  const { base, token } = fixture;
  const context = await browserContext(browser, base, width, height);
  const page = await context.newPage();
  page.setDefaultTimeout(18000);
  const url = base + "/ui#project/atlas";
  const field = page.getByLabel("Remote token", { exact: true });
  const title = page.getByRole("heading", { name: "Atlas", exact: true });
  await page.goto(url);
  await field.waitFor();
  assert.equal(await field.getAttribute("type"), "password");
  await field.fill("wrong-fixture-token");
  await field.press("Tab");
  const save = page.getByRole("button", { name: "Save", exact: true });
  assert.equal(await save.evaluate(el => el === document.activeElement), true);
  const rejected = page.waitForResponse(r => r.url().startsWith(base + "/") && r.status() === 401 &&
    r.request().headers().authorization === "Bearer wrong-fixture-token");
  await save.press("Enter");
  await rejected;
  await field.waitFor();
  assert.equal(await title.isVisible(), false);
  await field.fill(token);
  await save.click();
  await title.waitFor();
  await field.waitFor({ state: "hidden" });
  assert.equal(page.url(), url);
  await page.reload();
  await title.waitFor();
  assert.equal(await field.isVisible(), false);
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  assert.equal(page.url(), url);
  const fresh = await browserContext(browser, base, width, height);
  try {
    const otherPage = await fresh.newPage();
    await otherPage.goto(url);
    await otherPage.getByLabel("Remote token", { exact: true }).waitFor();
    assert.equal(await otherPage.getByRole("heading", { name: "Atlas", exact: true }).isVisible(), false);
  } finally { await fresh.close(); }

  const newToken = randomUUID();
  const lostAccess = page.waitForResponse(r => r.url().startsWith(base + "/") && r.status() === 401);
  await fixture.restart(newToken);
  await lostAccess;
  await field.waitFor();
  assert.equal(page.url(), url);
  await field.fill(newToken);
  await save.click();
  await field.waitFor({ state: "hidden" });
  await title.waitFor();
  assert.equal(page.url(), url);
  await page.reload();
  await title.waitFor();
  assert.equal(await field.isVisible(), false);
  await page.goto(base + "/ui#project/missing");
  await page.getByRole("heading", { name: "Project not found", exact: true }).waitFor();
  await page.getByText("Return to the Agents tab and choose an active project.", { exact: true }).waitFor();
  assert.equal(await field.isVisible(), false);
  await context.close();
  console.log(width + "x" + height + " passed: missing and wrong bearer, Tab and Enter, Save, saved reload, fresh context, live 401, reconnect, missing project");
}

function startFixture(target, executable, root, projects, token, port, codex, peerCA, trackWorkers, scheduleClock) {
  const env = { PATH: TOOL_PATH, HOME: root, TMPDIR: root,
    ...(peerCA ? { SSL_CERT_FILE: peerCA, CURL_CA_BUNDLE: peerCA } : {}) };
  if (target) {
    if (scheduleClock) {
      env.TYCHO_SCHEDULE_CLOCK_FILE = path.join(root, "clock");
      if (!fs.existsSync(env.TYCHO_SCHEDULE_CLOCK_FILE)) fs.writeFileSync(env.TYCHO_SCHEDULE_CLOCK_FILE, scheduleClock);
    }
    writeCatalog(path.join(root, "catalog.json"), JSON.stringify({ projects }), { mode: 0o600 });
    if (token) fs.writeFileSync(path.join(root, "remote-token"), token, { mode: 0o600 });
    const args = target === "--ruby" ? [path.resolve(__dirname, "../../app/server.rb")] : [];
    return spawn(executable, args, { cwd: root, stdio: "ignore", detached: trackWorkers,
      env: { ...env, TYCHO_STATE_DIR: root, TYCHO_PORT: String(port), ...(codex ? { TYCHO_CODEX: codex } : {}) } });
  }

  const config = path.join(root, "hq.yml");
  if (!fs.existsSync(config)) fs.writeFileSync(config, JSON.stringify({ projects }));
  return spawn(RUBY, ["test/browser/project_creation_server.rb",
    "serve", "--host", "127.0.0.1", "--port", String(port)], {
    cwd: executable, detached: trackWorkers,
    env: { ...env, GEM_PATH: execFileSync(RUBY, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" }),
      TYCHO_PROJECT_TEST_HOME: root, TYCHO_HOME: path.join(root, ".tycho"),
      TYCHO_DISABLE_SCHEDULE_PROCESS_DETECTION: "1",
      TYCHO_CONFIG_PATH: config, TYCHO_SCHEDULES_PATH: path.join(root, "schedules.yml"),
      TYCHO_LOGS_ROOT: path.join(root, "logs"), TYCHO_REMOTE_TOKEN: token, TYCHO_GH_BIN: "/usr/bin/false",
      ...(codex ? { TYCHO_CODEX_BIN: codex } : {}) },
    stdio: "ignore",
  });
}

async function withCleanup(check, cleanup) {
  let failed = false;
  try {
    await check();
  } catch (error) {
    failed = true;
    throw error;
  } finally {
    try {
      await cleanup(failed);
    } catch (error) {
      if (!failed) throw error;
      console.error("Fixture cleanup failed:", error);
    }
  }
}

function fixtureProcesses(sessions, signal) {
  // macOS ps does not expose the POSIX session ID. Read it with CRuby.
  const script = `
    signal = ARGV.shift
    sessions = ARGV.map(&:to_i)
    IO.popen(["/bin/ps", "-ax", "-o", "pid=,stat="]) do |processes|
      processes.each_line do |line|
        pid, state = line.split
        next if state.start_with?("Z")
        pid = pid.to_i
        begin
          next unless sessions.include?(Process.getsid(pid))
          puts pid
          Process.kill(signal, pid) unless signal.empty?
        rescue Errno::ESRCH, Errno::EPERM
          # The process exited or is no longer accessible.
        end
      end
    end
    abort "Could not list fixture processes" unless $?.success?
  `;
  return execFileSync(RUBY, ["-e", script, signal, ...sessions], {
    encoding: "utf8", timeout: 20000,
  }).trim();
}

async function stopFixtureWorkers(sessions, failed) {
  if (!sessions.size) return;

  async function drain(timeout) {
    const deadline = performance.now() + timeout;
    let empty = false;
    for (;;) {
      const pending = fixtureProcesses(sessions, "");
      if (!pending && empty) return "";
      if (pending && performance.now() >= deadline) return pending;
      // Recheck an empty scan in case a worker exited while spawning a child.
      empty = !pending;
      await delay(50);
    }
  }

  // Workers use separate process groups inside the fixture's session.
  let pending = await drain(failed ? 0 : 4000);
  for (const signal of ["TERM", "KILL"]) {
    if (!pending) return;
    fixtureProcesses(sessions, signal);
    pending = await drain(2000);
  }
  if (pending) throw Error("Fixture processes still running: " + pending.replaceAll("\n", ", "));
}

async function withFixture(target, executable, protectedAccess, check, projectCount, worker, peerCA, trackWorkers, scheduleClock) {
  const socket = net.createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const port = socket.address().port;
  await new Promise(resolve => socket.close(resolve));
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "remote-ui-access-")));
  const workspace = path.join(root, "atlas");
  const projects = [];
  if (projectCount > 0) {
    fs.mkdirSync(workspace);
    projects.push({ key: "atlas", name: "Atlas", path: workspace });
  }
  for (let index = 1; index < projectCount; ++index) {
    const suffix = String(index).padStart(2, "0");
    const key = "fixture-" + suffix;
    const folder = path.join(root, key);
    fs.mkdirSync(folder, { mode: 0o700 });
    projects.push({ key, name: "Fixture project " + suffix, path: folder });
  }
  let codex;
  if (worker) {
    codex = path.join(root, "codex");
    fs.copyFileSync(worker, codex);
    fs.chmodSync(codex, 0o700);
  }
  const token = protectedAccess ? randomUUID() : "";
  const base = "http://127.0.0.1:" + port;
  const sessions = trackWorkers ? new Set() : null;
  let child, stopped;
  async function start(value) {
    fs.writeFileSync(path.join(root, "schedules.yml"), "schedules: []\n");
    child = startFixture(target, executable, root, projects, value, port, codex, peerCA, trackWorkers, scheduleClock);
    if (child.pid) sessions?.add(child.pid);
    let spawnError;
    child.once("error", error => { spawnError = error; });
    stopped = new Promise(resolve => child.once("close", resolve));
    const deadline = Date.now() + 15000;
    for (;;) {
      if (spawnError) throw spawnError;
      if (child.exitCode !== null || child.signalCode || Date.now() > deadline) throw Error("Fixture did not start");
      const response = await fetch(base + "/projects", {
        headers: value ? { Authorization: "Bearer " + value } : {}, signal: AbortSignal.timeout(1000),
      }).catch(() => null);
      if (response?.ok) {
        const { projects } = await response.json();
        assert.equal(projects.length, projectCount);
        assert.equal(projects.find(item => item.key === "atlas")?.path, projectCount > 0 ? workspace : undefined);
        break;
      }
      await delay(100);
    }
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timeout = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await stopped; } finally { clearTimeout(timeout); child = null; }
  }
  await withCleanup(async () => {
    await start(token);
    // Restart keeps independent workers from the old server alive.
    await check({ base, root, workspace, token, restart: async value => { await stop(); await start(value); } });
  }, async failed => {
    await stop();
    if (sessions) await stopFixtureWorkers(sessions, failed);
    fs.rmSync(root, { recursive: true, force: true, maxRetries: 3 });
  });
}

async function checkAnonymous(browser, { base }, width, height) {
  const context = await browserContext(browser, base, width, height);
  try {
    const page = await context.newPage();
    const catalog = page.waitForResponse(r => [base + "/projects", base + "/servers/resources"].includes(r.url()) && r.status() === 200);
    await page.goto(base + "/ui#project/atlas");
    await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    assert.equal((await catalog).request().headers().authorization, undefined);
    assert.equal(await page.getByLabel("Remote token", { exact: true }).isVisible(), false);
  } finally { await context.close(); }
  console.log(width + "x" + height + " passed: anonymous loopback with no bearer");
}

async function run(args, checks, { trackWorkers = false } = {}) {
  if (args.length > 0 && (args.length !== 2 || !["--original", "--ruby", "--binary"].includes(args[0]))) {
    throw Error("Use [--original REPO | --ruby RUBY_PATH | --binary BINARY_PATH]");
  }
  const [mode = "--original", input = "."] = args;
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "shell-browser-")));
  let browser;
  await withCleanup(async () => {
    let executable = path.resolve(input);
    if (mode === "--original") {
      executable = path.join(root, "reference");
      fs.mkdirSync(executable);
      const archive = path.join(root, "original.tar");
      execFileSync("git", ["-C", path.resolve(input), "archive", "-o", archive, PIN, "bin", "lib", "config",
        "test/browser/project_creation_server.rb", "test/support/test_environment.rb", "Gemfile", "Gemfile.lock"]);
      execFileSync("tar", ["-xf", archive, "-C", executable]);
    } else fs.accessSync(executable, fs.constants.X_OK);
    browser = await chromium.launch({ executablePath: process.env.CHROME_PATH ||
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      env: fixtureChromeEnvironment(root, TOOL_PATH) });
    console.log(`${mode} Chrome ${browser.version()} on ${os.type()} ${os.release()} ${os.arch()}`);
    const trackFixtureWorkers = trackWorkers && process.platform !== "win32";
    await checks(browser, (protectedAccess, check, projectCount = 1, worker, peerCA, scheduleClock) =>
      withFixture(mode === "--original" ? null : mode, executable, protectedAccess, check,
        projectCount, worker, peerCA, trackFixtureWorkers, scheduleClock), mode === "--original");
  }, async () => {
    await browser?.close();
    fs.rmSync(root, { recursive: true, force: true });
  });
}

module.exports = { run, browserContext, VIEWPORTS };
if (require.main === module) run(process.argv.slice(2), async (browser, fixture) => {
  for (const [width, height] of VIEWPORTS) {
    await fixture(true, sample => checkAccess(browser, sample, width, height));
    await fixture(false, sample => checkAnonymous(browser, sample, width, height));
  }
}).catch(error => { console.error(error); process.exitCode = 1; });
