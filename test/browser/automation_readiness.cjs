"use strict";

const { deleteDocument, readDocument, writeDocument, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { spawn, execFileSync } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, input] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && input);
const original = target === "--reference";
const ruby = target === "--ruby" ? path.resolve(input) :
  execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const source = original ? path.resolve(input) : path.resolve(__dirname, "../..");
const builtins = ["codex", "claude", "opencode", "pi", "agy", "dsh"];
const configuredMarker = "synthetic-private-environment-value";

async function badgeContrast(badge) {
  return badge.evaluate(element => {
    const style = getComputedStyle(element);
    const canvas = document.createElement("canvas").getContext("2d", { colorSpace: "srgb" });
    const luminance = color => {
      canvas.clearRect(0, 0, 1, 1);
      canvas.fillStyle = color;
      canvas.fillRect(0, 0, 1, 1);
      return [...canvas.getImageData(0, 0, 1, 1).data].slice(0, 3)
        .map(channel => channel / 255)
        .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4)
        .reduce((sum, value, index) => sum + value * [0.2126, 0.7152, 0.0722][index], 0);
    };
    const foreground = luminance(style.color);
    const background = luminance(style.backgroundColor);
    return (Math.max(foreground, background) + 0.05) / (Math.min(foreground, background) + 0.05);
  });
}

async function trial(browser, width, height) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-readiness-")));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const schemaPath = original ? path.join(state, "config", "schemas", "agent_result.json") : "SQLite database";
  const executable = path.join(root, "fixture-codex");
  const missing = path.join(root, "fixture-missing");
  const claude = path.join(root, "fixture-claude");
  const pi = path.join(root, "fixture-pi");
  const observed = {};
  let child, exited, context, logs = "";

  async function start() {
    const listener = net.createServer().listen(0, "127.0.0.1");
    await once(listener, "listening");
    const { port } = listener.address();
    await new Promise(resolve => listener.close(resolve));
    const base = `http://127.0.0.1:${port}`;
    const env = { HOME: home, TMPDIR: root, LANG: "en_US.UTF-8",
      PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter) };
    const providerPaths = { codex: executable, claude, pi, tailscale: missing };
    for (const name of [...builtins, "tailscale"]) {
      env[`TYCHO_${name.toUpperCase()}${original ? "_BIN" : ""}`] = providerPaths[name] || missing;
    }
    let command;
    if (original) {
      Object.assign(env, { GEM_PATH: process.env.GEM_PATH, TYCHO_HOME: state,
        TYCHO_PROJECT_TEST_HOME: home, TYCHO_REMOTE_TOKEN: "", TYCHO_GH_BIN: missing });
      command = [ruby, path.join(source, "test/browser/project_creation_server.rb"), "serve", "--host", "127.0.0.1", "--port", String(port)];
    } else {
      Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port) });
      command = target === "--ruby" ? [ruby, path.join(source, "app/server.rb")] : [path.resolve(input)];
    }
    child = spawn(command[0], command.slice(1), { cwd: root, env });
    exited = once(child, "close");
    child.stderr.on("data", bytes => { logs = (logs + bytes).slice(-4000); });
    for (let i = 0; i < 120 && child.exitCode === null; i++) {
      if (await fetch(base + "/ui", { signal: AbortSignal.timeout(1000) }).then(response => response.ok).catch(() => false)) return base;
      await delay(100);
    }
    throw Error("Disposable host did not start");
  }

  try {
    fs.mkdirSync(home, { mode: 0o700 });
    fs.mkdirSync(path.join(state, "config"), { recursive: true, mode: 0o700 });
    fs.copyFileSync(path.join(__dirname, "../fixtures/welcome_codex.rb"), executable);
    fs.chmodSync(executable, 0o700);
    fs.writeFileSync(claude, '#!/bin/sh\ncase "$*" in\n"--version") echo "Claude fixture 1.2";;\n"--help") echo "--effort <level> (low, medium, high)";;\n"auth status") echo "fixture output is private" >&2; exit 1;;\n*) exit 2;;\nesac\n', { mode: 0o700 });
    fs.writeFileSync(pi, '#!/bin/sh\ncase "$*" in\n"--list-models") printf "provider model\nfixture pi-model\n";;\n"--version") echo "Pi fixture 1.2";;\n*) exit 2;;\nesac\n', { mode: 0o700 });
    const custom_harnesses = [
      { key: "wrapper", adapter: "codex", execution_command: ["env", `FIXTURE_SETTING=${configuredMarker}`, executable] },
      { key: "wrapper-missing", adapter: "codex", execution_command: [missing] },
    ];
    const config = JSON.stringify({ custom_harnesses });
    if (original) fs.writeFileSync(path.join(state, "config/hq.yml"), config, { mode: 0o600 });
    else writeSetting(path.join(state, "harnesses.json"), config);

    const base = await start();
    const api = async (route, method = "GET", status = 200, body = {}) => {
      const response = await fetch(base + route, { method, signal: AbortSignal.timeout(12000),
        headers: { "Content-Type": "application/json", Connection: "close" },
        body: method === "POST" ? JSON.stringify(body) : undefined });
      assert.equal(response.status, status, `${method} ${route}`);
      const payload = await response.json();
      assert(!JSON.stringify(payload).includes(configuredMarker));
      return payload;
    };
    const initial = (await api("/setup")).setup;
    assert.deepEqual(initial.schema, { valid: true, path: schemaPath });
    const validSchema = original ? fs.readFileSync(schemaPath) : readDocument(state, "settings", "result-schema");
    const saveSchema = value => original ? fs.writeFileSync(schemaPath, value) :
      writeDocument(state, "settings", "result-schema", value);
    const profile = (setup, name) => setup.harnesses.find(item => item.name === name);
    assert.equal(profile(initial, "codex").ready, true);
    assert.equal(profile(initial, "wrapper").ready, true);
    assert.equal(profile(initial, "agy").ready, false);
    assert.equal(profile(initial, "wrapper-missing").ready, false);
    assert.equal(profile(initial, "pi").version, "Pi fixture 1.2");
    assert.deepEqual(profile(initial, "pi").auth_providers, ["fixture"]);
    assert(profile(initial, "pi").capabilities.includes("native session resume"));
    assert(profile(initial, "pi").safety_gaps.length > 0);
    await api("/setup/welcome", "POST", 201);

    context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1, colorScheme: "dark",
      hasTouch: width === 390, isMobile: width === 390, serviceWorkers: "block", reducedMotion: "reduce" });
    await context.route("**/*", route => new URL(route.request().url()).origin === base ? route.continue() : route.abort());
    const page = await context.newPage();
    page.setDefaultTimeout(12000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    await page.goto(base + "/ui#settings");
    await page.getByRole("button", { name: "Automation", exact: true }).click();
    const automation = page.locator("#settings-automation");
    const refresh = automation.getByRole("button", { name: original ? "Refresh harness catalogs" : "Refresh catalogs", exact: true });
    const schemaRow = automation.locator(original ? ".detail-row" : "[data-result-schema]")
      .filter({ hasText: "Agent result schema" });
    const detailRow = name => automation.locator(original ? `[data-harness-name="${name}"]` : `[data-harness="${name}"]`);
    const awaitReply = (route, method) => page.waitForResponse(response =>
      response.url() === base + route && response.request().method() === method);
    const closedClaudeBadge = detailRow("claude").locator(":scope > summary .settings-status-badge")
      .filter({ hasText: /^Unauthenticated$/ });
    const missingBadge = detailRow("agy").locator(":scope > summary .settings-status-badge")
      .filter({ hasText: /^Missing$/ });
    async function showSchema(label) {
      const badge = schemaRow.getByText(label, { exact: true });
      await badge.waitFor();
      await schemaRow.getByText(schemaPath, { exact: true }).waitFor();
      return badge.textContent();
    }
    async function changeSchema(label, valid, reason) {
      const before = (await api("/setup")).setup.schema;
      assert.equal(before.path, schemaPath);
      assert.equal(before.valid, valid);
      if (reason) assert.match(before.error, reason);
      else assert.equal(before.error, undefined);
      const [reply] = await Promise.all([awaitReply("/setup/harnesses/refresh", "POST"), refresh.click()]);
      assert(reply.ok());
      assert.deepEqual((await reply.json()).setup.schema, before);
      const visible = await showSchema(valid ? "Valid" : "Invalid");
      await refresh.waitFor();
      observed[label] = { routeValid: before.valid, visible };
    }
    observed.initial = { routeValid: initial.schema.valid, visible: await showSchema("Valid") };
    saveSchema("{");
    await changeSchema("invalid", false, /invalid JSON|unexpected|end|object|parse/i);
    if (original) fs.unlinkSync(schemaPath);
    else deleteDocument(state, "settings", "result-schema");
    await changeSchema("missing", false, /No saved agent result schema|No such file|missing/i);
    if (original) assert(!fs.existsSync(schemaPath));
    else assert.equal(readDocument(state, "settings", "result-schema"), undefined);
    saveSchema(validSchema);
    await changeSchema("repaired", true);

    observed.harnesses = [];
    for (const [name, readiness, state, label] of [
      ["codex", "Ready", "authenticated", "Authenticated"],
      ["wrapper", "Ready", "authenticated", "Authenticated"],
      ["claude", "Ready", "unauthenticated", "Unauthenticated"],
      ["agy", "Missing", "unknown", "Unknown"],
      ["wrapper-missing", "Missing", "unknown", "Unknown"],
    ]) {
      const row = detailRow(name);
      const summary = row.locator(":scope > summary");
      const readyBadge = (await summary.innerText()).match(/\b(Ready|Missing)\b/)?.[0];
      assert.equal(readyBadge, readiness);
      if (await row.getAttribute("open") === null) await summary.click();
      await row.getByText("Authentication: Not checked", { exact: true }).waitFor();
      if (!original && name === "claude") await summary.click();
      const actions = automation.locator(`[data-harness-actions="${name}"]`);
      if (original) await row.getByLabel(`${name} actions`, { exact: true }).click();
      else await actions.locator(":scope > summary").click();
      const check = original ? page.locator(`[data-check-harness-auth="${name}"]:visible`) :
        actions.getByRole("button", { name: "Check authentication", exact: true });
      const endpoint = `/setup/harnesses/${name}/auth-check`;
      let result;
      if (original) {
        // The pinned button is wired to a form submit handler. Its click leaves the snapshot unchanged.
        await check.click();
        assert.equal(profile((await api("/setup")).setup, name).auth_snapshot, undefined);
        result = await api(endpoint, "POST");
        const [reply] = await Promise.all([awaitReply("/setup/harnesses/refresh", "POST"), refresh.click()]);
        assert(reply.ok());
        observed.referenceAuthAction = "API then UI refresh";
      } else {
        const [reply] = await Promise.all([awaitReply(endpoint, "POST"), check.click()]);
        assert(reply.ok());
        result = await reply.json();
      }
      const snapshot = profile(result.setup, name).auth_snapshot;
      assert.equal(snapshot.state, state);
      assert.match(snapshot.checked_at, /^\d{4}-\d\d-\d\dT/);
      if (!original) assert(snapshot.detail.length > 0);
      assert(!JSON.stringify(snapshot).includes("fixture output is private"));
      const authState = row.getByText(`Authentication: ${label}`, { exact: true });
      await authState.waitFor({ state: "attached" });
      if (!original && name === "claude") {
        const feedback = automation.locator("[data-harness-status]");
        await feedback.filter({ hasText: /^Authentication failed\.$/ }).waitFor();
        await closedClaudeBadge.waitFor();
        assert.equal(await row.getAttribute("open"), null);
        if (width < 400) {
          const identity = await summary.locator(".settings-harness-identity").boundingBox();
          assert((await closedClaudeBadge.boundingBox()).y >= identity.y + identity.height);
        }
        assert(await actions.locator(":scope > summary").evaluate(summary => document.activeElement === summary));
        await refresh.click();
        await page.locator("#action-announcement").filter({ hasText: "Harnesses refreshed." }).waitFor();
        await closedClaudeBadge.waitFor();
        assert.equal(await row.getAttribute("open"), null);
      }
      if (await row.getAttribute("open") === null) await summary.click();
      await authState.waitFor();
      observed.harnesses.push([name, readyBadge, snapshot.state]);
    }
    const wrapper = detailRow("wrapper");
    assert(!(await wrapper.textContent()).includes(configuredMarker));
    await wrapper.getByText("Custom models and efforts", { exact: original }).click();
    await wrapper.getByLabel("Custom models", { exact: !original }).fill("fixture-custom");
    await wrapper.getByLabel("Custom efforts", { exact: !original }).fill("fixture-effort");
    const [saved] = await Promise.all([awaitReply("/setup/harnesses/wrapper/catalog", "PATCH"),
      wrapper.getByRole("button", { name: "Save catalog" }).click()]);
    assert(saved.ok());
    const catalog = await api("/harnesses/wrapper/catalog");
    assert.deepEqual(catalog.model_suggestions.map(item => item.value), ["fixture-model", "fixture-custom"]);
    assert(catalog.reasoning_effort_suggestions.includes("fixture-effort"));
    assert.deepEqual(profile(await api("/quick-agent/options"), "wrapper").configured_model_suggestions, ["fixture-custom"]);

    observed.overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    assert(observed.overflow <= 1);
    assert(!(await automation.innerText()).includes("fixture output is private"));
    if (!original) {
      assert.equal(await refresh.innerText(), "Refresh catalogs");
      observed.missingBadgeContrast = {};
      for (const theme of ["dark", "light"]) {
        await page.evaluate(value => localStorage.setItem("hq.remote.appearance", value), theme);
        await page.reload();
        await page.getByRole("button", { name: "Automation", exact: true }).click();
        const claude = detailRow("claude");
        if (await claude.getAttribute("open") !== null) await claude.locator(":scope > summary").click();
        await closedClaudeBadge.waitFor();
        assert.equal(await page.locator("html").getAttribute("data-appearance"), theme);
        assert(await detailRow("agy").locator(":scope > summary .settings-status-mark svg").isVisible());
        const ratio = await badgeContrast(missingBadge);
        assert(ratio >= 4.5, `Missing badge contrast is ${ratio.toFixed(2)}:1 in ${theme}`);
        observed.missingBadgeContrast[theme] = Number(ratio.toFixed(2));
      }
    }
    await page.goto(base + "/ui#project/welcome/agent/new");
    const form = page.locator(original ? "#agent-form" : "#task-form");
    if (original) {
      await form.locator(".agent-options > summary").click();
      await form.locator(".agent-advanced-config > summary").click();
    } else {
      await form.getByRole("button", { name: "Options" }).click();
      await form.locator("#task-advanced > summary").click();
    }
    await form.locator('select[name="agent"]').selectOption("wrapper");
    const model = form.locator('select[name="model"]');
    for (const value of ["fixture-model", "fixture-custom"]) await model.locator(`option[value="${value}"]`).waitFor({ state: "attached" });
    await model.selectOption("fixture-custom");
    const effort = form.locator('select[name="reasoning_effort"]');
    await effort.selectOption("fixture-effort");
    observed.agentForm = [await model.inputValue(), await effort.inputValue()];

    await page.goto(base + "/ui#schedule/new");
    const schedule = page.locator("#schedule-form");
    await schedule.locator('select[name="agent"]').selectOption("wrapper");
    const scheduleModel = schedule.locator('select[name="model"]');
    for (const value of ["fixture-model", "fixture-custom"]) await scheduleModel.locator(`option[value="${value}"]`).waitFor({ state: "attached" });
    await scheduleModel.selectOption("fixture-custom");
    const scheduleEffort = schedule.locator('select[name="reasoning_effort"]');
    await scheduleEffort.selectOption("fixture-effort");
    observed.scheduleForm = [await scheduleModel.inputValue(), await scheduleEffort.inputValue()];

    if (!original) {
      async function startAgent() {
        const { agent: created } = await api("/agents", "POST", 201, {
          project_key: "welcome", agent: "codex", prompt: "Inspect the Welcome notes", start: true,
          client_request_id: randomUUID(),
        });
        const until = Date.now() + 12000;
        while (Date.now() < until) {
          const { agent } = await api(`/agents/${created.key}`);
          if (!agent.running && agent.finished_at) return agent;
          await delay(75);
        }
        throw Error("Agent did not finish");
      }
      const launchLog = path.join(home, "tycho-projects/welcome/launches.jsonl");
      saveSchema("{");
      const failed = await startAgent();
      assert.equal(failed.status, "failed");
      assert.match(failed.summary, /Invalid JSON in the agent result schema/);
      assert.equal(fs.existsSync(launchLog), false);
      saveSchema(validSchema);
      const recovered = await startAgent();
      assert.equal(recovered.status, "succeeded");
      assert.equal(fs.readFileSync(launchLog, "utf8").trim().split("\n").length, 1);
      observed.runs = [failed.status, recovered.status];
    }
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ target, width, height, ...observed }));
  } catch (error) {
    console.error("Completed observations", observed, "Host messages", logs);
    throw error;
  } finally {
    if (context) await context.close();
    if (child && child.exitCode === null && child.signalCode === null) {
      child.kill("SIGTERM");
      const timeout = setTimeout(() => child.kill("SIGKILL"), 3000);
      try { await exited; } finally { clearTimeout(timeout); }
    }
    fs.rmSync(root, { recursive: true, force: true });
  }
}

(async () => {
  const browser = await chromium.launch(process.env.CHROME_PATH ? { executablePath: process.env.CHROME_PATH } : { channel: "chrome" });
  console.log("Chrome " + browser.version());
  try {
    for (const [width, height] of [[1440, 1000], [390, 844]]) await trial(browser, width, height);
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
