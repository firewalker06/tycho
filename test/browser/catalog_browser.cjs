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

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const [target, input] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(target) && input,
  "Usage: catalog_browser.cjs --original REPO | --ruby SERVER_RB | --binary EXECUTABLE");
const original = target === "--original";
const product = path.resolve(input);
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gemPath = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const toolPath = [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter);
const plan = [];
const observations = {};

function check(width, label, actual, expected) {
  const id = `${target.slice(2)}:${width}:${label}`;
  assert(!observations[id], id);
  plan.push({ check: id, samples: 1, op: "eq", expect: expected });
  observations[id] = [actual];
  assert.equal(actual, expected, id);
}

async function until(label, action) {
  const deadline = Date.now() + 15000;
  while (Date.now() < deadline) {
    const value = await action();
    if (value) return value;
    await delay(70);
  }
  throw Error("Timed out: " + label);
}

async function fixture(root, source) {
  const worker = path.join(root, "codex");
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  for (const dir of [root, home, state]) fs.mkdirSync(dir, { mode: 0o700 });
  fs.copyFileSync(path.join(__dirname, "../fixtures/daily_codex.rb"), worker);
  fs.chmodSync(worker, 0o700);
  const projects = [
    ["atlas", "Atlas", "Catalog Lab"], ["birch", "Birch", "Catalog Lab"], ["empty", "Café", "Zero Lane"],
  ].map(([key, name, group]) => {
    const workspace = path.join(root, key);
    fs.mkdirSync(workspace, { mode: 0o700 });
    return { key, name, group, path: workspace, agent: "codex" };
  });
  const [atlas, birch] = projects;
  const prompt = "Read the catalog fixture";
  const proof = "catalog proof";
  for (const project of [atlas, birch]) {
    fs.writeFileSync(path.join(project.path, "expected-prompt"), prompt);
    fs.writeFileSync(path.join(project.path, "proof"), proof);
  }
  fs.writeFileSync(path.join(atlas.path, "hold"), "");
  fs.writeFileSync(path.join(birch.path, "outcome"), "no_action_needed");
  const token = randomUUID();
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  const catalogPath = path.join(state, "catalog.json");
  const config = path.join(root, "hq.yml");
  const schedules = path.join(root, "schedules.yml");
  writeCatalog(catalogPath, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(config, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(schedules, "schedules: []\n", { mode: 0o600 });

  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const { port } = listener.address();
  await new Promise(resolve => listener.close(resolve));
  const origin = "http://127.0.0.1:" + port;
  const headers = { Authorization: "Bearer " + token };
  const command = original ? [ruby, path.join(source, "test/browser/project_creation_server.rb"),
    "serve", "--host", "127.0.0.1", "--port", String(port)] : target === "--ruby" ? [ruby, product] : [product];
  const env = { HOME: home, TMPDIR: root, PATH: toolPath };
  if (original) Object.assign(env, {
    TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_LOGS_ROOT: path.join(state, "logs"),
    TYCHO_CONFIG_PATH: config, TYCHO_SCHEDULES_PATH: schedules, TYCHO_REMOTE_TOKEN: token,
    TYCHO_CODEX_BIN: worker, TYCHO_GH_BIN: "/usr/bin/false", GEM_PATH: gemPath,
  });
  else Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: worker });

  async function api(route, body, method = body ? "POST" : "GET", status) {
    const init = { method, headers: { ...headers }, signal: AbortSignal.timeout(10000) };
    if (body) {
      init.body = JSON.stringify(body);
      init.headers["Content-Type"] = "application/json";
    }
    let response;
    try {
      response = await fetch(origin + route, init);
    } catch (error) {
      throw new Error(`${method} ${route} did not return a response: ${error.message}`, { cause: error });
    }
    assert(status ? response.status === status : response.ok, `${method} ${route}: HTTP ${response.status}`);
    return response.json();
  }

  let child, closed;
  async function start() {
    child = spawn(command[0], command.slice(1), { cwd: source || root, env, stdio: "ignore" });
    closed = once(child, "close");
    await until("fixture host", async () => {
      assert(child.exitCode === null && !child.signalCode, "Fixture server exited on startup");
      return api("/projects").catch(() => null);
    });
    return child.pid;
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timeout = setTimeout(() => child.kill("SIGKILL"), 5000);
    try { await closed; } finally { clearTimeout(timeout); child = null; }
  }
  const create = async (name, projectKey, start = false) => (await api("/agents", {
    project_key: projectKey, name, start, prompt, agent: "codex", template_key: "custom", client_request_id: randomUUID(),
  })).agent;
  return { atlas, birch, projects, state, catalogPath, root, origin, token, prompt, proof, api, start, stop, create,
    release: () => fs.writeFileSync(path.join(atlas.path, "release"), "") };
}

const agentHash = key => "#agent/" + encodeURIComponent(key);
const nameSort = new Intl.Collator(undefined, { sensitivity: "base", numeric: true });
const compareName = (a, b) => nameSort.compare(a.name, b.name) || nameSort.compare(a.key, b.key);
const timestamp = a => Date.parse(a.updated_at || a.finished_at || a.started_at || a.created_at) || 0;

async function checkCatalog(browser, vm, width, height) {
  const where = hash => vm.origin + "/ui" + hash;
  const contexts = [];
  const errors = [];
  async function open(hash) {
    const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
      colorScheme: "dark", reducedMotion: "reduce", isMobile: width === 390, hasTouch: width === 390,
      serviceWorkers: "block" });
    contexts.push(context);
    await context.route("**/*", route => new URL(route.request().url()).origin === vm.origin ? route.continue() : route.abort());
    const page = await context.newPage();
    page.on("pageerror", error => errors.push(error.message));
    page.setDefaultTimeout(15000);
    await page.goto(where(hash));
    if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    return page;
  }
  const mascot = page => page.locator(original ? "[data-now-mascot]" : "#all-clear");
  const filter = page => page.getByRole("searchbox", { name: "Filter agents and projects" });
  const project = (page, entry) => original
    ? page.getByRole("link", { name: entry.name, exact: true })
    : page.locator(`.catalog-project-link[href="#project/${encodeURIComponent(entry.key)}"]`)
      .filter({ has: page.getByText(entry.name, { exact: true }) });
  const agentSelector = original ? "[data-open-agent]" : ".catalog-agent a";
  const agent = (page, key) => page.locator(original ? `[data-open-agent="${key}"]` : `main a[href="${agentHash(key)}"], main button[data-open-agent="${key}"]`).filter({ visible: true }).first();
  async function rows(page) {
    return page.locator(agentSelector).filter({ visible: true }).evaluateAll((nodes, ref) => nodes.map(node =>
      ref ? node.dataset.openAgent : decodeURIComponent(node.getAttribute("href").slice(7))), original);
  }
  async function expectOrder(page, label, agents) {
    const keys = agents.map(item => item.key).join(",");
    const actual = await until(label, async () => {
      const result = (await rows(page)).join(",");
      return result === keys ? result || [] : null;
    });
    check(width, label + ":ordered-rows", Array.isArray(actual) ? actual.length : actual.split(",").length, agents.length);
  }
  async function sort(page, value) {
    if (original) {
      const trigger = page.locator(".agent-sort-trigger:visible, .agent-mobile-toolbar-trigger:visible");
      await trigger.click();
      await page.locator(`[data-agent-sort-choice="${value}"]:visible`).click();
    } else {
      await page.locator(".project-sort summary").click();
      await page.locator(`input[name="agent-sort"][value="${value}"]`).click();
    }
  }
  function unreadMark(page, key) {
    if (original) return agent(page, key).filter({ has: page.locator('.status-mark.unread,[data-status="unread"]') });
    return agent(page, key).filter({ has: page.getByRole("img", { name: "Unread", exact: true }).or(page.getByText("Unread", { exact: true })) });
  }
  async function count(page, value) {
    const selector = original ? ".subtitle-status-text" : "#connection-text";
    await page.locator(selector).and(page.getByText(value, { exact: true })).waitFor();
  }
  async function noOverflow(page, label) {
    check(width, label + ":horizontal-overflow-css-px", await page.evaluate(() =>
      document.documentElement.scrollWidth - document.documentElement.clientWidth), 0);
  }

  try {
    const oldPid = await vm.start();
    const { projects } = await vm.api("/projects");
    const cafe = projects.find(entry => entry.key === "empty");
    assert.equal(cafe?.name, "Café");
    assert.equal(projects.find(entry => entry.key === "atlas")?.name, vm.atlas.name);
    const ledger = await open("#agents");
    const now = await open("#now");
    await mascot(now).waitFor();
    check(width, "A06-empty:illustration", Number(await mascot(now).isVisible()), 1);
    await filter(ledger).waitFor();
    await sort(ledger, "project_asc");
    await project(ledger, cafe).waitFor();
    await filter(ledger).fill("zErO lAnE");
    await filter(ledger).press("Enter");
    await ledger.waitForURL(where("#project/empty"));
    await ledger.getByRole("heading", { name: "Café", exact: true }).waitFor();
    check(width, "A07-group-match-Enter:zero-agent-project", Number(ledger.url() === where("#project/empty")), 1);
    await ledger.goto(where("#agents"));
    await filter(ledger).fill("");
    await project(ledger, vm.atlas).click();
    await ledger.waitForURL(where("#project/atlas"));
    await ledger.getByText(vm.atlas.path, { exact: true }).filter({ visible: true }).first().waitFor();
    await ledger.reload();
    await ledger.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    await ledger.getByRole("link", { name: "New agent", exact: true })
      .or(ledger.getByRole("button", { name: "New agent", exact: true })).click();
    const form = original ? ledger.locator("main #agent-form") : ledger.locator("main #task-full-entry #task-form");
    const options = original ? form.locator("summary").filter({ hasText: "Options" }) : form.getByRole("button", { name: "Options", exact: true });
    await options.click();
    await form.getByRole("textbox", { name: "Name (optional)" }).fill("Report 2");
    await form.getByRole("textbox", { name: "Prompt" }).fill(vm.prompt);
    const [createdReply] = await Promise.all([
      ledger.waitForResponse(response => response.url() === vm.origin + "/agents" && response.request().method() === "POST"),
      form.getByRole("button", { name: /^create and run$/i }).click(),
    ]);
    assert(createdReply.ok(), "project New agent created a run");
    const run = (await createdReply.json()).agent;
    check(width, "A08-create:project-key", run.project_key, "atlas");
    await ledger.waitForURL(where(agentHash(run.key)));
    await ledger.goto(where("#agents"));
    const detail = await open("#project/atlas");
    await agent(now, run.key).waitFor();
    await agent(detail, run.key).waitFor();
    await agent(ledger, run.key).waitFor();
    check(width, "A06-A08-running:discoverable-surfaces", 3, 3);
    await noOverflow(detail, "A08-project");
    if (!original) {
      const data = await vm.api("/projects/atlas");
      check(width, "A08-running:count", data.project.running_agent_count, 1);
    }
    const idleA = await vm.create("Report 10", "atlas");
    const idleB = await vm.create("Same name", "birch");
    await delay(1100); // Original timestamps can have one-second precision.
    const idleC = await vm.create("Same name", "atlas");
    const quiet = await vm.create("Atlas quiet", "birch", true);
    const quietResult = await until("quiet run completed", async () => {
      const { agent } = await vm.api("/agents/" + quiet.key);
      return !agent.running && agent.last_result?.toLowerCase() === "no action" ? agent : null;
    });
    check(width, "A12-no-action:unread", Number(quietResult.unread), 0);
    vm.release();
    await until("completion away from Conversation", async () => (await vm.api("/agents/" + run.key)).agent.unread);
    await count(ledger, "5 managed / 3 projects / 1 unread");

    for (const context of contexts.splice(0)) await context.close();
    await vm.stop();
    check(width, "A06-A08-restart:new-process", Number((await vm.start()) !== oldPid), 1);
    const newNow = await open("#now");
    const newLedger = await open("#agents");
    const newDetail = await open("#project/atlas");
    const visible = [newNow, newLedger, newDetail];
    for (const page of visible) await agent(page, run.key).waitFor();
    check(width, "A06-A08-restart:discoverable-surfaces", 3, 3);
    await count(newLedger, "5 managed / 3 projects / 1 unread");
    if (!original) {
      for (const page of visible) await unreadMark(page, run.key).waitFor();
      await newNow.getByRole("region", { name: "Unread", exact: true }).getByRole("button", { name: /^Open Report 2/ }).waitFor();
    } else {
      await newNow.getByText("Unread", { exact: true }).waitFor();
    }

    const all = (await vm.api("/agents")).agents;
    assert.equal(all.length, 5);
    const ascending = [...all].sort(compareName);
    if (!original) {
      const endpoint = "**/ui/fragments/catalog?*";
      await sort(newLedger, "project_asc");
      await project(newLedger, vm.atlas).waitFor();
      // Keep the loaded group in the flat snapshot to exercise the local filter.
      const group = await project(newLedger, vm.atlas).evaluate(link => link.closest("li").outerHTML);
      for (const fail of [false, true]) {
        await newLedger.route(endpoint, async route => {
          const response = await route.fetch();
          const json = await response.json();
          json.html = json.html.replace('<ul id="projects" aria-label="Project list">', match => match + group);
          await route.fulfill({ response, json });
        }, { times: 1 });
        if (fail) await newLedger.reload();
        else await sort(newLedger, "agent_name_asc");
        await project(newLedger, vm.atlas).waitFor();
        let release;
        const held = new Promise(resolve => { release = resolve; });
        const intercept = async route => {
          if (!new URL(route.request().url()).searchParams.get("q")) return route.continue();
          const response = fail ? null : await route.fetch();
          await held;
          return fail ? route.fulfill({ status: 503, json: {} }) : route.fulfill({ response });
        };
        await newLedger.route(endpoint, intercept);
        try {
          const started = newLedger.waitForRequest(request => new URL(request.url()).searchParams.get("q") === "Atlas");
          await filter(newLedger).fill("Atlas");
          await started;
          assert(await agent(newLedger, idleA.key).isVisible());
          const pending = await project(newLedger, vm.atlas).count();
          release();
          await newLedger.getByText(fail ? /Incomplete results/ : /match “Atlas”/).waitFor();
          assert.equal(pending, 0, "Flat pending search excludes populated projects");
          assert.equal(await project(newLedger, vm.atlas).count(), 0);
          assert(await agent(newLedger, idleA.key).isVisible());
        } finally {
          release();
          await newLedger.unroute(endpoint, intercept);
        }
        await filter(newLedger).fill("");
        await project(newLedger, cafe).waitFor();
        await newLedger.waitForFunction(() => document.querySelector("#results").textContent.includes("5 agents"));
      }
    }
    await sort(newLedger, "agent_name_asc");
    await expectOrder(newLedger, "B01-name-asc", ascending);
    await sort(newLedger, "agent_name_desc");
    await expectOrder(newLedger, "B01-name-desc", [...ascending].reverse());
    await sort(newLedger, "agent_updated_asc");
    await expectOrder(newLedger, "B01-activity-asc", [...all].sort((a, b) => timestamp(a) - timestamp(b) || compareName(a, b)));
    const recent = [...all].sort((a, b) => timestamp(b) - timestamp(a) || compareName(a, b));
    await sort(newLedger, "agent_updated_desc");
    await expectOrder(newLedger, "B01-activity-desc", recent);
    await sort(newLedger, "relevancy");
    await expectOrder(newLedger, "B01-relevancy", [...recent.filter(a => a.key !== quiet.key), recent.find(a => a.key === quiet.key)]);
    const grouped = [...all].sort((a, b) => Date.parse(a.created_at) - Date.parse(b.created_at) || a.key.localeCompare(b.key));
    const atlasRows = grouped.filter(a => a.project_key === "atlas");
    const birchRows = grouped.filter(a => a.project_key === "birch");
    await sort(newLedger, "project_asc");
    await expectOrder(newLedger, "B01-project-asc", [...atlasRows, ...birchRows]);
    await sort(newLedger, "project_desc");
    const descendingGroups = [...birchRows, ...atlasRows];
    await expectOrder(newLedger, "B01-project-desc", descendingGroups);
    await newLedger.reload();
    await expectOrder(newLedger, "B01-reload-same-sort", descendingGroups);
    await noOverflow(newLedger, "A07-ledger");

    if (original) await filter(newLedger).fill("Atlas");
    else {
      const immediate = await filter(newLedger).evaluate((input, href) => {
        input.value = "Atlas";
        input.dispatchEvent(new Event("input", { bubbles: true }));
        return document.querySelector("#results").textContent === "Searching…" &&
          [...document.querySelectorAll("#catalog-results a")].some(link => link.hash === href && link.getClientRects().length);
      }, agentHash(quiet.key));
      assert(immediate, "Loaded name matches before the catalog reply");
    }
    await expectOrder(newLedger, "B01-name-match-before-project-match", [quiet, ...ascending.filter(a => a.project_key === "atlas")]);
    await newLedger.locator("main mark").filter({ hasText: /^Atlas$/ }).first().waitFor();
    await filter(newLedger).fill("aTlAs");
    await newLedger.getByText(/match “aTlAs”/).waitFor();
    assert.equal(await newLedger.locator("main mark").filter({ hasText: /^Atlas$/ }).first().innerText(), "Atlas");
    await filter(newLedger).fill("none here");
    await newLedger.getByText("No matches", { exact: true }).waitFor();
    check(width, "A07-no-matches:rows", (await rows(newLedger)).length, 0);
    await filter(newLedger).fill("");
    await expectOrder(newLedger, "A07-clear-restores", descendingGroups);
    await filter(newLedger).fill(" report 10 ");
    await filter(newLedger).press("Enter");
    await newLedger.waitForURL(where(agentHash(idleA.key)));
    check(width, "A07-agent-Enter:saved-route", Number(newLedger.url() === where(agentHash(idleA.key))), 1);
    await newLedger.goto(where("#agents"));
    await filter(newLedger).fill("");
    await count(newLedger, "5 managed / 3 projects / 1 unread");

    const reader = await open(agentHash(run.key) + "/summary");
    await reader.getByText("Workspace result " + vm.proof, { exact: true }).filter({ visible: true }).first().waitFor();
    check(width, "A12-summary-still-unread", Number((await vm.api("/agents/" + run.key)).agent.unread), 1);
    if (!original) {
      const backTo = encodeURIComponent(agentHash(run.key).slice(1));
      const split = await open("#project/atlas/diff?scope=staged&back_to=" + backTo);
      await split.bringToFront();
      await split.locator('[data-agent-result][data-unread-run]:not([data-unread-run=""])').waitFor({ state: "attached" });
      assert.equal(await split.evaluate(() => document.visibilityState), "visible");
      check(width, "A12-project-diff-still-unread", Number((await vm.api("/agents/" + run.key)).agent.unread), 1);
      await split.close();
    }
    const projectObserver = !original && await open("#project/atlas");
    if (projectObserver) await unreadMark(projectObserver, run.key).waitFor();
    await newDetail.bringToFront();
    await agent(newDetail, run.key).click();
    await newDetail.waitForURL(where(agentHash(run.key)));
    await newDetail.getByText("Workspace result " + vm.proof, { exact: true }).filter({ visible: true }).first().waitFor();
    await until("read acknowledged", async () => (await vm.api("/agents/" + run.key)).agent.unread === false);
    await count(newLedger, "5 managed / 3 projects / 0 unread");
    await mascot(newNow).waitFor();
    check(width, "A12-other-contexts-cleared:unread", Number((await vm.api("/agents/" + run.key)).agent.unread), 0);
    await noOverflow(newDetail, "A12-conversation");

    if (!original) {
      await unreadMark(projectObserver, run.key).waitFor({ state: "hidden" });
      await agent(projectObserver, run.key).waitFor();
      check(width, "A12-open-project:unread-marker-count", await unreadMark(projectObserver, run.key).count(), 0);
      const retained = [[newNow, "#now"], [newLedger, "#agents"], [projectObserver, "#project/atlas"]];
      check(width, "A12-after-poll:retained-routes", retained.filter(([page, hash]) => page.url() === where(hash)).length, 3);
      await newDetail.locator("#task-conversation-actions > summary").click();
      await newDetail.getByRole("menuitem", { name: "Open project" }).click();
      await newDetail.waitForURL(url => url.hash.startsWith("#project/atlas?back_to="));
      await agent(newDetail, run.key).waitFor();
      await unreadMark(newDetail, run.key).waitFor({ state: "hidden" });
      await newDetail.getByRole("link", { name: "Back", exact: true }).click();
      await newDetail.waitForURL(where(agentHash(run.key)));
      check(width, "A08-project-back:saved-agent", Number(newDetail.url() === where(agentHash(run.key))), 1);
      await checkUnavailable(newLedger, newNow, vm, width);
    }
    for (const context of contexts.splice(0)) await context.close();
    await vm.stop();
    await vm.start();
    const fresh = await open("#now");
    await mascot(fresh).waitFor();
    check(width, "A12-read-restart:unread", Number((await vm.api("/agents/" + run.key)).agent.unread), 0);
    if (!original) {
      const sender = await open(agentHash(run.key));
      await checkLaterRun(fresh, sender, vm, run, width);
      await fresh.getByRole("link", { name: "Back", exact: true }).click();
      await fresh.waitForURL(where("#agents"));
      await fresh.getByRole("link", { name: "Schedules", exact: true }).click();
      await fresh.getByRole("heading", { name: "Schedules", exact: true }).waitFor();
      await fresh.locator("#schedule-view").waitFor();
      check(width, "schedule-navigation:catalog-hidden", await fresh.locator("#now-agents, #catalog").filter({ visible: true }).count(), 0);
      await checkSeededAndHidden(fresh, vm, run.key, width);
    }
    assert(idleB.key !== idleC.key, "duplicate names have distinct keys");
    if (!original) check(width, "page-script-errors:count", errors.length, 0);
  } finally {
    vm.release();
    for (const context of contexts) await context.close();
    await vm.stop();
  }
}

async function checkLaterRun(now, sender, vm, first, width) {
  const replyPath = "/agents/" + first.key;
  const conversation = vm.origin + "/ui" + agentHash(first.key);
  const firstSummary = conversation + "/summary/" + first.current_run_id;
  const prompt = "Continue the catalog fixture";
  const proof = "continued catalog proof";
  fs.unlinkSync(path.join(vm.atlas.path, "release"));
  fs.writeFileSync(path.join(vm.atlas.path, "expected-prompt"), prompt);
  fs.writeFileSync(path.join(vm.atlas.path, "proof"), proof);
  await sender.getByRole("textbox", { name: "Prompt", exact: true }).fill(prompt);
  const [accepted] = await Promise.all([
    sender.waitForResponse(response => response.url() === vm.origin + replyPath + "/messages" && response.request().method() === "POST"),
    sender.getByRole("button", { name: "Send prompt", exact: true }).click(),
  ]);
  assert.equal(accepted.status(), 200);
  const secondId = (await accepted.json()).run_id;
  assert(secondId);
  check(width, "A12-follow-up:distinct-run", Number(secondId !== first.current_run_id), 1);
  await sender.goto(firstSummary);
  const summary = sender.getByRole("region", { name: "Summary", exact: true });
  await summary.getByText("Workspace result " + vm.proof, { exact: true }).waitFor();
  await now.getByRole("region", { name: "Running", exact: true }).getByRole("button", { name: /^Open Report 2/ }).waitFor();
  vm.release();
  await until("continued run completed away from Conversation", async () => {
    const { agent } = await vm.api(replyPath);
    return agent.current_run_id === secondId && agent.unread && agent.last_result === "success";
  });
  await vm.api(replyPath + "/reading", { run_id: first.current_run_id }, "PUT", 409);
  check(width, "A12-follow-up:stale-read-keeps-unread", Number((await vm.api(replyPath)).agent.unread), 1);
  check(width, "A12-follow-up:history-route-preserved", Number(sender.url() === firstSummary), 1);
  await summary.getByText("Workspace result " + vm.proof, { exact: true }).waitFor();
  await now.bringToFront();
  await now.getByRole("region", { name: "Unread", exact: true }).getByRole("button", { name: /^Open Report 2/ }).click();
  await now.waitForURL(conversation);
  await now.getByRole("region", { name: "Conversation" }).getByText("Workspace result " + proof, { exact: true }).first().waitFor();
  await until("second read acknowledged", async () => (await vm.api(replyPath)).agent.unread === false);
  const { agent } = await vm.api(replyPath);
  check(width, "A12-follow-up:second-read-clears", Number(agent.unread), 0);
  check(width, "A12-follow-up:native-session", agent.session_id, "daily-proof-thread");
}

async function checkSeededAndHidden(page, vm, key, width) {
  const edit = build => {
    writeCatalog(vm.catalogPath, JSON.stringify(build()));
  };
  edit(() => ({ projects: vm.projects, agents: [
    { project_key: "atlas", key, unread: true, running: true },
    { project_key: "birch", unread: true, running: true },
  ] }));
  const { projects } = await vm.api("/projects");
  const [atlas, birch] = projects;
  check(width, "A08-legacy-overlap:atlas-count", atlas.agent_count, 3);
  check(width, "A08-legacy-overlap:atlas-unread", atlas.unread_agent_count, 0);
  check(width, "A08-legacy-seed:birch-count", birch.agent_count, 3);
  check(width, "A08-legacy-seed:birch-unread", birch.unread_agent_count, 1);
  const workspacePath = "/projects/atlas/workspace";
  const { workspace } = await vm.api(workspacePath);
  check(width, "workspace-visible-project:proof-file", workspace.entries.some(entry => entry.name === "proof"), true);
  edit(() => ({ projects: vm.projects.map(project => ({ ...project, hidden: true })) }));
  await vm.api("/projects/atlas", null, "GET", 404);
  const { agent: bookmarked } = await vm.api("/agents/" + key);
  check(width, "A07-hidden-agent:direct-key", bookmarked.key, key);
  const hiddenWorkspace = await vm.api(workspacePath, null, "GET", 404);
  check(width, "workspace-hidden-project:error-code", hiddenWorkspace.details.code, "project_not_found");
  await page.goto(vm.origin + "/ui#agents");
  await page.locator("#catalog").getByText("No projects configured", { exact: true }).waitFor();
  check(width, "A07-hidden-empty:rows", await page.locator(".catalog-agent").filter({ visible: true }).count(), 0);
  check(width, "A07-hidden-empty:new-project-link", Number(await page.locator("#catalog").getByRole("link", { name: "New project" }).isVisible()), 1);
  await page.goto(vm.origin + "/ui" + agentHash(key));
  await page.getByRole("heading", { name: bookmarked.name, exact: true, level: 1 }).waitFor();
}

async function checkUnavailable(ledger, now, vm, width) {
  const endpoint = "**/ui/fragments/catalog?*";
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  const hold = async route => {
    await gate;
    try {
      if (route.request().frame().page() === ledger && await ledger.evaluate(() => window.catalogRetryClicked === true)) {
        await route.continue();
        return;
      }
      await route.fulfill({ status: 503, json: { error: "Fixture unavailable" } });
    } catch (error) {
      if (!error.message.includes("Route is already handled")) throw error;
    }
  };
  await ledger.route(endpoint, hold);
  await now.route(endpoint, hold);
  try {
    await ledger.goto(vm.origin + "/ui#search");
    await Promise.all([
      ledger.reload({ waitUntil: "domcontentloaded" }),
      now.reload({ waitUntil: "domcontentloaded" }),
    ]);
    await ledger.getByText("Loading agents…", { exact: true }).waitFor();
    await now.getByText("Loading agents", { exact: true }).waitFor();
    check(width, "A07-loading:rows-visible", Number(await ledger.locator("#catalog-results").isVisible()), 0);
    release();
    await ledger.getByText("Agents unavailable", { exact: true }).waitFor();
    await now.getByText("Cannot confirm all clear", { exact: true }).filter({ visible: true }).waitFor();
    check(width, "A06-unavailable:all-clear-visible", Number(await now.locator("#all-clear").isVisible()), 0);
    const retry = ledger.getByRole("button", { name: "Retry", exact: true });
    await retry.evaluate(button => button.addEventListener("click", () => { window.catalogRetryClicked = true; }, { capture: true }));
    await retry.click();
    await ledger.getByRole("link", { name: "Report 2", exact: true }).waitFor();
  } finally {
    release();
    await ledger.unroute(endpoint, hold);
    await now.unroute(endpoint, hold);
  }
  await now.reload();
  await now.locator("#all-clear").waitFor();
  check(width, "A07-retry-restored:selected-route", Number(new URL(ledger.url()).hash === "#search"), 1);
}

async function main() {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-catalog-")));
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
    browser = await chromium.launch({ executablePath: process.env.CHROME_PATH ||
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", env: { HOME: root, TMPDIR: root, PATH: toolPath } });
    console.log("Chrome " + browser.version());
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      const vm = await fixture(path.join(root, String(width)), source);
      await checkCatalog(browser, vm, width, height);
      console.log(`${target} ${width}x${height}: ${plan.filter(item => item.check.includes(`:${width}:`)).length} assertions passed`);
    }
    if (process.env.CATALOG_RESULTS) fs.writeFileSync(process.env.CATALOG_RESULTS, JSON.stringify({ plan, observations }, null, 2));
  } finally {
    try { await browser?.close(); } finally { fs.rmSync(root, { recursive: true, force: true }); }
  }
}
main().catch(error => { console.error(error.stack); process.exitCode = 1; });
