const assert = require("node:assert/strict");
const { setTimeout: delay } = require("node:timers/promises");

async function auditPeerOwners({ page, base, api, peers, local, file, original, width, height, requests, errors }) {
  const [north, south] = peers;
  const agentPath = "/agents/" + local.key;
  const ownerPath = peer => "/servers/" + peer.owner;
  const agentHash = peer => "#agent/" + encodeURIComponent(peer.owner + "/" + local.key);
  const fileHash = peer => agentHash(peer) + "/attachment/" + encodeURIComponent(original ? peer.owner + "/" + file.id : file.id);
  const visibleText = text => page.getByText(text, { exact: true }).filter({ visible: true });
  const report = result => console.log(width + "x" + height + " " + result);

  for (const peer of peers) {
    const pages = ownerPath(peer) + "/agents/archived?per_page=2&page=";
    const first = await api(pages + "1");
    const second = await api(pages + "2");
    assert.deepEqual(first.agents.map(row => row.name), [peer.name + " First", peer.name + " Second"]);
    assert.equal(first.pagination.next_page, 2);
    assert.deepEqual(second.agents.map(row => row.name), [peer.name + " Third"]);
    assert.equal(second.pagination.next_page, null);
  }
  report("archive paging preserved both owners");

  north.openInquiry();
  south.openInquiry();
  await page.goto(base + "/ui" + agentHash(north));
  await page.getByRole("heading", { name: "North agent", exact: true }).waitFor();
  if (original) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
  if (width < 900) {
    await page.locator(original ? ".mobile-inquiry > summary" : "#inquiry-disclosure").click();
  }
  const form = page.locator("#inquiry-form");
  await form.getByRole("textbox", { name: "Peer decision" }).fill("Approve North only");
  const answer = page.waitForResponse(response => new URL(response.url()).pathname ===
    ownerPath(north) + agentPath + "/inquiries/" + north.inquiryId + "/answer" && response.request().method() === "POST");
  await form.getByRole("button", { name: /Send answer/i }).click();
  const receipt = await answer;
  assert.equal(receipt.status(), 200);
  assert.equal((await receipt.json()).answer_receipt.server_id, north.identity);
  if (original) await visibleText("Answer saved").waitFor();
  else await visibleText("North inquiry accepted").waitFor();
  await form.waitFor({ state: "hidden" });
  assert.equal((await api(ownerPath(north) + agentPath)).agent.awaiting_input, false);
  assert.equal(north.answers.length, 1);
  assert.match(JSON.stringify(north.answers[0]), /Approve North only/);
  assert.deepEqual(south.answers, []);
  assert.equal((await api(ownerPath(south) + agentPath)).agent.latest_inquiry.id, south.inquiryId);
  report("browser answered North once and left South's inquiry open");

  const schedule = "owner-audit";
  for (const peer of peers) {
    const denied = await api(ownerPath(peer) + "/schedules/" + schedule + "/run", "POST", {}, [404]);
    assert.ok(denied.error);
    assert.ok(!peer.requests.some(request => request.pathname.startsWith("/schedules")));
  }
  const created = await api("/schedules", "POST", { key: schedule, name: "Owner audit schedule", project_key: "atlas",
    cron: "0 9 * * *", timezone: "local", agent: "codex", message_source: "inline", message: "Audit Atlas totals." }, [201]);
  assert.equal(created.schedule.key, schedule);
  assert.ok((await api("/schedules")).schedules.some(row => row.key === schedule));
  await page.goto(base + "/ui#schedules");
  await page.reload();
  const row = page.locator('[data-live-row="schedule:owner-audit"]');
  const scheduleActions = row.getByLabel("Schedule actions", { exact: true });
  await scheduleActions.click();
  const ran = page.waitForResponse(response => new URL(response.url()).pathname === "/schedules/" + schedule + "/run" &&
    response.request().method() === "POST");
  await visibleText("Run now").click();
  assert.ok([200, 202].includes((await ran).status()));
  if (!original) await page.locator("#schedule-command-status").waitFor({ state: "hidden" });
  await row.getByLabel("Open scheduled session", { exact: true }).click();
  const scheduled = (await api("/schedules/" + schedule)).schedule;
  assert.ok(scheduled.last_target_key && scheduled.last_target_key !== local.key);
  await page.waitForURL("**/ui#agent/" + encodeURIComponent(scheduled.last_target_key));
  let result;
  for (let attempt = 0; attempt < 60; attempt++) {
    result = (await api("/agents/" + scheduled.last_target_key)).agent;
    if (result.summary === "Atlas audit report" || result.last_summary === "Atlas audit report") break;
    await delay(150);
  }
  assert.equal(result.summary || result.last_summary, "Atlas audit report");
  assert.ok(!peers.some(peer => peer.requests.some(request => request.pathname.startsWith("/schedules"))));
  report("local Run now completed in a separate session and neither peer received a schedule call");

  async function openFile(peer) {
    await page.goto(base + "/ui" + fileHash(peer));
    await visibleText(peer.name + " file contents").waitFor();
  }
  await openFile(north);
  const southFileReads = () => south.requests.filter(request => request.pathname.startsWith("/attachments/")).length;
  const southBeforeOutage = southFileReads();
  await north.stop();
  const failed = page.waitForResponse(response => new URL(response.url()).pathname.startsWith(ownerPath(north) + "/") &&
    response.status() === 502);
  await page.getByLabel("Attachment actions", { exact: true }).click();
  await page.getByText("Refresh cache", { exact: true }).click();
  const failure = await failed;
  if (!original) await visibleText((await failure.json()).error).first().waitFor();
  assert.equal(new URL(page.url()).hash, fileHash(north));
  assert.equal(await visibleText("South file contents").count(), 0);
  assert.equal(southFileReads(), southBeforeOutage);
  await openFile(south);
  await north.restart();
  await api(ownerPath(north) + "/resources/refresh", "POST", { force: true }, [202]);
  await openFile(north);
  report("North file refresh returned 502 during outage, South opened, and North reopened at the same address");

  const archivePath = ownerPath(north) + "/agents/archive";
  const preview = await api(archivePath + "/preview", "POST", { keys: [local.key] });
  const confirmed = { keys: [local.key], expected_descendant_scope: preview.scope,
    expected_work_states: { [local.key]: preview.agents[0].archive_work_token } };
  await api(archivePath, "POST", { ...confirmed, expected_work_states: { [local.key]: "stale-fixture-token" } }, [409]);
  if (original) {
    await page.goto(base + "/ui" + agentHash(north) + "/archive");
    await page.getByRole("button", { name: "Archive selected", exact: true }).click();
    await page.locator("[data-confirmation-cancel]").click();
    assert.equal((await api(ownerPath(north) + agentPath)).agent.archived, false);
    await page.getByRole("button", { name: "Archive selected", exact: true }).click();
    const archiveAgentPath = ownerPath(north) + agentPath + "/archive";
    const archived = page.waitForResponse(response => new URL(response.url()).pathname === archiveAgentPath &&
      response.request().method() === "POST");
    await page.locator("[data-confirmation-accept]").click();
    assert.equal((await archived).status(), 200);
  } else {
    assert.equal((await api(archivePath, "POST", confirmed)).archive_count, 1);
  }
  assert.equal((await api(ownerPath(north) + agentPath)).agent.archived, true);
  assert.equal((await api(ownerPath(south) + agentPath)).agent.archived, false);
  assert.equal((await api(agentPath)).agent.archived, false);
  assert.ok(requests.every(entry => !peers.some(peer => entry.url.startsWith(peer.url + "/"))));
  assert.deepEqual(errors, []);
  report("stale archive rejected and confirmation archived North only");
}

async function checkOfflineProjectEdit({ page, base, api, peers, original, width, height }) {
  const [north, south] = peers;
  const ownerPath = peer => "/servers/" + peer.owner;
  const projectHash = peer => "#project/" + encodeURIComponent(peer.owner + "/atlas");
  const editHash = projectHash(north) + "/edit";
  await page.goto(base + "/ui" + editHash);
  const edit = page.locator(original ? "#project-form" : "#project-edit-form");
  const name = edit.getByLabel("Name", { exact: true });
  const group = edit.getByLabel("Group", { exact: true });
  const save = edit.getByRole("button", { name: "Save project", exact: true });
  await name.waitFor();
  assert.equal(await name.inputValue(), "North Atlas");
  await name.fill("North retained project draft");
  await group.fill("North retained group draft");
  const projectPath = ownerPath(north) + "/projects/atlas";
  await north.stop();
  const unavailable = page.waitForResponse(response => new URL(response.url()).pathname.includes(projectPath) &&
    response.request().method() === "PATCH");
  await save.click();
  assert.equal((await unavailable).status(), 502);
  await name.waitFor();
  assert.equal(await name.inputValue(), "North retained project draft");
  assert.equal(await group.inputValue(), "North retained group draft");
  assert.equal(new URL(page.url()).hash, editHash);
  assert.deepEqual(north.projectWrites, []);
  assert.deepEqual(south.projectWrites, []);
  assert.equal((await api(ownerPath(south) + "/projects/atlas")).project.name, "South Atlas");
  await north.restart();
  const [recovered] = await Promise.all([
    page.waitForResponse(response => new URL(response.url()).pathname.includes(projectPath) &&
      response.request().method() === "PATCH"),
    save.click()
  ]);
  assert.equal(recovered.status(), 200);
  await page.waitForURL(url => url.hash === projectHash(north));
  assert.deepEqual(north.projectWrites, [{ name: "North retained project draft", group: "North retained group draft" }]);
  assert.deepEqual(south.projectWrites, []);
  console.log(width + "x" + height + " Edit kept both draft fields after owner HTTP 502 and saved the draft once after reconnect");

  const workspaceHash = peer => projectHash(peer) + "/files?file=marker.txt";
  const workspace = peer => ownerPath(peer) + "/projects/atlas/workspace";
  const marker = peer => page.getByText(peer.name + " file contents", { exact: true }).filter({ visible: true });
  const matchesFile = (peer, response) => {
    const url = new URL(response.url());
    const path = original ? "preview" : "view";
    const key = original ? "path" : "file";
    return url.pathname === workspace(peer) + "/" + path && url.searchParams.get(key) === "marker.txt";
  };

  async function projectFile(peer, phase) {
    try {
      const [response] = await Promise.all([
        page.waitForResponse(reply => matchesFile(peer, reply)),
        (async () => {
          await page.goto(base + "/ui" + workspaceHash(peer));
          // The reference retains a failed preview for this path until a reload.
          if (original && phase === "after-reconnect") await page.reload();
        })()
      ]);
      assert.equal(response.status(), 200, response.url());
      assert((await response.text()).includes(peer.name + " file contents"), response.url());
      await marker(peer).waitFor();
      assert.equal(new URL(page.url()).hash, workspaceHash(peer));
      console.log(JSON.stringify({ width, height, phase, page: page.url(), request: response.url(), status: response.status() }));
    } catch (error) {
      const content = await page.locator("main").innerText();
      const paths = peer.requests.filter(request => request.pathname.includes("/workspace")).map(request => request.pathname);
      throw Error("Workspace preview was absent for " + peer.name + " at " + page.url() + ": " + content.slice(0, 700) +
        " Peer workspace requests: " + JSON.stringify(paths), { cause: error });
    }
  }

  await projectFile(north, "before-outage");
  await north.stop();
  const [outage] = await Promise.all([
    page.waitForResponse(response => matchesFile(north, response)),
    page.reload()
  ]);
  assert.equal(outage.status(), 502, outage.url());
  assert.equal(new URL(page.url()).hash, workspaceHash(north));
  assert.equal(await marker(south).count(), 0);
  console.log(JSON.stringify({ width, height, phase: "outage", page: page.url(), request: outage.url(), status: outage.status() }));
  await projectFile(south, "other-owner");
  await north.restart();
  await api(ownerPath(north) + "/resources/refresh", "POST", { force: true }, [202]);
  assert.equal((await api(projectPath)).project.name, "North retained project draft");
  assert.equal((await api(workspace(north) + "/preview?path=marker.txt")).preview.content, "North file contents");
  await projectFile(north, "after-reconnect");
}

module.exports = { auditPeerOwners, checkOfflineProjectEdit };
