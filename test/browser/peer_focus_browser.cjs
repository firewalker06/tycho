const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const http = require("node:http");
const https = require("node:https");
const { once } = require("node:events");
const { randomUUID } = require("node:crypto");
const { isDeepStrictEqual } = require("node:util");
const { setTimeout: delay } = require("node:timers/promises");
const path = require("node:path");
const { auditPeerOwners, checkOfflineProjectEdit } = require("./peer_owner_audit.cjs");
const { checkPeerArchive, checkSinglePeerArchive, checkArchiveStartupInterruption } = require("./peer_archive_browser.cjs");
const { checkPeerDelegation } = require("./peer_delegation_browser.cjs");
const { makePeerTLS, checkPeerRecovery } = require("./peer_recovery_browser.cjs");
const { run, browserContext } = require("./original_access.cjs");

const focusTitle = name => name + " checklist";
const fileTitle = "Shared Focus file";
const missingTitle = "Removed Focus file";
const content = name => name + " file contents";
const section = (name, attachments) => [{
  title: name + " work", subtitle: null, icon: "note",
  items: [{ title: focusTitle(name), subtitle: null, attachments }],
}];

async function startPeer(name, local, localFile, archiveUI, tls) {
  const token = randomUUID();
  let activeToken = token;
  let updating = false;
  let updated = false;
  const requests = [];
  const project = { key: "atlas", name: name + " Atlas", path: "/fixture/" + name.toLowerCase(), agent_count: 1 };
  const file = { id: localFile.id, agent_key: local.key, type: "file", format: "text", content_type: "text/plain",
    filename: "marker.txt", title: fileTitle, path: project.path + "/marker.txt", blob_path: "/attachments/" + localFile.id + "/blob" };
  const projectWrites = [];
  const agent = { key: local.key, name: name + " agent", project_key: project.key, workspace: project.path,
    agent: "codex", status: "idle", running: false, unread: false, attachments: [file] };
  let focus = { revision: 1, updated_at: null, sections: section(name, [
    { type: "file", title: fileTitle, path: file.path },
  ]) };
  let failFocusRead = false;
  let raceFocusWrite = false;
  let refreshedSummary = false;
  let inquiryOpen = false;
  let archived = false;
  const archivedChildren = new Set();
  const childKey = "north-archive-child";
  const keptChildKey = "north-archive-kept";
  const childKeys = archiveUI && name === "North" ? [childKey] : [];
  if (archiveUI === "single" && name === "North") childKeys.push(keptChildKey);
  let refreshedName = false;
  const answers = [];
  const inquiryId = "shared-inquiry";
  const identity = name.toLowerCase() + "-fixture-server";
  const historicalLink = archiveUI === "delegation" && name === "North";
  let childActivity = historicalLink ? { status: undefined, agent: undefined } : {};
  const reference = (key, label, isArchived) => ({ agent_key: key, project_key: project.key,
    server_id: identity, relationship_id: "north-parent-child", name: label, status: "idle",
    state: isArchived ? "archived" : "active", archived: isArchived, connected: true,
    owner: "parent", ownership_generation: 1 });
  const record = () => ({ ...agent, name: name + " agent" + (refreshedName ? " refreshed" : ""), archived, archive_work_token: identity, inquiry_receipt_version: 1,
    delegation: { server_id: identity, ...(historicalLink ? {
      children: [reference(childKey, "North archive child", archivedChildren.has(childKey))],
    } : {}) },
    ...(inquiryOpen ? { status: "awaiting-input", awaiting_input: true, latest_inquiry: {
      id: inquiryId, message: name + " asks for a decision", fields: [
        { key: "decision", label: "Peer decision", input_type: "text", required: true },
      ],
    } } : { awaiting_input: false, latest_inquiry: null }) });
  const archiveParent = archiveUI === "single"
    ? { agent_key: local.key, project_key: project.key, state: "active", name: "North agent" }
    : { key: local.key };
  const child = key => ({ ...record(), key, name: key === childKey ? "North archive child" : "North delegate to keep",
    ...childActivity,
    archived: archivedChildren.has(key), archive_work_token: identity + "-" + key,
    parent_agent_key: local.key, delegation: { server_id: identity,
      parent: historicalLink ? reference(local.key, "North agent", archived) : archiveParent } });
  const activeChildren = () => childKeys.filter(key => !archivedChildren.has(key));
  const activeAgents = () => [...(archived ? [] : [record()]), ...activeChildren().map(child)];
  const conversation = () => [
    { kind: "message", role: "assistant", content: name + (updated ? " after fixture update" : " conversation") },
    ...answers.map(() => ({ kind: "message", role: "assistant", content: name + " inquiry accepted" })),
    ...(refreshedSummary ? [{ kind: "run_summary", role: "assistant", content: name + " refreshed summary",
      metadata: { summary_id: "refreshed-summary" } }] : []),
  ];
  const agentPath = "/agents/" + local.key;
  const focusPath = agentPath + "/focus";
  const handle = async (req, res) => {
    const url = new URL(req.url, "http://127.0.0.1");
    const { pathname } = url;
    const authenticated = req.headers.authorization === "Bearer " + activeToken;
    requests.push({ method: req.method, pathname, authenticated, page: url.searchParams.get("page"),
      replacement: authenticated && activeToken !== token, tls: req.socket.encrypted === true });
    const json = (code, data) => res.writeHead(code, { "Content-Type": "application/json" }).end(JSON.stringify(data));
    if (!authenticated) return json(401, { error: "Unauthorized" });
    if (tls && !updating && !updated && req.method === "POST" && pathname === "/update") {
      updating = true;
      res.once("finish", () => setTimeout(() => {
        server.close();
        server.closeAllConnections();
      }, 100));
      return json(202, { accepted: true });
    }
    if (pathname === "/resources") return json(200, { schema_version: 1,
      build: { version: updated ? "fixture-2" : "peer-focus-fixture" },
      agents: activeAgents(), projects: [project], server: { update: { available: Boolean(tls && !updated) } } });
    if (pathname === "/activity") return json(200, { schema_version: 1, ready: true, agents: activeAgents(), unread_count: 0 });
    if (pathname === "/agents") return json(200, { agents: activeAgents() });
    const childAgent = childKeys.find(key => pathname === "/agents/" + key);
    if (childAgent) return json(200, { agent: child(childAgent) });
    if (historicalLink && pathname === "/agents/" + childKey + "/conversation") return json(200, { conversation: [] });
    if (pathname === agentPath) {
      const decorated = structuredClone(focus);
      decorated.sections[0].items[0].attachments = focus.sections[0].items[0].attachments.map(entry =>
        entry.path === file.path ? { ...file, title: entry.title } : { ...entry, unavailable: true });
      return json(200, { agent: { ...record(), focus: decorated } });
    }
    if (pathname === agentPath + "/conversation/metadata") return json(200, { metadata: {} });
    if (pathname === agentPath + "/conversation") return json(200, { conversation: conversation() });
    if (pathname === focusPath && req.method === "GET") {
      return failFocusRead ? json(503, { error: name + " Focus temporarily unavailable." }) : json(200, { focus });
    }
    if (pathname === focusPath && req.method === "PUT") {
      let source = "";
      for await (const chunk of req) source += chunk;
      const { revision, sections, operation } = JSON.parse(source);
      if (!Array.isArray(sections) || operation) return json(422, { error: "Classic Focus requires a document." });
      if (raceFocusWrite) {
        raceFocusWrite = false;
        focus.revision++;
        focus.sections.push({ title: "Peer concurrent work", subtitle: null, icon: "note", items: [] });
      }
      if (revision !== focus.revision) return json(409, { error: "Focus changed." });
      if (sections[0]?.items[0]?.attachments.some(entry => entry.type === "file" && entry.path !== file.path)) {
        return json(422, { error: "Focus files must reference an existing agent attachment path" });
      }
      if (!isDeepStrictEqual(sections[0]?.items[0]?.attachments, focus.sections[0].items[0].attachments)) {
        return json(422, { error: "Focus file references changed." });
      }
      focus = { revision: revision + 1, updated_at: new Date().toISOString(), sections };
      return json(200, { focus });
    }
    if (pathname === "/agents/archived") {
      const names = archiveUI ? Array.from({ length: 27 }, (_, index) => "Archive " + (index + 1)) : ["First", "Second", "Third"];
      const rows = names.map((label, index) => ({
        key: "archive-" + (index + 1), name: name + " " + label, project_key: project.key, archived: true,
        updated_at: new Date(Date.UTC(2025, 0, archiveUI === true && name === "North" ? 1 : names.length - index)).toISOString(),
      }));
      if (archiveUI && archived) rows.unshift(record());
      rows.unshift(...[...archivedChildren].map(child));
      const params = new URL(req.url, "http://127.0.0.1").searchParams;
      const page = Number(params.get("page") || 1);
      const per_page = Number(params.get("per_page") || 2);
      return json(200, { agents: rows.slice((page - 1) * per_page, page * per_page),
        pagination: { page, per_page, total: rows.length, next_page: page * per_page < rows.length ? page + 1 : null } });
    }
    if (req.method === "POST" && [agentPath + "/inquiries/" + inquiryId + "/answer",
        "/agents/archive/preview", "/agents/archive", agentPath + "/archive"].includes(pathname)) {
      let source = "";
      for await (const chunk of req) source += chunk;
      const body = JSON.parse(source);
      if (pathname.endsWith("/answer")) {
        if (!inquiryOpen || body.expected_server_id !== identity || body.response_mode !== "answer_receipt") {
          return json(409, { error: name + " rejected the inquiry destination." });
        }
        const answer = JSON.parse(body.answer);
        answers.push(answer);
        inquiryOpen = false;
        return json(200, { agent: record(), conversation: conversation(), answer_receipt: { version: 1, accepted: true,
          agent_key: local.key, server_id: identity, inquiry_id: inquiryId, client_request_id: body.client_request_id,
          replayed: false, accepted_at: new Date().toISOString(), authority: null, start_result: "started" } });
      }
      if (pathname === agentPath + "/archive") {
        if (body.guard_work_state !== true || body.expected_work_token !== identity) {
          return json(409, { error: name + " archive confirmation changed." });
        }
        archived = true;
        return json(200, { agent: record(), archived: true });
      }
      if (!Array.isArray(body.keys) || !body.keys.length ||
          body.keys.some(key => key !== local.key && !childKeys.includes(key))) {
        return json(404, { error: "Fixture agent not found." });
      }
      const members = [...body.keys];
      if (body.keys.includes(local.key)) members.push(...activeChildren().filter(key => !members.includes(key)));
      const scope = { root_keys: [...body.keys].sort(), member_keys: members.sort() };
      if (pathname.endsWith("/preview")) {
        return json(200, { scope, agents: members.map(key => key === local.key ? record() : child(key)) });
      }
      requests.at(-1).archiveKeys = body.keys;
      for (const key of body.keys) {
        const token = key === local.key ? record().archive_work_token : child(key).archive_work_token;
        if (body.expected_work_states?.[key] !== token) return json(409, { error: name + " archive work changed." });
      }
      if (body.expected_descendant_scope &&
          !isDeepStrictEqual(body.expected_descendant_scope.member_keys,
            [...new Set(body.expected_descendant_scope.root_keys.flatMap(key =>
              key === local.key ? [key, ...activeChildren()] : [key]))].sort())) {
        return json(409, { error: name + " archive scope changed.", details: { scope_changed: true } });
      }
      for (const key of body.keys) {
        if (key === local.key) archived = true;
        else archivedChildren.add(key);
      }
      return json(200, { archive_count: body.keys.length,
        archived: body.keys.map(agent_key => ({ agent_key })), skipped: [], failed: [] });
    }
    if (pathname === "/projects") return json(200, { projects: [project] });
    if (pathname === "/projects/atlas" && req.method === "PATCH") {
      let source = "";
      for await (const chunk of req) source += chunk;
      const update = JSON.parse(source);
      project.name = update.name;
      project.group = update.group;
      projectWrites.push({ name: project.name, group: project.group });
      return json(200, { project });
    }
    if (pathname === "/projects/atlas") return json(200, { project });
    if (pathname === "/projects/atlas/deletion" && req.method === "GET") return json(200, { deletion: null });
    const marker = { name: "marker.txt", path: "marker.txt", kind: "file", size_bytes: content(name).length };
    if (pathname === "/projects/atlas/workspace") {
      return json(200, { workspace: { path: "", entries: [marker], total: 1, next_offset: null } });
    }
    if (pathname === "/projects/atlas/workspace/preview") {
      return json(200, { preview: { ...marker, format: "text", content: content(name), editable: false } });
    }
    if (pathname === "/projects/atlas/skills/codex") return json(200, { skills: [] });
    if (pathname === "/attachments/" + file.id) return json(200, { attachment: { ...file, content: content(name) } });
    if (pathname === file.blob_path) return res.writeHead(200, { "Content-Type": "text/plain" }).end(content(name));
    requests.at(-1).unsupported = true;
    return json(404, { error: "Fixture route unavailable." });
  };
  const server = tls ? https.createServer({ key: tls.key, cert: tls.cert }, handle) : http.createServer(handle);
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const port = server.address().port;
  return { name, token, file, focusPath, requests, projectWrites, readFocus: () => focus, answers, identity, inquiryId,
    childKey, keptChildKey,
    url: (tls ? "https" : "http") + "://127.0.0.1:" + port,
    rotateToken() { activeToken = randomUUID(); return activeToken; },
    openInquiry() { inquiryOpen = true; },
    publishName() { refreshedName = true; },
    publishChildActivity(activity) { childActivity = activity; },
    publishSummary() { refreshedSummary = true; },
    async restart() {
      if (updating) {
        updating = false;
        updated = true;
      }
      server.listen(port, "127.0.0.1");
      await once(server, "listening");
    },
    failRead(fail = true) { failFocusRead = fail; },
    raceWrite() { raceFocusWrite = true; },
    seedRemovedReference() {
      // Keep a reference to a deleted file at a path that exists on the local host.
      const item = focus.sections[0].items[0];
      item.attachments.push({ type: "file", title: missingTitle, path: localFile.path });
      focus.revision++;
    },
    async stop() {
      if (!server.listening) return;
      server.closeAllConnections();
      await new Promise(resolve => server.close(resolve));
    },
  };
}

async function check(browser, fixture, original, width, height, audit, editOutage, archiveUI, tls) {
  const { base } = fixture;
  const context = await browserContext(browser, base, width, height);
  const peers = [];
  const page = await context.newPage();
  const requests = [];
  const errors = [];
  const archiveTrace = [];
  const traceArchive = archiveUI && archiveUI !== "delegation";
  let entryRecorded = false;
  const archivePage = () => page.evaluate(() => ({
    shellReady: document.documentElement.hasAttribute("data-shell-script-ready"),
    shellAssetFailed: document.documentElement.hasAttribute("data-shell-asset-failed"),
    boot: document.querySelector("#boot:not([hidden]), #tycho-boot-shell:not([hidden])")?.innerText,
    view: document.querySelector("#app")?.dataset.view,
    heading: document.querySelector("#title")?.textContent,
    status: document.querySelector("#catalog-status")?.textContent,
    serverFilter: document.querySelector("#catalog-server")?.outerHTML,
    focused: document.hasFocus(),
    rendered: document.body.innerText.slice(0, 350)
  }));
  const recordEntry = async () => {
    console.log("Archive entry", JSON.stringify({ url: page.url(), page: await archivePage(), routes: archiveTrace }));
    entryRecorded = true;
    archiveTrace.length = 0;
  };
  page.setDefaultTimeout(12000);
  page.on("request", request => requests.push({ method: request.method(), url: request.url() }));
  page.on("pageerror", error => errors.push(error.message));
  if (traceArchive) {
    const archiveRoute = url => {
      const path = new URL(url).pathname;
      return /^(?:\/ui(?:[-/.]|$)|\/projects$|\/setup\/summary$|\/live\/ticket$|\/servers\/)/.test(path);
    };
    page.on("response", response => {
      if ((entryRecorded && !response.url().includes("/servers/")) || !archiveRoute(response.url())) return;
      const step = { method: response.request().method(), url: response.url(), status: response.status() };
      archiveTrace.push(step);
      if (response.ok() && new URL(response.url()).pathname === "/ui/fragments/catalog") {
        void response.json().then(data => {
          step.servers = data.servers?.map(server => [server.key, server.status]);
          step.filterVisible = data.server_options?.visible;
        }).catch(() => {});
      }
    });
    page.on("requestfailed", request => {
      if (archiveRoute(request.url())) archiveTrace.push({ url: request.url(), failure: request.failure()?.errorText });
    });
    page.on("websocket", socket => {
      if (new URL(socket.url()).pathname !== "/live") return;
      const step = { url: socket.url(), live: "opened" };
      archiveTrace.push(step);
      socket.on("socketerror", error => { step.live = error; });
      socket.on("framereceived", frame => {
        if (String(frame.payload).includes('action="tycho_state"')) step.live = "received state";
      });
    });
  }

  async function api(route, method = "GET", data, statuses = [200]) {
    const response = await context.request.fetch(base + route, { method, data, timeout: 10000 });
    assert.ok(statuses.includes(response.status()), method + " " + route + " returned " + response.status());
    return response.json();
  }

  try {
    let { agent: local } = await api("/agents", "POST", { project_key: "atlas", agent: "codex", template_key: "custom",
      name: "Local agent", prompt: "Local duplicate", start: false, client_request_id: randomUUID() }, [201]);
    const agentPath = "/agents/" + local.key;
    await api(agentPath + "/messages", "POST", {
      prompt: "Keep the local file", start: false, client_request_id: randomUUID(),
      attachments: [{ filename: "marker.txt", title: fileTitle, content_type: "text/plain",
        content_base64: Buffer.from(content("Local")).toString("base64") }],
    }, [200, 201, 202]);
    local = (await api(agentPath)).agent;
    const file = local.attachments.find(entry => entry.filename === "marker.txt" || entry.title === fileTitle);
    assert.ok(file);
    assert.equal((await api("/attachments/" + file.id)).attachment.content, content("Local"));
    const localFocus = (await api(agentPath + "/focus", "PUT", {
      revision: 0, sections: section("Local", [{ type: "file", title: fileTitle, path: file.path }]),
    })).focus;

    for (const name of ["North", "South"]) {
      const peer = await startPeer(name, local, file, archiveUI, name === "North" ? tls : null);
      peers.push(peer);
      const { server } = await api("/servers", "POST", { name, url: peer.url, token: peer.token }, [200, 201]);
      peer.owner = server.key;
      if (original) await api("/servers/" + peer.owner + "/credentials", "POST", { token: peer.token }, [200, 202]);
      await api("/servers/" + peer.owner + "/resources/refresh", "POST", { force: true }, [202]);
    }
    let catalog;
    for (let attempt = 0; attempt < 60; attempt++) {
      catalog = (await api("/servers/resources")).servers;
      if (peers.every(peer => catalog.some(server => server.key === peer.owner && server.status === "online"))) break;
      await delay(100);
    }
    for (const peer of peers) assert.ok(catalog.some(server => server.key === peer.owner && server.status === "online"));
    if (traceArchive) console.log(JSON.stringify({ width, height, archive: archiveUI,
      resources: catalog.map(server => [server.key, server.status, server.agents.length]) }));

    if (tls) {
      await checkPeerRecovery({ page, context, fixture, base, api, peers, local, original, width, height, requests, errors });
      return;
    }
    if (archiveUI === "delegation") {
      await checkPeerDelegation({ page, base, api, peers, local, original, width, height, requests, errors });
      return;
    }
    if (archiveUI === "single") {
      await checkSinglePeerArchive({ page, base, api, peers, local, file, original, width, height, requests, errors, recordEntry });
      return;
    }
    if (archiveUI === "startup-interruption") {
      assert.ok(!original, "This check uses the rebuilt catalog fragments");
      await checkArchiveStartupInterruption({ page, base, api, peers, recordEntry });
      return;
    }
    if (archiveUI) {
      await checkPeerArchive({ page, base, api, peers, local, file, original, width, height, requests, errors, recordEntry, baseline: archiveUI === "baseline" });
      return;
    }
    if (editOutage) {
      await checkOfflineProjectEdit({ page, base, api, peers, original, width, height });
      return;
    }
    if (audit) {
      await auditPeerOwners({ page, base, api, peers, local, file, original, width, height, requests, errors });
      return;
    }

    for (const peer of peers) {
      const other = peers.find(candidate => candidate !== peer);
      const sameKeyRequests = list => list.filter(entry => entry.pathname === peer.focusPath || entry.pathname.startsWith("/attachments/"));
      const otherCount = sameKeyRequests(other.requests).length;
      const ownerHash = "#agent/" + encodeURIComponent(peer.owner + "/" + local.key);
      await page.goto(base + "/ui" + ownerHash);
      await page.getByRole("heading", { name: peer.name + " agent", exact: true }).waitFor();
      const toggle = page.locator(original ? '.side-conversation-controls [data-side-conversation="focus"]' : "#task-focus-toggle");
      await toggle.waitFor();
      const focus = page.locator(original ? "[data-agent-focus]" : "#task-focus");
      if (width < 900) {
        assert.equal(await focus.isVisible(), false, "Phone Focus starts closed");
        await toggle.click();
      }
      await focus.waitFor();
      const checkbox = focus.getByRole("checkbox", { name: "Complete item: " + focusTitle(peer.name), exact: true });
      await checkbox.waitFor();
      const fileLink = focus.getByRole("link", { name: new RegExp(fileTitle) });
      const href = await fileLink.getAttribute("href");
      assert.ok(href.startsWith(ownerHash + "/attachment/"));
      assert.equal(decodeURIComponent(href.split("/").at(-1)), original ? peer.owner + "/" + file.id : file.id);
      const fileContents = page.getByText(content(peer.name), { exact: true }).filter({ visible: true });
      await fileLink.click();
      await fileContents.waitFor();
      assert.equal(new URL(page.url()).hash, ownerHash);
      async function returnFromPreview() {
        const dismiss = original ? page.locator('.side-conversation-controls [data-side-conversation="conversation"]') :
          page.getByRole("button", { name: "Close preview", exact: true });
        await dismiss.click();
        if (!await focus.isVisible()) await toggle.click();
        await focus.waitFor();
        assert.equal(new URL(page.url()).hash, ownerHash);
      }
      await returnFromPreview();
      assert.equal(await fileContents.isVisible(), false);

      await focus.getByRole("button", { name: "Open " + fileTitle + " in new panel", exact: true }).click();
      await fileContents.waitFor();
      await returnFromPreview();
      const downloaded = page.waitForEvent("download");
      await focus.getByRole("button", { name: "Download " + fileTitle, exact: true }).click();
      const artifact = await downloaded;
      assert.equal(await fs.readFile(await artifact.path(), "utf8"), content(peer.name));

      const ownerPath = "/servers/" + peer.owner;
      const writePath = ownerPath + peer.focusPath + (original ? "" : "/operation");
      const writesBefore = peer.requests.filter(entry => entry.method === "PUT" && entry.pathname === peer.focusPath).length;
      if (!original) peer.raceWrite();
      const saved = page.waitForResponse(response => new URL(response.url()).pathname === writePath &&
        response.request().method() === "PUT");
      await checkbox.click();
      const savedResponse = await saved;
      assert.equal(savedResponse.status(), 200);
      if (!original) {
        assert.equal(savedResponse.request().postDataJSON().operation.kind, "check");
        assert.equal((await savedResponse.json()).chainable_check, undefined);
        assert.equal(savedResponse.request().postDataJSON().sections, undefined);
        assert.equal(peer.requests.filter(entry => entry.method === "PUT" && entry.pathname === peer.focusPath).length, writesBefore + 2);
        assert.equal(peer.readFocus().sections[1].title, "Peer concurrent work");
      }
      assert.equal(peer.readFocus().revision, original ? 2 : 3);
      assert.equal(peer.readFocus().sections[0].items[0].completed, true);

      await focus.getByRole("heading", { name: "Completed", exact: true }).waitFor();
      if (!original) {
        await page.locator("#action-announcement").filter({ hasText: "Focus saved." }).waitFor();
        assert.equal(await focus.locator("[data-focus-status]").boundingBox(), null);
      }
      peer.seedRemovedReference();
      const readsBefore = peer.requests.filter(entry => entry.method === "GET" && entry.pathname === peer.focusPath).length;
      async function refreshFocus() {
        const refresh = focus.getByRole("button", { name: "Refresh Focus", exact: true });
        if (await refresh.isVisible()) await refresh.click();
        else {
          await focus.getByLabel("Focus actions", { exact: true }).click();
          await focus.getByRole("menuitem", { name: "Refresh Focus", exact: true }).click();
        }
      }
      await refreshFocus();
      if (!await checkbox.isVisible()) {
        const expand = focus.getByRole("button", { name: /Expand group/ }).first();
        if (await expand.isVisible()) await expand.click();
      }
      const missing = focus.getByRole("button", { name: new RegExp(missingTitle) });
      await missing.waitFor();
      assert.equal(await missing.isDisabled(), true);
      assert.match(await missing.textContent(), /Removed Focus file \(unavailable\)/);
      assert.equal(await focus.getByRole("link", { name: new RegExp(missingTitle) }).count(), 0);
      assert.equal(await focus.getByRole("button", { name: "Download " + missingTitle }).count(), 0);
      assert.ok(peer.requests.filter(entry => entry.method === "GET" && entry.pathname === peer.focusPath).length > readsBefore);
      assert.ok(peer.requests.some(entry => entry.pathname === "/attachments/" + file.id));
      assert.ok(peer.requests.some(entry => entry.pathname === file.blob_path));
      peer.failRead();
      await refreshFocus();
      await focus.getByRole("status").filter({ hasText: peer.name + " Focus temporarily unavailable." }).waitFor();
      await missing.waitFor();
      if (!original) {
        const actions = page.getByRole("group", { name: "Side Conversations", exact: true });
        const focusAction = actions.getByRole("button", { name: "Focus", exact: true });
        const summaryAction = actions.getByRole("link", { name: "Summary", exact: true });
        await focusAction.waitFor();
        await summaryAction.waitFor();
        const refreshed = page.waitForResponse(response => new URL(response.url()).pathname ===
          ownerPath + "/ui/fragments/agents/" + local.key && response.ok());
        peer.failRead(false);
        peer.publishSummary();
        await page.reload();
        assert.match(await (await refreshed).text(), new RegExp(peer.name + " refreshed summary"));
        await focusAction.waitFor();
        if (width < 900) await focusAction.click();
        await focus.waitFor();
        await focusAction.click();
        await focus.waitFor({ state: "hidden" });
        await focusAction.click();
        await focus.waitFor();
        assert.equal(await summaryAction.getAttribute("href"), ownerHash + "/summary/refreshed-summary");
        await summaryAction.click();
        await page.getByRole("region", { name: "Summary", exact: true })
          .getByText(peer.name + " refreshed summary", { exact: true }).waitFor();
        assert.equal(new URL(page.url()).hash, ownerHash + "/summary/refreshed-summary");
        console.log(width + "x" + height + " " + peer.name + " retained working Focus and Summary actions after Focus refresh and browser reload");
      }
      assert.ok(sameKeyRequests(peer.requests).every(entry => entry.authenticated));
      assert.equal(sameKeyRequests(other.requests).length, otherCount);
      console.log(width + "x" + height + " " + peer.name + " passed: owner Focus read/refresh/write" +
        (original ? "" : " and classic CAS retry") + ", same-ID file preview and download bytes, disabled missing file, owner 503, return to owner");
    }
    assert.deepEqual((await api(agentPath + "/focus")).focus, localFocus);
    assert.equal((await api("/attachments/" + file.id)).attachment.content, content("Local"));
    assert.ok(requests.every(entry => !peers.some(peer => entry.url.startsWith(peer.url + "/"))));
    const localDuplicatePaths = new Set([agentPath, agentPath + "/focus", "/ui/fragments" + agentPath,
      "/ui/fragments" + agentPath + "/focus", "/attachments/" + file.id, "/attachments/" + file.id + "/blob",
      "/ui/fragments/attachments/" + file.id]);
    assert.ok(requests.every(entry => !localDuplicatePaths.has(new URL(entry.url).pathname)));
    assert.deepEqual(errors, []);
    console.log(width + "x" + height + " isolation: local revision and document unchanged, zero browser requests to local duplicate or peer origin");
  } catch (error) {
    if (traceArchive) {
      console.error("Archive browser routes", archiveTrace);
      if (!page.isClosed()) console.error("Archive browser page", page.url(), await archivePage());
    }
    console.error("Browser Focus state", await page.locator("#task-focus, [data-agent-focus]").evaluateAll(panels =>
      panels.map(panel => ({ visible: Boolean(panel.getClientRects().length), heading: panel.querySelector("h2")?.textContent,
        status: panel.querySelector("[role=status]")?.textContent,
        paneHidden: panel.closest("[data-agent-pane]")?.hidden,
        checkbox: panel.querySelector('input[type=checkbox]')?.getAttribute("aria-label") }))));
    console.error("Browser signed routes", requests.filter(request => request.method === "POST" ||
      /focus|inquiries/.test(new URL(request.url).pathname)));
    console.error("Browser errors", errors, await page.locator("#task-agent-status").allTextContents());
    for (const peer of peers) {
      const unsupported = peer.requests.filter(entry => entry.unsupported).map(entry => entry.method + " " + entry.pathname);
      if (unsupported.length) console.error(peer.name + " unsupported routes", [...new Set(unsupported)]);
    }
    throw error;
  } finally {
    await context.close();
    await Promise.all(peers.map(peer => peer.stop()));
  }
}

async function checkRebuiltOwner(browser, broker, owner) {
  const headers = { Authorization: "Bearer " + owner.token };
  async function ownerAPI(route, method = "GET", data, status = 200) {
    const response = await fetch(owner.base + route, { method, headers: { ...headers, "Content-Type": "application/json" },
      body: JSON.stringify(data) });
    assert.equal(response.status, status);
    return response.json();
  }
  const { agent } = await ownerAPI("/agents", "POST", {
    project_key: "atlas", agent: "codex", template_key: "custom", name: "Rebuilt owner",
    prompt: "Check the peer export", start: false, client_request_id: randomUUID(),
  }, 201);
  const focusPath = "/agents/" + agent.key + "/focus";
  await ownerAPI(focusPath, "PUT", { revision: 0, sections: section("Rebuilt owner", []) });
  const context = await browserContext(browser, broker.base, 1440, 1000);
  try {
    const registered = await context.request.post(broker.base + "/servers", { data: {
      name: "Rebuilt owner", url: owner.base, token: owner.token,
    } });
    assert.equal(registered.status(), 201);
    const { server } = await registered.json();
    const page = await context.newPage();
    const focus = page.locator("#task-focus");
    await page.goto(broker.base + "/ui#agent/" + encodeURIComponent(server.key + "/" + agent.key));
    const saved = page.waitForResponse(response => new URL(response.url()).pathname ===
      "/servers/" + server.key + focusPath + "/operation" && response.request().method() === "PUT");
    await focus.getByRole("checkbox", { name: "Complete item: Rebuilt owner checklist" }).click();
    const response = await saved;
    assert.equal(response.status(), 200);
    assert.equal(response.headers()["x-tycho-owner-scoped"], undefined);
    assert.equal((await response.json()).chainable_check, true);
    await focus.getByRole("heading", { name: "Completed", exact: true }).waitFor();
    const { focus: stored } = await ownerAPI(focusPath);
    assert.equal(stored.revision, 2);
    assert.equal(stored.sections[0].completed, true);
    console.log("Rebuilt peer owner accepted the operation and persisted completion in its own state.");
  } finally {
    await context.close();
  }
}

const args = process.argv.slice(2);
const audit = args[0] === "--owner-audit";
const editOutage = args[0] === "--edit-outage";
const archiveUI = args[0] === "--archive-single" ? "single" :
  args[0] === "--archive-baseline" ? "baseline" :
  args[0] === "--archive-startup-interruption" ? "startup-interruption" :
  args[0] === "--delegation-links" ? "delegation" : args[0] === "--archive-ui";
const recovery = args[0] === "--peer-recovery";
if (audit || editOutage || archiveUI || recovery) args.shift();
run(args, async (browser, fixture, original) => {
  const worker = audit ? path.join(__dirname, "../fixtures/agent_panels_worker.rb") : undefined;
  const tls = recovery ? await makePeerTLS() : null;
  try {
    const modes = archiveUI === true ? [true, "single"] : [archiveUI];
    for (const mode of modes) {
      for (const [width, height] of [[1440, 1000], [390, 844]]) {
        await fixture(false, fixture => check(browser, fixture, original, width, height, audit, editOutage, mode, tls),
          1, worker, tls?.ca);
      }
    }
  } finally {
    if (tls) await tls.remove();
  }
  if (!original && !audit && !editOutage && !archiveUI && !recovery)
    await fixture(false, broker => fixture(true, owner => checkRebuiltOwner(browser, broker, owner)));
}).catch(error => { console.error(error); process.exitCode = 1; });
