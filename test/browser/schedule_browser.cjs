"use strict";

const { readSchedules, writeCatalog, writeSchedules, writeSetting } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const { mkdir, mkdtemp, readFile, rename, rm, symlink, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { createInterface } = require("node:readline");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const chrome = process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const command = process.argv.slice(2);
const project = { key: "atlas", name: "Atlas" };
const second = { key: "notes", name: "Notes" };
const inline = { key: "weekly-check", name: "Weekly check", project_key: "notes", cron: "0 9 * * 1-5",
  timezone: "UTC", agent_name: "Weekly session", agent: "codex", model: "gpt-6.2-sol",
  reasoning_effort: "high", system_message: "Use the fixture context.", message: "Check fixtures." };
const initialMarkdown = "Original file fixture.\n";
const savedMarkdown = "\n## Saved fixture\n\nTwo lines.\n";
const dimensions = [{ width: 1440, height: 1000 }, { width: 390, height: 844 }];
const plan = [];
const observations = {};

function check(viewport, id, actual, expected) {
  const name = `${viewport.width}:${id}`;
  assert.deepEqual(actual, expected, name);
  const measure = value => typeof value === "object" ? JSON.stringify(value) : value;
  plan.push({ check: name, samples: 1, op: "eq", expect: measure(expected) });
  observations[name] = [measure(actual)];
}

async function launch(root, port = 0) {
  const [file, ...args] = command;
  const child = spawn(file, args, {
    cwd: root, env: { PATH: process.env.PATH, HOME: root, TMPDIR: root, TZ: "UTC",
      TYCHO_STATE_DIR: root, TYCHO_PORT: String(port) },
    stdio: ["ignore", "pipe", "inherit"],
  });
  const exit = once(child, "close");
  const lines = createInterface({ input: child.stdout });
  const stop = async () => {
    child.kill();
    const forced = setTimeout(() => child.kill("SIGKILL"), 3000);
    try { await exit; } finally { clearTimeout(forced); }
  };
  try {
    const [line] = await Promise.race([
      once(lines, "line", { signal: AbortSignal.timeout(8000) }),
      exit.then(status => { throw Error("Host exited at startup: " + status.join(" ")); }),
    ]);
    const [origin] = line.match(/http:\/\/127\.0\.0\.1:\d+/) || [];
    assert(origin, "Host must report its loopback URL");
    return { origin, pid: child.pid, stop };
  } catch (error) {
    await stop();
    throw error;
  } finally {
    lines.close();
    child.stdout.resume();
  }
}

async function browserSession(origin, viewport, errors) {
  const browser = await chromium.launch({ executablePath: chrome });
  const context = await browser.newContext({
    viewport, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce", timezoneId: "Asia/Jakarta",
    serviceWorkers: "block", isMobile: viewport.width < 500, hasTouch: viewport.width < 500,
  });
  await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
  const page = await context.newPage();
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(8000);
  return { browser, page, version: browser.version() };
}

async function authorize(page, origin, token, hash) {
  await page.goto(origin + "/ui" + hash);
  await page.getByLabel("Remote token").fill(token);
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await page.getByLabel("Remote token").waitFor({ state: "hidden" });
}

async function exercise(viewport) {
  const root = await mkdtemp(join(tmpdir(), "tnext-schedule-browser-"));
  const token = randomUUID();
  const errors = [];
  let host, browser;
  try {
    const directory = join(root, "schedules");
    const file = join(directory, "message.md");
    await mkdir(directory, { mode: 0o700 });
    await writeFile(file, initialMarkdown);
    await writeFile(join(root, "remote-token"), token + "\n", { mode: 0o600 });
    writeCatalog(join(root, "catalog.json"), JSON.stringify({ projects: [
      { ...project, path: root }, { ...second, path: root },
    ] }));
    writeSetting(join(root, "harnesses.json"), JSON.stringify({
      harness_catalogs: { codex: { models: [inline.model] } },
    }), { mode: 0o600 });
    host = await launch(root);
    const { origin } = host;
    const api = async (resource, method = "GET", data, expected = 200) => {
      const response = await fetch(origin + resource, { method, headers: {
        Authorization: "Bearer " + token, "Content-Type": "application/json",
      }, body: data === undefined ? undefined : JSON.stringify(data) });
      const body = await response.json();
      assert.equal(response.status, expected, JSON.stringify(body));
      return body;
    };
    check(viewport, "unauthenticated schedule list status", (await fetch(origin + "/schedules")).status, 401);
    let session = await browserSession(origin, viewport, errors);
    browser = session.browser;
    let page = session.page;
    const open = (hash) => page.goto(origin + "/ui" + hash);
    const row = key => page.locator(`[data-live-row="schedule:${key}"]:visible`);
    const form = () => page.locator("#schedule-form");
    const field = name => form().locator(`[name="${name}"]`);
    const cancel = () => page.getByRole("button", { name: "Cancel", exact: true }).click();
    const submit = name => page.getByRole("button", { name, exact: true }).click();
    const list = async () => {
      await page.waitForURL("**/ui#schedules");
      await page.getByRole("heading", { name: "Schedules", exact: true }).waitFor();
    };
    const editHash = "#schedule/weekly-check/edit";
    const messagePath = "/schedules/file-plan/message";
    const messageHash = "#schedule/file-plan/message";
    const messageField = () => page.getByRole("textbox", { name: "Message sent each run", exact: true });

    await authorize(page, origin, token, "#schedules");
    await page.getByRole("heading", { name: "Create your first schedule" }).waitFor();
    const create = page.getByRole("link", { name: "Create schedule" });
    await create.press("Enter");
    await form().waitFor();
    check(viewport, "empty action default key", await field("key").inputValue(), "atlas-schedule");
    check(viewport, "default cron", await field("cron").inputValue(), "0 9 * * 1-5");
    await cancel();
    await list();

    await open("#schedule/new?project=notes");
    await form().waitFor();
    check(viewport, "project-scoped route", await field("project_key").inputValue(), "notes");
    for (const name of ["key", "name", "cron", "agent_name", "system_message", "message"]) await field(name).fill(inline[name]);
    for (const name of ["timezone", "agent", "model", "reasoning_effort"]) await field(name).selectOption(inline[name]);
    await field("ends_at").fill("2099-05-11T09:15");
    await submit("Create schedule");
    await list();
    await row(inline.key).waitFor();
    const recordPath = "/schedules/" + inline.key;
    const saved = (await api(recordPath)).schedule;
    check(viewport, "create fields", Object.fromEntries(Object.keys(inline).map(key => [key, saved[key]])), inline);
    check(viewport, "end time normalized", saved.ends_at, "2099-05-11T02:15:00Z");
    check(viewport, "next due timestamp", Boolean(Date.parse(saved.next_due_at)), true);
    await page.getByRole("link", { name: "New schedule", exact: true }).waitFor();

    await row(inline.key).getByLabel("Schedule actions", { exact: true }).press("Enter");
    await row(inline.key).getByRole("menuitem", { name: "Edit schedule" }).press("Enter");
    await form().waitFor();
    check(viewport, "fixed key input", await field("key").getAttribute("readonly"), "");
    await field("name").fill("Invalid draft");
    await field("cron").fill("invalid");
    await submit("Save schedule");
    await page.getByRole("alert").filter({ hasText: "has invalid cron" }).waitFor();
    await page.reload();
    await form().waitFor();
    check(viewport, "invalid draft after reload", await field("name").inputValue(), "Invalid draft");
    check(viewport, "invalid edit committed name", (await api(recordPath)).schedule.name, inline.name);
    await cancel();
    await list();
    await open(editHash);
    await form().waitFor();
    check(viewport, "cancel removes draft", await field("name").inputValue(), inline.name);
    await api(recordPath, "PUT", { key: "other" }, 400);
    await api(recordPath, "PATCH", { ends_at: "2099-02-31T09:15:00Z" }, 400);
    await api(recordPath, "PATCH", { timezone: "GMT" }, 400);
    check(viewport, "invalid API update preserves full record", (await api(recordPath)).schedule, saved);

    await field("name").fill("Edited from browser");
    await field("project_key").selectOption("atlas");
    await field("message").fill("Inline prompt after edit.");
    await submit("Save schedule");
    await list();
    await row(inline.key).getByText("Edited from browser").waitFor();
    check(viewport, "inline edited prompt", (await api(recordPath)).schedule.message, "Inline prompt after edit.");
    await api(recordPath, "PATCH", { name: "Updated by another client" });
    await row(inline.key).getByText("Updated by another client").waitFor({ timeout: 7000 });
    check(viewport, "external update preserves list route", new URL(page.url()).hash, "#schedules");

    await open(editHash);
    await form().waitFor();
    await field("name").fill("Stale regular edit");
    await api(recordPath, "PATCH", { name: "Newest external definition" });
    await submit("Save schedule");
    await page.getByRole("alert").filter({ hasText: "This schedule changed" }).waitFor();
    check(viewport, "stale schedule draft held", await field("name").inputValue(), "Stale regular edit");
    await cancel();
    await list();

    await open(editHash);
    await form().waitFor();
    await field("name").fill("Save with a delayed response");
    const accepted = Promise.withResolvers();
    const release = Promise.withResolvers();
    let writes = 0;
    const delayReply = async route => {
      if (route.request().method() !== "PATCH") return route.continue();
      writes++;
      const response = await route.fetch();
      accepted.resolve(response.status());
      await release.promise;
      await route.fulfill({ response });
    };
    await page.route(origin + recordPath, delayReply);
    try {
      await submit("Save schedule");
      check(viewport, "delayed response already committed", await Promise.race([
        accepted.promise, new Promise((_, reject) => setTimeout(() => reject(Error("No patch observed")), 8000).unref()),
      ]), 200);
      await form().dispatchEvent("submit");
      check(viewport, "duplicate submit while pending", writes, 1);
      await api(recordPath, "PATCH", { name: "Newest external definition" });
      await open("#schedules");
      await row(inline.key).getByText("Newest external definition").waitFor();
      await open(editHash);
      await form().waitFor();
      await field("name").fill("Newer browser draft");
      const received = page.waitForResponse(response => response.url() === origin + recordPath && response.request().method() === "PATCH");
      release.resolve();
      await (await received).finished();
      check(viewport, "late response preserves newer draft", await field("name").inputValue(), "Newer browser draft");
      check(viewport, "late response preserves edit route", new URL(page.url()).hash, editHash);
      await cancel();
      await row(inline.key).getByText("Newest external definition").waitFor();
    } finally {
      release.resolve();
      await page.unroute(origin + recordPath, delayReply);
    }

    const backup = (await api("/schedules")).schedules;
    await api("/schedules", "POST", { key: "file-plan", project_key: "atlas", cron: "*/20 * * * *",
      message_source: "file", message_file: "schedules/message.md" }, 201);
    const dataPath = join(root, "schedules.json");
    const fixture = JSON.parse(readSchedules(dataPath));
    const stored = fixture.schedules.find(item => item.key === "file-plan");
    Object.assign(stored, { status: "paused", session_run_count: 31, last_target_key: "fixture-agent" });
    fixture.daemon = { status: "running" };
    fixture.schedules.push({ ...backup[0], key: "hidden-schedule", archived: true });
    writeSchedules(dataPath, JSON.stringify(fixture));
    await page.reload();
    await row("file-plan").getByText("Paused").waitFor();
    check(viewport, "attention first and archived row omitted", await page.locator(".schedule-row:visible").evaluateAll(
      rows => rows.map(item => item.dataset.liveRow)), ["schedule:file-plan", "schedule:weekly-check"]);
    check(viewport, "archived API alias", (await api("/schedules/?include_archived=true")).schedules.length, 3);
    check(viewport, "session link", await row("file-plan").getByLabel("Open scheduled session").getAttribute("href"), "#agent/fixture-agent");
    await row("file-plan").getByText("31 runs").waitFor();
    await page.getByRole("link", { name: "Now", exact: true }).click();
    await page.locator("#all-clear:visible").waitFor();
    check(viewport, "Now keeps schedule definitions out of agent attention", await page.locator(".schedule-row:visible").count(), 0);
    await page.getByRole("link", { name: "Schedules", exact: true }).click();

    const unavailable = (url) => url.pathname === "/schedule-view" && url.searchParams.get("route") === "#schedules";
    const failList = route => route.fulfill({ status: 503, json: { error: "Fixture schedule read failed" } });
    await page.route(unavailable, failList);
    await page.reload();
    await page.getByRole("heading", { name: "Schedules unavailable" }).waitFor();
    check(viewport, "failed read shows no empty create action", await page.getByRole("link", { name: "Create schedule", exact: true }).count(), 0);
    await page.unroute(unavailable, failList);
    await row("file-plan").waitFor({ timeout: 7000 });
    check(viewport, "list recovers without navigation", new URL(page.url()).hash, "#schedules");

    await row("file-plan").getByLabel("Schedule actions", { exact: true }).click();
    await row("file-plan").getByRole("menuitem", { name: "Edit schedule", exact: true }).click();
    await page.getByRole("link", { name: "Edit message file", exact: true }).click();
    check(viewport, "editor reads configured file", await messageField().inputValue(), initialMarkdown);
    await messageField().fill("Canceled file draft.");
    await cancel();
    await list();
    check(viewport, "cancel preserves file bytes", await readFile(file, "utf8"), initialMarkdown);
    await open(messageHash);
    await messageField().fill(savedMarkdown);
    await submit("Save message");
    await list();
    check(viewport, "actual Markdown file bytes", await readFile(file, "utf8"), savedMarkdown);
    check(viewport, "message file alias GET", (await api("/schedules/file-plan/message_file")).content, savedMarkdown);

    await open(messageHash);
    await messageField().fill("Stale file draft.");
    const aliasPath = "/schedules/file-plan/message_file";
    await api(aliasPath, "PUT", { message_file: "schedules/message.md", content: "Newest bytes.\n" });
    await submit("Save message");
    await page.getByRole("alert").filter({ hasText: "This schedule changed" }).waitFor();
    check(viewport, "stale Markdown keeps newer bytes", await readFile(file, "utf8"), "Newest bytes.\n");
    check(viewport, "stale Markdown draft held", await messageField().inputValue(), "Stale file draft.");
    await cancel();
    await list();
    await api(messagePath, "PUT", { content: savedMarkdown });

    await api("/schedules", "POST", { key: "file-convert", project_key: "atlas", cron: "0 9 * * *",
      message_source: "file", message_file: "schedules/message.md" }, 201);
    await open("#schedule/file-convert/edit");
    await form().waitFor();
    check(viewport, "schedule form reads configured file", await field("message").inputValue(), savedMarkdown);
    await field("message").fill("New inline version.");
    await submit("Save schedule");
    await list();
    check(viewport, "schedule form saves inline", (await api("/schedules/file-convert")).schedule.message_source, "inline");
    check(viewport, "inline conversion preserves file bytes", await readFile(file, "utf8"), savedMarkdown);

    await open("#schedule/weekly-check/message");
    await page.getByRole("heading", { name: "No Markdown file" }).waitFor();
    await open("#schedule/unknown/message");
    await page.getByText("Return to Now and choose an active schedule.").waitFor();
    await api("/schedules/unknown/message", "GET", undefined, 404);
    await api(aliasPath + "?path=schedules%2F..%2Fcatalog.json", "GET", undefined, 400);
    await symlink(join(root, "state.sqlite3"), join(directory, "outside.md"));
    await api(aliasPath + "?path=schedules%2Foutside.md", "GET", undefined, 400);
    await rename(file, file + ".saved");
    await open(messageHash);
    await page.getByRole("heading", { name: "Run message file unavailable" }).waitFor();
    await rename(file + ".saved", file);

    const winter = "2099-01-01T18:30:00Z";
    const summer = "2099-07-01T18:30:00Z";
    await api(recordPath, "PATCH", { ends_at: winter });
    await api("/schedules/file-convert", "PATCH", { ends_at: summer });
    const due = (await api(recordPath)).schedule.next_due_at;
    const stamp = value => page.locator('time[datetime="' + value + '"]:visible');
    const zone = () => page.getByLabel("Display time zone");
    const capture = async name => {
      if (process.env.DISPLAY_TIME_CAPTURE) await page.screenshot({
        path: join(process.env.DISPLAY_TIME_CAPTURE, viewport.width + "-" + name + ".png")
      });
    };
    const changeZone = async value => {
      await open("#settings");
      await zone().scrollIntoViewIfNeeded({ timeout: 25000 });
      await zone().selectOption(value);
      await page.locator("#action-announcement").filter({ hasText: "Display time zone saved." }).waitFor();
      await capture(value ? "new-york-settings" : "device-settings");
    };
    await open("#schedules");
    check(viewport, "device date rollover", await stamp(winter).innerText(), "2099-01-02 01:30");
    await capture("jakarta");
    await open(editHash);
    await field("ends_at").fill("2099-01-02T03:30");
    await changeZone("America/New_York");
    await open(editHash);
    check(viewport, "draft retains instant", await field("ends_at").inputValue(), "2099-01-01T15:30");
    await cancel();
    await api("/settings/display-time-zone", "PATCH", { time_zone: "../invalid" }, 400);
    await browser.close();
    browser = null;
    const firstPid = host.pid;
    await host.stop();
    host = null;
    host = await launch(root, Number(new URL(origin).port));
    check(viewport, "new host PID", host.pid !== firstPid, true);
    session = await browserSession(origin, viewport, errors);
    browser = session.browser;
    page = session.page;
    await authorize(page, origin, token, messageHash);
    check(viewport, "restarted Chrome reads saved Markdown", await messageField().inputValue(), savedMarkdown);
    check(viewport, "restarted host returns saved Markdown", (await api(messagePath)).message.content, savedMarkdown);
    await open(editHash);
    await form().waitFor();
    check(viewport, "restarted Chrome reads committed edit", await field("name").inputValue(), "Newest external definition");
    check(viewport, "restarted Chrome reads inline message", await field("message").inputValue(), "Inline prompt after edit.");
    check(viewport, "form horizontal overflow pixels", await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
    await open("#schedules");
    check(viewport, "winter after restart", await stamp(winter).innerText(), "2099-01-01 13:30");
    check(viewport, "summer after restart", await stamp(summer).innerText(), "2099-07-01 14:30");
    await capture("new-york");
    await changeZone("");
    await page.reload();
    check(viewport, "device default restored", await zone().inputValue({ timeout: 25000 }), "");
    await open("#schedules");
    check(viewport, "device time restored", await stamp(winter).innerText(), "2099-01-02 01:30");
    check(viewport, "unchanged execution", (await api(recordPath)).schedule.next_due_at, due);
    check(viewport, "browser page errors", errors.length, 0);
    console.log(`Chrome ${session.version}, ${viewport.width} × ${viewport.height}: ${plan.filter(item => item.check.startsWith(viewport.width + ":")).length} checks passed`);
  } finally {
    try { await browser?.close(); } finally {
      await host?.stop();
      await rm(root, { recursive: true, force: true });
    }
  }
}

async function main() {
  if (!command.length) throw Error("Usage: node schedule_browser.cjs /absolute/server-command [args ...]");
  try {
    for (const viewport of dimensions) await exercise(viewport);
  } finally {
    const output = process.env.SCHEDULE_EVIDENCE;
    if (output) {
      await mkdir(output, { recursive: true });
      await writeFile(join(output, "plan.json"), JSON.stringify(plan, null, 2) + "\n");
      await writeFile(join(output, "observations.json"), JSON.stringify(observations, null, 2) + "\n");
    }
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
