const { writeCatalog } = require("../support/local_state.cjs");
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");

const agentKey = "shared-agent";
const projectKey = "atlas";
const attachmentId = "shared-note";
const textFile = "marker.txt";

async function originalPeer(root, name) {
  const token = randomUUID();
  const requests = [];
  const identity = "fixture-server-" + name.toLowerCase();
  const inquiryId = "shared-inquiry";
  let archived = false;
  let inquiryShown = false;
  const model = `fixture/${name.toLowerCase()}`;
  const harness = name === "North" ? "north-wrapper" : "codex";
  const effort = name === "North" ? "medium" : "high";
  const catalog = {
    model_suggestions: [{ value: model, reasoning_efforts: [effort], default_reasoning_effort: effort }],
    reasoning_effort_suggestions: [effort, "fixture-extra"], configured_reasoning_effort_suggestions: ["fixture-extra"],
  };
  const project = { key: projectKey, name, path: "/fixture/" + name.toLowerCase(), agent: name === "North" ? undefined : harness,
    git_metadata_known: true, git_metadata_state: "fresh", branch: name.toLowerCase() + "-branch",
    commit_hash: "f012345", dirty_files: 0, dirty: false, agent_count: 0, running_agent_count: 0, unread_agent_count: 0 };
  const note = { id: attachmentId, agent_key: agentKey, type: "file", format: "text",
    title: "Fixture note", path: project.path + "/note.txt", blob_path: "/attachments/" + attachmentId + "/blob" };
  const record = path.join(root, name + "-agents.json");
  const readAgents = () => fs.existsSync(record) ? JSON.parse(fs.readFileSync(record, "utf8")) : [];
  function projectRow() { return { ...project, agent_count: readAgents().length }; }
  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url, "http://127.0.0.1");
    const p = url.pathname;
    requests.push({ method: req.method, path: p, query: url.search });
    const json = (status, data) => res.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(data));
    if (req.headers.authorization !== "Bearer " + token) return json(401, { error: "Unauthorized" });
    if (req.method === "POST" && p === "/agents") {
      let source = "";
      for await (const chunk of req) source += chunk;
      const payload = JSON.parse(source);
      if (payload.project_key !== projectKey) return json(404, { error: "Fixture project not found" });
      if (payload.agent !== harness) return json(400, { error: "Fixture harness not found" });
      const saved = { key: agentKey, project_key: projectKey, workspace: project.path, name: payload.name,
        agent: harness, status: "idle", running: false, unread: false, prompt: payload.prompt, attachments: [note],
        model: payload.model, reasoning_effort: payload.reasoning_effort };
      fs.writeFileSync(record, JSON.stringify([saved]), { mode: 0o600 });
      return json(201, { agent: saved });
    }
    const agents = readAgents();
    if (p === "/resources") return json(200, { schema_version: 1, build: { version: "original-fixture" },
      server: { update: { available: false } }, agents, projects: [projectRow()] });
    if (p === "/activity") return json(200, { schema_version: 1, ready: true, agents, unread_count: 0 });
    if (p === "/agents") return json(200, { agents });
    if (p === "/agents/archived") {
      const rows = ["First", "Second", "Third"].map((label, index) => ({
        key: "archive-" + (index + 1), project_key: projectKey, name: name + " " + label, archived: true,
      }));
      const page = Number(url.searchParams.get("page") || 1);
      const per_page = Number(url.searchParams.get("per_page") || 50);
      return json(200, { agents: rows.slice((page - 1) * per_page, page * per_page), pagination: {
        page, per_page, total: rows.length, next_page: page * per_page < rows.length ? page + 1 : null,
      } });
    }
    if (req.method === "POST" && ["/agents/archive/preview", "/agents/archive"].includes(p)) {
      let source = "";
      for await (const chunk of req) source += chunk;
      const input = JSON.parse(source);
      if (input.keys?.length !== 1 || input.keys[0] !== agentKey) return json(404, { error: "Fixture agent not found." });
      const scope = { root_keys: [agentKey], member_keys: [agentKey] };
      if (p.endsWith("/preview")) return json(200, { scope, agents: [{ ...agents[0], archive_work_token: identity }] });
      if (input.expected_work_states?.[agentKey] !== identity ||
          input.expected_descendant_scope?.root_keys?.[0] !== agentKey ||
          input.expected_descendant_scope?.member_keys?.[0] !== agentKey) {
        return json(409, { error: name + " work changed." });
      }
      archived = true;
      return json(200, { archive_count: 1, archived: [{ agent_key: agentKey }], failed: [] });
    }
    if (p === "/agents/" + agentKey && agents[0]) {
      return json(200, { agent: { ...agents[0], archived, delegation: { server_id: identity },
        ...(inquiryShown ? { awaiting_input: true, latest_inquiry: { id: inquiryId, message: name + " inquiry", fields: [] } } : {}) } });
    }
    if (req.method === "POST" && p === "/agents/" + agentKey + "/inquiries/" + inquiryId + "/answer") {
      let source = "";
      for await (const chunk of req) source += chunk;
      const input = JSON.parse(source);
      if (input.expected_server_id !== identity) return json(409, { error: name + " destination changed." });
      return json(200, { answer_receipt: { accepted: true, version: 1, client_request_id: input.client_request_id,
        agent_key: agentKey, inquiry_id: inquiryId, server_id: identity } });
    }
    if (p === "/agents/" + agentKey + "/conversation" && agents[0]) return json(200, { conversation: [
      { kind: "message", role: "user", content: agents[0].prompt },
      { kind: "message", role: "assistant", content: name + " peer transcript" },
      { kind: "run_summary", role: "assistant", content: name + " peer summary", metadata: { summary_id: "summary-1" } }
    ] });
    if (p === "/quick-agent/options") return json(200, { quick_agent: { effective_project_key: projectKey },
      projects: [projectRow()], harnesses: [{ name: harness, adapter: "codex", ...catalog }] });
    if (p === `/harnesses/${harness}/catalog`) return json(200, catalog);
    if (p === "/projects") return json(200, { projects: [projectRow()] });
    if (p === "/projects/" + projectKey) return json(200, { project: projectRow() });
    if (p === "/projects/" + projectKey + "/git/diff") return json(200, { diff: { scope: url.searchParams.get("scope"),
      files: [], additions: 0, deletions: 0, dirty: false, branch: project.branch } });
    if ([`/projects/${projectKey}/workspace`, `/projects/${projectKey}/workspace/search`].includes(p)) {
      const entries = [{ kind: "file", name: textFile, path: textFile, size_bytes: 20, symlink: false }];
      return json(200, { workspace: { entries, total: 1, next_offset: null } });
    }
    if (p === `/projects/${projectKey}/workspace/preview` && url.searchParams.get("path") === textFile) {
      return json(200, { preview: { name: textFile, path: textFile, format: "text", size_bytes: 20, content: name + " workspace contents" } });
    }
    if (p === "/attachments/" + attachmentId && agents[0]) return json(200, { attachment: { ...note, content: name + " attachment contents" } });
    if (p === "/attachments/" + attachmentId + "/blob" && agents[0]) {
      return res.writeHead(200, { "Content-Type": "application/octet-stream" }).end(name + " attachment contents");
    }
    return json(404, { error: "Original fixture route is unavailable." });
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const port = server.address().port;
  return {
    name, token, requests, record, port, harness, model, effort, url: "http://127.0.0.1:" + port, owner: "loopback-" + port,
    identity, inquiryId, showInquiry() { inquiryShown = true; },
    async restart() {
      assert.equal(server.listening, false);
      server.listen(port, "127.0.0.1");
      await once(server, "listening");
    },
    async stop() {
      if (!server.listening) return;
      server.closeAllConnections();
      await new Promise(resolve => server.close(resolve));
    },
  };
}

async function withHost(executable, mode, verify) {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-original-detail-")));
  const [north, south] = await Promise.all([originalPeer(root, "North"), originalPeer(root, "South")]);
  const workspace = path.join(root, "host-workspace");
  fs.mkdirSync(workspace);
  writeCatalog(path.join(root, "catalog.json"), JSON.stringify({ projects: [
    { key: projectKey, name: "Local Atlas", path: workspace },
  ] }), { mode: 0o600 });
  const child = spawn(executable, mode === "--ruby" ? [path.resolve(__dirname, "../../app/server.rb")] : [], {
    cwd: root, env: { HOME: root, TMPDIR: root, PATH: "/usr/bin:/bin", TNEXT_STATE_DIR: root, TNEXT_PORT: "0" },
    stdio: ["ignore", "pipe", "inherit"],
  });
  const stopped = once(child, "exit");
  try {
    let source = "";
    let base;
    for await (const chunk of child.stdout) {
      source += chunk;
      base = source.match(/Tycho Next listening on (http:\/\/127\.0\.0\.1:\d+)/)?.[1];
      if (base) break;
    }
    assert.ok(base, "The fixture host did not start");
    const api = (route, method = "GET", body) => fetch(base + route, { method, signal: AbortSignal.timeout(15000),
      headers: body ? { "Content-Type": "application/json" } : {}, body: body && JSON.stringify(body) });
    for (const peer of [north, south]) {
      const response = await api("/servers", "POST", { name: peer.name, url: peer.url, token: peer.token });
      assert.equal(response.status, 201);
      assert.equal((await response.json()).server.key, peer.owner);
    }
    await verify(base, api, north, south);
  } finally {
    child.kill();
    await stopped;
    await Promise.all([north.stop(), south.stop()]);
    fs.rmSync(root, { recursive: true, force: true });
  }
}

const scoped = (peer, key) => encodeURIComponent(peer.owner + "/" + key);
const pathAt = (peer, path) => "/servers/" + peer.owner + path;
const agentHash = peer => "#agent/" + scoped(peer, agentKey);
const projectHash = peer => "#project/" + scoped(peer, projectKey);
const fragments = peer => pathAt(peer, "/ui/fragments/agents/" + agentKey);

async function httpCheck(base, api, north, south) {
  const options = await (await api("/quick-agent/options")).json();
  assert.deepEqual(options.projects.map(project => project.key), [projectKey, north.owner + "/" + projectKey, south.owner + "/" + projectKey]);
  assert.deepEqual(options.project_order, options.projects.map(project => project.key));
  for (const peer of [north, south]) {
    const ownedOptions = await (await api(pathAt(peer, "/quick-agent/options"))).json();
    assert.deepEqual(ownedOptions.project_order, [projectKey]);
    assert.equal(ownedOptions.projects[0].creation_defaults.quick.agent, peer.harness);
    assert.deepEqual(ownedOptions.harnesses[0].model_suggestions[0].effort_options,
      { allowed: [peer.effort, "fixture-extra"], default: peer.effort });
    await api(pathAt(peer, "/agents"), "POST", { project_key: projectKey, agent: peer.harness, name: peer.name + " agent", prompt: peer.name + " prompt" });
    const response = await api(fragments(peer));
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("X-Tycho-Owner-Scoped"), "1");
    const content = await response.text();
    assert.ok(content.includes(peer.name + " peer transcript"));
    const historyVersion = /data-history-version="([a-f0-9]+)"/.exec(content)?.[1];
    assert.ok(historyVersion);
    for (let count = 0; count < 3; count++) {
      const unchanged = await api(fragments(peer) + "?history_version=" + historyVersion);
      assert.equal(unchanged.status, 200);
      const html = await unchanged.text();
      assert.match(html, /data-history-unchanged><\/ol>/, "Classic peer should omit unchanged history");
      assert.ok(!html.includes(peer.name + " peer transcript"));
    }
    const stale = await api(fragments(peer) + "?history_version=stale");
    assert.equal(stale.status, 200);
    assert.ok((await stale.text()).includes(peer.name + " peer transcript"));
    assert.ok(content.includes(projectHash(peer)));
    assert.ok(content.includes("data-project-key=\"" + peer.owner + "/" + projectKey + "\""));
    assert.match(await (await api(fragments(peer) + "?attachment=" + attachmentId)).text(), new RegExp(peer.name + " attachment contents"));
    assert.match(await (await api(pathAt(peer, "/projects/atlas/workspace/view?file=" + textFile))).text(), new RegExp(peer.name + " workspace contents"));
    assert.ok(!peer.requests.some(request => request.path.startsWith("/ui/")));
  }
  const agentPath = "/agents/" + agentKey;
  for (const peer of [north, south]) {
    const browse = pathAt(peer, "/agents/archived?per_page=2&page=");
    const first = await (await api(browse + "1")).json();
    const second = await (await api(browse + "2")).json();
    assert.deepEqual(first.agents.map(row => row.name), [peer.name + " First", peer.name + " Second"]);
    assert.equal(first.pagination.next_page, 2);
    assert.deepEqual(second.agents.map(row => row.name), [peer.name + " Third"]);
    assert.equal(second.pagination.next_page, null);

    const archiveCatalog = new URLSearchParams({ view: "agents", archived: "true", server: peer.owner });
    const archiveRows = await (await api("/ui/fragments/catalog?" + archiveCatalog)).json();
    assert.match(archiveRows.html, new RegExp(peer.name + " First"));
    assert.ok(archiveRows.html.includes("#agent/" + scoped(peer, "archive-1")));
    assert.ok(!archiveRows.html.includes((peer === north ? south.name : north.name) + " First"));
    const dialog = await api(pathAt(peer, "/ui/fragments/agents/archive-preview"), "POST", { keys: [agentKey] });
    assert.equal(dialog.status, 200);
    const projected = await dialog.json();
    assert.deepEqual(projected.scope, { root_keys: [agentKey], member_keys: [agentKey] });
    assert.equal(projected.agents[0].archive_work_token, peer.identity);
    assert.match(projected.html, new RegExp("Server <strong>" + peer.name + "</strong>"));
    const mismatched = await api(pathAt(peer, "/agents/archive"), "POST", {
      keys: [agentKey, (peer === north ? south.owner : north.owner) + "/" + agentKey],
    });
    assert.equal(mismatched.status, 400);

    peer.showInquiry();
    assert.match(await (await api(fragments(peer))).text(), new RegExp('data-server="' + peer.identity + '"'));
    const id = randomUUID();
    const answer = pathAt(peer, agentPath + "/inquiries/" + peer.inquiryId + "/answer");
    const body = { expected_server_id: peer.identity, client_request_id: id, response_mode: "answer_receipt" };
    const receipt = (await (await api(answer, "POST", body)).json()).answer_receipt;
    assert.deepEqual(receipt, { accepted: true, version: 1, client_request_id: id, agent_key: agentKey,
      inquiry_id: peer.inquiryId, server_id: peer.identity });
    assert.equal((await api(answer, "POST", { ...body, expected_server_id: "wrong-fixture-server" })).status, 409);
    assert.equal((await api(pathAt(peer, "/schedules"))).status, 404);
    assert.ok(!peer.requests.some(request => request.path === "/schedules"));
  }

  const preview = await (await api(pathAt(north, "/agents/archive/preview"), "POST", { keys: [agentKey] })).json();
  const archive = await api(pathAt(north, "/agents/archive"), "POST", { keys: [agentKey],
    expected_work_states: { [agentKey]: preview.agents[0].archive_work_token }, expected_descendant_scope: preview.scope });
  assert.equal((await archive.json()).archive_count, 1);
  assert.equal((await (await api(pathAt(north, agentPath))).json()).agent.archived, true);
  assert.equal((await (await api(pathAt(south, agentPath))).json()).agent.archived, false);
  await north.stop();
  assert.equal((await api(fragments(north))).status, 502);
  assert.match(await (await api(fragments(south))).text(), /South peer transcript/);
  await north.restart();
  assert.match(await (await api(fragments(north))).text(), /North peer transcript/);
  console.log("PASS original-only peer HTTP: duplicate keys, scoped creation, conversation, attachment and workspace, archive paging and North-only archive, bound inquiry receipts and conflicts, blocked schedules, and owner outage/reconnect");
}

async function browserCheck(browser, browserContext, width, height, base, api, north, south) {
  const context = await browserContext(browser, base, width, height);
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(18000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const outbound = [];
    page.on("request", request => {
      if ([north.url, south.url].includes(new URL(request.url()).origin)) outbound.push(request.url());
    });
    const heading = name => page.getByRole("heading", { name, exact: true });
    const selectServer = page.getByRole("combobox", { name: "Filter by server" });
    const optionsResponse = await api("/quick-agent/options");
    assert.equal(optionsResponse.status, 200);
    const { project_order: projectOrder } = await optionsResponse.json();
    assert.deepEqual(projectOrder, [projectKey, north.owner + "/" + projectKey, south.owner + "/" + projectKey]);
    for (const peer of [north, south]) {
      await page.goto(base + "/ui#agents");
      await selectServer.selectOption(peer.owner);
      await page.locator(`a[href="${projectHash(peer)}"]`).click();
      await heading(peer.name).waitFor();
      const receivedOptions = page.waitForResponse(response => response.url() === base + pathAt(peer, "/quick-agent/options"));
      await page.locator("#project-new-agent").click();
      const ownerOptions = await receivedOptions;
      assert.equal(ownerOptions.status(), 200);
      const payload = await ownerOptions.json();
      const ownerModel = payload.harnesses.find(item => item.name === peer.harness)
        .model_suggestions.find(item => item.value === peer.model);
      assert.deepEqual(ownerModel.effort_options, { allowed: [peer.effort, "fixture-extra"], default: peer.effort });
      const form = page.locator("#task-full-entry #task-form");
      await form.locator("[name=prompt]").fill(peer.name + " input");
      const options = form.getByRole("button", { name: "Options", exact: true });
      if (await options.getAttribute("aria-expanded") !== "true") await options.click();
      const project = form.locator("select[name=project_key]");
      await project.waitFor({ state: "attached" });
      assert.equal(await project.inputValue(), peer.owner + "/" + projectKey);
      assert.deepEqual(await project.locator("option").evaluateAll(items => items.map(item => item.value)), projectOrder);
      await form.locator("#task-advanced > summary").click();
      const models = form.locator('select[name="model"]');
      await models.locator(`option[value="${peer.model}"]`).waitFor({ state: "attached" });
      assert.equal(await form.locator('select[name="agent"]').inputValue(), peer.harness);
      assert.deepEqual(await models.locator("option").evaluateAll(items => items.map(item => item.text)), ["Default", peer.model, "Custom ID…"]);
      await models.selectOption(peer.model);
      const effort = form.getByRole("combobox", { name: "Effort" });
      assert.equal(await effort.inputValue(), ownerModel.effort_options.default);
      assert.deepEqual(await effort.locator("option").evaluateAll(items => items.map(item => item.value)), ["", ...ownerModel.effort_options.allowed]);
      await form.locator("[name=name]").fill(peer.name + " agent");
      await form.getByRole("button", { name: "Create", exact: true }).click();
      await heading(peer.name + " agent").waitFor();
      assert.equal(new URL(page.url()).hash, agentHash(peer));
      await page.getByText(peer.name + " peer transcript", { exact: true }).waitFor();
      const [saved] = JSON.parse(fs.readFileSync(peer.record, "utf8"));
      assert.equal(saved.project_key, projectKey);
      assert.equal(saved.key, agentKey);
      assert.equal(saved.prompt, peer.name + " input");
      assert.equal(saved.model, peer.model);
      assert.equal(saved.reasoning_effort, peer.effort);
      await page.getByRole("link", { name: "Summary", exact: true }).click();
      await page.getByLabel("Summary", { exact: true }).getByText(peer.name + " peer summary", { exact: true }).waitFor();
      await page.getByRole("link", { name: "Conversation", exact: true }).click();
      await page.getByLabel("Show attachments", { exact: true }).click();
      await page.locator(".attachment-collection-panel:popover-open")
        .getByRole("link", { name: "Fixture note", exact: true }).click();
      await page.getByRole("region", { name: "Attachment preview", exact: true })
        .getByText(peer.name + " attachment contents", { exact: true }).waitFor();
      const downloaded = page.waitForEvent("download");
      const menu = page.getByLabel("Attachment actions", { exact: true });
      await menu.click();
      await page.getByRole("button", { name: "Download file", exact: true }).click();
      assert.equal(fs.readFileSync(await (await downloaded).path(), "utf8"), peer.name + " attachment contents");
      await page.getByRole("link", { name: "Conversation", exact: true }).click();
      await page.getByRole("link", { name: "Project: " + peer.name, exact: true }).click();
      await heading(peer.name).waitFor();
      await page.getByText(peer.name.toLowerCase() + "-branch", { exact: true }).waitFor();
      await page.locator("#project-back").click();
      await heading(peer.name + " agent").waitFor();
      assert.equal(new URL(page.url()).hash, agentHash(peer));
      await page.getByRole("link", { name: "Project: " + peer.name, exact: true }).click();
      await page.getByLabel("Project actions", { exact: true }).click();
      await page.locator("#project-workspace-link").click();
      await page.getByRole("link", { name: "Preview file " + textFile, exact: true }).click();
      await page.getByText(peer.name + " workspace contents", { exact: true }).waitFor();
      assert.ok(new URL(page.url()).hash.startsWith(projectHash(peer) + "/files"));
    }
    await page.goto(base + "/ui" + agentHash(north));
    await heading("North agent").waitFor();
    await north.stop();
    await page.reload();
    await page.getByText("North is unavailable.", { exact: true }).waitFor();
    assert.equal(new URL(page.url()).hash, agentHash(north));
    assert.equal(await page.getByText("South peer transcript", { exact: true }).isVisible(), false);
    await page.goto(base + "/ui" + projectHash(north));
    await page.getByText(/Git status unavailable.*North is unavailable/).waitFor();
    await page.goto(base + "/ui" + agentHash(south));
    await page.getByText("South peer transcript", { exact: true }).waitFor();
    await north.restart();
    assert.equal((await api(pathAt(north, "/resources/refresh"), "POST", {})).status, 202);
    await page.goto(base + "/ui" + agentHash(north));
    await page.getByText("North peer transcript", { exact: true }).waitFor();
    assert.equal(new URL(page.url()).hash, agentHash(north));
    await page.goto(base + "/ui#schedules");
    await heading("Schedules").waitFor();
    await page.goto(base + "/ui#settings");
    await page.getByRole("heading", { name: "Automation", exact: true }).waitFor();
    await page.getByRole("heading", { name: "Servers", exact: true }).waitFor();
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    assert.equal(outbound.length, 0);
    assert.deepEqual(errors, []);
    assert.equal((await (await api("/projects/atlas")).json()).project.name, "Local Atlas");
    assert.ok([north, south].every(peer => !peer.requests.some(request => request.path.startsWith("/ui/"))));
    console.log(width + "x" + height + " passed: owner-specific options and duplicate create, detail, project return, attachment, workspace, peer outage and reconnect, with local Settings and Schedules");
  } finally { await context.close(); }
}

async function run() {
  const [mode, executable, only] = process.argv.slice(2);
  assert.ok(["--ruby", "--binary"].includes(mode) && executable);
  if (only === "--http-only") return withHost(path.resolve(executable), mode, httpCheck);
  const { browserContext } = require("./original_access.cjs");
  const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || require.resolve("playwright", { paths: [process.cwd()] }));
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  try {
    console.log(`${mode} Chrome ${browser.version()} on ${os.type()} ${os.release()} ${os.arch()}`);
    for (const [width, height] of [[1440, 1000], [390, 844]]) {
      await withHost(path.resolve(executable), mode, (...args) => browserCheck(browser, browserContext, width, height, ...args));
    }
  } finally { await browser.close(); }
}

run().catch(error => { console.error(error); process.exitCode = 1; });
