#!/usr/bin/env node
"use strict";

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const { once } = require("node:events");
const { createHash } = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { isDeepStrictEqual } = require("node:util");

const root = path.resolve(__dirname, "../..");

const widths = [[1440, 1000], [390, 844]];
const product = path.join(root, "app/server.rb");
const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
const rubyVersion = execFileSync(ruby, ["-e", "print RUBY_VERSION"], { encoding: "utf8" });
assert.equal(rubyVersion, "4.0.10");
assert.equal(process.versions.node.split(".")[0], "26");
process.env.ENTRY_PLAYWRIGHT ||= require.resolve("playwright", { paths: [process.cwd()] });
const { run, browserContext } = require(path.join(__dirname, "original_access.cjs"));

const read = file => JSON.parse(fs.readFileSync(file, "utf8"));
const git = (...args) => execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim();
const emit = data => console.log(JSON.stringify(data));
const seen = new Map();
let scope;

function record(check, kind, controls, matches) {
  assert(!seen.get(check)?.samples.has(scope), `Duplicate probe ${check} at ${scope}`);
  const result = seen.get(check) || { kind, samples: new Set() };
  assert.equal(result.kind, kind);
  for (const expectedWrong of controls) {
    assert.equal(matches(expectedWrong), false, `Wrong value accepted for ${check}`);
  }
  seen.set(check, result);
  result.samples.add(scope);
}

function exact(check, kind, observed, expected, extraControls = []) {
  const matches = value => isDeepStrictEqual(value, expected);
  const wrong = value => typeof value === "boolean" ? !value :
    typeof value === "number" ? value + 1 : "wrong fixture value";
  const controls = Array.isArray(expected) && expected.length
    ? expected.map((value, index) => expected.with(index, wrong(value)))
    : [wrong(expected)];
  assert(matches(observed), `${check} at ${scope}: ${JSON.stringify({ observed, expected })}`);
  controls.push(...extraControls);
  record(check, kind, controls, matches);
  emit({ check, scope, kind, observed, expected, wrong_values: controls, status: "pass" });
}

function atLeast(check, observed, minimum) {
  const matches = value => Number.isFinite(value) && value >= minimum;
  assert(matches(observed), `${check} at ${scope}: ${observed} below ${minimum}`);
  record(check, "browser", [minimum - 1], matches);
  emit({ check, scope, kind: "browser", observed, minimum, wrong_values: [minimum - 1], status: "pass" });
}

const browserFact = (check, observed, expected, controls) => exact(check, "browser", observed, expected, controls);
const httpFact = (check, observed, expected) => exact(check, "http", observed, expected);
const hash = page => new URL(page.url()).hash;
const heading = (page, name) => page.getByRole("heading", { name, exact: true, level: 1 });
const button = (page, name) => page.getByRole("button", { name, exact: true });
const link = (page, name) => page.getByRole("link", { name, exact: true });
const visible = (page, text) => page.getByText(text, { exact: true }).filter({ visible: true });

function request(vm, route, { method = "GET", data, token = vm.token } = {}) {
  const headers = { "Content-Type": "application/json" };
  if (token) headers.Authorization = "Bearer " + token;
  return fetch(vm.base + route, { method, headers, body: JSON.stringify(data), signal: AbortSignal.timeout(10000) });
}

async function createAgent(vm, fields) {
  const response = await request(vm, "/agents", { method: "POST", data: {
    project_key: "atlas", prompt: "Stay idle in this fixture.", start: false, ...fields,
  } });
  assert.equal(response.status, 201);
  return (await response.json()).agent.key;
}

async function shell(page, vm, parent, child) {
  const go = fragment => page.goto(vm.base + "/ui" + fragment);
  const titles = async samples => {
    const result = [];
    for (const [fragment, title] of samples) {
      await go(fragment);
      const displayed = heading(page, title);
      await displayed.waitFor();
      result.push(await displayed.innerText());
    }
    return result;
  };
  browserFact("shell.now_fallback", await titles([["", "Needs attention"], ["#invalid", "Needs attention"], ["#now", "Needs attention"]]),
    ["Needs attention", "Needs attention", "Needs attention"]);
  browserFact("shell.project_action_fallback", await titles([["#project/atlas/action/fixture-guard", "Needs attention"]]),
    ["Needs attention"]);
  browserFact("shell.agents_aliases", await titles([["#search", "Agents"], ["#projects", "Agents"]]), ["Agents", "Agents"]);
  const settings = await titles([["#settings", "Settings"], ["#setup", "Settings"]]);
  await page.locator("#shell-more summary").click();
  const hidden = link(page, "Hidden projects");
  const entry = await hidden.getAttribute("href");
  const visibilityPath = "/settings/hidden";
  const readCounts = ({ hidden: { counts } }) => [counts.hidden_projects, counts.hidden_agents];
  const visibilityRead = async () => {
    const response = await page.waitForResponse(response =>
      response.url() === vm.base + visibilityPath && response.request().method() === "GET");
    assert.equal(response.status(), 200);
    return readCounts(await response.json());
  };
  const [initial] = await Promise.all([visibilityRead(), hidden.click()]);
  await heading(page, "Hidden").waitFor();
  browserFact("setup.hidden_entry", [entry, await heading(page, "Hidden").innerText()], ["#settings/hidden", "Hidden"]);
  assert.deepEqual(initial, [0, 0]);
  await visible(page, "0 hidden projects / 0 hidden agents").waitFor();
  const changed = await request(vm, visibilityPath, { method: "PATCH", data: {
    scope: "project", key: "fixture-01", hidden: true,
  } });
  assert.equal(changed.status, 200);
  assert.deepEqual(readCounts(await changed.json()), [1, 0]);
  const counts = visible(page, "1 hidden projects / 0 hidden agents");
  const hiddenAliases = [];
  for (const [from, title, fragment] of [
    ["#now", "Needs attention", "#settings/hidden"],
    ["#settings", "Settings", "#setup/hidden"],
  ]) {
    await go(from);
    await heading(page, title).waitFor();
    assert.equal(hash(page), from);
    await heading(page, "Hidden").waitFor({ state: "hidden" });
    const [current] = await Promise.all([visibilityRead(), go(fragment)]);
    assert.equal(hash(page), fragment);
    assert.deepEqual(current, [1, 0]);
    await counts.waitFor();
    hiddenAliases.push(await heading(page, "Hidden").innerText(), await counts.innerText());
  }
  const [reloaded] = await Promise.all([visibilityRead(), page.reload()]);
  assert.equal(hash(page), "#setup/hidden");
  assert.deepEqual(reloaded, [1, 0]);
  await counts.waitFor();
  browserFact("setup.hidden_alias", [...hiddenAliases, await counts.innerText()],
    ["Hidden", "1 hidden projects / 0 hidden agents", "Hidden", "1 hidden projects / 0 hidden agents", "1 hidden projects / 0 hidden agents"]);
  browserFact("shell.settings_aliases", [...settings, hiddenAliases[0], hiddenAliases[2]], ["Settings", "Settings", "Hidden", "Hidden"]);

  await go("#agents");
  const navAgents = page.getByRole("navigation", { name: "Primary navigation" }).getByRole("link", { name: "Agents", exact: true });
  await navAgents.focus();
  await page.keyboard.press("Control+k");
  const panel = page.locator("#agent-switcher");
  const search = panel.getByRole("searchbox");
  const row = key => panel.locator(`[data-switcher-agent="${key}"]`);
  async function find(query) {
    await search.fill("nothing-matches-fixture");
    await panel.getByText("No matching agents", { exact: true }).waitFor();
    await search.fill(query);
    await row(parent).waitFor();
    return row(parent).locator("strong").innerText();
  }
  const byProject = await find("Atlas");
  const byName = await find("Coordinator");
  browserFact("shell.switcher_search", [byProject, byName], ["Coordinator", "Coordinator"]);

  await page.keyboard.press("Escape");
  await search.waitFor();
  const cleared = await search.inputValue();
  await page.keyboard.press("Escape");
  await panel.waitFor({ state: "hidden" });
  await page.waitForFunction(node => node === document.activeElement, await navAgents.elementHandle());
  browserFact("shell.switcher_escape", [cleared, await panel.isVisible(), await navAgents.evaluate(el => el === document.activeElement)],
    ["", false, true]);

  await page.keyboard.press("Control+k");
  await find("Coordinator");
  await page.waitForFunction(key => document.querySelector(`[data-switcher-agent="${key}"]`)?.getAttribute("aria-current") === "true", parent);
  await page.keyboard.press("Alt+ArrowRight");
  await panel.getByText("Linked agents / Coordinator", { exact: true }).waitFor();
  await row(child).waitFor();
  browserFact("shell.switcher_linked", [await row(child).locator("strong").innerText(), await row(parent).count()], ["Needle child", 0]);

  await page.keyboard.press("Escape");
  await panel.waitFor({ state: "hidden" });
  await go("#schedules");
  await heading(page, "Schedules").waitFor();
  await page.keyboard.press("Control+k");
  await search.waitFor();
  await heading(page, "Schedules").click();
  await panel.waitFor({ state: "hidden" });
  browserFact("shell.switcher_outside", [await panel.isVisible(), hash(page)], [false, "#schedules"]);
}

async function openAtlas(page, vm) {
  await page.goto(vm.base + "/ui#agents");
  await heading(page, "Agents").waitFor();
  await page.locator(".project-sort > summary").click();
  await page.getByRole("radio", { name: "Projects ascending" }).click();
  const projects = page.getByRole("list", { name: "Project list", exact: true });
  await link(projects, "Atlas").click();
  await heading(page, "Atlas").waitFor();
}

async function workspace(page, vm, width) {
  await openAtlas(page, vm);
  await page.locator('summary[aria-label="Project actions"]').click();
  await link(page, "Browse workspace").click();
  const list = page.locator(".workspace-list-pane");
  const preview = page.getByRole("region", { name: "File preview" });
  const folder = link(page, "Open directory chapter");
  const story = link(page, "Preview file story.txt");
  await folder.waitFor();
  const rootURL = new URL(page.url());
  browserFact("workspace.address", rootURL.pathname + rootURL.hash, "/ui#project/atlas/files");
  browserFact("workspace.optional_route_state", [rootURL.hash.includes("?"), await folder.isVisible()], [false, true]);
  await folder.click();
  await story.waitFor();
  const before = [await list.isVisible(), await preview.isVisible()];
  await story.click();
  const text = page.getByLabel("Preview of story.txt");
  await text.waitFor();
  const address = () => {
    const params = new URLSearchParams(hash(page).split("?")[1]);
    return [params.get("path"), params.get("file")];
  };
  const states = [...address()];
  if (width === 1440) {
    const a = await list.boundingBox();
    const b = await preview.boundingBox();
    browserFact("workspace.desktop_panes", [Boolean(a), Boolean(b), a.x + a.width <= b.x, Math.abs(a.y - b.y) <= 1],
      [true, true, true, true]);
  } else {
    const menu = page.getByLabel("File actions", { exact: true });
    await menu.click();
    browserFact("workspace.narrow_panes", [...before, await list.isVisible(), await preview.isVisible(), await menu.isVisible(),
      await preview.getByRole("link", { name: "Close", exact: true }).filter({ visible: true }).isVisible()],
    [true, false, false, true, true, true]);
    await menu.click();
  }
  await page.goBack();
  await story.waitFor();
  states.push(...address(), await text.isVisible());
  await page.goForward();
  await text.waitFor();
  states.push(...address());
  await page.reload();
  await text.waitFor();
  states.push(...address(), (await text.innerText()).trim());
  browserFact("workspace.history", states,
    ["chapter", "chapter/story.txt", "chapter", null, false, "chapter", "chapter/story.txt", "chapter", "chapter/story.txt", "First draft"]);

  await page.goto(vm.base + "/ui#project/atlas/files?file=diagram.svg");
  const image = page.getByRole("img", { name: "diagram.svg", exact: true });
  await image.waitFor();
  const facts = await image.evaluate(async img => {
    await img.decode();
    return [new URL(img.src).origin, img.naturalWidth];
  });
  const imageTab = await page.context().newPage();
  try {
    await imageTab.goto(await image.getAttribute("src"));
    browserFact("workspace.svg_origin", [...facts, await imageTab.evaluate(() => self.origin)], ["null", 2, "null"]);
  } finally { await imageTab.close(); }

  if (width === 1440) {
    const api = "/projects/atlas/workspace";
    const result = [];
    for (const [name, original] of [["chapter", ""], ["inside.txt", "First draft\n"],
      ["invalid.txt", Buffer.from([0xff, 0xfe])], ["chapter/story.txt", "First draft\n"]]) {
      const data = { path: name, content: "Replacement", version: createHash("sha256").update(original).digest("hex") };
      const reply = await request(vm, api + "/file", { method: "PUT", data });
      const body = await reply.json();
      result.push(reply.status, body.details?.code || body.preview?.content);
    }
    httpFact("workspace.editable_file", result, [409, "wrong_type", 409, "not_editable", 415, "not_editable", 200, "Replacement"]);
  }
}

async function changes(page, vm, parent, revision) {
  await openAtlas(page, vm);
  browserFact("project.from_agents", hash(page), "#project/atlas");
  const gitInfo = page.locator("#project-metadata");
  const readText = text => visible(gitInfo, text).innerText();
  browserFact("project.metadata", [await page.locator("#project-path").innerText(), await readText("fixture"),
    await readText(revision + " on fixture"), await readText("2 dirty files in this workspace")],
  [vm.workspace, "fixture", revision + " on fixture", "2 dirty files in this workspace"]);
  await button(gitInfo, "Copy").click();
  await button(gitInfo, "Copied").waitFor();
  browserFact("project.commit_clipboard", await page.evaluate(() => navigator.clipboard.readText()), revision, [revision.slice(0, 7)]);
  fs.writeFileSync(path.join(vm.workspace, "late.txt"), "Late status sample\n");
  const updated = visible(gitInfo, 3 + " dirty files in this workspace");
  await updated.waitFor({ timeout: 25000 });
  browserFact("project.metadata_refresh", [hash(page), await updated.innerText()],
    ["#project/atlas", 3 + " dirty files in this workspace"]);

  const menu = () => page.locator('summary[aria-label="Project actions"]').click();
  await menu();
  await link(page, "Edit project").click();
  const form = page.getByRole("form", { name: "Edit project", exact: true });
  await form.waitFor();
  browserFact("project.edit_entry", [hash(page), await form.isVisible()], ["#project/atlas/edit", true]);
  browserFact("project.fixed_fields", [await form.locator("dd").allTextContents(),
    await form.locator("input[name=key], input[name=path], input[name=pr_url]").count()], [["atlas", vm.workspace, "n/a"], 0]);

  const deletion = page.locator("#project-delete-form");
  const confirmation = deletion.getByRole("textbox", { name: "Confirm project key: atlas", exact: true });
  const submit = button(deletion, "Delete project");
  const dialog = page.getByRole("dialog", { name: "Delete project?", exact: true });
  const markedForPurge = await deletion.getByRole("checkbox").isChecked();
  await confirmation.fill("Atlas");
  await submit.click();
  const feedback = visible(deletion, "Type the project key to confirm deletion.");
  await feedback.waitFor();
  const rejected = [await feedback.innerText(), await dialog.isVisible()];
  await confirmation.fill("atlas");
  await submit.click();
  await dialog.waitFor();
  browserFact("setup.delete_confirmation", [...rejected, await dialog.isVisible()],
    ["Type the project key to confirm deletion.", false, true]);
  const archiveImpact = "Agents stop and are archived with their logs";
  const description = dialog.getByText(archiveImpact, { exact: false });
  await description.waitFor();
  browserFact("setup.default_archive", [markedForPurge, (await description.innerText()).includes(archiveImpact)], [false, true]);
  await button(dialog, "Cancel").click();
  await link(form, "Cancel").click();
  await heading(page, "Atlas").waitFor();
  await menu();
  await link(page, "See diff").click();
  const diff = page.getByRole("region", { name: "Git diff", exact: true });
  const disclosure = [];
  for (const name of ["late.txt", "tracked.txt"]) {
    const file = diff.locator(`details[data-diff-file="${name}"]`);
    const hunk = file.getByRole("region", { name: "Hunk 1" });
    await hunk.waitFor();
    disclosure.push(await file.getAttribute("data-diff-file"), await hunk.isVisible());
    await file.locator("summary").click();
    await hunk.waitFor({ state: "hidden" });
    disclosure.push(await hunk.isVisible());
    await file.locator("summary").click();
    await hunk.waitFor();
    disclosure.push(await hunk.isVisible());
  }
  browserFact("project.diff_hunks", disclosure, ["late.txt", true, false, true, "tracked.txt", true, false, true]);

  const parentHash = "#agent/" + encodeURIComponent(parent);
  const wantDiff = "#project/atlas/diff?scope=worktree";
  const fromProject = hash(page) === wantDiff;
  await page.goto(vm.base + "/ui" + parentHash);
  await heading(page, "Coordinator").waitFor();
  await page.locator('summary[aria-label="Conversation actions"]').click();
  await page.getByRole("menuitem", { name: "See diff", exact: true }).click();
  await diff.waitFor();
  browserFact("project.diff_entry", [fromProject, hash(page).split("?")[0]], [true, "#project/atlas/diff"]);

  fs.appendFileSync(path.join(vm.workspace, "tracked.txt"), "Refresh marker\n");
  await button(page, "Refresh").first().click();
  const line = visible(page, "+Refresh marker");
  await line.waitFor();
  browserFact("project.diff_refresh", await line.innerText(), "+Refresh marker");

  const limit = 64 * 1024;
  const large = path.join(vm.workspace, "clip.txt");
  fs.writeFileSync(large, "x".repeat(limit) + "after the limit");
  const clipped = visible(page, "The output limit was reached. The diff shows part of the changes.");
  await button(page, "Refresh").first().click();
  await clipped.waitFor();
  browserFact("project.diff_clipping_notice", await clipped.innerText(), "The output limit was reached. The diff shows part of the changes.");
  if (scope === "1440x1000") {
    const response = await request(vm, "/projects/atlas/git/diff?scope=worktree");
    const { diff: result } = await response.json();
    const text = result.files.find(entry => entry.path === "clip.txt").hunks[0].lines[0].content;
    httpFact("project.untracked_preview_cap", [response.status, Buffer.byteLength(text), text.includes("after the limit"), result.truncated],
      [200, limit, false, true]);
  }
  fs.unlinkSync(large);

  const scopes = page.getByRole("group", { name: "Diff scope" });
  const selected = [];
  for (const fragment of ["#project/atlas/diff", "#project/atlas/diff/staged"]) {
    await page.goto(vm.base + "/ui" + fragment);
    selected.push(await scopes.locator('[aria-current="page"]').innerText());
  }
  browserFact("project.diff_scope_alias", selected, ["Worktree", "Staged"]);
  const returned = [];
  for (const param of ["back_to", "return_to"]) {
    await page.goto(vm.base + "/ui#project/atlas?" + new URLSearchParams({ [param]: parentHash.slice(1) }));
    await heading(page, "Atlas").waitFor();
    await page.locator("#project-back").click();
    await heading(page, "Coordinator").waitFor();
    returned.push(hash(page) === parentHash);
  }
  browserFact("project.overview_back_aliases", returned, [true, true]);
}

async function welcome(page, vm) {
  await page.goto(vm.base + "/ui");
  const starter = path.join(vm.root, "tycho-projects");
  const control = button(page, "Create Welcome Sandbox");
  fs.writeFileSync(starter, "Keep the starter path blocker");
  const post = () => page.waitForResponse(response => response.url() === vm.base + "/setup/welcome" && response.request().method() === "POST");
  const rejected = post();
  await control.click();
  const response = await rejected;
  await visible(page, "Choose a directory, not a file").waitFor();
  const catalog = (await (await request(vm, "/projects")).json()).projects;
  browserFact("setup.welcome_blocked", [response.status(), fs.readFileSync(starter, "utf8"), catalog.length],
    [400, "Keep the starter path blocker", 0]);
  fs.unlinkSync(starter);
  const retried = post();
  await control.click();
  const created = await retried;
  await page.waitForURL("**#project/welcome");
  browserFact("setup.welcome_retry", [created.status(), hash(page), fs.readdirSync(path.join(starter, "welcome")).sort()],
    [201, "#project/welcome", ["README.md", "notes.md"]]);
}

function seedWorkspace(vm) {
  const write = (file, value) => fs.writeFileSync(path.join(vm.workspace, file), value);
  fs.mkdirSync(path.join(vm.workspace, "chapter"));
  write("chapter/story.txt", "First draft\n");
  write("diagram.svg", '<svg xmlns="http://www.w3.org/2000/svg" width="2" height="2"><rect width="2" height="2"/></svg>');
  write("invalid.txt", Buffer.from([0xff, 0xfe]));
  fs.symlinkSync("chapter/story.txt", path.join(vm.workspace, "inside.txt"));
  write("tracked.txt", "Old worktree line\n");
  write("staged.txt", "Old staged line\n");
  const repo = (...args) => execFileSync("git", args, { cwd: vm.workspace, encoding: "utf8",
    env: { PATH: "/usr/bin:/bin", HOME: vm.root, GIT_CONFIG_NOSYSTEM: "1" } }).trim();
  repo("init", "-q", "-b", "fixture");
  repo("add", ".");
  repo("-c", "user.name=Audit", "-c", "user.email=audit@example.invalid", "commit", "-qm", "Fixture");
  write("tracked.txt", "New worktree line\n");
  write("staged.txt", "New staged line\n");
  repo("add", "staged.txt");
  return repo("rev-parse", "HEAD");
}

async function publicBrowser(browser, vm, width, height, action) {
  const context = await browserContext(browser, vm.base, width, height, { permissions: ["clipboard-read", "clipboard-write"] });
  await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
  const page = await context.newPage();
  page.setDefaultTimeout(8000);
  try { await action(page); }
  finally { await context.close(); }
}

async function fixtureResult(script, args, variable, output) {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-workspace-result-"));
  try {
    const env = { PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter),
      HOME: temporary, TMPDIR: temporary, ENTRY_PLAYWRIGHT: process.env.ENTRY_PLAYWRIGHT, [variable]: temporary };
    if (process.env.CHROME_PATH) env.CHROME_PATH = process.env.CHROME_PATH;
    const log = fs.openSync(path.join(temporary, "fixture.log"), "w");
    let result;
    try {
      const child = spawn(process.execPath, [path.join(__dirname, script), "--ruby", ...args], {
        cwd: root, env, stdio: ["ignore", log, log],
      });
      result = await once(child, "close");
    } finally { fs.closeSync(log); }
    if (result[0] !== 0) {
      const lines = fs.readFileSync(path.join(temporary, "fixture.log"), "utf8").split("\n");
      const diagnosis = lines.filter(line => /(?:AssertionError|TimeoutError|^Error:)/.test(line)).slice(-1);
      throw new Error(`${script} exited ${result[0] ?? result[1]}. ${diagnosis.join("")}`);
    }
    return read(path.join(temporary, output));
  } finally { fs.rmSync(temporary, { recursive: true, force: true }); }
}

async function readFixtureResults() {
  const changes = await fixtureResult("project_changes_browser.cjs", [product], "PROJECT_CHANGES_EVIDENCE", "ruby-results.json");
  const deletion = await fixtureResult("project_deletion_browser.cjs", [ruby], "PROJECT_MANAGEMENT_EVIDENCE", "deletion-ruby-results.json");
  for (const [width, height] of widths) {
    scope = `${width}x${height}`;
    const observation = name => {
      const sample = changes[`--ruby:${width}:${name}`];
      assert.equal(sample?.length, 1, name);
      return sample[0];
    };
    const original = observation("project-overview-back");
    assert.match(original, /^#agent\//);
    browserFact("project.legacy_diff_return", observation("legacy-diff-back"), original);
    browserFact("project.missing_agent_back", [
      observation("missing-agent-back"), observation("missing-agent-header-actions"),
      observation("missing-agent-copy-session-id"), observation("missing-agent-composer"),
    ], ["#agents", false, false, false]);
    const gap = deletion[`${scope}:deletion:gap-px`];
    assert.equal(gap?.length, 1);
    atLeast("setup.danger_zone_clearance", gap[0], 64);
  }
}

async function main() {
  emit({ product_commit: git("rev-parse", "HEAD"), app_tree: git("rev-parse", "HEAD:app"),
    ruby: rubyVersion, node: process.versions.node, host: `${os.type()} ${os.release()} ${os.arch()}` });
  await run(["--ruby", ruby], async (browser, fixture) => {
    for (const [width, height] of widths) {
      scope = `${width}x${height}`;
      await fixture(true, async vm => {
        const revision = seedWorkspace(vm);
        const parent = await createAgent(vm, { name: "Coordinator" });
        const child = await createAgent(vm, { name: "Needle child", parent_agent_key: parent });
        await publicBrowser(browser, vm, width, height, async page => {
          await shell(page, vm, parent, child);
          await changes(page, vm, parent, revision);
          await workspace(page, vm, width);
        });
      }, 2);
      await fixture(false, vm => publicBrowser(browser, vm, width, height, page => welcome(page, vm)), 0);
    }
  });
  await readFixtureResults();
  assert(seen.size > 0);
  for (const [check, { kind, samples }] of seen) {
    const required = kind === "http" || check === "workspace.desktop_panes" ? ["1440x1000"] :
      check === "workspace.narrow_panes" ? ["390x844"] : widths.map(size => size.join("x"));
    assert.deepEqual([...samples], required, check);
  }
  emit({ status: "pass", checks: seen.size, samples: [...seen.values()].reduce((n, probe) => n + probe.samples.size, 0) });
}

main().catch(error => { console.error(error.stack); process.exitCode = 1; });
