"use strict";

const { readCatalog, writeCatalog, readDocument, writeDocument } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn, spawnSync } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, input] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && input,
  "Usage: node project_changes_browser.cjs --reference SOURCE | --ruby APP_SERVER | --binary EXECUTABLE");
const reference = target === "--reference";
const edgeCases = process.argv.includes("--edge-cases");
const conversationMenu = process.argv.includes("--conversation-menu");
const product = path.resolve(input);
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gems = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const strings = { old: "before staged edit", stage: "after staged edit", work: "after worktree edit", loose: "new untracked text" };
const savedResult = "Parent finished its local task";
const gitRoute = "/projects/atlas/git/";
const scopes = ["worktree", "staged", "all"];
const observations = {};
const plan = [];

function record(target, width, name, op, expect, result) {
  const check = [target, width, name].join(":");
  plan.push({ check, samples: 1, op, expect });
  observations[check] = [result];
  assert(op === "le" ? result <= expect : result === expect, check + " measured " + result);
}

async function fixture() {
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const { port } = listener.address();
  await new Promise(resolve => listener.close(resolve));
  const base = "http://127.0.0.1:" + port;
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-project-git-")));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const workspace = path.join(home, "atlas");
  const empty = path.join(home, "empty");
  const nongit = path.join(home, "nongit");
  const token = randomUUID();
  for (const dir of [home, state, workspace, empty, nongit]) fs.mkdirSync(dir, { mode: 0o700 });
  const localEnv = { HOME: home, TMPDIR: root, PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter),
    GIT_CONFIG_NOSYSTEM: "1", GIT_OPTIONAL_LOCKS: "0" };
  const git = (dir, ...args) => execFileSync("/usr/bin/git", ["-C", dir, ...args], { env: localEnv, encoding: "utf8" }).trim();
  const write = (file, content) => fs.writeFileSync(path.join(workspace, file), content, { mode: 0o600 });
  git(workspace, "init", "-q", "-b", "fixture");
  git(empty, "init", "-q", "-b", "unborn");
  write("staged change.txt", strings.old + "\n");
  write("working.txt", "before worktree edit\n");
  write("renamed-old.txt", "same content\n");
  write("mode change.txt", "same mode content\n");
  write("binary-test.dat", Buffer.from([0, 1]));
  git(workspace, "add", ".");
  git(workspace, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test", "commit", "-qm", "Base");
  const revision = git(workspace, "rev-parse", "HEAD");
  write("staged change.txt", strings.stage + "\n");
  git(workspace, "add", "staged change.txt");
  git(workspace, "mv", "renamed-old.txt", "renamed-new.txt");
  write("working.txt", strings.work + "\n");
  write("untracked.txt", strings.loose + "\n");
  write("binary-test.dat", Buffer.from([0, 2]));
  fs.chmodSync(path.join(workspace, "mode change.txt"), 0o700);
  const linked = path.join(home, "linked");
  const conflict = "staged change.txt";
  git(workspace, "worktree", "add", "-qb", "linked", linked, revision);
  function commitConflict(text) {
    fs.writeFileSync(path.join(linked, conflict), text + "\n");
    git(linked, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.test", "commit", "-qam", text);
  }
  git(linked, "switch", "-qc", "incoming");
  commitConflict("incoming change");
  git(linked, "switch", "-q", "linked");
  commitConflict("linked change");
  const merge = spawnSync("/usr/bin/git", ["-C", linked, "merge", "incoming"],
    { env: localEnv, encoding: "utf8" });
  assert.equal(merge.status, 1);
  assert.match(merge.stdout, /CONFLICT/);
  fs.writeFileSync(path.join(linked, "working.txt"), "linked worktree edit\n");
  const linkedIndex = path.resolve(linked, git(linked, "rev-parse", "--git-path", "index"));
  const linkedSnapshot = () => [linkedIndex, path.join(linked, conflict), path.join(linked, "working.txt")]
    .map(file => fs.readFileSync(file));

  const selectedFiles = ["staged change.txt", "working.txt", "untracked.txt", "renamed-new.txt", "binary-test.dat"];
  const snapshot = () => [fs.readFileSync(path.join(workspace, ".git/index")), ...selectedFiles.map(file => fs.readFileSync(path.join(workspace, file)))];
  const projects = [{ key: "atlas", name: "Atlas", path: workspace, group: "Original", agent: "codex" },
    { key: "empty", name: "Empty repo", path: empty }, { key: "nongit", name: "Folder only", path: nongit },
    { key: "linked", name: "Linked worktree", path: linked },
    { key: "missing", name: "Missing folder", path: path.join(home, "missing") }];
  const config = path.join(root, "hq.yml");
  const schedules = path.join(root, "schedules.yml");
  const catalog = path.join(state, "catalog.json");
  fs.writeFileSync(config, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(schedules, "schedules: []\n", { mode: 0o600 });
  writeCatalog(catalog, JSON.stringify({ projects, groups: { Hidden: { hidden: true } }, agents: [],
    project_creation_receipts: { retained: { key: "atlas", fingerprint: "fixture" } } }), { mode: 0o600 });
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });

  const wrapperDir = path.join(root, "bin");
  const forceTimeout = path.join(root, "force-git-timeout");
  const timeoutPid = path.join(root, "slow-git-pid");
  fs.mkdirSync(wrapperDir);
  fs.writeFileSync(path.join(wrapperDir, "git"), `#!/bin/sh
if [ -f "$FIXTURE_GIT_TIMEOUT" ]; then
  worktree="$PWD"
  for arg do
    if [ "$arg" = "$FIXTURE_LINKED_WORKTREE" ]; then worktree="$arg"; fi
    if [ "$arg" = diff ] && [ "$worktree" = "$FIXTURE_LINKED_WORKTREE" ]; then
      exec "${ruby}" -e 'File.write(ENV.fetch("FIXTURE_GIT_PID"), Process.pid); IO.select(nil, nil, nil, 6.5)'
    fi
  done
fi
exec /usr/bin/git "$@"
`, { mode: 0o700 });
  const env = { ...localEnv, PATH: [wrapperDir, localEnv.PATH].join(path.delimiter),
    FIXTURE_GIT_TIMEOUT: forceTimeout, FIXTURE_GIT_PID: timeoutPid, FIXTURE_LINKED_WORKTREE: linked };
  const worker = path.join(wrapperDir, "fixture-codex");
  fs.copyFileSync(path.join(__dirname, "../fixtures/lifecycle_codex.rb"), worker);
  fs.chmodSync(worker, 0o700);
  if (reference) Object.assign(env, {
    GEM_PATH: gems, TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_CONFIG_PATH: config,
    TYCHO_SCHEDULES_PATH: schedules, TYCHO_LOGS_ROOT: path.join(state, "logs"), TYCHO_REMOTE_TOKEN: token,
    TYCHO_CODEX_BIN: worker, TYCHO_GH_BIN: "/usr/bin/false",
  });
  else Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_CODEX: worker });

  if (conversationMenu && !reference) {
    // Keep the fake CLI off PATH so this fixture exercises the configured override.
    const gh = path.join(root, "fixture-gh");
    fs.writeFileSync(gh, '#!/bin/sh\n[ "$1 $2" = "auth token" ] && echo fixture-token\n', { mode: 0o700 });
    env.TYCHO_GH_BIN = gh;
  }

  let child, stopped, diagnostic = "";
  function request(route, { method = "GET", data, auth = true } = {}) {
    return fetch(base + route, { method, body: JSON.stringify(data), headers: {
      ...(auth ? { Authorization: "Bearer " + token } : {}),
      ...(data === undefined ? {} : { "Content-Type": "application/json" }),
    }, signal: AbortSignal.timeout(10000) });
  }
  async function json(route, expected = 200, options) {
    const response = await request(route, options);
    const body = await response.json();
    assert.equal(response.status, expected, route + " " + JSON.stringify(body).slice(0, 512));
    return body;
  }
  async function start() {
    const command = reference
      ? [ruby, path.join(product, "test/browser/project_creation_server.rb"), "serve", "--host", "127.0.0.1", "--port", String(port)]
      : target === "--ruby" ? [ruby, product] : [product];
    child = spawn(command[0], command.slice(1), { cwd: reference ? product : root, env });
    diagnostic = "";
    for (const stream of [child.stdout, child.stderr]) stream.on("data", chunk => {
      diagnostic = (diagnostic + chunk.toString()).slice(-9000).replaceAll(token, "[redacted]");
    });
    stopped = once(child, "close").catch(() => {});
    const deadline = Date.now() + 12000;
    for (;;) {
      assert(child.exitCode === null && !child.signalCode && Date.now() <= deadline, "Fixture server failed to start " + diagnostic);
      if ((await request("/projects").catch(() => null))?.ok) return;
      await delay(75);
    }
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 4000);
    try { await stopped; } finally { clearTimeout(timer); child = null; }
  }
  return { base, root, token, revision, write, snapshot, request, json, start, stop, catalog,
    workspace, empty, git, linked, linkedSnapshot, conflict, forceTimeout, timeoutPid, diagnostics: () => diagnostic };
}

async function checkHttp(vm) {
  const before = vm.snapshot();
  const status = (await vm.json(gitRoute + "status")).git;
  assert.equal(status.branch, "fixture");
  assert.equal(status.dirty, true);
  assert(status.dirty_files >= 5);
  const byScope = {};
  for (const scope of scopes) byScope[scope] = (await vm.json(gitRoute + "diff/" + scope)).diff;
  assert(byScope.staged.files.some(file => file.path?.trimEnd() === "staged change.txt"));
  assert(!byScope.staged.files.some(file => file.path?.trimEnd() === "working.txt"));
  assert(byScope.worktree.files.some(file => file.path?.trimEnd() === "working.txt"));
  assert(!byScope.worktree.files.some(file => file.path?.trimEnd() === "staged change.txt"));
  assert(byScope.all.files.some(file => file.path === "untracked.txt"));
  const hunk = byScope.all.files.find(file => file.path?.trimEnd() === "staged change.txt").hunks[0];
  assert(hunk.header.startsWith("@@"));
  assert.deepEqual(hunk.lines.map(line => [line.kind, line.content]), [["removed", strings.old], ["added", strings.stage]]);
  assert.deepEqual(vm.snapshot(), before);
  await vm.json(gitRoute + "status", 401, { auth: false });
  await vm.json("/projects/nongit/git/diff", 409);
  await vm.json("/projects/missing/git/diff", 404);
  await vm.json("/projects/unknown/git/diff", 404);
  await vm.json(gitRoute + "diff/example", 400);
  const blank = (await vm.json("/projects/empty/git/diff?scope=staged")).diff;
  assert.equal(blank.files.length, 0);
  if (!reference) {
    for (const route of ["/projects/atlas", "/ui/fragments/catalog?view=project&key=atlas",
      "/ui/fragments/projects/atlas/edit", "/ui/fragments/projects/atlas/metadata", "/ui/fragments/projects/atlas/diff"]) {
      await vm.json(route, 401, { auth: false });
    }
    assert.equal(status.commit_hash, vm.revision);
    assert.equal(byScope.all.files.find(file => file.path === "renamed-new.txt").old_path, "renamed-old.txt");
    assert.equal(byScope.all.files.find(file => file.path === "binary-test.dat").binary, true);
    assert.equal(byScope.all.files.find(file => file.path === "mode change.txt").path, "mode change.txt");
    assert.deepEqual((await vm.json("/projects/empty/git/diff?scope=all")).diff.files, []);
    fs.writeFileSync(path.join(vm.empty, "new.txt"), "staged before first commit\n");
    vm.git(vm.empty, "add", "new.txt");
    fs.appendFileSync(path.join(vm.empty, "new.txt"), "working before first commit\n");
    const unborn = (await vm.json("/projects/empty/git/diff?scope=all")).diff;
    assert.deepEqual(unborn.files[0].hunks[0].lines.map(line => line.content),
      ["staged before first commit", "working before first commit"]);
    vm.git(vm.empty, "rm", "-f", "--cached", "new.txt");
    fs.unlinkSync(path.join(vm.empty, "new.txt"));
    vm.write("large.txt", "x\n".repeat(360_000));
    const bounded = await vm.request(gitRoute + "diff?scope=worktree");
    const body = await bounded.text();
    assert.equal(bounded.status, 200);
    assert(Buffer.byteLength(body) < 800_000);
    assert(JSON.parse(body).diff.truncated);
    fs.unlinkSync(path.join(vm.workspace, "large.txt"));
    vm.write("working.txt", "z".repeat(540_000) + "\n");
    const trackedLimit = (await vm.json(gitRoute + "diff?scope=worktree")).diff;
    assert(trackedLimit.truncated);
    vm.write("working.txt", strings.work + "\n");
    fs.symlinkSync(path.join(vm.root, "hq.yml"), path.join(vm.workspace, "config-link"));
    const linked = (await vm.json(gitRoute + "diff?scope=worktree")).diff.files.find(file => file.path === "config-link");
    assert.equal(linked.hunks.length, 0);
    fs.unlinkSync(path.join(vm.workspace, "config-link"));
    const endpoint = "/projects/atlas";
    await vm.json(endpoint, 401, { method: "PATCH", data: { name: "Denied" }, auth: false });
    for (const data of [{ key: "other" }, { path: "/other" }, { pr_url: "https://fixture.test" }, { agent: "other" },
      { name: " " }, { model: "invalid model" }, { reasoning_effort: "bogus" }, { group: "Hidden" }]) {
      await vm.json(endpoint, 400, { method: "PATCH", data: { name: "Never written", ...data } });
    }
    assert.equal((await vm.json(endpoint)).project.name, "Atlas");
    assert.deepEqual(vm.snapshot(), before);
  }
  console.log("HTTP Git scopes, status, hunk data, failure codes and unchanged Git index verified");
}

async function checkGitEdges(browser, vm, width, height) {
  const phone = width < 900;
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", isMobile: phone, hasTouch: phone, serviceWorkers: "block" });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.base
    ? route.continue() : route.abort());
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const gitRoute = "/projects/linked/git/";
  const parentBefore = vm.snapshot();
  const before = vm.linkedSnapshot();
  const status = (await vm.json(gitRoute + "status")).git;
  assert.equal(status.root, vm.linked);
  assert.equal(status.branch, "linked");
  assert.equal(status.files.find(file => file.path === vm.conflict).status, "conflicted");
  const worktree = (await vm.json(gitRoute + "diff/worktree")).diff;
  const staged = (await vm.json(gitRoute + "diff/staged")).diff;
  const all = (await vm.json(gitRoute + "diff/all")).diff;
  const lines = file => (file?.hunks || []).flatMap(hunk => hunk.lines.map(line => line.content));
  const conflict = diff => diff.files.find(file => file.path?.trimEnd() === vm.conflict);
  const neighbor = diff => diff.files.find(file => file.path?.trimEnd() === "working.txt");
  const changedLine = "linked worktree edit";
  assert(lines(neighbor(worktree)).includes(changedLine), "Worktree patch must belong to working.txt");
  assert(lines(neighbor(all)).includes(changedLine));
  assert(lines(conflict(all)).includes("<<<<<<< HEAD"));
  assert(!neighbor(staged));
  if (reference) {
    assert(!conflict(worktree) && !conflict(staged));
  } else {
    assert.deepEqual([worktree, staged, all].map(diff => conflict(diff)?.status),
      ["conflicted", "conflicted", "conflicted"]);
    assert(lines(conflict(worktree)).includes("incoming change"));
  }

  const visible = (value, exact = true) => page.getByText(value, { exact }).filter({ visible: true }).first();
  const button = name => page.getByRole("button", { name, exact: true });
  const url = vm.base + "/ui#project/linked/diff";
  try {
    await page.goto(url);
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await button("Save").click();
    await visible(changedLine, false).waitFor();
    const measurement = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    record(target, width, "linked-worktree:overflow-css-px", "le", 1, measurement);

    const started = performance.now();
    fs.writeFileSync(vm.forceTimeout, "");
    const diffPath = reference ? gitRoute + "diff" : "/ui/fragments/projects/linked/diff";
    const rejected = page.waitForResponse(response => new URL(response.url()).pathname === diffPath && response.status() === 409);
    await button("Refresh").first().click();
    assert.match(await (await rejected).text(), /Git command timed out/);
    const timeoutMs = Math.round(performance.now() - started);
    assert(timeoutMs >= (reference ? 4900 : 3900) && timeoutMs < 10000, String(timeoutMs));
    assert(Number(fs.readFileSync(vm.timeoutPid, "utf8")) > 0);
    const error = visible("Git command timed out", false);
    await error.waitFor();
    fs.unlinkSync(vm.forceTimeout);
    if (reference) await button("Refresh").first().click();
    else await button("Retry").click();
    await visible(changedLine, false).waitFor();
    assert.deepEqual(vm.linkedSnapshot(), before);
    assert.deepEqual(vm.snapshot(), parentBefore);

    console.log(JSON.stringify({ width, height, branch: status.branch, scopes: [worktree, staged, all]
      .map(diff => ({ scope: diff.scope, conflict: conflict(diff)?.status || "omitted", neighbor: lines(neighbor(diff)) })),
      timeoutStatus: 409, timeoutMs, retry: true, bothIndexesAndFilesUnchanged: true }));
  } finally {
    await context.close();
  }
}

async function checkConversationMenu(browser, vm, width, height) {
  const phone = width < 900;
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", isMobile: phone, hasTouch: phone, serviceWorkers: "block" });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
  await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const triggerSelector = (reference ? "button" : "summary") + '[aria-label="Conversation actions"]';
  const trigger = page.locator(triggerSelector);
  const menu = page.locator(reference ? "#header-more-panel" : "#task-conversation-actions").getByRole("menu");
  const item = name => menu.getByRole("menuitem").filter({ hasText: name });
  const waitForHash = hash => page.waitForURL(url => url.hash === hash);
  const check = (name, actual, expected = true) => record(target, width, name, "eq", expected, actual);
  const back = page.getByRole("link", { name: "Back", exact: true }).or(page.getByRole("button", { name: "Back", exact: true }));
  const menuAction = async name => { await trigger.click(); await item(name).click(); };
  async function sampleMenu(state, expected) {
    await trigger.first().waitFor();
    check(state + "-header-triggers", await trigger.filter({ visible: true }).count(), 1);
    await trigger.click();
    const labels = await menu.getByRole("menuitem").evaluateAll(elements => elements.map(element =>
      (element.querySelector("strong") || element).textContent.trim()));
    check(state + "-actions", labels.join(" | "), expected.join(" | "));
    const box = await menu.boundingBox();
    check(state + "-menu-in-viewport", Boolean(box && box.x >= -1 && box.y >= -1 &&
      box.x + box.width <= width + 1 && box.y + box.height <= height + 1));
    await page.keyboard.press("Escape");
    await menu.waitFor({ state: "hidden" });
    await page.waitForFunction(selector => document.activeElement.matches(selector), triggerSelector);
    check(state + "-escape-focus", await trigger.evaluate(element => document.activeElement === element));
  }
  try {
    const { agent } = await vm.json("/agents", 201, { method: "POST",
      data: { project_key: "atlas", name: "Conversation menu fixture", prompt: "Lifecycle worker held", agent: "codex", start: false } });
    const hash = "#agent/" + encodeURIComponent(agent.key);
    await page.goto(vm.base + "/ui" + hash);
    const labels = ["Refresh conversation", "Open project", "New agent", "See diff",
      "Conversation settings", "Loop session", "Edit agent", "Archive agent"];
    if (!reference) {
      labels.splice(4, 0, "Review");
      labels.splice(-1, 0, "Clone agent");
    }
    await sampleMenu("idle", labels);
    if (!reference) {
      await menuAction("Clone agent");
      await page.getByRole("heading", { name: "Clone agent", exact: true }).first().waitFor();
      await page.goBack();
      await waitForHash(hash);
      const system = page.locator(".task-event-group").filter({ hasText: "System context" });
      const detail = (name, text) => item(name).locator("small").filter({ hasText: text }).waitFor();
      await system.locator(":scope > summary").waitFor();
      check("collapsed-context", await system.evaluate(group => !group.open));
      await system.locator(":scope > summary").press("Enter");
      await system.getByText(/Key: atlas/).waitFor();
      await page.reload();
      await system.locator(":scope > summary").waitFor();
      check("one-context", await system.count(), 1);
      await page.locator("#task-conversation-actions > summary").waitFor();
      await trigger.press("ArrowDown");
      const { git } = await vm.json(gitRoute + "status");
      await detail("See diff", git.dirty_files + " dirty files");
      await detail("Review", "No pull requests");
      await detail("Open project", "Atlas");
      await detail("New agent", "Atlas");
      await detail("Conversation settings", "Custom");
      await detail("Loop session", "Run on a short schedule");
      await detail("Edit agent", agent.name);
      await detail("Archive agent", agent.name);
      check("icons", await menu.locator("svg[aria-hidden=true]").count(), 10);
      check("archive-warning", await item("Archive agent").evaluate(node =>
        getComputedStyle(node).color !== getComputedStyle(node.previousElementSibling).color));
      check("arrow-first-focus", await item("Refresh conversation").evaluate(element => document.activeElement === element));
      await page.keyboard.press("End");
      check("end-last-focus", await item("Archive agent").evaluate(element => document.activeElement === element));
      await page.keyboard.press("Home");
      check("home-first-focus", await item("Refresh conversation").evaluate(element => document.activeElement === element));
      const shell = page.waitForResponse(response => new URL(response.url()).pathname === "/setup/summary" && response.ok());
      const conversation = page.waitForResponse(response => new URL(response.url()).pathname === "/ui/fragments/agents/" + agent.key && response.ok());
      await page.keyboard.press("Enter");
      check("manual-refresh-requests", (await Promise.all([shell, conversation])).length, 2);
      check("manual-refresh-focus", await trigger.evaluate(element => document.activeElement === element));
    }
    const settings = page.getByRole("region", { name: "Conversation settings", exact: true });
    await menuAction("Conversation settings");
    await settings.waitFor();
    await settings.getByRole("button", { name: "Close", exact: true }).click();
    await settings.waitFor({ state: "hidden" });
    check("settings-toggled", await settings.isVisible(), false);
    await menuAction("Open project");
    await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    await page.goBack();
    await waitForHash(hash);
    await menuAction("New agent");
    await page.getByRole("heading", { name: "New agent", exact: true }).first().waitFor();
    await page.goBack();
    await waitForHash(hash);
    await menuAction("See diff");
    await page.getByRole("region", { name: "Git diff", exact: true }).getByText("working.txt", { exact: true }).first().waitFor();
    const destination = new URL(page.url()).hash;
    check("diff-project", destination.split("?")[0], "#project/atlas/diff");
    check("diff-back-to", new URLSearchParams(destination.split("?")[1]).get("back_to"), hash.slice(1));
    if (!reference) {
      const diff = page.getByRole("region", { name: "Git diff", exact: true });
      const panel = page.locator("#task-agent-view");
      const before = await panel.boundingBox();
      await menuAction("Conversation settings");
      await settings.waitFor();
      const bounds = await settings.boundingBox();
      if (width < 1000) {
        assert.deepEqual(bounds, { x: 0, y: 0, width, height });
      } else {
        assert.equal(bounds.x, before.x);
        assert.equal(bounds.y, before.y);
        assert.equal(bounds.width, before.width);
        assert.equal(bounds.y + bounds.height, height - 12);
        assert(await diff.isVisible());
        assert.equal(await page.locator("#task-agent-dock").boundingBox(), null);
      }
      await settings.getByRole("button", { name: "Close", exact: true }).click();
      assert.equal(new URL(page.url()).hash, destination);
      assert(await diff.isVisible());
      assert.deepEqual(await panel.boundingBox(), before);
    }
    await (reference ? page.getByRole("button", { name: "Close detail view", exact: true }).or(back) : back.first()).click();
    await waitForHash(hash);
    check("diff-returns-to-conversation", new URL(page.url()).hash, hash);
    if (!reference) {
      const state = path.dirname(vm.catalog);
      const longName = "Long".repeat(40);
      const { agent: other } = await vm.json("/agents", 201, { method: "POST",
        data: { project_key: "nongit", name: longName, prompt: "Fixture prompt", agent: "codex", start: false } });
      const record = readDocument(state, "agent", other.key);
      delete record.project_context;
      record.prompt = "";
      writeDocument(state, "agent", other.key, record);
      const route = "/agents/" + other.key;
      await vm.json(route + "/pull-requests", 201, { method: "POST",
        data: { catalog_revision: 0, url: "https://github.com/example/fixture/pull/12" } });
      await page.evaluate(key => { location.hash = "#agent/" + key; }, other.key);
      await page.getByText("No messages yet.", { exact: true }).waitFor();
      await sampleMenu("switched", labels);
      await trigger.click();
      await item("See diff").locator("small").filter({ hasText: "Workspace status unknown" }).waitFor();
      await item("Review").locator("small").filter({ hasText: "1 pull request" }).waitFor();
      check("new-target", await item("New agent").locator("small").textContent(), "Folder only");
      check("long-name", await item("Archive agent").locator("small").textContent(), longName);
      check("no-overflow", await menu.evaluate(node => node.scrollWidth === node.clientWidth));
      await page.keyboard.press("Escape");
      await vm.json(route + "/messages", 200, { method: "POST",
        data: { prompt: "Lifecycle worker held", start: true, client_request_id: randomUUID() } });
      await page.reload();
      await trigger.waitFor();
      await trigger.click();
      await item("Archive agent").locator("small").filter({ hasText: "Stops run and archives" }).waitFor();
      check("loop-disabled", await item("Loop session").getAttribute("aria-disabled"), "true");
      check("edit-disabled", await item("Edit agent").getAttribute("aria-disabled"), "true");
      await item("Review").locator("small").filter({ hasText: "1 pull request" }).waitFor();
      await page.keyboard.press("Escape");
      fs.writeFileSync(path.join(other.workspace, "release"), "");
      await page.evaluate(key => { location.hash = "#agent/" + key; }, agent.key);
      await page.getByRole("heading", { name: agent.name, exact: true }).waitFor();
      await vm.json("/agents/" + agent.key + "/start", 200, { method: "POST", data: { client_request_id: randomUUID() } });
      await page.reload();
      await trigger.click();
      await item("Conversation settings").locator("small").filter({ hasText: "Agent is running" }).waitFor();
      await item("Review").locator("small").filter({ hasText: "No pull requests" }).waitFor();
      await page.keyboard.press("Escape");
      fs.writeFileSync(path.join(vm.workspace, "release"), "");
      await page.getByText("Held result", { exact: true }).first().waitFor();
    }
    await vm.json("/agents/" + agent.key, 200, { method: "DELETE" });
    await page.reload();
    await sampleMenu("archived", reference ? ["Refresh conversation", "Conversation settings"] :
      ["Refresh conversation", "Open project", "Conversation settings"]);
    if (!reference) {
      await menuAction("Open project");
      await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    }
    console.log(`${width}×${height} passed active and archived Conversation menus and See diff return`);
  } catch (error) {
    console.error(new URL(page.url()).hash, (await page.locator("body").ariaSnapshot()).replaceAll(vm.token, "[redacted]").slice(0, 3800));
    throw error;
  } finally {
    await context.close();
  }
}

async function checkBrowser(browser, vm, width, height) {
  const phone = width < 900;
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", isMobile: phone, hasTouch: phone, serviceWorkers: "block",
    permissions: ["clipboard-read", "clipboard-write"] });
  await context.route("**/*", request => new URL(request.request().url()).origin === vm.base
    ? request.continue() : request.abort());
  if (reference) {
    await context.route(vm.base + "/setup/summary", async route => {
      const response = await route.fetch();
      if (!response.ok()) return route.fulfill({ response });

      const body = await response.json();
      body.setup.harnesses = [{ name: "codex", model_suggestions: [{ value: "gpt-5.4", reasoning_efforts: ["low", "high"] }],
        reasoning_effort_suggestions: ["low", "high"] }];
      await route.fulfill({ response, json: body });
    });
  }
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const button = name => page.getByRole("button", { name, exact: true });
  const link = name => page.getByRole("link", { name, exact: true });
  const heading = name => page.getByRole("heading", { name, exact: true }).first();
  const visible = (value, exact = true) => page.getByText(value, { exact }).filter({ visible: true }).first();
  const scope = name => reference ? button(name) : link(name);
  const more = (agent = false) => {
    const label = agent ? "Conversation actions" : "Project actions";
    return reference ? button(label) : page.locator('summary[aria-label="' + label + '"]');
  };
  const menu = (name, agent = false) => more(agent).click().then(() => visible(name).click());
  const go = fragment => page.goto(vm.base + "/ui#" + fragment);
  const baseHash = () => new URL(page.url()).hash;
  const exists = locator => locator.waitFor({ state: "visible" });
  const fit = async name => record(target, width, name + ":overflow-css-px", "le", 1,
    await page.evaluate(() => document.documentElement.scrollWidth - innerWidth));
  const projectForm = () => page.locator(reference ? "#project-form" : "#project-edit-form");
  const diffView = () => page.getByRole("region", { name: "Git diff", exact: true });
  const file = name => diffView().getByText(name, { exact: true }).first();
  const waitForHash = hash => page.waitForURL(url => url.hash === hash);
  const check = (name, actual, expected = true) => record(target, width, name, "eq", expected, actual);
  try {
    const snapshot = vm.snapshot();
    await go(reference ? "project/atlas" : "agents");
    await page.getByLabel("Remote token", { exact: true }).fill(vm.token);
    await button("Save").click();
    if (!reference) {
      await page.locator('[data-catalog-tab="projects"]').click();
      await visible("Atlas").click();
    }
    await heading("Atlas").waitFor();
    await visible(vm.revision.slice(0, 7), false).waitFor();
    await button("Copy").first().click();
    assert((await page.evaluate(() => navigator.clipboard.readText())).startsWith(vm.revision.slice(0, 7)));
    await fit("project-metadata");
    let releaseMetadata;
    let heldMetadataRequest;
    if (!reference) {
      let requested;
      const arrived = new Promise(resolve => { requested = resolve; });
      const release = new Promise(resolve => { releaseMetadata = resolve; });
      await page.route(url => url.pathname.endsWith("/atlas/metadata"), async route => {
        heldMetadataRequest = route.request();
        requested();
        await release;
        // Navigation can cancel the held read before Playwright continues it.
        if (!heldMetadataRequest.failure()) await route.continue();
      }, { times: 1 });
      await page.reload();
      await heading("Atlas").waitFor();
      await arrived;
    }

    await more().focus();
    await more().press("Enter");
    await exists(visible("Edit project"));
    if (!reference) {
      await page.waitForFunction(() => document.activeElement === document.getElementById("project-workspace-link"));
      const actions = page.locator("#project-more .workspace-menu");
      assert.deepEqual(await actions.locator("a, button").evaluateAll(items => items.map(item => item.ariaLabel)),
        ["Browse workspace", "See diff", "Edit project", "New agent"]);
      assert.equal(await more().evaluate(control => getComputedStyle(control).borderWidth), "0px");
      assert.equal(await more().evaluate(control => control.offsetWidth), 44);
      assert.equal(await page.locator("#project-workspace-link-detail").textContent(), "Read-only files");
      assert.equal(await page.locator("#project-edit-link-detail").textContent(), await page.locator("#title").textContent());
      await page.locator("#project-edit-link").focus();
      await page.keyboard.press("Escape");
      check("project-more-escape-focus", await more().evaluate(control => control === document.activeElement && !control.parentElement.open));
      await more().press("Enter");
    }
    await visible("Edit project").click();
    await heading("Edit project").waitFor();
    const name = projectForm().getByLabel("Name", { exact: true });
    await name.fill("Cancelled edit");
    if (releaseMetadata) {
      releaseMetadata();
      const received = await heldMetadataRequest.response();
      if (received) assert(received.ok());
      else assert.match(heldMetadataRequest.failure()?.errorText || "", /abort|cancel/i);
      assert.equal(await name.inputValue(), "Cancelled edit");
      assert.equal(baseHash(), "#project/atlas/edit");
    }
    await (reference ? button("Cancel") : link("Cancel")).click();
    await heading("Atlas").waitFor();

    await menu("Edit project");
    await exists(name);
    assert.equal(await name.inputValue(), "Atlas");
    await name.fill("Atlas updated");
    const group = projectForm().getByLabel("Group", { exact: true });
    await group.fill("Field notes");
    const model = projectForm().getByLabel("Default model", { exact: true });
    const effort = projectForm().getByRole("combobox", { name: "Default effort", exact: true });
    const modelValue = "gpt-5.4";
    if (reference) await model.selectOption(modelValue);
    else await model.fill(modelValue);
    assert.equal(await projectForm().getByRole("combobox", { name: "Default harness", exact: true }).inputValue(), "codex");
    const effortValue = "high";
    await effort.selectOption(effortValue);
    await fit("project-edit");
    if (!reference) {
      const transient = route => route.fulfill({ status: 503, json: { error: "Temporary catalog failure" } });
      await page.route(url => url.pathname === "/projects/atlas", transient, { times: 1 });
      await button("Save project").click();
      await exists(visible("Temporary catalog failure"));
      assert.equal(await name.inputValue(), "Atlas updated");
      assert.equal(await group.inputValue(), "Field notes");
      await delay(5100);
      assert.equal(await name.inputValue(), "Atlas updated");
    }
    await button("Save project").click();
    await heading("Atlas updated").waitFor();
    await page.reload();
    await heading("Atlas updated").waitFor();
    const edited = (await vm.json("/projects/atlas")).project;
    assert.deepEqual([edited.name, edited.group, edited.agent, edited.model, edited.reasoning_effort],
      ["Atlas updated", "Field notes", "codex", modelValue, effortValue]);

    await menu("See diff");
    await exists(file("working.txt"));
    assert.equal(await file("staged change.txt").count(), 0);
    await visible(strings.work, false).waitFor();
    await fit("worktree");
    await scope("Staged").click();
    await exists(file("staged change.txt"));
    assert.equal(await file("working.txt").count(), 0);
    await visible(strings.stage, false).waitFor();
    await scope("All").click();
    await exists(file("untracked.txt"));
    await exists(file("staged change.txt"));
    await exists(file("working.txt"));
    await fit("all");
    await button("Collapse all").click();
    await visible(strings.work, false).waitFor({ state: "hidden" });
    await button("Open all").click();
    await visible(strings.work, false).waitFor();
    vm.write("working.txt", "refreshed worktree value\n");
    await button("Refresh").first().click();
    await exists(visible("refreshed worktree value", false));
    vm.write("working.txt", strings.work + "\n");
    assert.deepEqual(vm.snapshot(), snapshot);

    if (!reference) {
      await page.route(url => url.pathname.endsWith("/atlas/diff"), route =>
        route.fulfill({ status: 409, json: { error: "Temporary Git failure" } }), { times: 1 });
      await button("Refresh").click();
      await exists(visible("Diff unavailable. Temporary Git failure"));
      await button("Retry").click();
      await visible(strings.work, false).waitFor();
      await go("project/atlas/diff/staged");
      await exists(file("staged change.txt"));
      await go("project/atlas/diff?scope=unknown");
      await exists(file("working.txt"));
    }
    await go("project/empty/diff?scope=staged");
    await exists(visible("No changes", false));
    await go("project/nongit/diff");
    await exists(visible("Diff unavailable", false));
    await go("project/missing/diff");
    await exists(visible("Diff unavailable", false));
    await go("project/unknown/diff");
    await heading("Project not found").waitFor();

    let agentKey;
    if (reference) {
      const { agent } = await vm.json("/agents", 201, { method: "POST", data: {
        project_key: "atlas", name: "Diff fixture agent", prompt: "Fixture prompt", agent: "codex", start: false,
      } });
      agentKey = agent.key;
      await go("agent/" + encodeURIComponent(agentKey));
    } else {
      await go("project/atlas");
      await link("New agent").click();
      await page.waitForURL(url => url.hash === "#project/atlas/agent/new");
      await page.reload();
      const form = page.locator("#task-full-entry #task-form");
      await form.getByRole("button", { name: "Options" }).click();
      await form.locator("#task-advanced > summary").click();
      assert.equal(await form.locator('select[name="project_key"]').inputValue(), "atlas");
      assert.equal(await form.getByLabel("Custom model ID", { exact: true }).inputValue(), modelValue);
      assert.equal(await form.getByRole("combobox", { name: "Effort", exact: true }).inputValue(), effortValue);
      await form.getByLabel("Name (optional)").fill("Diff fixture agent");
      await form.getByLabel("Prompt").fill("Fixture prompt");
      const [response] = await Promise.all([
        page.waitForResponse(reply => reply.url() === vm.base + "/agents" && reply.request().method() === "POST"),
        form.getByRole("button", { name: "Create", exact: true }).click(),
      ]);
      assert(response.ok());
      const { agent } = await response.json();
      agentKey = agent.key;
      assert.deepEqual([agent.project_key, agent.model, agent.reasoning_effort], ["atlas", modelValue, effortValue]);
      const second = (await vm.json("/agents", 201, { method: "POST", data: { project_key: "atlas", prompt: "Override",
        model: "gpt-explicit", reasoning_effort: "", start: false } })).agent;
      assert.equal(second.model, "gpt-explicit");
      assert.equal(second.reasoning_effort, null);
      const saved = (await vm.json("/projects/atlas", 200, { method: "PATCH", data: { name: "Atlas updated" } })).project;
      const detail = (await vm.json("/projects/atlas")).project;
      const ledger = await vm.json("/ui/fragments/catalog?view=project&key=atlas");
      assert.equal(saved.agent_count, 2);
      assert.deepEqual([detail.agent_count, ledger.project.agent_count], [2, 2]);
      assert.deepEqual([detail.model, ledger.project.model], [modelValue, modelValue]);
      assert(ledger.html.includes("Diff fixture agent"));
      const status = (await vm.json(gitRoute + "status")).git;
      assert.equal(status.commit_hash, vm.revision);
    }
    const agentHash = "#agent/" + encodeURIComponent(agentKey);
    await waitForHash(agentHash);
    await heading("Diff fixture agent").waitFor();
    const conversation = page.getByRole("region", { name: "Conversation", exact: true });
    const summary = reference ? page.locator('[data-side-kind="summary"]') : page.locator("#task-summary");
    const summaryLink = link("Summary");
    const card = conversation.getByRole(reference ? "button" : "link", { name: "Open full summary", exact: true });
    const endpoint = "/agents/" + encodeURIComponent(agentKey);
    await vm.json(endpoint + "/start", 200, { method: "POST", data: {} });
    // Reload after the worker publishes its result to open a fresh Conversation pane.
    let completed;
    const deadline = Date.now() + 12000;
    do {
      completed = (await vm.json(endpoint)).agent;
      if (!completed.running && completed.summary === savedResult) break;
      await delay(80);
    } while (Date.now() < deadline);
    assert.equal(completed.summary, savedResult, "Fixture run must save its result. Status " + completed.status + " (" + completed.summary + ")");
    await page.reload();
    await exists(card);
    const runId = reference ? await card.getAttribute("data-open-agent-summary-id") : completed.current_run_id;
    assert(runId, "Fixture run must have a saved Summary ID");
    const summaryAlias = agentHash + "/summary";
    const savedHash = summaryAlias + "/" + encodeURIComponent(runId);
    if (!reference) assert.equal(await summaryLink.getAttribute("href"), savedHash);
    async function expectSavedSummary(hash) {
      await waitForHash(hash);
      if (reference) await exists(summary.getByText(/Parent finished its local task|Structured fixture output/).first());
      else {
        await exists(summary.getByRole("heading", { name: "Structured fixture output", exact: true }));
        assert.equal(await summary.locator("[data-selected-run]").getAttribute("data-selected-run"), runId);
      }
    }
    await menu("See diff", true);
    await exists(file("working.txt"));
    await scope("Staged").click();
    await exists(file("staged change.txt"));
    assert(new URLSearchParams(baseHash().split("?")[1]).has("back_to"));
    await fit("agent-diff");
    const stagedUrl = page.url();
    await page.reload();
    await exists(file("staged change.txt"));
    assert.equal(page.url(), stagedUrl);
    assert.equal(await file("working.txt").count(), 0);
    await exists(visible("Atlas updated changes"));
    if (phone) {
      await conversation.waitFor({ state: "hidden" });
      await button("Send prompt").waitFor({ state: "hidden" });
      await scope("Worktree").click();
      await exists(file("working.txt"));
      await scope("Staged").click();
      await exists(file("staged change.txt"));
    } else {
      await exists(conversation);
      await exists(button("Send prompt"));
      const [left, right] = await Promise.all([conversation.boundingBox(), diffView().boundingBox()]);
      assert(left && right && left.width > 0 && left.x + left.width <= right.x + 1,
        "Conversation must be visible to the left of the staged diff after reload");
      await heading("Diff fixture agent").waitFor();
    }
    await fit("agent-diff-reload");
    if (!reference && !phone) {
      const fragmentUrl = vm.base + "/ui/fragments/agents/" + agentHash.slice("#agent/".length);
      await page.evaluate(fragmentUrl => {
        const fetch = window.fetch.bind(window);
        let release;
        const held = new Promise(resolve => { release = resolve; });
        const conversation = { release, status: null };
        window.heldConversation = conversation;
        window.fetch = async (url, options) => {
          if (new URL(url, location.href).href !== fragmentUrl) return fetch(url, options);

          window.fetch = fetch;
          // Read the full HTTP response first, then delay delivery to the application.
          const response = await fetch(url, { ...options, signal: AbortSignal.timeout(10000) });
          const saved = new Response(await response.text(), { status: response.status, headers: response.headers });
          conversation.status = response.status;
          await held;
          return saved;
        };
      }, fragmentUrl);
      try {
        await scope("Worktree").click();
        await page.waitForFunction(() => window.heldConversation.status !== null);
        assert.equal(await page.evaluate(() => window.heldConversation.status), 200);
        await summaryLink.click();
        await expectSavedSummary(savedHash);
        await page.evaluate(async () => {
          window.heldConversation.release();
          await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
        });
        check("late-conversation-keeps-summary", await summary.isVisible());
        assert.equal(await summary.getAttribute("data-summary-id"), runId);
        assert.equal(baseHash(), savedHash);
      } finally {
        await page.evaluate(() => {
          window.heldConversation.release();
          delete window.heldConversation;
        });
      }
      await page.goBack();
      await exists(file("working.txt"));
      await scope("Staged").click();
      await exists(file("staged change.txt"));
    }
    const back = page.getByRole("link", { name: "Back", exact: true }).or(button("Back"));
    await (reference ? button("Close detail view").or(button("Back")) : back.first()).click();
    await waitForHash(agentHash);
    await exists(conversation);
    if (reference) {
      await card.click();
      await expectSavedSummary(savedHash);
      check("saved-summary-after-diff-back", baseHash(), savedHash);
    } else {
      if (!phone) {
        // The earlier Summary is still open on desktop. Its toggle closes it on the Conversation URL.
        await expectSavedSummary(agentHash);
        const historyLength = await page.evaluate(() => history.length);
        await summaryLink.click();
        await summary.waitFor({ state: "hidden" });
        check("summary-close-keeps-conversation-hash", baseHash(), agentHash);
        check("summary-close-keeps-history-length", await page.evaluate(() => history.length), historyLength);
      }
      assert.equal(await summaryLink.getAttribute("href"), savedHash);
      await summaryLink.click();
      await expectSavedSummary(savedHash);
      check("saved-summary-after-diff-back", baseHash(), savedHash);
      await page.goBack();
      await waitForHash(agentHash);
      await exists(conversation);
      await page.goForward();
      await expectSavedSummary(savedHash);
      check("saved-summary-after-browser-forward", await summary.getAttribute("data-summary-id"), runId);
      await link("Conversation").click();
      await waitForHash(agentHash);
      await exists(conversation);
      await page.locator("#task-conversation-actions > summary").click();
      await page.getByRole("menuitem", { name: "Open project" }).click();
      await heading("Atlas updated").waitFor();
      await page.locator("#project-agents").getByRole("link", { name: /Diff fixture agent/ }).waitFor();
      await visible(vm.revision, false).waitFor();
      await back.first().click();
      await waitForHash(agentHash);
      check("project-overview-back", baseHash(), agentHash);
      await go("project/atlas/diff?return_to=" + encodeURIComponent(agentHash.slice(1)));
      await exists(file("working.txt"));
      await back.first().click();
      await waitForHash(agentHash);
      check("legacy-diff-back", baseHash(), agentHash);
      await go(summaryAlias.slice(1));
      await expectSavedSummary(summaryAlias);
      check("legacy-summary-selected-run", await summary.getAttribute("data-summary-id"), runId);
      await go("agent/missing-fixture-agent");
      await exists(visible("Agent not found."));
      check("missing-agent-header-actions", await more(true).isVisible(), false);
      check("missing-agent-copy-session-id", await button("Copy Session ID").isVisible(), false);
      check("missing-agent-composer", await button("Send prompt").isVisible(), false);
      await back.first().click();
      await waitForHash("#agents");
      check("missing-agent-back", baseHash(), "#agents");
      const receipts = JSON.parse(readCatalog(vm.catalog)).project_creation_receipts;
      assert.deepEqual(receipts, { retained: { key: "atlas", fingerprint: "fixture" } });
    }
    await vm.stop();
    await vm.start();
    const afterRestart = (await vm.json("/projects/atlas")).project;
    assert.equal(afterRestart.name, "Atlas updated");
    await page.goto(vm.base + "/ui?after-restart=1#project/atlas/edit");
    await name.waitFor({ state: "visible", timeout: 22000 });
    assert.equal(await name.inputValue(), "Atlas updated");
    assert.equal(await group.inputValue(), "Field notes");
    assert.deepEqual(vm.snapshot(), snapshot);
    console.log(width + "×" + height + " passed project edit, scopes, refresh, staged diff Back, saved Summary and restart");
  } catch (error) {
    const screen = await page.locator("body").ariaSnapshot();
    console.error(baseHash(), screen.replaceAll(vm.token, "[redacted]").slice(0, 3800));
    throw error;
  } finally {
    await context.close();
  }
}

async function main() {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  });
  console.log(target + " Chrome " + browser.version());
  try {
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      const vm = await fixture();
      try {
        await vm.start();
        if (edgeCases) await checkGitEdges(browser, vm, width, height);
        else if (conversationMenu) await checkConversationMenu(browser, vm, width, height);
        else {
          if (width === 1440) await checkHttp(vm);
          await checkBrowser(browser, vm, width, height);
        }
      } catch (error) {
        console.error(vm.diagnostics());
        throw error;
      } finally {
        await vm.stop();
        fs.rmSync(vm.root, { recursive: true, force: true });
      }
    }
    const evidence = process.env.PROJECT_CHANGES_EVIDENCE;
    if (evidence) {
      fs.writeFileSync(path.join(evidence, target.slice(2) + "-plan.json"), JSON.stringify(plan, null, 2) + "\n");
      fs.writeFileSync(path.join(evidence, target.slice(2) + "-results.json"), JSON.stringify(observations, null, 2) + "\n");
    }
  } finally {
    await browser.close();
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
