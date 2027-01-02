const assert = require("node:assert/strict");
const { setTimeout: delay } = require("node:timers/promises");

async function checkPeerDelegation({ page, base, api, peers, local, original, width, height, requests, errors }) {
  const [north, south] = peers;
  const ownerPath = peer => "/servers/" + peer.owner;
  const qualification = (peer, key) => peer.owner + "/" + key;
  const agentHash = (peer, key = local.key) => "#agent/" + encodeURIComponent(qualification(peer, key));
  const report = text => console.log(`${width}x${height} ${text}`);
  const detail = "/agents/" + local.key;
  const childDetail = "/agents/" + north.childKey;
  const archive = ownerPath(north) + "/agents/archive";
  const preview = await api(archive + "/preview", "POST", { keys: [local.key] });
  assert.deepEqual(preview.scope.member_keys.sort(), [local.key, north.childKey].sort());
  assert.equal((await api(archive, "POST", { keys: [local.key], expected_descendant_scope: preview.scope,
    expected_work_states: { [local.key]: preview.agents.find(agent => agent.key === local.key).archive_work_token },
  })).archive_count, 1);
  await api(ownerPath(north) + "/resources/refresh", "POST", { force: true }, [202]);
  for (let attempt = 0; ; attempt++) {
    const { servers } = await api("/servers/resources");
    const snapshot = servers.find(server => server.key === north.owner);
    if (snapshot.agents.some(agent => agent.key === north.childKey) &&
        !snapshot.agents.some(agent => agent.key === local.key)) break;
    assert.ok(attempt < 50, "The North catalog did not reflect the archived relationship");
    await delay(100);
  }
  const { agent: child } = await api(ownerPath(north) + childDetail);
  assert.equal(child.delegation.parent.agent_key, local.key);
  assert.equal(child.delegation.parent.state, "archived");
  assert.equal(child.delegation.parent.server_id, north.identity);
  const southBefore = (await api(ownerPath(south) + detail)).agent;
  assert.equal(southBefore.key, local.key);
  assert.equal(southBefore.archived, false);
  report("North's child retained its archived parent reference. South's same-key agent stayed active.");

  await page.goto(base + "/ui#agents");
  if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
  await page.locator(original ? "#header-mark" : "#agent-switcher-trigger").click();
  const panel = page.locator(original ? "#unread-agents-panel" : "#agent-switcher");
  const keyAttr = original ? "data-open-agent" : "data-switcher-agent";
  const rows = panel.locator(`[${keyAttr}]`);
  const row = key => panel.locator(`[${keyAttr}="${key}"]`);
  await panel.getByRole("searchbox").fill("North archive child");
  const source = row(qualification(north, north.childKey));
  await source.waitFor();
  if (!original) {
    const status = source.locator(".switcher-status-icon");
    await status.locator("svg").waitFor();
    assert.equal(await status.getAttribute("data-status"), "unknown");
    assert.equal(await status.getAttribute("aria-label"), "Unknown status");
    assert.equal(await source.locator(".catalog-harness").count(), 0);
    await source.getByRole("img", { name: "Subagent" }).waitFor();
    const before = await status.innerHTML();
    await source.focus();
    north.publishChildActivity({ status: "running", running: true, unread: true, scheduled: true });
    await api(ownerPath(north) + "/resources/refresh", "POST", { force: true }, [202]);
    await source.getByRole("img", { name: "Scheduled agent" }).waitFor();
    assert.equal(await status.getAttribute("data-status"), "running");
    assert.notEqual(await status.innerHTML(), before);
    assert.equal(await status.getAttribute("aria-label"), "Running, Unread");
    assert(await source.evaluate(el => el === document.activeElement));
  }
  const showLinks = original ? source.locator("[data-show-linked-agents]") :
    panel.getByRole("button", { name: "Show linked agents for North archive child", exact: true });
  assert.equal(await showLinks.count(), 1, "The North child must expose its historical relationship in the switcher");
  await showLinks.click();
  const target = row(qualification(north, local.key));
  await target.waitFor();
  assert.deepEqual(await rows.evaluateAll((nodes, attr) => nodes.map(node => node.getAttribute(attr)), keyAttr),
    [qualification(north, local.key)]);
  assert.match(await target.innerText(), /North agent/);
  if (!original) {
    assert.equal(await target.locator(".switcher-status-icon").getAttribute("data-status"), "archived");
    assert.equal(await target.locator(".switcher-status-icon").getAttribute("aria-label"), "Archived");
  }
  report("The linked list contains only North's owner-qualified parent.");
  const detailPath = ownerPath(north) + (original ? detail : "/ui/fragments" + detail);
  const [response] = await Promise.all([
    page.waitForResponse(response => new URL(response.url()).pathname === detailPath),
    // The pinned click handler closes the switcher before it resolves an archive-only target.
    original ? panel.getByRole("searchbox").press("Enter") : target.click(),
  ]);
  assert.equal(response.status(), 200);
  await page.waitForURL(url => url.hash === agentHash(north));
  const archived = original ? "This is read-only history. Delegation links and callbacks remain available." : "Archived session.";
  await page.getByText(archived, { exact: true }).waitFor();
  await page.getByText("North conversation", { exact: true }).waitFor();
  assert.equal(await page.getByText("South conversation", { exact: true }).count(), 0);
  report("The switcher selected North, kept its owner in the address, and opened the archived Conversation with HTTP 200.");

  await page.goto(base + "/ui" + agentHash(south));
  await page.getByText("South conversation", { exact: true }).waitFor();
  assert.equal(new URL(page.url()).hash, agentHash(south));
  assert.equal(await page.getByText(archived, { exact: true }).count(), 0);
  assert.deepEqual((await api(ownerPath(south) + detail)).agent, southBefore);
  assert.equal((await api(detail)).agent.archived, false);
  assert.deepEqual(north.requests.filter(request => request.archiveKeys).map(request => request.archiveKeys), [[local.key]]);
  assert.equal(south.requests.filter(request => request.method !== "GET").length, 0);
  assert.ok(requests.every(request => !peers.some(peer => request.url.startsWith(peer.url + "/"))));
  assert.deepEqual(errors, []);
  report("South opened its own active Conversation. Its record stayed unchanged, and the local copy stayed active.");
}

module.exports = { checkPeerDelegation };
