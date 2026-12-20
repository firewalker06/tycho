const { writeCatalog } = require("../support/local_state.cjs");
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, executable] = process.argv.slice(2);
assert(["--ruby", "--binary", "--reference"].includes(target) && executable,
  "Usage: project_onboarding.cjs --ruby RUBY | --binary BINARY | --reference EXPORTED_SOURCE");
const source = path.resolve(executable);
const reference = target === "--reference";
const capture = process.env.PROJECT_CAPTURE_DIR;

async function fixture() {
  const listening = net.createServer().listen(0, "127.0.0.1");
  await once(listening, "listening");
  const { port } = listening.address();
  await new Promise(resolve => listening.close(resolve));
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "next-project-check-")));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const temp = path.join(root, "tmp");
  [home, state, temp].forEach(dir => fs.mkdirSync(dir, { mode: 0o700 }));
  const config = path.join(root, "hq.yml");
  fs.writeFileSync(config, "projects: []\n", { mode: 0o600 });
  writeCatalog(path.join(state, "catalog.json"), '{"projects":[]}\n', { mode: 0o600 });
  const base = "http://127.0.0.1:" + port;
  let child, stopped, failure, diagnostics;

  async function stop() {
    if (!child) return;
    child.kill();
    await stopped;
    child = null;
  }

  async function start() {
    failure = null;
    diagnostics = "";
    const env = { PATH: process.env.PATH, HOME: home, TMPDIR: temp };
    if (reference) {
      child = spawn("bundle", ["exec", "ruby", "test/browser/project_creation_server.rb",
        "serve", "--host", "127.0.0.1", "--port", String(port)], {
        cwd: source, env: { ...env, GEM_PATH: process.env.GEM_PATH, TYCHO_PROJECT_TEST_HOME: home,
          TYCHO_HOME: path.join(home, ".tycho"), TYCHO_CONFIG_PATH: config, TYCHO_LOGS_ROOT: path.join(root, "logs"),
          TYCHO_SCHEDULES_PATH: path.join(root, "schedules.yml"), TYCHO_REMOTE_TOKEN: "", TYCHO_GITHUB_TOKEN: "" },
      });
    } else {
      const args = target === "--ruby" ? [path.resolve(__dirname, "../../app/server.rb")] : [];
      child = spawn(source, args, { cwd: root, env: { ...env, TNEXT_STATE_DIR: state, TNEXT_PORT: String(port) } });
    }
    child.on("error", error => { failure = error; });
    for (const stream of [child.stdout, child.stderr]) stream.on("data", data => { diagnostics = (diagnostics + data).slice(-4000); });
    stopped = once(child, "close").catch(() => {});
    const deadline = Date.now() + 15000;
    for (;;) {
      if (failure) throw failure;
      if (child.exitCode !== null || child.signalCode || Date.now() >= deadline) throw Error("Fixture did not start\n" + diagnostics);
      const result = await fetch(base + "/projects", { signal: AbortSignal.timeout(1000) }).catch(() => null);
      if (result?.ok) break;
      await delay(100);
    }
  }

  async function request(route, body) {
    const options = body ? { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body) } : {};
    const result = await fetch(base + route, { ...options, signal: AbortSignal.timeout(5000) });
    return { status: result.status, data: await result.json() };
  }
  return { base, home, root, state, start, stop, request };
}

async function checkedContext(browser, vm, width, height) {
  const context = await browser.newContext({
    viewport: { width, height }, deviceScaleFactor: 1, colorScheme: "dark", serviceWorkers: "block",
  });
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.base
    ? route.continue() : route.abort());
  await context.addInitScript(() => sessionStorage.setItem("hq.remote.agentSort", "project_asc"));
  return context;
}

function compareIdentity(project, expected) {
  assert.deepEqual(Object.fromEntries(Object.keys(expected).map(key => [key, project[key]])), expected);
}

async function checkApi(vm) {
  const starter = path.join(vm.home, "tycho-projects");
  assert.deepEqual(await vm.request("/setup/project-creation"), {
    status: 200, data: { project_creation: { home: vm.home, starter_directory: starter } },
  });
  assert.deepEqual(await vm.request("/projects"), { status: 200, data: { projects: [] } });

  const outside = path.join(vm.root, "outside");
  const file = path.join(vm.home, "keep.txt");
  fs.mkdirSync(outside);
  fs.symlinkSync(outside, path.join(vm.home, "escape"));
  const shared = path.join(vm.home, "shared");
  fs.mkdirSync(shared);
  fs.chmodSync(shared, 0o777);
  fs.writeFileSync(file, "preserve");
  const invalid = ["~/../outside/bad", path.join(outside, "bad"), "~/escape/bad", "relative", "~/absent/bad", "~/shared/bad", file];
  for (const folder of invalid) {
    const result = await vm.request("/projects", { name: "Rejected", key: "reject", path: folder });
    assert.equal(result.status, 400, folder);
    assert.equal(result.data.details.creation_rejected, true);
  }
  assert.deepEqual(await vm.request("/projects"), { status: 200, data: { projects: [] } });
  assert.deepEqual(fs.readdirSync(outside), []);
  assert.deepEqual(fs.readdirSync(shared), []);
  assert.equal(fs.readFileSync(file, "utf8"), "preserve");
  assert.equal(fs.existsSync(starter), false);
  assert.equal(fs.existsSync(path.join(vm.home, "absent")), false);
}

async function checkFolderRegistration(vm) {
  const starter = path.join(vm.home, "tycho-projects");
  const existing = path.join(vm.home, "existing");
  fs.mkdirSync(existing);
  fs.writeFileSync(path.join(existing, "keep.txt"), "keep this content");
  fs.symlinkSync(existing, path.join(vm.home, "alias"));
  const id = randomUUID();
  const payload = { key: "linked_folder", name: "Linked", group: "Research", path: "~/alias", creation_request_id: id };
  const created = await vm.request("/projects", payload);
  assert.equal(created.status, 201);
  compareIdentity(created.data.project, {
    key: "linked_folder", name: "Linked", group: "Research", path: existing, creation_request_id: id,
  });
  const replay = await vm.request("/projects", payload);
  assert.equal(replay.status, 201);
  assert.equal(replay.data.project.path, existing);
  const changed = await vm.request("/projects", { ...payload, path: existing });
  assert.equal(changed.status, 409);
  assert.equal(changed.data.details.creation_rejected, true);
  assert.equal((await vm.request("/projects", { key: payload.key, name: "Duplicate" })).status, 409);
  assert.deepEqual(fs.readdirSync(existing), ["keep.txt"]);
  assert.equal(fs.readFileSync(path.join(existing, "keep.txt"), "utf8"), "keep this content");
  assert.equal(fs.existsSync(path.join(starter, payload.key)), false);
  const explicit = path.join(vm.home, "explicit-new");
  assert.equal((await vm.request("/projects", { key: "explicit", name: "Explicit", path: explicit })).status, 201);
  assert.equal(fs.statSync(explicit).isDirectory(), true);
  assert.equal((await vm.request("/projects")).data.projects.filter(p => p.key === payload.key).length, 1);
}

async function checkBrowser(browser, vm, width, height) {
  const context = await checkedContext(browser, vm, width, height);
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const issues = [];
  page.on("pageerror", error => issues.push(error.message));
  page.on("requestfailed", request => issues.push(request.url() + " " + request.failure()?.errorText));
  const post = request => request.method() === "POST" && new URL(request.url()).pathname === "/projects";
  const posts = [];
  page.on("request", request => { if (post(request)) posts.push(request.postDataJSON()); });
  const form = page.locator("#new-project-form");
  const name = form.getByLabel("Project Name");
  const key = form.getByLabel("Project Key");
  const group = form.getByLabel("Group", { exact: true });
  const submit = form.getByRole("button", { name: "Create project" });
  const dialog = page.getByRole("dialog", { name: "Project created" });
  const okay = dialog.getByRole("button", { name: "Okay" });
  const expected = { key: "cafe-workbench", name: "Café Workbench", group: null,
    path: path.join(vm.home, "tycho-projects", "cafe-workbench") };
  const snap = async label => {
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    if (capture) await page.screenshot({ path: path.join(capture, `${width}-${label}.png`) });
  };
  try {
    await page.goto(vm.base + "/ui");
    await page.getByRole("heading", { name: "Coding agent orchestrations using your own harness" }).last().waitFor();
    await page.getByText("New project", { exact: true }).filter({ visible: true }).click();
    await page.waitForURL(url => url.hash === "#projects/new");
    await name.waitFor();
    assert.deepEqual(await form.locator("input").evaluateAll(inputs => inputs.map(el => el.name)), ["name", "key", "group"]);
    assert.equal(await form.locator("input:visible").count(), 1);
    assert.equal(await name.getAttribute("required"), "");
    await snap("form");
    await form.getByText("Options", { exact: true }).click();
    await name.fill(expected.name);
    assert.equal(await key.inputValue(), expected.key);
    assert.equal(await group.inputValue(), "");
    await key.fill("manual_key");
    await name.fill("   ");
    await page.reload();
    await name.waitFor();
    if (!(await key.isVisible())) await form.getByText("Options", { exact: true }).click();
    assert.equal(await key.inputValue(), "manual_key");
    assert.equal(await name.inputValue(), "   ");
    await key.focus();
    await key.evaluate(field => field.setSelectionRange(2, 5));
    const rejected = page.waitForResponse(r => post(r.request()) && r.status() === 400);
    await key.press("Enter");
    await rejected;
    await page.getByRole("alert").filter({ hasText: "Enter a project name" }).waitFor();
    assert.deepEqual(await key.evaluate(el => [el === document.activeElement, el.selectionStart, el.selectionEnd]), [true, 2, 5]);
    assert.equal((await vm.request("/projects")).data.projects.length, 0);
    await name.fill(expected.name);
    await form.getByRole("button", { name: "Use name" }).click();
    assert.equal(await key.inputValue(), expected.key);

    // Let the real server commit the POST, then replace only its browser reply.
    await page.route("**/projects", async route => {
      if (!post(route.request())) return route.fallback();
      const result = await route.fetch();
      assert.equal(result.status(), 201);
      await route.fulfill({ response: result, contentType: "application/json", body: "{}" });
    });
    await submit.click();
    await page.getByRole("alert").filter({ hasText: /retry safely/i }).waitFor();
    assert.equal(fs.statSync(expected.path).isDirectory(), true);
    assert.equal(await name.isDisabled(), true);
    await page.unroute("**/projects");
    await page.reload();
    await page.getByRole("alert").filter({ hasText: /retry safely/i }).waitFor();
    assert.equal(posts.length, 2);
    await submit.click();
    await dialog.waitFor();
    assert.equal(posts.length, 3);
    assert.deepEqual(posts[1], posts[2]);
    assert.equal(Object.hasOwn(posts[2], "path"), false);
    const catalog = (await vm.request("/projects")).data.projects;
    assert.equal(catalog.length, 1);
    compareIdentity(catalog[0], expected);
    await snap("confirmation");
    await page.reload();
    await dialog.waitFor();
    assert.equal(posts.length, 3);
    assert.equal(await okay.evaluate(el => el === document.activeElement), true);
    for (const button of ["Tab", "Shift+Tab", "Escape"]) {
      await okay.press(button);
      assert.equal(await okay.evaluate(el => el === document.activeElement), true);
      assert.equal(await dialog.isVisible(), true);
    }
    await okay.click();
    await page.waitForURL(url => url.hash === "#project/" + expected.key);
    await page.getByRole("heading", { name: expected.name, exact: true }).first().waitFor();
    await snap("project");
    await vm.stop();
    await vm.start();
    const fresh = await checkedContext(browser, vm, width, height);
    try {
      const reopened = await fresh.newPage();
      await reopened.goto(vm.base + "/ui#project/" + expected.key);
      await reopened.getByRole("heading", { name: expected.name, exact: true }).first().waitFor();
      const reopenedData = await vm.request("/projects/" + expected.key);
      assert.equal(reopenedData.status, 200);
      compareIdentity(reopenedData.data.project, expected);
      const retryAfterRestart = await vm.request("/projects", posts[2]);
      assert.equal(retryAfterRestart.status, 201);
      compareIdentity(retryAfterRestart.data.project, { ...expected, creation_request_id: posts[2].creation_request_id });
      await reopened.goto(vm.base + "/ui#agents");
      await reopened.locator('a[href="#project/' + expected.key + '"]').filter({ hasText: expected.name, visible: true }).click();
      await reopened.waitForURL(url => url.hash === "#project/" + expected.key);
      await reopened.getByRole("heading", { name: expected.name, exact: true }).first().waitFor();
      await reopened.goto(vm.base + "/ui#agents");
      const create = reopened.getByRole("button", { name: "Create", exact: true });
      await create.press("Enter");
      const menu = reopened.getByRole("menu", { name: "Create" });
      const first = menu.getByRole("menuitem", { name: "New agent" });
      const last = menu.getByRole("menuitem", { name: "New project" });
      await last.waitFor();
      await menu.evaluate(async el => Promise.allSettled(el.getAnimations().map(animation => animation.finished)));
      const bounds = await menu.boundingBox();
      const clearance = Math.min(bounds.x, width - bounds.x - bounds.width);
      console.log(`${width}x${height}: settled Create menu horizontal clearance ${clearance.toFixed(2)} CSS px`);
      if (!reference) assert(clearance >= -1);
      await first.press("End");
      assert.equal(await last.evaluate(el => el === document.activeElement), true);
      await last.press("Home");
      assert.equal(await first.evaluate(el => el === document.activeElement), true);
      await first.press("Escape");
      await reopened.waitForFunction(el => el === document.activeElement, await create.elementHandle());
      await create.press("Enter");
      await last.press("Enter");
      await reopened.locator("#new-project-form").waitFor();
    } finally {
      await fresh.close();
    }
  } catch (error) {
    console.error(`${width}x${height}: ${new URL(page.url()).hash} ${await page.locator("h1:visible, #boot-message:visible").allTextContents()}`);
    console.error(issues.slice(-8));
    throw error;
  } finally {
    await context.close();
  }
}

async function main() {
  if (capture) fs.mkdirSync(capture, { recursive: true });
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH ||
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  try {
    console.log("Chrome " + browser.version());
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      const vm = await fixture();
      try {
        await vm.start();
        await checkApi(vm);
        await checkBrowser(browser, vm, width, height);
        await checkFolderRegistration(vm);
        console.log(`${width}x${height}: empty catalog, server validation, one write after retry, restart, menu, existing-folder registration, and path rules passed`);
      } finally {
        await vm.stop();
        fs.rmSync(vm.root, { recursive: true, force: true });
      }
    }
  } finally {
    await browser.close();
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
