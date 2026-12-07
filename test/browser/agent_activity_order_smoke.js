const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const net = require("node:net");
const { execFile, spawn } = require("node:child_process");
const { once } = require("node:events");
const { promisify } = require("node:util");
const { chromium } = require("playwright");

const exec = promisify(execFile);
const root = path.resolve(__dirname, "../..");
const fixture = path.join(__dirname, "agent_activity_order_fixture.rb");

async function availablePort() {
  const probe = net.createServer();
  probe.listen(0, "127.0.0.1");
  await once(probe, "listening");
  const { port } = probe.address();
  probe.close();
  await once(probe, "close");
  return port;
}

async function waitFor(check, duration = 10000) {
  const expires = Date.now() + duration;
  while (Date.now() < expires) {
    if (await check()) return;
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  throw Error("Timed out waiting for fixture state");
}

async function main() {
  const temp = await fs.mkdtemp(path.join(os.tmpdir(), "tycho-agent-activity-order-"));
  const config = path.join(temp, "config.yml");
  const logs = path.join(temp, "logs");
  const env = {
    ...process.env, HOME: temp, TYCHO_HOME: temp, TYCHO_CONFIG_PATH: config, TYCHO_LOGS_ROOT: logs,
    TYCHO_SCHEDULES_PATH: path.join(temp, "schedules.yml"),
  };
  delete env.TYCHO_REMOTE_TOKEN;
  delete env.TYCHO_GITHUB_TOKEN;
  delete env.TYCHO_AGENT_KEY;
  delete env.TYCHO_NATIVE_RELEASE_PATH;
  const run = command => exec("bundle", ["exec", "ruby", fixture, command], { cwd: root, env });
  let browser, server, releaseActivity;
  try {
    await fs.mkdir(logs);
    await fs.writeFile(config, `projects:\n  - key: web\n    name: Web\n    path: ${JSON.stringify(path.join(temp, "workspace"))}\n    agent: codex\n`);
    await run("start");
    await run("stop");
    const port = await availablePort();
    const baseUrl = `http://127.0.0.1:${port}`;
    server = spawn("bundle", ["exec", "ruby", fixture, "serve", String(port)], {
      cwd: root, env, stdio: ["ignore", "ignore", "inherit"],
    });
    await waitFor(async () => {
      try { return (await fetch(`${baseUrl}/diagnostics/serve`)).ok; }
      catch { return false; }
    });

    browser = await chromium.launch({ executablePath: process.env.TYCHO_BROWSER_EXECUTABLE || undefined });
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
    await page.addInitScript(() => {
      window.fixtureSockets = [];
      window.WebSocket = class extends WebSocket {
        constructor(...args) {
          super(...args);
          window.fixtureSockets.push(this);
        }
      };
    });
    await page.goto(`${baseUrl}/#agent/runner`);
    await page.locator('#composer[data-agent-running="false"]').waitFor();
    await waitFor(() => page.evaluate(() => liveReady));
    await page.route("**/live/ticket", route => route.abort());

    const release = new Promise(resolve => { releaseActivity = resolve; });
    let capturedActivity;
    await page.route("**/servers/activity", async route => {
      const response = await route.fetch();
      const wire = await response.json();
      capturedActivity ||= wire.servers.find(server => server.key === "local")?.agents.find(agent => agent.key === "runner");
      await release;
      await route.fulfill({ response });
    });
    await page.bringToFront();
    await page.evaluate(() => window.fixtureSockets.at(-1).close());
    await waitFor(() => capturedActivity, 20000);
    assert.equal(capturedActivity.running, false);

    await run("start");
    const current = await page.evaluate(async () => {
      await ensureAgentDetail("runner", true);
      render({ preserveLiveEditor: true, preservePollContent: true });
      return findAgent("runner");
    });
    assert.equal(current.running, true);
    assert.ok(BigInt(current.state_revision) > BigInt(capturedActivity.state_revision));

    const response = page.waitForResponse("**/servers/activity");
    releaseActivity();
    await response;
    await waitFor(() => page.evaluate(() => !state.activityInFlight));
    assert.equal(await page.evaluate(() => findAgent("runner").state_revision), current.state_revision);

    await page.evaluate(() => { location.hash = "#agent/runner/loop"; });
    await page.getByText("Stop before looping", { exact: true }).waitFor();
    assert.equal(await page.locator("#agent-loop-form").count(), 0);
    await page.evaluate(() => { location.hash = "#agent/runner"; });
    await page.locator('#composer[data-agent-running="true"]').waitFor();
    assert.equal(await page.evaluate(() => findAgent("runner").prompt), "Detail-only fixture prompt");

    await page.unroute("**/servers/activity");
    await run("stop");
    await waitFor(() => page.evaluate(() => findAgent("runner")?.status === "stopped"));
    await page.evaluate(() => { location.hash = "#agent/runner/loop"; });
    await page.locator("#agent-loop-form").waitFor();
    console.log("agent_activity_order_smoke: old automatic activity rejected and genuine later stop applied");
  } finally {
    releaseActivity?.();
    await browser?.close();
    if (server?.exitCode === null) {
      server.kill("SIGTERM");
      await once(server, "exit");
    }
    await run("stop").catch(() => {});
    await fs.rm(temp, { recursive: true, force: true });
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
