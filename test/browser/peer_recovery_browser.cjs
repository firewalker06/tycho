const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");

async function makePeerTLS() {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "tnext-peer-tls-"));
  const ca = path.join(root, "ca.pem");
  const key = path.join(root, "key.pem");
  const cert = path.join(root, "cert.pem");
  const csr = path.join(root, "cert.csr");
  const caKey = path.join(root, "ca.key");
  const config = path.join(root, "server.ext");
  const openssl = args => execFileSync("openssl", args, { stdio: "ignore" });
  const remove = () => fs.rm(root, { recursive: true, force: true });
  try {
    openssl(["req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=Peer fixture CA",
      "-addext", "basicConstraints=critical,CA:TRUE", "-addext", "keyUsage=critical,keyCertSign", "-keyout", caKey, "-out", ca]);
    openssl(["req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=127.0.0.1", "-keyout", key, "-out", csr]);
    await fs.writeFile(config, "basicConstraints=critical,CA:FALSE\nextendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n");
    openssl(["x509", "-req", "-in", csr, "-CA", ca, "-CAkey", caKey, "-CAcreateserial", "-days", "1", "-extfile", config, "-out", cert]);
    return { ca, key: await fs.readFile(key), cert: await fs.readFile(cert), remove };
  } catch (error) {
    await remove();
    throw error;
  }
}

async function checkPeerRecovery({ page, context, fixture, base, api, peers, local, original, width, height, requests, errors }) {
  const [north, south] = peers;
  const owner = peer => "/servers/" + peer.owner;
  const agentPath = "/agents/" + local.key;
  const link = peer => base + "/ui#agent/" + encodeURIComponent(peer.owner + "/" + local.key);
  const saved = link(north);
  const shown = (target, text) => target.getByText(text, { exact: true }).filter({ visible: true }).first();

  await page.goto(saved);
  await shown(page, "North conversation").waitFor();
  const other = await context.newPage();
  other.on("request", request => requests.push({ method: request.method(), url: request.url() }));
  try {
    await other.goto(link(south));
    await shown(other, "South conversation").waitFor();
    await page.bringToFront();
    await page.goto(base + "/ui#settings");
    const row = original ? page.locator(".remote-server-list-item").filter({ hasText: "North" }) :
      page.locator(`[data-server-row="${north.owner}"]`);
    const menu = row.getByLabel("North actions", { exact: true });
    const select = label => row.getByRole(original ? "menuitem" : "button", { name: label, exact: true });
    await menu.click();
    await select("Edit token").click();
    const field = row.locator('input[name="token"]:visible');
    assert.equal(await field.getAttribute("type"), "password");
    assert.equal(await field.inputValue(), "");
    const replacement = north.rotateToken();
    const stale = await context.request.get(base + owner(north) + agentPath);
    assert.ok([401, 502].includes(stale.status()));
    await field.fill(replacement);
    const savedToken = page.waitForResponse(response => new URL(response.url()).pathname === owner(north) + "/credentials" &&
      response.request().method() === "POST");
    await row.getByRole("button", { name: original ? "Move token" : "Save token", exact: true }).click();
    assert.ok((await savedToken).ok());
    await field.waitFor({ state: "hidden" });
    const assertPrivate = async () => {
      const meta = await api("/servers/resources");
      assert.ok(![north.token, south.token, replacement].some(token => JSON.stringify(meta).includes(token)));
      const selected = meta.servers.find(server => server.key === north.owner);
      assert.ok(selected && !selected.instance);
    };
    await assertPrivate();
    assert.equal((await api(owner(north) + agentPath)).agent.key, local.key);
    assert.equal((await api(owner(south) + agentPath)).agent.key, local.key);

    const update = page.waitForResponse(response => response.request().method() === "POST" &&
      new URL(response.url()).pathname === owner(north) + "/update");
    await menu.click();
    await select("Update Tycho").click();
    const accept = original ? page.locator("[data-confirmation-accept]") :
      page.locator("[data-server-confirm] [data-server-confirm-action]");
    const offline = page.waitForResponse(async response => {
      const route = new URL(response.url()).pathname;
      if (original) return route === owner(north) + "/activity" && response.status() === 502;
      if (route !== "/servers" || !response.ok()) return false;
      const { servers } = await response.json().catch(() => ({}));
      return servers?.some(server => server.key === north.owner && ["stale", "offline"].includes(server.status));
    });
    await accept.click();
    assert.ok((await update).ok());
    for (let index = 0; index < 60; index++) {
      const unavailable = await context.request.get(base + owner(north) + agentPath);
      if (unavailable.status() === 502) break;
      assert.equal(index < 59, true, "North listener did not go offline");
      await delay(100);
    }
    await offline;
    await other.reload();
    await shown(other, "South conversation").waitFor();
    await north.restart();
    await page.bringToFront();
    if (original) await shown(page, "North updated and restarted").waitFor();
    else await page.locator("#action-announcement").filter({ hasText: "North updated and reconnected." }).waitFor();
    assert.equal(new URL(page.url()).hash, "#settings");
    await page.goto(saved);
    if (original) {
      await page.getByRole("heading", { name: "North agent", exact: true }).waitFor();
      // The original keeps the open tab's latest conversation snapshot in memory.
      await page.reload();
    }
    await shown(page, "North after fixture update").waitFor();
    assert.equal(page.url(), saved);
    await fixture.restart(fixture.token);
    await page.reload();
    await shown(page, "North after fixture update").waitFor();
    await assertPrivate();
    assert.equal(page.url(), saved);
    const updates = north.requests.filter(request => request.method === "POST" && request.pathname === "/update");
    assert.equal(updates.length, 1);
    assert.ok(updates[0].replacement && updates[0].tls);
    assert.ok(north.requests.some(request => request.pathname === agentPath && request.replacement && request.tls));
    assert.ok(north.requests.some(request => request.pathname === agentPath && !request.authenticated && request.tls));
    assert.ok(south.requests.every(request => request.authenticated && !request.replacement));
    assert.ok(!south.requests.some(request => request.pathname === "/update"));
    assert.ok(requests.every(request => !peers.some(peer => request.url.startsWith(peer.url + "/"))));
    assert.ok(!requests.some(request => {
      const route = new URL(request.url).pathname;
      return route === agentPath || route.startsWith(agentPath + "/");
    }));
    assert.deepEqual(errors, []);
    console.log(width + "x" + height + " TLS replacement, North-only update, actual downtime, legacy reconnect and saved-route reload passed");
  } finally {
    await other.close();
  }
}

module.exports = { makePeerTLS, checkPeerRecovery };
