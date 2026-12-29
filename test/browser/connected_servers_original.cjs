const assert = require("node:assert/strict");
const http = require("node:http");
const { once } = require("node:events");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");
const { run, browserContext } = require("./original_access.cjs");

async function probe(browser, fixture, width, height) {
  const token = randomUUID();
  const requests = [];
  const peer = http.createServer((req, res) => {
    requests.push(req.url);
    res.setHeader("Content-Type", "application/json");
    if (req.headers.authorization !== "Bearer " + token) {
      res.writeHead(401).end(JSON.stringify({ error: "Unauthorized" }));
      return;
    }
    const project = { key: "atlas", name: "Peer Atlas", path: "/fixture/atlas",
      agent_count: 1, unread_agent_count: 0, running_agent_count: 0 };
    const agent = { key: "fixture-agent", project_key: "atlas", name: "Fixture peer agent", status: "idle" };
    const payloads = {
      "/resources": { schema_version: 1, build: { version: "0.0.fixture" },
        server: { update: { available: true } }, agents: [agent], projects: [project] },
      "/agents": { agents: [agent] },
      "/activity": { schema_version: 1, revision: 1, ready: true, unread_count: 0, agents: [agent] },
      "/projects": { projects: [project] }, "/projects/atlas": { project },
    };
    res.writeHead(payloads[req.url] ? 200 : 404).end(JSON.stringify(payloads[req.url] || { error: "Fixture route unavailable" }));
  });
  peer.listen(0, "127.0.0.1");
  await once(peer, "listening");
  const peerUrl = "http://127.0.0.1:" + peer.address().port;
  const context = await browserContext(browser, fixture.base, width, height);
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(15000);
    await page.goto(fixture.base + "/ui#settings");
    await page.locator("#settings-servers").waitFor();
    await page.getByLabel("Server actions", { exact: true }).click();
    await page.locator("[data-toggle-server-form]").click();
    const form = page.locator("#server-connection-form");
    await form.locator("[name=name]").fill("Fixture Peer");
    const rejected = await fetch(fixture.base + "/servers", { method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ name: "Fixture Peer", url: "ftp://127.0.0.1/" }),
    });
    assert.equal(rejected.status, 400);
    assert.equal(await form.locator("[name=token]").getAttribute("type"), "password");
    const cancelToggle = page.locator("[data-toggle-server-form]");
    if (!await cancelToggle.isVisible()) await page.getByLabel("Server actions", { exact: true }).click();
    await cancelToggle.click();
    await form.waitFor({ state: "detached" });
    const post = (route, body) => fetch(fixture.base + route, {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
    });
    const registration = await post("/servers", { name: "Fixture Peer", url: peerUrl, token });
    assert.equal(registration.ok, true);
    const { server: configured } = await registration.json();
    const route = "/servers/" + configured.key;
    assert.equal((await post(route + "/credentials", { token })).ok, true);
    assert.equal((await post(route + "/resources/refresh", { force: true })).status, 202);
    let catalog, remote;
    for (let index = 0; index < 60; index++) {
      catalog = await (await fetch(fixture.base + "/servers/resources")).json();
      remote = catalog.servers.find(server => !server.local);
      if (remote.status === "online") break;
      await delay(150);
    }
    assert.equal(remote.status, "online");
    await page.reload();
    const row = page.locator(".remote-server-list-item").filter({ hasText: "Fixture Peer" });
    await row.getByText("Online", { exact: true }).waitFor();
    assert.equal(remote.projects[0].key, "atlas");
    assert.equal(remote.version, "0.0.fixture");
    assert.equal(JSON.stringify(catalog).includes(token), false);
    const proxied = await fetch(fixture.base + "/servers/" + remote.key + "/projects/atlas");
    assert.equal((await proxied.json()).project.name, "Peer Atlas");
    await row.getByLabel("Fixture Peer actions", { exact: true }).click();
    for (const label of ["Refresh", "Edit identity", "Edit token", "Forget cached data", "Remove server", "Update Tycho"])
      await page.getByRole("menuitem", { name: label, exact: true }).waitFor();
    await page.goto(fixture.base + "/ui#agents");
    const peerAgent = page.getByText("Fixture peer agent", { exact: true }).first();
    await peerAgent.waitFor();
    if (width <= 640) {
      await page.getByLabel("Agent list actions", { exact: true }).click();
      await page.locator('[data-agent-server-choice=""]').waitFor();
      await page.locator(`[data-agent-server-choice="${remote.key}"]`).click();
    } else {
      const filter = page.getByRole("combobox", { name: "Filter by server" });
      await filter.waitFor();
      assert.equal(await filter.locator("option").first().textContent(), "All servers");
      await filter.selectOption(remote.key);
    }
    await peerAgent.waitFor();
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    const forbidden = await fetch(fixture.base + "/servers/" + remote.key + "/proxy/server/restart", { method: "POST" });
    assert.equal(forbidden.ok, false);
    console.log(width + "x" + height + " reference: add form and cancel, public registration/invalid URL, Online, identity/token/refresh/forget/remove/update menus, combined catalog, owner project read, restart proxy refused; peer saw " + [...new Set(requests)].join(", "));
  } finally {
    await context.close();
    peer.closeAllConnections();
    await new Promise(resolve => peer.close(resolve));
  }
}

run(process.argv.slice(2), async (browser, fixture) => {
  for (const [width, height] of [[1440, 1000], [390, 844]])
    await fixture(false, sample => probe(browser, sample, width, height));
}).catch(error => { console.error(error); process.exitCode = 1; });
