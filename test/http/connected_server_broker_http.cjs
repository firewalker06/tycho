const { readSetting, writeCatalog, writeSetting } = require("../support/local_state.cjs");
const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");

async function originalPeer(name, token, legacy = false) {
  const requests = [];
  const project = { key: "atlas", name, path: "/fixture/atlas" };
  const agent = { key: "shared-agent", name, project_key: "atlas" };
  const bytes = Buffer.from([3, 0, 255, 170]);
  const server = http.createServer((req, res) => {
    requests.push({ path: req.url, method: req.method, valid: req.headers.authorization === "Bearer " + token });
    const json = (status, value) => {
      res.writeHead(status, { "Content-Type": "application/json" }).end(JSON.stringify(value));
    };
    if (req.headers.authorization !== "Bearer " + token) return json(401, { error: "Unauthorized" });
    const route = new URL(req.url, "http://127.0.0.1");
    if (route.pathname === "/resources" && !legacy) {
      return json(200, { schema_version: 1, agents: [agent], projects: [project] });
    }
    if (route.pathname === "/agents") return json(200, { agents: [agent] });
    if (route.pathname === "/projects") return json(200, { projects: [project] });
    if (route.pathname === "/agents/archived") {
      return json(200, { agents: [agent], q: route.searchParams.get("q") });
    }
    if (route.pathname === "/agents/shared-agent") return json(200, { agent });
    if (route.pathname === "/agents/shared-agent/conversation") {
      return json(200, { conversation: Array.from({ length: 75 }, (_, index) => ({
        kind: "message", role: "assistant", content: `${name} history ${index}`,
      })) });
    }
    if (route.pathname === "/attachments/duplicate") return json(200, { attachment: { id: "duplicate", title: name } });
    if (route.pathname === "/attachments/duplicate/blob") {
      return res.writeHead(200, { "Content-Type": "application/octet-stream" }).end(bytes);
    }
    if (route.pathname === "/projects/atlas" && req.method === "PATCH") {
      let body = "";
      req.on("data", chunk => body += chunk);
      return req.on("end", () => {
        project.name = JSON.parse(body).name;
        json(200, { project });
      });
    }
    if (route.pathname === "/projects/atlas") return json(200, { project });
    if (route.pathname === "/agents/shared-agent/start") return json(409, { error: name + " is busy" });
    return json(404, { error: "Fixture route unavailable" });
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  return { server, requests, url: "http://127.0.0.1:" + server.address().port, bytes };
}

async function run() {
  const [mode, input] = process.argv.slice(2);
  assert.ok(["--ruby", "--binary"].includes(mode) && input, "Use --ruby RUBY_PATH or --binary BINARY_PATH");
  const tokenA = "a";
  const tokenB = randomUUID();
  const browserToken = randomUUID();
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-peer-broker-")));
  const [first, second] = await Promise.all([originalPeer("First peer", tokenA), originalPeer("Second peer", tokenB, true)]);
  writeCatalog(path.join(root, "catalog.json"), JSON.stringify({ projects: [] }), { mode: 0o600 });
  fs.writeFileSync(path.join(root, "remote-token"), browserToken, { mode: 0o600 });
  writeSetting(path.join(root, "connected-servers.json"), JSON.stringify({ peers: [
    { key: "first", url: first.url, name: "First peer", icon: "server", token_env: "TNEXT_TEST_PEER_A", token: "old-inline" },
    { key: "second", url: second.url, name: "Second peer", icon: "computer", token: tokenB },
  ] }), { mode: 0o600 });
  const child = spawn(path.resolve(input), mode === "--ruby" ? [path.resolve(__dirname, "../../app/server.rb")] : [], {
    cwd: root, env: { HOME: root, PATH: "/usr/bin:/bin", TNEXT_STATE_DIR: root, TNEXT_PORT: "0", TNEXT_TEST_PEER_A: tokenA },
    stdio: ["ignore", "pipe", "inherit"],
  });
  const stopped = once(child, "exit");
  try {
    let text = "";
    let address;
    for await (const chunk of child.stdout) {
      text += chunk;
      address = text.match(/Tycho Next listening on (http:\/\/127\.0\.0\.1:\d+)/)?.[1];
      if (address) break;
    }
    assert.ok(address, "Broker did not start");
    const request = (route, method = "GET", body, override) => {
      const headers = { Authorization: "Bearer " + browserToken };
      if (body) headers["Content-Type"] = "application/json";
      if (override) headers["X-Tycho-Remote-Server-Token"] = override;
      return fetch(address + route, { method, headers, body: body && JSON.stringify(body), signal: AbortSignal.timeout(5000) });
    };
    const read = async route => (await request(route)).json();
    let catalog;
    for (let index = 0; index < 60; index++) {
      catalog = await read("/servers/resources");
      if (catalog.servers?.slice(1).every(peer => peer.status === "online")) break;
      await delay(100);
    }
    assert.deepEqual(catalog.servers.map(server => server.status), ["online", "online", "online"]);
    assert.deepEqual(catalog.servers.slice(1).map(server => server.agents[0].key), ["shared-agent", "shared-agent"]);
    assert.equal((await read("/servers/first/agents/shared-agent")).agent.name, "First peer");
    assert.equal((await read("/servers/second/agents/shared-agent")).agent.name, "Second peer");
    const history = "/servers/second/ui/fragments/agents/shared-agent";
    const firstPage = await (await request(history)).text();
    const cursor = /data-first="25" data-end="75" data-first-version="([a-f0-9]+)"/.exec(firstPage);
    assert(cursor);
    assert(firstPage.includes("Second peer history 25") && !firstPage.includes("First peer history"));
    const older = await request(history + "?before=25&version=" + cursor[1]);
    assert.equal(older.status, 200);
    const olderHTML = await older.text();
    assert(olderHTML.includes('data-first="0" data-end="25"') && olderHTML.includes("Second peer history 0"));
    assert.equal((await request(history + "?before=25&version=stale")).status, 409);
    const archive = await read("/servers/second/agents/archived?q=one%2Btwo");
    assert.equal(archive.q, "one+two", JSON.stringify({ archive, seen: second.requests.slice(-5) }));
    assert.equal(archive.agents[0].name, "Second peer");
    const binary = await request("/servers/second/attachments/duplicate/blob");
    assert.equal(binary.headers.get("X-Content-Type-Options"), "nosniff");
    assert.deepEqual(Buffer.from(await binary.arrayBuffer()), second.bytes);
    assert.equal((await read("/servers/first/attachments/duplicate")).attachment.title, "First peer");
    assert.equal((await read("/servers/second/attachments/duplicate")).attachment.title, "Second peer");
    const error = await request("/servers/second/agents/shared-agent/start", "POST", {});
    assert.equal(error.status, 409);
    assert.equal((await error.json()).error, "Second peer is busy");
    assert.equal((await request("/servers/first/projects/atlas", "PATCH", { name: "Saved at first" }, tokenB)).status, 200);
    assert.equal((await read("/servers/first/projects/atlas")).project.name, "Saved at first");
    assert.equal((await read("/servers/second/projects/atlas")).project.name, "Second peer");
    assert.equal((await request("/servers/second/projects/atlas", "GET", undefined, tokenA)).status, 502);
    assert.equal((await request("/servers/second/credentials", "POST", { token: tokenB })).status, 200);
    assert.equal((await request("/servers/first/credentials", "POST", { token: tokenB })).status, 409);
    const privateState = JSON.parse(readSetting(path.join(root, "connected-servers.json")));
    assert.equal(privateState.peers[1].token, undefined);
    const publicState = JSON.stringify(await read("/servers/resources"));
    for (const token of [tokenB, browserToken, "old-inline"]) assert.equal(publicState.includes(token), false);
    assert.ok(first.requests.every(request => request.valid));
    assert.deepEqual(second.requests.filter(request => !request.valid).map(request => request.path), ["/projects/atlas"]);
    assert.ok(second.requests.some(request => request.path === "/agents"));
    console.log("PASS configured-peer broker: owner-scoped agents and history, stale history rejected, archive query, attachment metadata and bytes, saved project edit, visible conflict, credential precedence, inline promotion and legacy catalog fallback");
  } finally {
    child.kill();
    await stopped;
    for (const peer of [first, second]) {
      peer.server.closeAllConnections();
      await new Promise(resolve => peer.server.close(resolve));
    }
    fs.rmSync(root, { recursive: true, force: true });
  }
}

run().catch(error => { console.error(error); process.exitCode = 1; });
