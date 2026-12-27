"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { run, browserContext } = require("./original_access.cjs");

const worker = path.join(__dirname, "../fixtures/schedule_codex.rb");
const mode = process.argv[2];
const original = mode === "--original";
const cases = [[1440, 900], [390, 844]];
const findings = {};
const failures = [];
const selectedStages = process.env.SCHEDULE_PARITY_STAGES?.split(",");

function request(fixture) {
  return async (route, method = "GET", body) => {
    const headers = { Authorization: "Bearer " + fixture.token, "Content-Type": "application/json" };
    const response = await fetch(fixture.base + route, { method, headers,
      body: body === undefined ? undefined : JSON.stringify(body) });
    return { status: response.status, body: await response.json() };
  };
}

async function until(read) {
  for (let i = 0; i < 100; i++) {
    const value = await read();
    if (value) return value;
    await delay(100);
  }
  throw Error("Fixture condition did not become true: " + read);
}

async function exercise(browser, fixture, peer, width, height) {
  const api = request(fixture);
  const remote = request(peer);
  const context = await browserContext(browser, fixture.base, width, height, { timezoneId: "UTC" });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(12000);
  const report = findings[width] ||= {};
  const open = hash => page.goto(fixture.base + "/ui" + hash);
  const heading = name => page.getByRole("heading", { name, exact: true });
  const button = name => page.getByRole("button", { name, exact: true });
  const action = label => page.getByRole("menuitem", { name: label, exact: true }).or(button(label));
  const row = key => page.locator('[data-live-row="schedule:' + key + '"]:visible');
  const schedulePath = key => "/schedules/" + key;
  const agentHash = key => "#agent/" + encodeURIComponent(key);
  const definition = { project_key: "atlas", cron: "0 9 * * 1-5", timezone: "UTC", agent: "codex" };
  const create = async (key, message, attrs = {}, send = api) => {
    const reply = await send("/schedules", "POST", { ...definition, key, name: key, message, ...attrs });
    assert.equal(reply.status, 201, JSON.stringify(reply.body));
    return reply.body.schedule;
  };
  const agent = async (key, send = api) => (await send("/agents/" + encodeURIComponent(key))).body.agent;
  const start = async (key, send = api) => {
    const reply = await send(schedulePath(key) + "/run", "POST", {});
    assert.equal(reply.status, 200, JSON.stringify(reply.body));
    return reply.body.agent.key;
  };
  const daemon = "/schedules/daemon/";
  const scheduleMore = () => button("Schedules actions");
  const headerSchedule = () => original ? page.locator("[data-header-schedule-menu] summary:visible") :
    page.locator("[data-local-schedule-control] summary:visible");
  const note = (name, value) => {
    report[name] = value;
    console.log(JSON.stringify({ width, [name]: value }));
  };
  try {
    async function stage(name, exercise) {
      if (selectedStages && !selectedStages.includes(name)) return;
      try {
        await exercise();
      } catch (error) {
        failures.push(width + " " + name + ": " + error.message);
        console.error(width + " " + name, error);
      }
    }
    await open("#now");
    await page.getByLabel("Remote token", { exact: true }).fill(fixture.token);
    await button("Save").click();
    await page.getByLabel("Remote token", { exact: true }).waitFor({ state: "hidden" });

    if (!peer) {
      await stage("restart with missing files", async () => {
        const directory = path.join(fixture.root, "schedules");
        const clock = path.join(fixture.root, "clock");
        const advance = async time => {
          await fs.writeFile(clock + ".next", time);
          await fs.rename(clock + ".next", clock);
        };
        const capture = async state => {
          const output = process.env.SCHEDULE_PARITY_SCREENSHOTS;
          if (output) await page.screenshot({ path: path.join(output, state + "-" + width + "x" + height + ".png") });
        };
        const missing = "missing-check";
        const working = "working-check";
        await fs.mkdir(directory, { recursive: true });
        for (const key of [missing, working]) {
          const file = key + ".md";
          await fs.writeFile(path.join(directory, file), "Prompt for " + key);
          const cron = key === working ? "1 * * * *" : "* * * * *";
          await create(key, "", { cron, message_source: "file", message_file: "schedules/" + file });
        }
        const started = await api(daemon + "start", "POST", { interval: 1 });
        assert.equal(started.status, 202);
        await until(async () => (await api("/schedules")).body.daemon.last_result);
        await fs.unlink(path.join(directory, missing + ".md"));
        await open("#schedules");
        await row(working).waitFor();
        await scheduleMore().click();
        await action("Restart daemon").click();
        const response = page.waitForResponse(fixture.base + daemon + "restart");
        await page.locator("#schedule-confirmation").getByRole("button", { name: "Restart daemon" }).click();
        const restarted = await response;
        assert.equal(restarted.status(), 202);
        const result = await restarted.json();
        assert.notEqual(result.pid, started.body.pid);
        assert.deepEqual(result.missing_message_files, [{ key: missing, path: "schedules/missing-check.md" }]);
        await advance("2031-03-10T10:01:00Z");
        const warning = row(missing).getByText("Missing message file for missing-check: schedules/missing-check.md");
        const checkRows = async count => {
          await row(working).getByText("1 run", { exact: true }).waitFor();
          await row(missing).getByText(count + (count === 1 ? " run" : " runs"), { exact: true }).waitFor();
          await warning.waitFor({ state: count ? "hidden" : "visible" });
          await row(missing).getByText(count ? "Scheduled" : "Waiting for file", { exact: true }).waitFor();
          assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
        };
        await until(async () => (await api(schedulePath(working))).body.schedule.last_status === "succeeded");
        await page.reload();
        await checkRows(0);
        await capture("missing");
        await fs.writeFile(path.join(directory, missing + ".md"), "Restored prompt");
        await advance("2031-03-10T10:02:00Z");
        await until(async () => (await api(schedulePath(missing))).body.schedule.last_status === "succeeded");
        await checkRows(1);
        await page.reload();
        await checkRows(1);
        await capture("recovered");
        await api(daemon + "stop", "POST", {});
        const prompts = (await fs.readFile(path.join(fixture.workspace, "schedule-prompts.jsonl"), "utf8")).trim().split("\n");
        assert.equal(prompts.length, 2);
        assert.ok(prompts[0].includes("Prompt for working-check") && prompts[1].includes("Restored prompt"));
        note("missingRestart", { missing: result.missing_message_files, recoveredRuns: 1 });
      });
      assert.deepEqual(errors, []);
      return;
    }

    await stage("now", async () => {
      await create("paused-check", "Paused definition fixture.");
      assert.equal((await api(schedulePath("paused-check") + "/pause", "POST", {})).status, 200);
      await page.locator(original ? ".now-empty" : "#all-clear").waitFor();
      await create("waiting-check", "[ask-operator]", { agent_name: "Scheduled inquiry" });
      const waiting = await start("waiting-check");
      await until(async () => (await agent(waiting))?.awaiting_input).catch(async error => {
        console.error("Schedule inquiry state", (await api(schedulePath("waiting-check"))).body.schedule?.last_status, (await agent(waiting))?.status);
        throw error;
      });
      const answer = page.getByRole("button", { name: "Answer Scheduled inquiry", exact: true });
      await answer.waitFor();
      await answer.click();
      await page.waitForURL(url => url.hash === agentHash(waiting));
      const held = await api(schedulePath("waiting-check") + "/run", "POST", {});
      assert.equal(held.status, 409);
      const waitingResult = await until(async () => {
        const row = (await api(schedulePath("waiting-check"))).body.schedule;
        return row.status === "stopped" && row;
      });
      assert.equal(waitingResult.status, "stopped");
      assert.equal(waitingResult.stopped_reason, "awaiting_input");
      assert.equal(await page.locator(original ? ".now-empty:visible" : "#all-clear:visible").count(), 0);
      note("now", { pausedDefinitionAllClear: true, stoppedReason: waitingResult.stopped_reason, answerOpenedTarget: true });
    });

    await stage("form", async () => {
      const examples = {
        "* * * * *": "every minute",
        "*/10 * * * 1-5": "every 10 minutes on weekdays",
        "5 */3 * * *": "every 3 hours at :05",
        "*/15 9-17 * * 1-5": "every 15 minutes on weekdays, 09:00-17:45",
        "30 8 * * 0,6": "weekends at 08:30",
        "30 8 * * 2,4": "Tue, Thu at 08:30",
        "0 9 5,20 * *": "monthly on day 5, 20 at 09:00",
        "0 9 1 1,7 *": "Jan, Jul 1 at 09:00",
      };
      await create("choices-check", "Save provider choices.", { model: "saved-fixture-model", reasoning_effort: "high" });
      const editor = "#schedule/choices-check/edit";
      if (original) {
        const detailed = page.waitForResponse(response => response.url() === fixture.base + "/setup" && response.ok());
        await open("#settings");
        await detailed;
      }
      await open(editor);
      const form = page.locator("#schedule-form");
      await form.waitFor();
      const cron = form.locator('[name="cron"]');
      const hint = page.locator("#schedule-cron-help");
      const model = form.locator('[name="model"]');
      const effort = form.locator('[name="reasoning_effort"]');
      assert.equal(await model.inputValue(), "saved-fixture-model");
      await until(async () => await model.locator('option[value="fixture-model"]').count() ? true : null);
      const initialHint = await hint.innerText();
      const typed = {};
      for (const expression of Object.keys(examples)) {
        await cron.fill(expression);
        typed[expression] = await hint.innerText();
      }
      const selected = await model.selectOption("fixture-model-small");
      const availableEfforts = await effort.locator("option").evaluateAll(options => options.map(option => [option.value, option.textContent]));
      await effort.selectOption("low");
      const save = button("Save schedule");
      if (original) await save.click();
      else {
        let release;
        const held = new Promise(resolve => { release = resolve; });
        const endpoint = fixture.base + schedulePath("choices-check");
        await page.route(endpoint, async route => {
          await held;
          await route.continue();
        }, { times: 1 });
        try {
          const submitted = page.waitForRequest(request => request.url() === endpoint && request.method() === "PATCH");
          await save.click();
          await submitted;
          const status = form.getByRole("status");
          assert.equal(await status.textContent(), "Saving schedule…");
          assert(await status.evaluate(node => node === document.activeElement));
          assert(await save.isDisabled());
        } finally { release(); }
      }
      await page.waitForURL(url => url.hash === "#schedules");
      await open(editor);
      await form.waitFor();
      const saved = (await api(schedulePath("choices-check"))).body.schedule;
      assert.deepEqual([saved.model, saved.reasoning_effort, saved.cron], [selected[0], "low", "0 9 1 1,7 *"]);
      assert.deepEqual([await model.inputValue(), await effort.inputValue()], [saved.model, saved.reasoning_effort]);
      const savedHint = await hint.innerText();
      assert.equal(savedHint, examples[saved.cron]);
      assert.deepEqual(availableEfforts, [["", "Project default"], ["low", "low"], ["high", "Custom (high)"]]);
      const argsLog = path.join(fixture.workspace, "schedule-arguments.jsonl");
      const workerArgs = async () => {
        try {
          return (await fs.readFile(argsLog, "utf8")).trim().split("\n").map(line => JSON.parse(line));
        } catch (error) {
          if (error.code === "ENOENT") return [];
          throw error;
        }
      };
      const before = (await workerArgs()).length;
      const updatedTarget = await start("choices-check");
      const launch = await until(async () => (await workerArgs())[before]);
      assert(launch.some((arg, index) => ["--model", "-m"].includes(arg) && launch[index + 1] === saved.model));
      assert(launch.some(arg => /model_reasoning_effort=.*low/.test(arg)));
      await until(async () => (await agent(updatedTarget))?.status === "succeeded");
      const hints = Object.entries(examples);
      for (const [index, [expression]] of hints.entries()) {
        const key = "cron-check-" + index;
        await create(key, "Cron example", { cron: expression });
        await api(schedulePath(key) + "/pause", "POST", {});
      }
      await open("#schedules");
      for (const [index, [, description]] of hints.entries())
        await row("cron-check-" + index).getByText(description, { exact: false }).waitFor();
      assert(Object.values(typed).every(value => value === initialHint));
      note("form", { initialHint, changedWhileTyping: false, verifiedListHints: Object.values(examples),
        availableEfforts, savedHint, model: saved.model, effort: saved.reasoning_effort, dispatchedSavedOptions: true });
    });

    await stage("active actions", async () => {
      await create("remove-check", "Hold fixture");
      const removeTarget = await start("remove-check");
      await until(async () => (await agent(removeTarget))?.running);
      const guard = await api(schedulePath("remove-check") + "/archive", "POST", {});
      assert.equal(guard.status, 409);
      assert.equal((await agent(removeTarget)).running, true);
      await open("#schedules");
      await page.reload();
      await row("remove-check").getByLabel("Open scheduled session", { exact: true }).click();
      await headerSchedule().click();
      const removeItem = page.getByRole("menuitem", { name: /^Remove schedule/ });
      await removeItem.click();
      await page.getByRole("dialog").getByRole("button", { name: "Remove schedule", exact: true }).click();
      await until(async () => (await api(schedulePath("remove-check"))).status === 404);
      assert.equal((await agent(removeTarget)).running, true);
      await fs.writeFile(path.join(fixture.workspace, "release-all"), "");
      await until(async () => !(await agent(removeTarget))?.running);
      await fs.unlink(path.join(fixture.workspace, "release-all"));

      await create("archive-check", "Hold fixture");
      const archiveTarget = await start("archive-check");
      await until(async () => (await agent(archiveTarget))?.running);
      const archived = await api(schedulePath("archive-check") + "/archive-session", "POST", {});
      assert.equal(archived.status, 200);
      assert.equal(archived.body.archived, true);
      const savedArchive = (await api(schedulePath("archive-check"))).body.schedule;
      assert.equal(savedArchive.status, "scheduled");
      assert.equal(Boolean(savedArchive.last_target_key), false);
      const archiveProof = await agent(archiveTarget);
      assert(archiveProof.archived && !archiveProof.running);
      note("activeActions", { definitionArchive: guard.status, removeKeptProcess: true, removeKeptConversation: true,
        sessionArchiveStoppedRun: true, archiveKeptSchedule: true });
    });

    await stage("peer", async () => {
      await create("only-peer", "Regular fixture", { agent_name: "Peer schedule target" }, remote);
      const peerTarget = await start("only-peer", remote);
      await until(async () => !(await agent(peerTarget, remote))?.running);
      const configured = (await api("/servers", "POST", { name: "Schedule Peer", url: peer.base, token: peer.token })).body.server;
      assert(configured?.key);
      await api("/servers/" + configured.key + "/credentials", "POST", { token: peer.token });
      await api("/servers/" + configured.key + "/resources/refresh", "POST", { force: true });
      await until(async () => {
        const catalog = (await api("/servers/resources")).body.servers;
        return catalog.find(item => item.key === configured.key && item.status === "online");
      });
      const proxied = (await api("/servers/" + configured.key + "/agents/" + peerTarget)).body.agent;
      assert.equal(proxied?.name, "Peer schedule target");
      const peerHash = agentHash(configured.key + "/" + peerTarget);
      const peerTitle = original ? page.locator("#screen-title").filter({ hasText: "Peer schedule target" }) : heading("Peer schedule target");
      await open(peerHash);
      await page.reload();
      await peerTitle.waitFor();
      assert.equal(await headerSchedule().count(), 0);
      await create("only-peer", "Local schedule with the peer's key");
      await page.reload();
      await peerTitle.waitFor();
      const collision = await headerSchedule().count();
      if (!original) assert.equal(collision, 0);
      const blocked = await api("/servers/" + configured.key + "/schedules/only-peer/pause", "POST", {});
      assert.equal(blocked.status, 404);
      assert.equal((await remote(schedulePath("only-peer"))).body.schedule.status, "scheduled");
      assert.equal((await api(schedulePath("only-peer"))).body.schedule.status, "scheduled");
      note("peer", { onlyPeerMenu: false, sameKeyMenu: Boolean(collision), brokerRefusal: blocked.status });
    });

    await stage("daemon actions", async () => {
      await create("daemon-check", "Daemon control fixture.");
      await open("#schedules");
      if (original) await page.reload();
      await row("daemon-check").waitFor();
      await scheduleMore().click();
      const startButton = action("Start daemon");
      await startButton.waitFor();
      const failureText = "Disposable scheduler start failure";
      const reject = route => route.fulfill({ status: 409, json: { error: failureText } });
      await page.route(fixture.base + daemon + "start", reject);
      await startButton.click();
      await page.getByText(failureText, { exact: false }).filter({ visible: true }).first().waitFor();
      assert.equal(new URL(page.url()).hash, "#schedules");
      await page.unroute(fixture.base + daemon + "start", reject);
      const started = await api(daemon + "start", "POST", { interval: 60 });
      assert.equal(started.status, 202);
      await until(async () => (await api("/schedules")).body.daemon?.status === "running");
      const conflict = await api(daemon + "start", "POST", {});
      assert.equal(conflict.status, 409);
      await open("#schedules");
      if (original) await page.reload();
      await row("daemon-check").waitFor();
      await scheduleMore().click();
      await action("Restart daemon").waitFor();
      await action("Stop daemon").waitFor();
      assert.equal((await api(daemon + "stop", "POST", {})).status, 202);
      await until(async () => (await api("/schedules")).body.daemon?.status === "stopped");
      note("daemonActions", { failureVisible: true, runningMenu: true, duplicateStart: conflict.status, stopped: true });
    });

    await stage("missing file", async () => {
      const messageDir = path.join(fixture.root, ...(original ? [".tycho"] : []), "schedules");
      const file = path.join(messageDir, "removed.md");
      await fs.mkdir(messageDir, { recursive: true });
      await fs.writeFile(file, "Original Markdown fixture.\n");
      await create("file-check", "", { message_source: "file", message_file: "schedules/removed.md" });
      const fileTarget = await start("file-check");
      await until(async () => (await agent(fileTarget))?.status === "succeeded");
      const messageRoute = "#schedule/file-check/message";
      await open(messageRoute);
      const text = page.getByRole("textbox", { name: "Message sent each run", exact: true });
      assert.equal(await text.inputValue(), "Original Markdown fixture.\n");
      await text.fill("Draft after the file is removed.\n");
      await fs.unlink(file);
      const patched = page.waitForResponse(response => response.url() === fixture.base + schedulePath("file-check") + "/message"
        && response.request().method() === "PATCH");
      await button("Save message").click();
      const failedSave = await patched;
      assert.equal(failedSave.status(), 404);
      assert.match((await failedSave.json()).error, /message_file/);
      assert.equal(new URL(page.url()).hash, messageRoute);
      await assert.rejects(fs.stat(file), { code: "ENOENT" });
      const invalidStart = await api(daemon + "start", "POST", {});
      assert.equal(invalidStart.status, 400);
      const afterMissing = await api("/schedules");
      const failedRefresh = await api(schedulePath("file-check") + "/refresh-session", "POST", {});
      assert.equal(failedRefresh.status, 404);
      const draftVisible = await text.isVisible();
      const draft = draftVisible ? await text.inputValue() : null;
      if (!original) assert.equal(draft, "Draft after the file is removed.\n");
      await fs.writeFile(file, "Restored Markdown fixture.\n");
      const afterRestore = (await api(schedulePath("file-check"))).body.schedule;
      assert.equal(afterRestore.last_target_key, fileTarget);
      note("missingFile", { failedSave: failedSave.status(), fileRecreated: false, invalidStart: invalidStart.status,
        listStatusAfterRemoval: afterMissing.status, draft, failedRefresh: failedRefresh.status,
        refreshKeptCurrentSession: afterRestore.last_target_key === fileTarget });
    });

    assert.deepEqual(errors, []);
  } finally {
    await context.close();
    await fs.writeFile(path.join(fixture.workspace, "release-all"), "").catch(() => {});
    await api(daemon + "stop", "POST", {}).catch(() => {});
  }
}

run(process.argv.slice(2), async (browser, fixture) => {
  for (const [width, height] of cases) {
    let hostRoot, peerRoot;
    if (!original && (!selectedStages || selectedStages.includes("restart with missing files"))) {
      await fixture(true, host => exercise(browser, host, null, width, height), 1, worker, undefined, "2031-03-10T10:00:00Z");
    }
    await fixture(true, host => {
      hostRoot = host.root;
      return fixture(true, peer => {
        peerRoot = peer.root;
        return exercise(browser, host, peer, width, height);
      }, 1, worker);
    }, 1, worker);
    await assert.rejects(fs.stat(hostRoot), { code: "ENOENT" });
    await assert.rejects(fs.stat(peerRoot), { code: "ENOENT" });
    findings[width].fixtureCleanup = { hostRemoved: true, peerRemoved: true };
    console.log(JSON.stringify({ width, fixtureCleanup: findings[width].fixtureCleanup }));
  }
  assert.deepEqual(failures, []);
}, { trackWorkers: true }).catch(error => {
  console.error(error);
  process.exitCode = 1;
}).finally(async () => {
  if (process.env.SCHEDULE_PARITY_EVIDENCE)
    await fs.writeFile(process.env.SCHEDULE_PARITY_EVIDENCE, JSON.stringify(findings, null, 2) + "\n");
});
