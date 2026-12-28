const { readAgent, readCatalog } = require("../support/local_state.cjs");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const { setTimeout: delay } = require("node:timers/promises");
const { fixture, reference, target } = require("../support/project_management_fixture.cjs");

const endpoint = "/projects/alpha/deletion";
const flags = { confirmation: "alpha", request_id: "fixture-deletion", remove_data: true };
const plan = [], observations = {};

async function until(read, matches) {
  const deadline = Date.now() + 12000;
  let value;
  do {
    value = await read();
    if (matches(value)) return value;
    await delay(70);
  } while (Date.now() < deadline);
  throw Error("Fixture state did not settle: " + JSON.stringify(value));
}

function markers(vm, alpha, neighbor) {
  const agentRoot = path.join(vm.state, "agent-runs");
  const neighborRecord = reference ? neighbor.log_path : path.join(agentRoot, `${neighbor.key}.json`);
  const alphaRecord = reference ? alpha.log_path : path.join(agentRoot, `${alpha.key}.json`);
  const neighborRun = path.join(agentRoot, neighbor.key);
  const alphaRun = path.join(agentRoot, alpha.key);
  const projectLogs = name => path.join(vm.logs, "projects", name);
  for (const key of ["alpha", "neighbor"]) {
    const dir = projectLogs(key);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, "action.log"), `${key} project log\n`);
  }
  if (reference) {
    fs.mkdirSync(path.dirname(alphaRecord), { recursive: true });
    fs.writeFileSync(alphaRecord, "alpha agent log\n");
    fs.writeFileSync(neighborRecord, "neighbor agent log\n");
  } else {
    for (const [name, dir] of [["alpha", alphaRun], ["neighbor", neighborRun]]) {
      fs.mkdirSync(dir, { recursive: true });
      fs.writeFileSync(path.join(dir, "marked-run.log"), `${name} agent log\n`);
    }
  }
  const snapshot = reference ? fs.readFileSync(neighborRecord) : readAgent(neighborRecord);
  const neighborIntact = () => {
    assert.deepEqual(reference ? fs.readFileSync(neighborRecord) : readAgent(neighborRecord), snapshot);
    assert.equal(fs.readFileSync(path.join(projectLogs("neighbor"), "action.log"), "utf8"), "neighbor project log\n");
    if (!reference) assert.equal(fs.readFileSync(path.join(neighborRun, "marked-run.log"), "utf8"), "neighbor agent log\n");
    vm.workspacesIntact();
  };
  const archiveRoot = reference ? path.join(vm.logs, "projects", "archived") : path.join(vm.state, "project-deletions");
  const selectedProjectArchive = () => (fs.existsSync(archiveRoot) ? fs.readdirSync(archiveRoot) : [])
    .map(name => path.join(archiveRoot, name, "action.log"))
    .find(file => fs.existsSync(file) && fs.readFileSync(file, "utf8") === "alpha project log\n");
  function selectedAgentArchived() {
    if (!reference) return JSON.parse(readAgent(alphaRecord) || "{}").archived === true;
    const root = path.join(vm.logs, "agents", "archive");
    return (fs.existsSync(root) ? fs.readdirSync(root) : []).some(name => {
      const manifest = path.join(root, name, "agent_manifest.json");
      return fs.existsSync(manifest) && JSON.parse(fs.readFileSync(manifest, "utf8")).key === alpha.key;
    });
  }
  function failureLink() {
    if (reference) {
      const dir = path.join(vm.logs, "agents", "archive");
      const target = path.join(vm.root, "unsafe");
      fs.mkdirSync(dir, { recursive: true });
      fs.mkdirSync(target);
      fs.writeFileSync(path.join(target, "agent_manifest.json"), JSON.stringify({ project_key: "alpha" }));
      fs.writeFileSync(path.join(target, "keep"), "untouched");
      const link = path.join(dir, "unsafe");
      fs.symlinkSync(target, link);
      return () => {
        assert.equal(fs.readFileSync(path.join(target, "keep"), "utf8"), "untouched");
        fs.unlinkSync(link);
      };
    }
    const parked = alphaRun + ".parked";
    fs.renameSync(alphaRun, parked);
    fs.symlinkSync(neighborRun, alphaRun);
    return () => { fs.unlinkSync(alphaRun); fs.renameSync(parked, alphaRun); };
  }
  return { neighborIntact, selectedProjectArchive, selectedAgentArchived, failureLink, alphaRecord, alphaRun };
}

async function browserCase(browser, vm, width, height, removeData) {
  const [alpha, neighbor] = await vm.agents();
  const files = markers(vm, alpha, neighbor);
  const { context, page } = await vm.pageFor(browser, width, height);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const editUrl = vm.base + "/ui#project/alpha/edit";
  const form = page.locator("#project-delete-form");
  const confirm = form.getByRole("textbox", { name: "Confirm project key: alpha" });
  const submit = form.getByRole("button", { name: "Delete project", exact: true });
  const checkbox = form.getByRole("checkbox");
  const heading = name => page.getByRole("heading", { name, exact: true });
  const dialog = page.getByRole("dialog", { name: "Delete project?", exact: true });
  const accept = dialog.getByRole("button", { name: "Delete project", exact: true });
  const cancel = dialog.getByRole("button", { name: "Cancel", exact: true });
  const status = () => vm.json(endpoint).then(data => data.deletion);
  const measure = (name, match, expected, value) => {
    const check = `${width}x${height}:deletion:${name}`;
    plan.push({ check, samples: 1, op: match, expect: expected });
    observations[check] = [value];
  };
  try {
    let fix;
    if (removeData) fix = files.failureLink();
    await page.goto(editUrl);
    await form.waitFor();
    assert.equal(await heading("Danger zone").count(), 1);
    assert.equal(await checkbox.isChecked(), false);
    await confirm.fill("neighbor");
    await submit.click();
    await form.getByText("Type the project key to confirm deletion.", { exact: true }).waitFor();
    assert.equal(await status(), null);
    await vm.json(endpoint, "POST", { ...flags, confirmation: "neighbor" }, 409);
    await confirm.fill("alpha");
    await checkbox.setChecked(removeData);
    await form.scrollIntoViewIfNeeded();
    const [gap, overflow] = await page.evaluate(() => {
      const form = document.querySelector("#project-delete-form");
      const card = form.querySelector(".detail-card") || form;
      const actions = document.querySelector("#project-form .form-actions, #project-edit-form .project-change-actions");
      return [card.getBoundingClientRect().top - actions.getBoundingClientRect().bottom, document.documentElement.scrollWidth - innerWidth];
    });
    measure("gap-px", "ge", 64, gap);
    measure("overflow-px", "le", 0, overflow);
    assert(Number.isFinite(gap) && gap >= 64 && overflow <= 0);
    await confirm.focus();
    await page.keyboard.press("Tab");
    assert(await submit.evaluate(node => node === document.activeElement));
    await page.keyboard.press("Enter");
    await dialog.waitFor();
    await page.waitForFunction(() => document.activeElement?.hasAttribute("data-confirmation-cancel"));
    const impact = removeData ? /Agents and identified logs are permanently removed/ : /Agents stop and are archived with their logs/;
    await dialog.getByText(impact).waitFor();
    await cancel.click();
    assert.equal(await status(), null);

    let release;
    const replyHeld = new Promise(resolve => { release = resolve; });
    let releasePost;
    const postHeld = new Promise(resolve => { releasePost = resolve; });
    let accepted;
    const requestAccepted = new Promise(resolve => { accepted = resolve; });
    await page.route("**/projects/alpha/deletion", async route => {
      if (route.request().method() !== "POST") {
        await replyHeld;
        return route.continue();
      }
      const response = await route.fetch();
      assert.equal(response.status(), 202);
      accepted(await response.json());
      await postHeld;
      await route.fulfill({ response });
    });
    await submit.click();
    await accept.click();
    const receipt = (await requestAccepted).deletion;
    assert.equal(receipt.status, "queued");
    try {
      await form.getByText("Submitting deletion.", { exact: true }).waitFor();
      assert.equal(await submit.isDisabled(), true);
    } finally { releasePost(); }
    try {
      await heading("Deleting project").waitFor();
      await page.getByRole("button", { name: "Back to agents", exact: true }).click();
      await heading("Agents").waitFor();
    } finally { release(); }
    await page.goto(editUrl);
    if (removeData) {
      await heading("Project deletion needs attention").waitFor();
      const failed = await status();
      assert.equal(failed.phase, "archived");
      assert.equal(failed.request_id, receipt.request_id);
      if (!reference) assert(files.selectedAgentArchived());
      assert(!(await vm.json("/agents")).agents.some(agent => agent.key === alpha.key));
      assert(files.selectedProjectArchive());
      assert.deepEqual((await vm.json("/projects")).projects.map(item => item.key).sort(), ["alpha", "neighbor"]);
      files.neighborIntact();
      await vm.json(endpoint, "POST", { ...flags, request_id: receipt.request_id, remove_data: false }, 409);
      await vm.json(endpoint, "POST", { ...flags, request_id: "different-retry" }, 409);
      const retry = page.getByRole("button", { name: "Retry deletion", exact: true });
      await retry.click();
      await dialog.getByText(impact).waitFor();
      await cancel.click();
      assert.equal((await status()).status, "failed");
      fix();
      await retry.click();
      await accept.click();
    }
    await heading("Project deleted").waitFor();
    await page.unroute("**/projects/alpha/deletion");
    const result = await status();
    assert.deepEqual([result.status, result.remove_data, result.request_id], ["completed", removeData, receipt.request_id]);
    const replay = (await vm.json(endpoint, "POST", { ...flags, request_id: receipt.request_id, remove_data: removeData }, 202)).deletion;
    assert.equal(replay.finished_at, result.finished_at);
    assert.deepEqual((await vm.json("/projects")).projects.map(item => item.key), ["neighbor"]);
    assert((await vm.json("/agents")).agents.some(agent => agent.key === neighbor.key));
    assert.equal(files.selectedAgentArchived(), !removeData);
    assert.equal(!!files.selectedProjectArchive(), !removeData);
    if (!reference) {
      assert.equal((reference ? fs.existsSync(files.alphaRecord) : !!readAgent(files.alphaRecord)), !removeData);
      assert.equal(fs.existsSync(files.alphaRun), !removeData);
      const archived = (await vm.json("/agents/archived")).agents;
      assert.equal(archived.some(agent => agent.key === alpha.key), !removeData);
    }
    files.neighborIntact();
    await page.getByRole("button", { name: "Back to agents", exact: true }).click();
    await heading("Agents").waitFor();
    await vm.stop();
    await vm.start();
    await page.goto(editUrl);
    await page.reload();
    await heading("Project deleted").waitFor();
    assert.deepEqual(errors, []);
    console.log(`${width}x${height} PASS ${removeData ? "purge failed after archive and resumed" : "archive retained"}; correct key, cancel focus, HTTP 409/202, progress, replay, completion after restart, both workspaces and neighbor data preserved, gap ${gap}px, overflow ${overflow}px`);
  } catch (error) {
    console.error((await page.locator("body").innerText()).slice(0, 2400));
    throw error;
  } finally { await context.close(); }
}

async function httpCases(vm) {
  const [alpha, neighbor] = await vm.agents();
  const files = markers(vm, alpha, neighbor);
  const post = (change, code) => vm.json(endpoint, "POST", { ...flags, ...change }, code);
  const read = () => vm.json(endpoint).then(payload => payload.deletion);
  await vm.json("/schedules", "POST", { key: "alpha-schedule", name: "Fixture", project_key: "alpha", cron: "0 9 * * *",
    timezone: "UTC", agent_name: "Fixture schedule agent", message_source: "inline", message: "Fixture never runs" }, 201);
  const rejected = await post({}, 409);
  assert.match(rejected.error, /alpha-schedule/);
  assert.equal(await read(), null);
  await vm.json("/schedules/alpha-schedule", "DELETE");

  const lookup = () => vm.json(`/agents/${encodeURIComponent(alpha.key)}`).then(payload => payload.agent);
  await vm.json(`/agents/${encodeURIComponent(alpha.key)}/start`, "POST", {});
  await until(lookup, agent => agent.running && fs.existsSync(path.join(agent.workspace, "trace.jsonl")));
  const agentLock = path.join(vm.state, "agent-runs", `${alpha.key}.lock`);
  const holder = spawn("/usr/bin/ruby", ["-e", 'File.open(ARGV[0], "a") { |f| f.flock(File::LOCK_EX); puts "held"; $stdout.flush; STDIN.read }', agentLock]);
  const stopped = once(holder, "close");
  try {
    await once(holder.stdout, "data");
    assert.equal((await post({}, 202)).deletion.status, "queued");
    await until(read, job => job?.status === "running");
    const job = JSON.parse(readCatalog(vm.catalog, "utf8")).project_deletions.alpha;
    process.kill(job.worker_pid, "SIGKILL");
    assert.equal((await until(read, current => current?.status === "failed")).error, "Deletion was interrupted. Check the project state, then retry.");
    assert((reference ? fs.existsSync(files.alphaRecord) : !!readAgent(files.alphaRecord)));
    files.neighborIntact();
  } finally { holder.stdin.end(); await stopped; }
  await vm.stop();
  await vm.start();
  assert.equal((await read()).status, "failed");
  assert.equal((await post({}, 202)).deletion.status, "queued");
  const completed = await until(read, job => ["completed", "failed"].includes(job?.status));
  assert.equal(completed.status, "completed", completed.error);
  assert(!(reference ? fs.existsSync(files.alphaRecord) : !!readAgent(files.alphaRecord)));
  files.neighborIntact();
  console.log("PASS schedule guard, held native agent, killed deletion worker, durable failed status after restart, exact retry stopped the agent before purge");
}

async function main() {
  if (process.argv.includes("--http-only")) {
    const vm = await fixture({ codex: path.resolve(__dirname, "../fixtures/lifecycle_codex.rb"), prompt: "Lifecycle worker held" });
    try { await vm.start(); await httpCases(vm); }
    finally { await vm.stop(); fs.rmSync(vm.root, { recursive: true, force: true }); }
    return;
  }
  const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  console.log(`${target} Chrome ${browser.version()}`);
  try {
    for (const [width, height, removeData] of [[1440, 1000, false], [390, 844, true]]) {
      const vm = await fixture();
      try { await vm.start(); await browserCase(browser, vm, width, height, removeData); }
      finally { await vm.stop(); fs.rmSync(vm.root, { recursive: true, force: true }); }
    }
    const evidence = process.env.PROJECT_MANAGEMENT_EVIDENCE;
    if (evidence) for (const [name, data] of [["plan", plan], ["results", observations]]) {
      fs.writeFileSync(`${evidence}/deletion-${target.slice(2)}-${name}.json`, JSON.stringify(data, null, 2) + "\n");
    }
  } finally { await browser.close(); }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
