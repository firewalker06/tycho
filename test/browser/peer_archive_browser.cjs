const assert = require("node:assert/strict");
const { setTimeout: delay } = require("node:timers/promises");

async function openArchiveEntry(page, url, original) {
  const response = await page.goto(url);
  assert.equal(response?.status(), 200, "The archive entry document must load");
  assert.equal(page.url(), url);
  if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
  else await page.locator("html[data-shell-script-ready] #app:not([hidden])").waitFor();
}

async function checkArchiveStartupInterruption({ page, base, api, peers, recordEntry }) {
  const url = base + "/ui#agents";
  const catalog = address => address.pathname === "/ui/fragments/catalog" && address.searchParams.get("view") === "agents";
  const disconnect = route => route.abort("connectionreset");
  const filter = page.getByRole("combobox", { name: "Filter by server", exact: true });
  await page.route(catalog, disconnect);
  const failed = page.waitForEvent("requestfailed", { predicate: request => catalog(new URL(request.url())) });
  await openArchiveEntry(page, url, false);
  assert.match((await failed).failure().errorText, /ERR_CONNECTION_RESET/);
  await page.getByText("Agents unavailable", { exact: true }).waitFor();
  assert.equal(await filter.isVisible(), false);
  const ready = await api("/ui/fragments/catalog?view=agents");
  assert.equal(ready.server_options.visible, true);
  assert.ok(peers.every(peer => ready.servers.some(server => server.key === peer.owner && server.status === "online")));
  await recordEntry();

  await page.unroute(catalog, disconnect);
  const restored = page.waitForResponse(response => catalog(new URL(response.url())) && response.ok());
  await page.locator("#catalog-retry").click();
  assert.equal((await (await restored).json()).server_options.visible, true);
  await filter.selectOption(peers[0].owner);
  await page.getByRole("link", { name: "North agent", exact: true }).waitFor();
  console.log("The browser catalog connection reset hid the filter while the broker catalog still returned both owners. Retry restored North in the same page.");
}

async function checkPeerArchive({ page, base, api, peers, local, file, original, width, height, requests, errors, baseline, recordEntry }) {
  const [north, south] = peers;
  const peerPath = peer => "/servers/" + peer.owner;
  const agentPath = "/agents/" + local.key;
  const scopedKey = (peer, key = local.key) => peer.owner + "/" + key;
  const report = text => console.log(width + "x" + height + " " + text);
  const button = name => page.getByRole("button", { name, exact: true });
  const phone = width <= 640;
  const originalPhone = original && phone;
  const phoneMenu = page.getByLabel("Agent list actions", { exact: true });
  const menu = phone ? phoneMenu : original ? page.locator(".agent-bulk-select-button:visible") :
    page.locator("#agent-catalog-actions > summary");
  const archiveAction = page.locator(original ? "[data-run-bulk-archive]:visible" : '[data-lifecycle="preview"]:visible').first();
  const confirm = page.locator(original ? "[data-confirmation-accept]" : '#agent-archive-confirmation button[type="submit"]');
  const cancel = page.locator(original ? "[data-confirmation-cancel]" : '#agent-archive-confirmation [data-lifecycle="cancel"]');
  const selected = key => page.locator(original ? `[data-select-agent="${key}"]:visible` : `[data-agent-select][value="${key}"]:visible`);

  async function phoneAction(action) {
    for (let attempt = 0; attempt < 3 && !await action.isVisible(); attempt++) await phoneMenu.press("Enter");
    await action.click();
  }

  async function startSelection() {
    if (originalPhone) {
      await phoneAction(page.locator("[data-toggle-bulk-archive]:visible").first());
    } else if (original) {
      await menu.click();
    } else {
      await button("Select agents").click();
    }
  }

  async function filter(key) {
    if (originalPhone) {
      await phoneAction(page.locator(`[data-agent-server-choice="${key}"]:visible`));
    } else {
      await page.getByRole("combobox", { name: "Filter by server", exact: true }).selectOption(key);
    }
  }

  async function openArchive() {
    if (originalPhone) return phoneAction(archiveAction);

    for (let attempt = 0; attempt < 3 && !await archiveAction.isVisible(); attempt++) await menu.click();
    await archiveAction.click();
  }

  await openArchiveEntry(page, base + "/ui#agents", original);
  await filter(north.owner);
  await recordEntry();

  if (original) {
    const first = await api(peerPath(north) + "/agents/archived?per_page=25&page=1");
    const second = await api(peerPath(north) + "/agents/archived?per_page=25&page=2");
    assert.deepEqual([first.agents.length, second.agents.length], [25, 2]);
    assert.ok([...first.agents, ...second.agents].every(row => row.name.startsWith("North ")));
    report("original broker archive pages returned 25 and 2 North records");
  } else {
    const archiveRequests = () => north.requests.filter(request => request.pathname === "/agents/archived");
    assert.equal(archiveRequests().length, 0);
    // The classic owner ignores sort parameters. The host must keep its
    // archive-date order across the boundary even with an old saved sort.
    await page.locator(".project-sort summary").click();
    await page.getByRole("radio", { name: "Agents oldest update" }).check();
    await button("Archived").click();
    assert.equal(await page.locator(".project-sort").isVisible(), false);
    const archivedRows = page.locator("#catalog-results .catalog-agent > a");
    await page.getByText("Page 1 · 25 agents shown · Newest first").waitFor();
    assert.equal(await archivedRows.count(), 25);
    const names = await archivedRows.evaluateAll(rows => rows.map(row => row.getAttribute("aria-label")));
    await button("Next").click();
    await page.getByText("Page 2 · 2 agents shown · Newest first").waitFor();
    assert.equal(await archivedRows.count(), 2);
    names.push(...await archivedRows.evaluateAll(rows => rows.map(row => row.getAttribute("aria-label"))));
    assert.deepEqual(names, Array.from({ length: 27 }, (_, index) => "North Archive " + (index + 1)));
    assert.ok((await archivedRows.evaluateAll(nodes => nodes.map(node => decodeURIComponent(node.hash))))
      .every(hash => hash.startsWith("#agent/" + north.owner + "/")));
    assert.deepEqual(archiveRequests().map(request => request.page), ["1", "2"]);
    assert.ok(archiveRequests().every(request => request.authenticated));
    await button("Agents").click();
    await button("Select agents").waitFor();
    await button("Archived").click();
    await page.getByText("Page 2 · 2 agents shown · Newest first").waitFor();
    assert.equal(archiveRequests().length, 2);
    await button("Previous").click();
    await page.getByText("Page 1 · 25 agents shown · Newest first").waitFor();
    assert.deepEqual(archiveRequests().map(request => request.page), ["1", "2", "1"]);
    assert.ok(!south.requests.some(request => request.pathname === "/agents/archived"));
    await button("Agents").filter({ visible: true }).click();
    await page.locator(".project-sort summary").click();
    await page.getByRole("radio", { name: "Agents latest update" }).check();
    report("loaded North archive pages in the ledger with zero South archive requests");
  }

  await startSelection();
  await selected(scopedKey(north)).check();
  if (original) {
    if (!originalPhone) {
      await filter("");
      await filter(north.owner);
    }
  } else {
    north.publishName();
    await api(peerPath(north) + "/resources/refresh", "POST", {}, [202]);
    await page.getByRole("link", { name: "North agent refreshed", exact: true }).waitFor();
    assert.equal(await page.getByRole("combobox", { name: "Filter by server", exact: true }).inputValue(), north.owner);
    assert.equal(page.url(), base + "/ui#agents");
  }
  assert.equal(await selected(scopedKey(north)).isChecked(), true);

  const archiveWrites = () => requests.filter(request => request.method === "POST" &&
    /(?:\/agents\/archive|\/agents\/archive-review\/confirm)$/.test(new URL(request.url).pathname));
  const peerWrites = peer => peer.requests.filter(request => request.method === "POST" && request.pathname === "/agents/archive");
  const ledger = async (prefix, key) => {
    const entries = await api(prefix + "/agents/archived?per_page=25&page=1");
    return entries.agents.some(agent => agent.key === key);
  };
  async function clickConfirm() {
    const confirmed = page.waitForResponse(response => response.request().method() === "POST" &&
      /(?:\/agents\/archive|\/agents\/archive-review\/confirm)$/.test(new URL(response.url()).pathname));
    await confirm.click();
    return confirmed;
  }

  if (baseline) {
    await filter("");
    await selected(scopedKey(south)).check();
    await openArchive();
    await page.getByText("Select agents on one server before archiving.", { exact: true }).waitFor();
    assert.equal(archiveWrites().length, 0);
    assert.ok(!await ledger(peerPath(north), local.key) && !await ledger(peerPath(south), local.key));
    report("previous full Spinel binary refused a mixed selection with zero archive writes");
    return;
  }

  await filter("");
  await selected(local.key).check();
  await selected(scopedKey(south)).check();
  await openArchive();
  await confirm.waitFor();
  if (!original) {
    const review = page.locator("#agent-archive-confirmation");
    for (const owner of ["Host", "North", "South"]) await review.getByRole("heading", { name: owner, exact: true }).waitFor();
    await review.getByText("North archive child", { exact: true }).waitFor();
  }
  await cancel.click();
  await confirm.waitFor({ state: "hidden" });
  assert.equal(archiveWrites().length, 0);
  for (const peer of peers) {
    assert.equal(peerWrites(peer).length, 0);
    assert.equal(await ledger(peerPath(peer), local.key), false);
    assert.equal(await selected(scopedKey(peer)).isChecked(), true);
  }
  assert.equal(await ledger("", local.key), false);
  assert.equal(await selected(local.key).isChecked(), true);
  report("Cancel kept all three owner-qualified copies active with zero archive writes");

  south.openInquiry();
  await openArchive();
  await confirm.waitFor();
  await page.getByLabel("Ignore unanswered questions", { exact: true }).uncheck();
  await page.getByLabel(/Archive all descendants/).uncheck();
  const choicesResponse = await clickConfirm();
  if (!original) {
    await page.getByText(/Kept active on South/).waitFor();
    const result = await choicesResponse.json();
    assert.deepEqual(result.archived.map(item => [item.server_key, item.agent_key]).sort(),
      [["local", local.key], [north.owner, local.key]].sort());
    const active = page.locator("#catalog-results");
    await active.getByRole("link", { name: "North agent refreshed", exact: true }).waitFor({ state: "hidden" });
    await active.getByRole("link", { name: "North archive child", exact: true }).waitFor();
    await active.getByRole("link", { name: "South agent", exact: true }).waitFor();
  }
  for (let attempt = 0; attempt < 40; attempt++) {
    if (await ledger("", local.key) && await ledger(peerPath(north), local.key)) break;
    assert.ok(attempt < 39, "The Host and North archive receipts did not reach the ledgers");
    await delay(100);
  }
  assert.equal(await ledger(peerPath(south), local.key), false);
  assert.equal(await ledger(peerPath(north), north.childKey), false);
  assert.equal(peerWrites(south).length, 0);
  assert.deepEqual(peerWrites(north).map(request => request.archiveKeys), [[local.key]]);
  report("choices archived the Host and North copies and kept the South inquiry and North descendant active");

  const { agent: later } = await api("/agents", "POST", { project_key: "atlas", agent: "codex", template_key: "custom",
    name: "Local partial archive", prompt: "Local partial archive", start: false }, [201]);
  await page.reload();
  if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
  await filter("");
  await startSelection();
  await selected(later.key).check();
  await selected(scopedKey(north, north.childKey)).check();
  await selected(scopedKey(south)).check();
  await openArchive();
  await confirm.waitFor();
  await south.stop();
  const partialResponse = await clickConfirm();
  if (!original) {
    await page.locator("#agent-bulk-result").filter({ hasText: "South" }).waitFor();
    assert.equal(await selected(scopedKey(south)).isChecked(), true);
    const result = await partialResponse.json();
    assert.deepEqual(result.archived.map(item => [item.server_key, item.agent_key]).sort(),
      [["local", later.key], [north.owner, north.childKey]].sort());
    assert.deepEqual(result.failed_keys, [scopedKey(south)]);
  }
  for (let attempt = 0; attempt < 40; attempt++) {
    if (await ledger("", later.key) && await ledger(peerPath(north), north.childKey)) break;
    assert.ok(attempt < 39, "The successful receipts from the partial archive did not reach the ledgers");
    await delay(100);
  }
  let duringOutage;
  if (!original) {
    const reads = () => requests.filter(request => {
      const url = new URL(request.url);
      return url.pathname === "/ui/fragments/catalog" && url.searchParams.get("archived") === "true";
    }).length;
    const peerReads = () => north.requests.filter(request => request.pathname === "/agents/archived").length;
    const warning = page.locator("#catalog-status").filter({ hasText: "South" });
    const retry = page.locator("#catalog-retry");
    const before = [reads(), peerReads()];
    await button("Archived").click();
    await page.getByRole("link", { name: later.name, exact: true }).waitFor();
    await warning.waitFor();
    await retry.waitFor();
    await delay(3500);
    assert.deepEqual([reads(), peerReads()], before.map(count => count + 1), "Idle partial page");
    ({ agent: duringOutage } = await api("/agents", "POST", { project_key: "atlas", agent: "codex",
      template_key: "custom", name: "Weekly report", prompt: "Weekly report", start: false }, [201]));
    await api("/agents/" + duringOutage.key + "/archive", "POST", {}, [200]);
    const reportLink = page.getByRole("link", { name: duringOutage.name, exact: true });
    await reportLink.waitFor();
    report("Partial page after local archive. Catalog reads " + (reads() - before[0]) +
      ", North reads " + (peerReads() - before[1]) + ", visible new links " + await reportLink.count());
    assert.deepEqual([reads(), peerReads()], before.map(count => count + 2), "One replacement page");
    assert.equal(await reportLink.count(), 1);
    assert.ok(await warning.isVisible() && await retry.isVisible());
    await delay(3500);
    assert.deepEqual([reads(), peerReads()], before.map(count => count + 2), "Idle replacement page");
    await button("Agents").click();
    await button("Select agents").waitFor();
  }
  await south.restart();
  await api(peerPath(south) + "/resources/refresh", "POST", { force: true }, [202]);
  assert.equal(await ledger(peerPath(south), local.key), false);
  assert.equal((await api(peerPath(south) + agentPath)).agent.latest_inquiry.id, south.inquiryId);
  assert.equal(peerWrites(south).length, 0);
  assert.deepEqual(peerWrites(north).map(request => request.archiveKeys), [[local.key], [north.childKey]]);
  report("South became unavailable after review. Host and North receipts stayed in their public ledgers.");

  if (!original) {
    const replay = await api(new URL(partialResponse.url()).pathname, "POST", partialResponse.request().postDataJSON());
    assert.deepEqual(replay, await partialResponse.json());
    assert.equal(peerWrites(south).length, 0);
    assert.equal(peerWrites(north).length, 2);
    report("Reusing the same review ID returned identical receipts with zero additional peer archive writes.");
  }

  await page.reload();
  if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
  await filter(south.owner);
  await startSelection();
  await selected(scopedKey(south)).check();
  await openArchive();
  await confirm.waitFor();
  await clickConfirm();
  for (let attempt = 0; attempt < 40; attempt++) {
    if (await ledger(peerPath(south), local.key)) break;
    assert.ok(attempt < 39, "The South archive receipt did not reach its ledger");
    await delay(100);
  }
  assert.deepEqual(peerWrites(south).map(request => request.archiveKeys), [[local.key]]);
  report("A fresh South review archived its duplicate after the connection recovered.");

  if (original) {
    await page.goto(base + "/ui#agent/" + encodeURIComponent(scopedKey(north)));
  } else {
    await filter("");
    await button("Archived").click();
    const readPage = async number => {
      await page.getByText(new RegExp("^Page " + number + " · ")).waitFor();
      return page.locator("#catalog-results .catalog-agent > a").evaluateAll(rows =>
        rows.map(row => decodeURIComponent(row.hash).slice("#agent/".length)));
    };
    const pages = [await readPage(1)];
    while (await button("Next").isEnabled()) {
      assert.ok(pages.length < 10, "Mixed archive pagination must terminate");
      await button("Next").click();
      pages.push(await readPage(pages.length + 1));
    }
    const links = pages.flat();
    assert.equal(new Set(links).size, links.length);
    assert.ok(pages.every(rows => rows.length <= 25));
    for (const peer of peers) {
      const expected = [local.key, ...peer === north ? [north.childKey] : [],
        ...Array.from({ length: 27 }, (_, index) => "archive-" + (index + 1))];
      assert.deepEqual(links.filter(key => key.startsWith(peer.owner + "/")).sort(),
        expected.map(key => scopedKey(peer, key)).sort());
      assert.deepEqual(links.filter(key => key.startsWith(peer.owner + "/archive-")),
        expected.filter(key => key.startsWith("archive-")).map(key => scopedKey(peer, key)));
    }
    assert.deepEqual(links.filter(key => !key.includes("/")).sort(), [local.key, later.key, duringOutage.key].sort());
    for (let index = pages.length - 2; index >= 0; index--) {
      await button("Previous").click();
      assert.deepEqual(await readPage(index + 1), pages[index]);
    }
    report("All servers returned " + links.length + " unique links and restored each previous page");
    await filter(north.owner);
    await page.getByRole("link", { name: "North agent refreshed", exact: true }).click();
    await page.getByText("Archived session.", { exact: true }).waitFor();
    await api(peerPath(north) + "/agents/archive", "POST", { keys: [local.key, scopedKey(south)] }, [400]);
  }
  await page.getByRole("heading", { name: original ? "North agent" : "North agent refreshed", exact: true }).waitFor();
  await checkArchivedFocusFile({ page, api, north, south, file, original, requests });
  const blob = await page.request.get(base + peerPath(north) + "/attachments/" + file.id + "/blob");
  assert.equal(blob.status(), 200);
  assert.deepEqual(await blob.body(), Buffer.from("North file contents"));
  await api("/attachments/" + file.id, "GET", undefined, [404]);
  if (!original) {
    const { conversation } = await api(agentPath + "/conversation");
    const unperformed = conversation.find(block => block.kind === "archived_work");
    assert.ok(unperformed?.metadata.entries.some(entry =>
      entry.state === "archived_unperformed" && entry.attachments?.some(upload => upload.id === file.id)));
  }
  report("After archive, North's Focus opened the shared ID on North. The unperformed Host upload returned 404.");
  assert.ok(peers.every(peer => peer.requests.filter(request => request.pathname.startsWith("/agents/archive"))
    .every(request => request.authenticated)));
  assert.ok(requests.every(request => !peers.some(peer => request.url.startsWith(peer.url + "/"))));
  assert.deepEqual(errors, []);

}

async function checkArchivedFocusFile({ page, api, north, south, file, original, requests }) {
  const rawPath = "/attachments/" + file.id;
  const northPath = "/servers/" + north.owner;
  const focus = page.locator(original ? "[data-agent-focus]" : "#task-focus");
  const toggle = page.locator(original ? '.side-conversation-controls [data-side-conversation="focus"]' : "#task-focus-toggle");
  await toggle.waitFor();
  if (!await focus.isVisible()) await toggle.click();
  const link = focus.getByRole("link").filter({ hasText: north.file.title });
  await link.waitFor();
  const counts = peer => peer.requests.filter(request => request.method === "GET" && request.pathname === rawPath).length;
  const northBefore = counts(north);
  const southBefore = counts(south);
  const browserBefore = requests.length;
  await link.click();
  await page.getByText("North file contents", { exact: true }).filter({ visible: true }).waitFor();
  const reads = requests.slice(browserBefore).filter(request => request.method === "GET")
    .map(request => new URL(request.url))
    .filter(url => url.pathname.endsWith(rawPath) || url.searchParams.get("attachment") === file.id);
  assert.ok(reads.some(url => url.pathname.startsWith(northPath + "/")));
  assert.ok(reads.every(url => url.pathname !== rawPath && !url.pathname.startsWith("/servers/" + south.owner + "/")));
  assert.ok(counts(north) > northBefore, "North must receive the file read from Focus");
  assert.equal(counts(south), southBefore, "South must not receive the file read from Focus");
  assert.equal((await api(northPath + rawPath)).attachment.content, "North file contents");
}

async function checkSinglePeerArchive({ page, base, api, peers, local, file, original, width, height, requests, errors, recordEntry }) {
  const [north, south] = peers;
  const ownerPath = peer => "/servers/" + peer.owner;
  const qualified = key => north.owner + "/" + key;
  const agentPath = "/agents/" + local.key;
  const reviewPath = "/ui/fragments/agents/archive-review";
  const archiveWrites = () => requests.filter(request =>
    ["POST", "DELETE"].includes(request.method) &&
    /(?:\/agents\/(?:[^/]+\/)?archive|\/agents\/archive-review\/confirm)$/.test(new URL(request.url).pathname));
  const peerWrites = peer => peer.requests.filter(request => request.archiveKeys);
  const confirm = page.locator(original ? "[data-confirmation-accept]" : '#agent-archive-confirmation button[type="submit"]');
  const cancel = page.locator(original ? "[data-confirmation-cancel]" : '#agent-archive-confirmation [data-lifecycle="cancel"]');
  await openArchiveEntry(page, base + "/ui#agent/" + encodeURIComponent(qualified(local.key)), original);
  await page.getByRole("heading", { name: "North agent", exact: true }).waitFor();
  await recordEntry();
  await page.locator(original ? "#header-more-button" : "#task-conversation-actions summary").click();
  await page.locator(original ? "[data-archive-agent]:visible" : "[data-agent-archive]:visible").click();
  await page.getByRole("heading", { name: "Archive agent", exact: true }).waitFor();
  assert.match(decodeURIComponent(new URL(page.url()).hash), new RegExp(qualified(local.key) + "/archive$"));
  const archiveButton = page.getByRole("button", { name: "Archive selected", exact: true });
  const delegates = page.getByRole("group", { name: "Active delegated agents" });
  const chosen = delegates.getByRole("checkbox", { name: /North archive child/ });
  const kept = delegates.getByRole("checkbox", { name: /North delegate to keep/ });
  assert.equal(await chosen.isChecked(), true);
  await kept.uncheck();
  assert.equal(await chosen.inputValue(), qualified(north.childKey));
  assert.equal(await kept.inputValue(), qualified(north.keptChildKey));

  if (!original) {
    await api(reviewPath, "POST", { mode: "single", keys: [qualified(local.key)], delegates: [south.owner + "/" + north.childKey] }, [400]);
  }
  await archiveButton.click();
  await confirm.waitFor();
  if (!original) {
    const review = page.locator("#agent-archive-confirmation");
    await review.getByRole("heading", { name: "North", exact: true }).waitFor();
    await review.getByText("North archive child", { exact: true }).waitFor();
    assert.equal(await review.getByText("North delegate to keep", { exact: true }).count(), 0);
  }
  await cancel.click();
  await confirm.waitFor({ state: "hidden" });
  assert.equal(archiveWrites().length, 0);
  assert.equal(peerWrites(north).length, 0);
  assert.equal(await kept.isChecked(), false);
  assert.equal((await api(ownerPath(north) + agentPath)).agent.archived, false);

  await archiveButton.click();
  await confirm.waitFor();
  const completed = page.waitForResponse(response => response.request().method() === "POST" &&
    new URL(response.url()).pathname === (original ? ownerPath(north) + "/agents/archive" : reviewPath + "/confirm"));
  await confirm.click();
  const response = await completed;
  assert.equal(response.status(), 200);
  const result = await response.json();
  assert.deepEqual(result.archived.map(item => item.agent_key).sort(), [local.key, north.childKey].sort());
  if (!original) assert.ok(result.archived.every(item => item.server_key === north.owner));

  if (!original) {
    const replay = await api(reviewPath + "/confirm", "POST", response.request().postDataJSON());
    assert.deepEqual(replay, result);
  }

  const archiveLedger = "/agents/archived?per_page=25&page=1";
  const northLedger = (await api(ownerPath(north) + archiveLedger)).agents.map(row => row.key);
  assert.ok(northLedger.includes(local.key) && northLedger.includes(north.childKey));
  assert.ok(!northLedger.includes(north.keptChildKey));
  assert.equal((await api(ownerPath(north) + "/agents/" + north.keptChildKey)).agent.archived, false);
  for (const path of ["", ownerPath(south)]) {
    assert.ok(!(await api(path + archiveLedger)).agents.some(row => row.key === local.key));
    assert.equal((await api(path + agentPath)).agent.archived, false);
  }
  assert.deepEqual(peerWrites(north).map(request => [...request.archiveKeys].sort()), [[local.key, north.childKey].sort()]);
  assert.equal(peerWrites(south).length, 0);
  const rawPath = "/attachments/" + file.id;
  assert.equal((await api(rawPath)).attachment.content, "Local file contents");
  assert.equal((await api(ownerPath(north) + rawPath)).attachment.content, "North file contents");
  assert.equal((await api(ownerPath(south) + rawPath)).attachment.content, "South file contents");
  for (const [prefix, name] of [["", "Local"], [ownerPath(north), "North"], [ownerPath(south), "South"]]) {
    const blob = await page.request.get(base + prefix + rawPath + "/blob");
    assert.equal(blob.status(), 200);
    assert.deepEqual(await blob.body(), Buffer.from(name + " file contents"));
  }
  await page.goto(base + "/ui#agent/" + encodeURIComponent(qualified(local.key)));
  await page.getByRole("heading", { name: "North agent", exact: true }).waitFor();
  await checkArchivedFocusFile({ page, api, north, south, file, original, requests });
  assert.deepEqual(errors, []);
  console.log(width + "x" + height +
    " North's Archive kept the excluded delegate and both duplicates. Cancel sent zero writes. Confirm archived North and its selected delegate." +
    (original ? "" : " Confirm replay returned the original receipts with zero new peer writes.") +
    " After archive, Focus opened North's attachment. Each owner returned its own blob bytes.");
}

module.exports = { checkPeerArchive, checkSinglePeerArchive, checkArchiveStartupInterruption };
