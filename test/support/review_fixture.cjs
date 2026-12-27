"use strict";

const { writeCatalog } = require("./local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");

const pin = "6375f0e62a3f5a901121e0cd232781de0b2c9854";
const pull = "/repos/example/fixture/pulls/12";
const issue = "/repos/example/fixture/issues/12/comments";
const pullUrl = "https://github.com/example/fixture/pull/12";
const secondPullUrl = "https://github.com/example/fixture/pull/34";

async function fixture(target, product, { before = {}, after = {} } = {}) {
  const original = target === "--reference";
  const ruby = execFileSync(process.env.TYCHO_CHECK_RUBY || "ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-review-"));
  const home = fs.realpathSync(fs.mkdirSync(path.join(root, "home"), { recursive: true, mode: 0o700 }));
  const state = path.join(root, "state"), workspace = path.join(root, "workspace");
  fs.mkdirSync(state, { mode: 0o700 });
  fs.mkdirSync(workspace, { mode: 0o700 });
  const token = randomUUID(), ghToken = "fixture_" + randomUUID();
  const env = { HOME: home, TMPDIR: root, PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter) };
  const gitEnv = { ...env, GIT_AUTHOR_DATE: "2026-12-10T00:00:00Z", GIT_COMMITTER_DATE: "2026-12-10T00:00:00Z" };
  const git = (...args) => execFileSync("git", args, { encoding: "utf8", cwd: workspace, env: gitEnv });
  const write = (file, content) => fs.writeFileSync(path.join(workspace, file), content);
  const commit = subject => {
    git("add", ".");
    git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-q", "-m", subject);
    return git("rev-parse", "HEAD").trim();
  };
  git("init", "-q", "-b", "main");
  write("first.rb", "class Example\n  old_value\nend\n");
  write("large.txt", "old large value\n");
  write("renamed name.txt", "contents to keep\n");
  for (const [file, content] of Object.entries(before)) write(file, content);
  const baseCommit = commit("Base");
  write("first.rb", "class Example\n  fixture_one\nend\n");
  write("large.txt", Array.from({ length: 420 }, (_, index) => "fixture line " + (index + 1)).join("\n") + "\n");
  write("second.js", "const fixture = 1;\n");
  fs.renameSync(path.join(workspace, "renamed name.txt"), path.join(workspace, "new name.txt"));
  for (const [file, content] of Object.entries(after)) write(file, content);
  const headOne = commit("First draft");
  write("first.rb", "class Example\n  fixture_two\nend\n");
  const headTwo = commit("Second draft");
  write("first.rb", "class Example\n  fixture_three_with_a_deliberately_wide_changed_line\nend\n");
  const headThree = commit("Third draft");

  const requests = [], posts = [], bad = [];
  const control = { head: headOne, fail: "", lost: false, pausePatch: null, rejected: 0 };
  const inline = [], discussion = [];
  const patch = head => git("diff", "--no-color", "--no-ext-diff", "--find-renames", baseCommit, head, "--");
  const metadata = head => ({
    number: 12, title: "Review fixture", body: "Fixture pull request body.", state: "open",
    html_url: pullUrl, user: { login: "fixture-author" }, base: { sha: baseCommit, ref: "main" },
    head: { sha: head, ref: "fixture" }, changed_files: 4, updated_at: "2026-12-10T00:00:00Z"
  });
  const api = http.createServer(async (req, res) => {
    const route = new URL(req.url, "http://127.0.0.1").pathname;
    const diff = req.headers.accept === "application/vnd.github.diff";
    requests.push({ method: req.method, route, diff });
    const send = (status, body) => {
      res.writeHead(status, { "Content-Type": typeof body === "string" ? "text/plain" : "application/json" });
      res.end(typeof body === "string" ? body : JSON.stringify(body));
    };
    if (req.headers.authorization !== "Bearer " + ghToken) {
      bad.push({ method: req.method, route });
      return send(401, { message: "Missing fixture authorization" });
    }
    if (req.method === "GET" && route === "/user") {
      if (control.pauseIdentity) await control.pauseIdentity;
      if (control.fail === "identity") return send(503, { message: "Fixture identity unavailable" });
      return send(200, { login: "fixture-gh-account" });
    }
    if (req.method === "GET" && route === "/repos/example/fixture/pulls/34") {
      const secondPatch = () => git("diff", "--no-color", "--no-ext-diff", baseCommit, headOne, "--", "second.js");
      return send(200, diff ? secondPatch() : {
        ...metadata(headOne), number: 34, title: "Second review fixture", html_url: secondPullUrl, changed_files: 1,
      });
    }
    if (req.method === "GET" && route === "/repos/example/fixture/pulls/34/comments") {
      return send(200, [{ id: 134, user: { login: "second-fixture-author" }, body: "Second PR thread",
        path: "second.js", line: 1, side: "RIGHT" }]);
    }
    if (req.method === "GET" && route === "/repos/example/fixture/issues/34/comments") return send(200, []);
    if (req.method === "GET" && route === pull) {
      if (diff && control.pausePatch) await control.pausePatch;
      if (control.fail === (diff ? "patch" : "metadata")) return send(503, { message: "Fixture read failed" });
      return send(200, diff ? patch(control.head) : metadata(control.head));
    }
    if (req.method === "GET" && route === pull + "/comments") {
      if (control.pauseInline) await control.pauseInline;
      if (control.inlineReadStatus) return send(control.inlineReadStatus, { message: "Fixture comments unavailable" });
      return send(200, control.hidePostedInline ? inline.filter(item => item.id <= 1000) : inline);
    }
    if (req.method === "GET" && route === issue) return send(200, discussion);
    if (req.method === "POST" && [issue, pull + "/comments", pull + "/comments/91/replies"].includes(route)) {
      let raw = "";
      for await (const part of req) raw += part;
      if (control.reject) {
        control.reject = false;
        control.rejected++;
        return send(422, { message: "Fixture denied post" });
      }
      const payload = JSON.parse(raw);
      posts.push({ route, payload });
      const comment = { ...payload, id: 1000 + posts.length, user: { login: "fixture-gh-account" } };
      if (route.endsWith("/replies")) comment.in_reply_to_id = 91;
      if (payload.commit_id) {
        comment.original_commit_id = payload.commit_id;
        comment.original_line = payload.line;
      }
      (route === issue ? discussion : inline).push(comment);
      if (control.pausePost) await control.pausePost;
      if (control.lost) {
        control.lost = false;
        return res.destroy();
      }
      return send(201, comment);
    }
    bad.push({ method: req.method, route });
    send(404, { message: "Unknown fixture endpoint" });
  }).listen(0, "127.0.0.1");
  await once(api, "listening");
  const apiUrl = "http://127.0.0.1:" + api.address().port;
  const listener = net.createServer().listen(0, "127.0.0.1");
  await once(listener, "listening");
  const port = listener.address().port;
  await new Promise(resolve => listener.close(resolve));
  const origin = "http://127.0.0.1:" + port;

  const gh = path.join(root, "gh"), authFile = path.join(root, "gh-auth");
  fs.writeFileSync(gh, '#!/bin/sh\n[ "$1 $2" = "auth token" ] || exit 1\ncat "$(dirname "$0")/gh-auth"\n', { mode: 0o700 });
  fs.writeFileSync(authFile, ghToken + "\n", { mode: 0o600 });
  const projects = [{ key: "fixture", name: "Fixture project", path: workspace, agent: "codex" }];
  const worker = path.join(root, "codex");
  fs.copyFileSync(path.join(__dirname, "../fixtures/review_worker.rb"), worker);
  fs.chmodSync(worker, 0o700);
  const config = path.join(root, "hq.yml"), schedules = path.join(root, "schedules.yml");
  fs.writeFileSync(config, JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(schedules, "schedules: []\n", { mode: 0o600 });
  writeCatalog(path.join(state, "catalog.json"), JSON.stringify({ projects }), { mode: 0o600 });
  fs.writeFileSync(path.join(state, "remote-token"), token, { mode: 0o600 });
  if (original) Object.assign(env, {
    GEM_PATH: [process.env.TYCHO_CHECK_GEMS, execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" })].filter(Boolean).join(path.delimiter),
    TYCHO_PROJECT_TEST_HOME: home, TYCHO_HOME: state, TYCHO_CONFIG_PATH: config, TYCHO_SCHEDULES_PATH: schedules,
    TYCHO_LOGS_ROOT: path.join(state, "logs"), TYCHO_REMOTE_TOKEN: token, TYCHO_GH_BIN: gh,
    TYCHO_GITHUB_API_URL: apiUrl, TYCHO_CODEX_BIN: worker
  });
  else Object.assign(env, {
    TYCHO_STATE_DIR: state, TYCHO_PORT: String(port), TYCHO_GH_BIN: gh, TYCHO_GITHUB_API_URL: apiUrl, TYCHO_CODEX: worker
  });

  let child, stopped, diagnostics = "";
  function request(route, { method = "GET", data, authenticated = true } = {}) {
    const headers = authenticated ? { Authorization: "Bearer " + token } : {};
    if (data !== undefined) headers["Content-Type"] = "application/json";
    return fetch(origin + route, { headers, method, body: JSON.stringify(data), signal: AbortSignal.timeout(12000) })
      .catch(error => { throw Error(method + " " + route + " did not return a response.", { cause: error }); });
  }
  async function json(route, expected = 200, options) {
    const response = await request(route, options);
    const body = await response.json();
    assert.equal(response.status, expected, route + " " + JSON.stringify(body).slice(0, 1200));
    return body;
  }
  async function start() {
    const command = original
      ? [ruby, path.join(product, "test/browser/project_creation_server.rb"), "serve", "--host", "127.0.0.1", "--port", String(port)]
      : target === "--ruby" ? [ruby, product] : [product];
    child = spawn(command[0], command.slice(1), { cwd: original ? product : root, env });
    stopped = once(child, "close");
    for (const stream of [child.stdout, child.stderr]) stream.on("data", chunk => {
      diagnostics = (diagnostics + chunk.toString()).replaceAll(token, "[redacted]").replaceAll(ghToken, "[redacted]").slice(-8000);
    });
    const deadline = Date.now() + 25000;
    while (Date.now() < deadline) {
      assert(child.exitCode === null && !child.signalCode, "Host exited\n" + diagnostics);
      if ((await request("/projects").catch(() => null))?.ok) return;
      await delay(75);
    }
    throw Error("Host did not start\n" + diagnostics);
  }
  async function stop() {
    if (!child) return;
    child.kill("SIGTERM");
    const timer = setTimeout(() => child.kill("SIGKILL"), 4000);
    try { await stopped; } finally { clearTimeout(timer); child = null; }
  }
  async function create(name, start = false) {
    const data = { project_key: "fixture", agent: "codex", name, prompt: "Review this fixture.", start, client_request_id: randomUUID() };
    return (await json("/agents", 201, { method: "POST", data })).agent.key;
  }
  async function completed(key, runs = 1) {
    const begin = performance.now();
    const deadline = begin + 30000;
    let latest;
    while (performance.now() < deadline) {
      const { agent } = await json("/agents/" + key);
      latest = {
        status: agent.status, runs: agent.run_count, running: agent.running, finished: Boolean(agent.finished_at),
        attachments: agent.attachments?.length || 0
      };
      if (!latest.running && latest.finished && latest.runs >= runs) {
        if (latest.attachments) return agent;
        break;
      }
      await delay(100);
    }
    const logPath = path.join(state, "agent-runs", key, "worker.log");
    const workerLog = fs.existsSync(logPath) ? fs.readFileSync(logPath, "utf8").slice(-2000) : "";
    const detail = JSON.stringify({ elapsedMs: Math.round(performance.now() - begin), ...latest });
    const redacted = workerLog.replaceAll(token, "[redacted]").replaceAll(ghToken, "[redacted]");
    throw Error("Fixture attachment not completed. " + detail + "\n" + redacted + diagnostics);
  }
  async function dispose() {
    await stop();
    api.closeAllConnections();
    await new Promise(resolve => api.close(resolve));
    fs.rmSync(root, { recursive: true, force: true });
  }
  function auth(enabled) {
    if (enabled) fs.writeFileSync(authFile, ghToken + "\n", { mode: 0o600 });
    else fs.rmSync(authFile);
  }
  return { origin, state, workspace, token, pullUrl, secondPullUrl, requests, posts, bad, control, inline, discussion, patch, git, baseCommit, headOne, headTwo, headThree,
    start, stop, dispose, auth, json, request, create, completed, diagnostics: () => diagnostics };
}

async function refreshDiff(page, id) {
  const action = page.locator('[data-review-action="' + id + '/refresh"]');
  await action.waitFor({ state: "attached" });
  if (!await action.isVisible()) await page.locator("[data-review-details] > summary").press("Enter");
  await action.click();
}

module.exports = { fixture, pin, pull, issue, refreshDiff };
