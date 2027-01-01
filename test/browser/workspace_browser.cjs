"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { createHash, randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const [target, input] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && input,
  "Usage: node workspace_browser.cjs --reference SOURCE | --ruby APP_SERVER | --binary EXECUTABLE");
const original = target === "--reference";
const product = path.resolve(input);
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const gems = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
const api = "/projects/atlas/workspace";
const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR42mMAAQAABQABoIJXOQAAAABJRU5ErkJggg==", "base64");

const gif = Buffer.from("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7", "base64");
const textSample = "\ufeffPortable text · lines stay exact\r\nSecond line\r\n";

async function fixture() {
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const { port } = listener.address();
  await new Promise(resolve => listener.close(resolve));
  const base = "http://127.0.0.1:" + port;
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tycho-workspace-test-")));
  const home = path.join(root, "home");
  const state = path.join(root, "state");
  const workspace = path.join(home, "atlas");
  const token = randomUUID();
  for (const dir of [home, state, workspace, "chapter", "chapter/empty", "pages", ".git", "build"]) {
    fs.mkdirSync(path.isAbsolute(dir) ? dir : path.join(workspace, dir), { mode: 0o700 });
  }
  const write = (file, content) => fs.writeFileSync(path.join(workspace, file), content, { mode: 0o600 });
  write("chapter/story.txt", "A first draft\n");
  write("chapter/delete-later.txt", "Another disposable sample\n");
  write("guide.md", "# Field Guide\n\nRead **this note** first.\n");
  write("plain.bin", Buffer.from([0, 8, 225, 0]));
  write("large.txt", "x".repeat(256 * 1024 + 1));
  write("map.png", png);
  write("sample.gif", gif);
  write("portable.txt", textSample);
  write("diagram.svg", '<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"><rect width="2" height="2"/></svg>');
  write("closed.txt", "file mode denies reads\n");
  fs.chmodSync(path.join(workspace, "closed.txt"), 0o000);
  write(".env", "ordinary hidden fixture\n");
  write(".env.example", "ordinary visible fixture\n");
  write(".editorconfig", "root = true\n");
  write(".git/keep.txt", "keep repository metadata\n");
  write("build/keep.txt", "keep generated fixture\n");
  write("keep.txt", "keep this unrelated file\n");
  write("raced.txt", "before either writer\n");
  write("first line%.txt", "\nspaced name\r\n");
  for (let i = 0; i < 103; i++) write("pages/page-" + String(i).padStart(3, "0") + ".txt", "Number " + i + "\n");
  const outside = path.join(root, "outside.txt");
  fs.writeFileSync(outside, "keep outside the workspace\n");
  fs.symlinkSync(outside, path.join(workspace, "outside-link.txt"));
  fs.symlinkSync(".env", path.join(workspace, "hidden-link.txt"));
  fs.symlinkSync("keep.txt", path.join(workspace, "inside-link.txt"));
  fs.symlinkSync("chapter", path.join(workspace, "a-linked-chapter"));
  const projects = [{ key: "atlas", name: "Atlas", path: workspace }];
  const config = path.join(root, "hq.yml");
  const schedules = path.join(root, "schedules.yml");
  fs.writeFileSync(config, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(schedules, "schedules: []\n", { mode: 0o600 });
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  const env = { HOME: home, TMPDIR: root, PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter) };
  if (original) Object.assign(env, {
    GEM_PATH: gems, TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_CONFIG_PATH: config,
    TYCHO_SCHEDULES_PATH: schedules, TYCHO_LOGS_ROOT: path.join(state, "logs"), TYCHO_REMOTE_TOKEN: token,
    TYCHO_CODEX_BIN: "/usr/bin/false", TYCHO_GH_BIN: "/usr/bin/false",
  });
  else Object.assign(env, { TYCHO_STATE_DIR: state, TYCHO_PORT: String(port) });

  let child, stopped, diagnostics;
  async function request(route, { method = "GET", data, authenticated = true } = {}) {
    const headers = authenticated ? { Authorization: "Bearer " + token } : {};
    if (data !== undefined) headers["Content-Type"] = "application/json";
    return fetch(base + route, { headers, method, body: JSON.stringify(data), signal: AbortSignal.timeout(5000) })
      .catch(error => { throw Error(method + " " + route + " did not return headers", { cause: error }); });
  }
  async function json(route, expected = 200, options) {
    const response = await request(route, options);
    const body = await response.json().catch(error => { throw Error("Invalid JSON response for " + route, { cause: error }); });
    assert.equal(response.status, expected, route + " " + JSON.stringify(body));
    return body;
  }
  async function start() {
    const command = original
      ? [ruby, path.join(product, "test/browser/project_creation_server.rb"), "serve", "--host", "127.0.0.1", "--port", String(port)]
      : target === "--ruby" ? [ruby, product] : [product];
    diagnostics = "";
    child = spawn(command[0], command.slice(1), { cwd: original ? product : root, env });
    for (const stream of [child.stdout, child.stderr]) stream.on("data", chunk => {
      diagnostics = (diagnostics + chunk.toString()).slice(-6000);
    });
    const deadline = Date.now() + 12000;
    stopped = once(child, "close").catch(() => {});
    let spawnError;
    child.once("error", error => { spawnError = error; });
    for (;;) {
      if (spawnError) throw spawnError;
      assert(child.exitCode === null && !child.signalCode && Date.now() <= deadline,
        "Fixture host did not start\n" + diagnostics);
      const response = await request("/projects").catch(() => null);
      if (response?.ok) {
        const catalog = await response.json();
        assert.deepEqual(catalog.projects.map(project => project.path), [workspace]);
        return;
      }
      await delay(75);
    }
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 4000);
    try { await stopped; } finally { clearTimeout(timer); child = null; }
  }
  return { base, root, start, stop, request, json, write, token, workspace, outside, diagnostics: () => diagnostics };
}

function route(action, params = {}) {
  const query = new URLSearchParams(params);
  return api + (action ? "/" + action : "") + (query.size ? "?" + query : "");
}

async function checkApi(vm) {
  const index = (await vm.json(api)).workspace;
  const names = index.entries.map(entry => entry.name);
  for (const name of [".editorconfig", ".env.example", "chapter", "inside-link.txt", "a-linked-chapter"]) assert(names.includes(name), name);
  for (const name of [".env", ".git", "build", "hidden-link.txt", "outside-link.txt"]) assert(!names.includes(name), name);
  const pages = (await vm.json(route("", { path: "pages" }))).workspace;
  assert.equal(pages.total, 103);
  assert.equal(pages.entries.length, 100);
  assert.equal(pages.next_offset, 100);
  const last = (await vm.json(route("", { path: "pages", offset: pages.next_offset }))).workspace;
  assert.deepEqual(last.entries.map(entry => entry.name), ["page-100.txt", "page-101.txt", "page-102.txt"]);
  assert.equal(last.next_offset, null);
  assert.equal((await vm.json(route("", { path: "chapter/empty" }))).workspace.total, 0);
  const query = (await vm.json(route("search", { query: "strytxt" }))).workspace;
  assert(query.entries.some(entry => entry.path === "chapter/story.txt"), "fuzzy path match");
  assert.equal((await vm.json(route("search", { query: "page-" }))).workspace.next_offset, 100);
  assert.equal((await vm.json(route("search", { query: "zzz-does-not-exist" }))).workspace.total, 0);
  assert.equal((await vm.json(route("preview", { path: "first line%.txt" }))).preview.content, "\nspaced name\r\n");
  assert.equal((await vm.json(route("preview", { path: "inside-link.txt" }))).preview.content, "keep this unrelated file\n");
  assert.equal((await vm.json(route("preview", { path: "guide.md" }))).preview.format, "markdown");
  assert.equal((await vm.json(route("preview", { path: "plain.bin" }), 415)).details.code, "binary");
  assert.equal((await vm.json(route("preview", { path: "large.txt" }), 413)).details.code, "too_large");
  assert.equal((await vm.json(route("preview", { path: "closed.txt" }), 403)).details.code, "permission_denied");
  const imageRoute = route("image", { path: "map.png" });
  assert.equal((await vm.request(imageRoute, { authenticated: false })).status, 401);
  const response = await vm.request(imageRoute);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("content-type"), "image/png");
  assert.equal(response.headers.get("x-content-type-options"), "nosniff");
  const imageBytes = await response.arrayBuffer().catch(error => { throw Error("Invalid image response", { cause: error }); });
  assert.deepEqual(Buffer.from(imageBytes), png);
  const gifResponse = await vm.request(route("image", { path: "sample.gif" }));
  assert.equal(gifResponse.status, 200);
  assert.equal(gifResponse.headers.get("content-type"), "image/gif");
  assert.deepEqual(Buffer.from(await gifResponse.arrayBuffer()), gif);
  assert.equal((await vm.json(route("preview", { path: "portable.txt" }))).preview.content, textSample);
  const svg = await vm.request(route("image", { path: "diagram.svg" }));
  assert.equal(svg.status, 200);
  assert.equal(svg.headers.get("content-type"), "image/svg+xml");
  if (!original) assert(svg.headers.get("content-security-policy")?.includes("sandbox"));
  assert((await svg.text()).includes("<rect"));
  for (const file of ["../outside.txt", "/outside.txt", "chapter\\..\\keep.txt", "outside-link.txt"]) {
    await vm.json(route("preview", { path: file }), 400);
  }
  await vm.json(route("image", { path: "../map.png" }), 400);
  await vm.json(route("preview", { path: ".git/keep.txt" }), 404);
  await vm.json(route("preview", { path: "hidden-link.txt" }), 404);
  await vm.json(route("", { path: "missing" }), 404);
  await vm.json(route("", { offset: "-1" }), 400);
  if (!original) {
    assert.equal((await vm.request(route("view", { file: "x\x00.txt" }))).status, 200);
    assert.equal((await vm.request(route("view", { path: "x".repeat(4097) }))).status, 400);
    await vm.json(api + "/preview?path=%ff", 400);
  }
  const linked = (await vm.json(route("preview", { path: "a-linked-chapter/story.txt" }))).preview;
  await vm.json(route("file"), 409, { method: "PUT", data: { path: linked.path, version: linked.version, content: "changed" } });
  const raced = (await vm.json(route("preview", { path: "raced.txt" }))).preview;
  const unauthenticated = await vm.request(route("file"), {
    method: "DELETE", data: { path: raced.path, version: raced.version }, authenticated: false,
  });
  assert.equal(unauthenticated.status, 401);
  const writers = await Promise.all(["first", "second"].map(content => vm.request(route("file"),
    { method: "PUT", data: { path: raced.path, version: raced.version, content } })));
  const statuses = writers.map(result => result.status).sort();
  if (original) {
    assert.equal(statuses[0], 200);
    assert([200, 409].includes(statuses[1]));
  } else {
    assert.deepEqual(statuses, [200, 409]);
  }
  for (const writer of writers) await writer.json();
  const out = await vm.json(route("file"), 409, { method: "DELETE", data: { path: raced.path, version: raced.version } });
  assert.equal(out.details.code, "stale");
  assert.equal(fs.statSync(path.join(vm.workspace, raced.path)).mode & 0o777, 0o600);
  console.log("HTTP passed: scoped listing, visibility, links, empty and paged folders, fuzzy search, preview, image auth, stale mutations; concurrent PUT " + statuses.join("/"));
}

function traceWorkspaceDelete(page, name) {
  return page.evaluateHandle(name => {
    const label = value => `[aria-label="${CSS.escape(value)}"]`;
    const row = label(name);
    const sibling = label("Open directory empty");
    const hasPreview = ".workspace-browser-grid.has-preview, .workspace-grid.has-preview";
    const action = "[data-delete-workspace-file], [data-workspace-delete]";
    const states = [];
    const start = performance.now();
    let previous;

    function record(event) {
      const params = new URLSearchParams(location.hash.split("?")[1]);
      const state = {
        list: params.get("path") === "chapter" && !params.has("file"),
        row: Boolean(document.querySelector(row)?.checkVisibility()),
        preview: Boolean(document.querySelector(hasPreview)),
        sibling: Boolean(document.querySelector(sibling)?.checkVisibility())
      };
      const key = JSON.stringify(state);
      if (event !== "dom" || key !== previous) states.push({ event, ms: Math.round(performance.now() - start), ...state });
      previous = key;
      return state;
    }

    function afterClick(event) {
      if (event.target.closest(action)) record("click");
    }
    const observer = new MutationObserver(() => record("dom"));
    observer.observe(document.body, { subtree: true, childList: true, attributes: true });
    window.addEventListener("click", afterClick);
    record("before-click");
    return {
      record,
      states,
      stop() {
        observer.disconnect();
        window.removeEventListener("click", afterClick);
      }
    };
  }, name);
}

async function checkBrowser(browser, vm, width, height) {
  const mobile = width < 900;
  const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1, colorScheme: "dark",
    reducedMotion: "reduce", isMobile: mobile, hasTouch: mobile, serviceWorkers: "block" });
  // Register the one-shot mutation routes on this context too. In Playwright
  // 1.56.1, expiring a page route can release requests still held by this guard.
  await context.route("**/*", (route, request) => new URL(request.url()).origin === vm.base
    ? route.continue() : route.abort());
  const page = await context.newPage();
  page.setDefaultTimeout(10000);
  const button = name => page.getByRole("button", { name, exact: true });
  const entry = (name, includeHidden = false) => page.getByRole(original ? "button" : "link", { name, exact: true, includeHidden });
  const visible = text => page.getByText(text, { exact: true }).filter({ visible: true });
  const overflowSamples = [];
  const fileEndpoint = vm.base + api + "/file";
  let deletes = 0;
  let puts = 0;
  page.on("request", request => {
    if (request.url() !== fileEndpoint) return;
    if (request.method() === "DELETE") deletes++;
    if (request.method() === "PUT") puts++;
  });

  async function fits() {
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    overflowSamples.push(overflow);
    assert(overflow <= 1, `viewport overflow ${overflow}px`);
  }

  try {
    await page.goto(vm.base + "/ui#project/atlas");
    const auth = page.getByLabel("Remote token", { exact: true });
    await auth.fill(vm.token);
    await button("Save").click();
    await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
    await (original ? button("Project actions") : page.locator("summary[aria-label='Project actions']")).click();
    await visible("Browse workspace").click();
    await page.getByRole("heading", { name: "Workspace files", exact: true }).waitFor();
    await fits();

    await entry("Open directory pages").click();
    await entry("Preview file page-099.txt").waitFor();
    assert(!(await entry("Preview file page-102.txt").isVisible()));
    await button("Load more").click();
    await entry("Preview file page-102.txt").waitFor();
    if (!original) assert.equal(await page.locator(".workspace-entry-list li").count(), 103);
    await entry("Root").click();
    await entry("Open directory chapter").click();
    await entry("Open directory empty").click();
    await visible("Empty directory").waitFor();
    await entry("chapter").click();
    await entry("Preview file story.txt").waitFor();

    const search = page.getByRole("searchbox", { name: "Search workspace files", exact: true });
    if (!original) {
      const pattern = "**/workspace/view?*";
      const requests = [];
      const started = page.waitForRequest(request => new URL(request.url()).searchParams.get("query") === "story");
      let release;
      const held = new Promise(resolve => { release = resolve; });
      const intercept = async route => {
        const query = new URL(route.request().url()).searchParams.get("query");
        if (!query) return route.continue();
        requests.push(query);
        if (query === "story") {
          const reply = await route.fetch();
          await held;
          return route.fulfill({ response: reply });
        }
        return route.abort();
      };
      await page.route(pattern, intercept);
      await search.evaluate(input => {
        for (const value of ["s", "story"]) {
          input.value = value;
          input.dispatchEvent(new Event("input", { bubbles: true }));
        }
      });
      assert(await entry("Preview file chapter/story.txt").isVisible(), "Local match before the request");
      await page.waitForFunction(() => document.querySelector(".workspace-search-status").textContent === "Searching…");
      await started;
      await search.fill("strytxt");
      await page.getByText(/Incomplete results/).waitFor();
      assert(await entry("Preview file chapter/story.txt").isVisible());
      assert.deepEqual(requests, ["story", "strytxt"]);
      await search.fill("");
      assert(await entry("Preview file story.txt").isVisible());
      const stale = page.waitForResponse(response => new URL(response.url()).searchParams.get("query") === "story");
      release();
      await stale;
      await page.unroute(pattern, intercept);
    }
    await search.fill("page-");
    await visible("103 matches").waitFor();
    await button("Load more").click();
    await entry("Preview file pages/page-102.txt").waitFor();
    await search.fill("zzz-does-not-exist");
    await visible("No matching files").waitFor();
    await search.fill("strytxt");
    await entry("Preview file chapter/story.txt").waitFor();
    await search.fill("");
    await entry("Preview file story.txt").click();
    await visible("A first draft").waitFor();
    assert.equal(new URLSearchParams(new URL(page.url()).hash.split("?")[1]).get("file"), "chapter/story.txt");
    await page.goBack();
    await entry("Preview file story.txt").waitFor();
    await page.goForward();
    await visible("A first draft").waitFor();
    await page.reload();
    await visible("A first draft").waitFor();
    await fits();

    await button("Edit").click();
    let editor = page.getByRole("textbox", { name: "File content", exact: true });
    assert.equal(await editor.inputValue(), "A first draft\n");
    await editor.fill("discard this\n");
    await button("Open full-screen editor").click();
    const full = page.getByRole("dialog", { name: "Full-screen file editor", exact: true });
    await full.waitFor();
    assert.equal(await full.getByRole("textbox", { name: "File content" }).inputValue(), "discard this\n");
    await fits();
    await full.getByRole("button", { name: "Close full-screen editor", exact: true }).first().click();
    await button("Cancel").click();
    await visible("A first draft").waitFor();
    assert.equal(fs.readFileSync(path.join(vm.workspace, "chapter/story.txt"), "utf8"), "A first draft\n");

    await button("Edit").click();
    editor = page.getByRole("textbox", { name: "File content", exact: true });
    if (!original) {
      await editor.fill("A stale draft\n");
      vm.write("chapter/story.txt", "An external revision\n");
      const stale = page.waitForResponse(res => res.url().endsWith(api + "/file") && res.status() === 409);
      await button("Save file").click();
      await stale;
      await button("Reload file").waitFor();
      assert.equal(await editor.inputValue(), "A stale draft\n");
      await button("Reload file").click();
      await visible("An external revision").waitFor();
      await button("Edit").click();
    }
    await editor.fill("A saved draft\n");
    const saved = page.waitForResponse(res => res.url().endsWith(api + "/file") && res.request().method() === "PUT" && res.ok());
    await button("Save file").click();
    await saved;
    await visible("A saved draft").waitFor();
    assert.equal(fs.readFileSync(path.join(vm.workspace, "chapter/story.txt"), "utf8"), "A saved draft\n");
    const selection = page.url();
    await vm.stop();
    await vm.start();
    await page.reload();
    await visible("A saved draft").waitFor();
    assert.equal(page.url(), selection);

    async function deleteAction() {
      if (mobile) {
        await page.getByLabel("File actions", { exact: true }).click();
        await visible("Delete file").click();
      } else {
        await button("Delete file").click();
      }
    }

    async function checkDelete(file, previewed, onDisk, expectedStatus, duringRequest = async () => {}) {
      const name = "Preview file " + path.basename(file);
      const count = deletes;
      const trace = await traceWorkspaceDelete(page, name);
      const listing = response => {
        const url = new URL(response.url());
        return response.request().method() === "GET" && url.searchParams.get("path") === "chapter" &&
          (original ? url.pathname === api : url.pathname === api + "/view" && url.searchParams.get("part") === "list");
      };
      let reads = 0;
      const countListing = response => { if (listing(response)) reads++; };
      page.on("response", countListing);
      let received, release;
      const sent = new Promise(resolve => { received = resolve; });
      const gate = new Promise(resolve => { release = resolve; });
      await context.route(fileEndpoint, async interception => {
        received(interception.request());
        if (await gate) await interception.continue();
        else await interception.abort();
      }, { times: 1 });
      try {
        await deleteAction();
        const request = await Promise.race([sent, delay(5000, null, { ref: false })]);
        assert(request, "Selecting Delete file must send a request before any further action");
        assert.equal(request.method(), "DELETE");
        assert((await request.headerValue("authorization")) === "Bearer " + vm.token, "The DELETE must use fixture authorization");
        assert.deepEqual(request.postDataJSON(), { path: file, version: createHash("sha256").update(previewed).digest("hex") });
        assert.equal(await page.getByRole("dialog", { name: "Delete file?", exact: true }).count(), 0);
        await page.waitForURL(url => {
          const params = new URLSearchParams(url.hash.split("?")[1]);
          return params.get("path") === "chapter" && !params.has("file");
        });
        await trace.evaluate(trace => trace.record("held"));
        // The reference updates its hash before the hashchange handler renders the list.
        // Measure the two states independently and keep the DELETE held throughout.
        let settled = true;
        try {
          const rendered = await page.waitForFunction(trace => {
            const state = trace.record("dom");
            return state.list && state.sibling && !state.row && !state.preview;
          }, trace, { timeout: 2000 });
          await rendered.dispose();
        } catch (error) {
          if (!original || error.name !== "TimeoutError") throw error;
          settled = false;
        }
        await entry("Open directory empty").waitFor();
        const readsBeforeRefresh = reads;
        if (expectedStatus === 200) {
          const refreshed = page.waitForResponse(listing);
          await button("Refresh workspace directory").click();
          const response = await refreshed;
          assert.equal(response.status(), 200);
          if (original) assert((await response.json()).workspace.entries.some(row => row.path === file));
          else assert((await response.text()).includes(`data-workspace-file="${file}"`));
          await entry("Open directory empty").waitFor();
        }
        const pending = await trace.evaluate(trace => new Promise(resolve => {
          requestAnimationFrame(() => requestAnimationFrame(() => resolve(trace.record("before-forward"))));
        }));
        const states = await trace.evaluate(trace => trace.states);
        if (!original) {
          assert(pending.list && pending.sibling && !pending.row && !pending.preview);
          assert(states.every(state => !state.list || (!state.row && !state.preview)), "The rebuilt list must hide the pending row from the first list render");
        }
        console.log("DELETE trace " + JSON.stringify({ width, file, expectedStatus, settled, readsBeforeRefresh, reads, states }));
        assert.equal(fs.readFileSync(path.join(vm.workspace, file), "utf8"), onDisk);
        await duringRequest();
        const reply = page.waitForResponse(response => response.url() === fileEndpoint && response.request().method() === "DELETE");
        release(true);
        const response = await reply;
        assert.equal(response.status(), expectedStatus);
        if (expectedStatus === 409) assert.equal((await response.json()).details.code, "stale");
        assert.equal(deletes, count + 1);
      } finally {
        release(false);
        page.off("response", countListing);
        await trace.evaluate(trace => trace.stop());
        await trace.dispose();
      }
    }

    const staleDeleteMessage = original ? "This file changed; reload it before deleting" : "This file changed. Reload it before you continue.";
    vm.write("chapter/story.txt", "Changed before delete\n");
    await checkDelete("chapter/story.txt", "A saved draft\n", "Changed before delete\n", 409);
    const staleDeleteAlert = original ? visible(staleDeleteMessage) : page.getByRole("alert").filter({ hasText: staleDeleteMessage });
    await staleDeleteAlert.waitFor();
    await visible("A saved draft").waitFor();
    assert.equal(page.url(), selection);
    await page.locator("li:not([hidden])").filter({ has: entry("Preview file story.txt", true) }).waitFor({ state: "attached" });
    assert.equal(fs.readFileSync(path.join(vm.workspace, "chapter/story.txt"), "utf8"), "Changed before delete\n");
    if (original) await page.reload();
    else await button("Reload file").click();
    await visible("Changed before delete").waitFor();

    await checkDelete("chapter/story.txt", "Changed before delete\n", "Changed before delete\n", 200);
    await visible("File deleted").waitFor();
    await entry("Preview file story.txt").waitFor({ state: "hidden" });
    await page.waitForURL(url => !url.hash.includes("file="));
    await vm.json(route("preview", { path: "chapter/story.txt" }), 404);
    assert(!fs.existsSync(path.join(vm.workspace, "chapter/story.txt")));

    if (!original) {
      await search.fill("page-");
      await visible("103 matches").waitFor();
      await search.fill("");
      assert(await entry("Preview file delete-later.txt").isVisible());
      assert.equal(await entry("Preview file pages/page-000.txt").count(), 0);
      assert.equal(await entry("Preview file story.txt").count(), 0);
    }
    await entry("Preview file delete-later.txt").click();
    await visible("Another disposable sample").waitFor();
    vm.write("chapter/delete-later.txt", "Preserve this later revision\n");
    let movedTo;
    const afterMove = [];
    const recordNavigation = frame => { if (frame === page.mainFrame()) afterMove.push(frame.url()); };
    try {
      await checkDelete("chapter/delete-later.txt", "Another disposable sample\n", "Preserve this later revision\n", 409, async () => {
        await entry("Open directory empty").click();
        await visible("Empty directory").waitFor();
        movedTo = page.url();
        page.on("framenavigated", recordNavigation);
      });
      if (original) await staleDeleteAlert.waitFor();
      await visible("Empty directory").waitFor();
      assert.equal(page.url(), movedTo);
      assert.equal(fs.readFileSync(path.join(vm.workspace, "chapter/delete-later.txt"), "utf8"), "Preserve this later revision\n");
      await entry("chapter").click();
      await entry("Preview file delete-later.txt").waitFor();
      assert.deepEqual(afterMove, [page.url()]);
    } finally {
      page.off("framenavigated", recordNavigation);
    }
    assert.equal(deletes, 3);

    await entry("Root").click();
    await entry("Preview file guide.md").click();
    if (original) await page.getByText("Field Guide", { exact: false }).filter({ visible: true }).last().waitFor();
    else await page.getByRole("heading", { name: "Field Guide", exact: true }).waitFor();
    if (mobile) {
      await page.getByLabel("File actions", { exact: true }).click();
      await visible("Close").click();
    } else {
      await page.getByLabel("Close file preview", { exact: true }).click();
    }
    await entry("Preview file plain.bin").click();
    await visible("Binary file").waitFor();
    await fits();
    await page.goBack();
    await entry("Preview file large.txt").click();
    await visible("File too large").waitFor();
    await page.goBack();
    await entry("Preview file map.png").click();
    const img = page.getByRole("img", { name: "map.png", exact: true });
    await img.waitFor();
    await page.waitForFunction(() => [...document.images].some(image => image.alt === "map.png" && image.naturalWidth === 1));
    await fits();
    await page.goBack();
    await entry("Preview file sample.gif").click();
    await page.getByRole("img", { name: "sample.gif", exact: true }).waitFor();
    await page.waitForFunction(() => [...document.images].some(image => image.alt === "sample.gif" && image.naturalWidth === 1));
    await fits();
    await page.goBack();
    await entry("Preview file portable.txt").click();
    const sample = page.getByText("Portable text · lines stay exact", { exact: false }).filter({ visible: true }).first();
    await sample.waitFor();
    assert.match(await sample.textContent(), /Portable text · lines stay exact\s+Second line/);
    await fits();
    await page.goBack();
    await entry("Preview file map.png").click();
    if (!original) {
      await page.goBack();
      await entry("Preview file diagram.svg").click();
      await page.waitForFunction(() => [...document.images].some(image => image.alt === "diagram.svg" && image.naturalWidth === 2));
      assert((await page.getByRole("img", { name: "diagram.svg", exact: true }).getAttribute("src")).startsWith("data:image/svg+xml;"));

      await page.goBack();
      await entry("Preview file raced.txt").click();
      await button("Edit").click();
      const version = createHash("sha256").update(await editor.inputValue()).digest("hex");
      const content = "A draft with an outdated version\n";
      await editor.fill(content);
      vm.write("raced.txt", "Keep this later version\n");
      const putsBeforeConflict = puts;
      let received, release;
      const reachedHost = new Promise(resolve => { received = resolve; });
      const afterNavigation = new Promise(resolve => { release = resolve; });
      await context.route(fileEndpoint, async (route, request) => {
        const response = await route.fetch({ maxRedirects: 0 });
        received({ request, status: response.status() });
        await afterNavigation;
        await route.fulfill({ response });
      }, { times: 1 });
      try {
        await button("Save file").click();
        const result = await Promise.race([reachedHost, delay(5000, null, { ref: false })]);
        assert(result, "Saving the stale draft must reach the fixture host before navigation");
        assert.equal(result.status, 409);
        assert.equal(result.request.method(), "PUT");
        assert((await result.request.headerValue("authorization")) === "Bearer " + vm.token, "The PUT must use fixture authorization");
        assert.deepEqual(result.request.postDataJSON(), { path: "raced.txt", version, content });
        await page.getByRole("link", { name: "Back", exact: true }).click();
        await page.getByRole("heading", { name: "Atlas", exact: true }).waitFor();
        const rejected = page.waitForResponse(res => res.url() === fileEndpoint && res.request().method() === "PUT");
        release();
        const response = await rejected;
        assert.equal(response.status(), 409);
        assert.equal((await response.json()).details.code, "stale");
        assert.equal(new URL(page.url()).hash, "#project/atlas");
        assert.equal(await page.getByText("This file changed.", { exact: false }).count(), 0);
        assert.equal(puts, putsBeforeConflict + 1);
        assert.equal(fs.readFileSync(path.join(vm.workspace, "raced.txt"), "utf8"), "Keep this later version\n");
      } finally {
        release();
      }
    }
    for (const [file, expected] of [["keep.txt", "keep this unrelated file\n"], [".git/keep.txt", "keep repository metadata\n"],
      ["build/keep.txt", "keep generated fixture\n"], [".env", "ordinary hidden fixture\n"]]) {
      assert.equal(fs.readFileSync(path.join(vm.workspace, file), "utf8"), expected);
    }
    assert.equal(fs.readFileSync(vm.outside, "utf8"), "keep outside the workspace\n");
    console.log(`${width}x${height} passed: More, paths, search and paging, preview history, editor, save after restart, binary/oversize/image states; viewport overflow CSS px [${overflowSamples.join(",")}]`);
    console.log(`${width}x${height} delete passed: 3 direct authenticated versioned requests; pending states recorded; 409 restored row, preview and error; 200 removed row and file; 409 after navigation kept the new route and disk bytes`);
  } catch (error) {
    console.error(page.url(), (await page.locator("main").innerText().catch(() => "")).slice(0, 1000));
    throw error;
  } finally {
    await context.close();
  }
}

async function main() {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  });
  console.log(`${target} Chrome ${browser.version()}`);
  try {
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      const vm = await fixture();
      try {
        await vm.start();
        if (width === 1440) await checkApi(vm);
        await checkBrowser(browser, vm, width, height);
      } catch (error) {
        console.error(vm.diagnostics());
        throw error;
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
