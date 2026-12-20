const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture, reference, target } = require("../support/project_management_fixture.cjs");

const firstSummary = "Parent finished its local task";
const secondSummary = "Child delivered a structured result";
const settings = "/settings/hidden";
const prompt = "Fixture only";
const followUp = "Lifecycle child task";
const focusTitle = "Saved bookmark Focus";
const focusItem = "Check saved workspace history";
const mode = process.argv[4] || "--bookmark-only";
assert(["--bookmark-only", "--expect-hidden-404", "--extended"].includes(mode), "Unknown bookmark check mode");
const baseline = mode === "--expect-hidden-404";

async function until(read, matches, description) {
  const deadline = Date.now() + 15000;
  do {
    const value = await read();
    if (matches(value)) return value;
    await delay(90);
  } while (Date.now() < deadline);
  throw new Error("Fixture did not settle: " + description);
}

async function check(browser, vm) {
  const { context, page } = await vm.pageFor(browser, 1440, 1000);
  const errors = [], network = [];
  page.on("pageerror", error => errors.push(error.message));
  page.on("requestfailed", request => {
    if (!request.url().startsWith(vm.base + "/")) return;
    const reason = request.failure()?.errorText;
    if (reason !== "net::ERR_ABORTED") network.push(request.method() + " " + new URL(request.url()).pathname + " " + reason);
  });
  page.on("response", response => {
    if (!response.ok()) network.push(response.status() + " " + new URL(response.url()).pathname);
  });
  page.setDefaultTimeout(10000);
  const ui = vm.base + "/ui";
  const reopen = async url => {
    await page.goto("about:blank");
    await page.goto(url);
  };
  const go = hash => reopen(ui + "#" + hash);
  const display = text => page.getByText(text, { exact: true });
  const conversation = page.getByRole("region", { name: "Conversation", exact: true });
  const summary = page.getByRole("region", { name: "Summary", exact: true });
  const visibleSummary = async (value, run) => {
    await summary.getByText(new RegExp("Run #" + run + "\\b")).first().waitFor();
    await summary.getByText(new RegExp(value + "|Structured fixture output"), { exact: true }).first().waitFor();
  };
  const summaryBookmark = async bookmark => {
    const card = conversation.getByRole(reference ? "button" : "link", { name: "Open full summary", exact: true }).last();
    await card.waitFor();
    if (reference) {
      const id = await card.getAttribute("data-open-agent-summary-id");
      assert(id, "Pinned Summary card has no bookmark ID");
      return bookmark + "/summary/" + encodeURIComponent(id);
    }
    return new URL(await card.getAttribute("href"), bookmark).href;
  };
  const focus = page.locator(reference ? "[data-agent-focus]" : "#task-focus");
  const apiFor = agent => "/agents/" + encodeURIComponent(agent.key);
  const get = async agent => (await vm.json(apiFor(agent))).agent;
  const done = (agent, result) => until(() => get(agent),
    current => !current.running && current.summary === result && current.last_exit_code === 0, result);
  const sections = item => [{ title: focusTitle, items: [{ title: item }] }];
  const hiddenCounts = async () => (await vm.json(settings)).hidden.counts;
  const pickerProjects = async () => (await vm.json("/quick-agent/options")).projects.map(project => project.key);
  const waitForPinnedCatalog = async expected => {
    if (!reference) return;
    const localCatalog = async () => (await vm.json("/servers/resources")).servers.find(server => server.key === "local");
    // The pinned browser reads a cached catalog. Refresh it through the public
    // resource endpoint after changing visibility on the host.
    await until(localCatalog, server => server && !server.refreshing, "pinned catalog refresh slot");
    await vm.json("/servers/local/resources/refresh", "POST", { force: true }, 202);
    await until(localCatalog, server => server.projects.map(project => project.key).sort().join(",") === expected.join(","),
      "pinned browser catalog has " + expected.join(","));
  };
  const newAgent = (project, name, value) => ({
    project_key: project, name, template_key: "custom", agent: "codex", prompt: value, start: false,
  });
  try {
    const [alpha, neighbor] = await vm.agents();
    const archived = (await vm.json("/agents", "POST", newAgent("alpha", "Hidden archive fixture", "Lifecycle worker held"), 201)).agent;
    const route = apiFor(alpha);
    const bookmark = ui + "#agent/" + alpha.key;
    await vm.json(route + "/start", "POST", {});
    const first = await done(alpha, firstSummary);
    const initialHistory = await vm.json(route + "/conversation");
    const index = initialHistory.conversation.findIndex(block => block.content === prompt);
    assert(index >= 0, "Could not find the first saved prompt");
    const promptIndex = initialHistory.conversation_window_start + index;
    const promptBlock = "/conversation/blocks/" + promptIndex;
    await vm.json(route + "/focus", "PUT", { revision: 0, sections: sections(focusItem) });
    await reopen(bookmark);
    await conversation.getByText(prompt, { exact: true }).last().waitFor({ state: "attached" });
    const savedSummary = await summaryBookmark(bookmark);
    await reopen(savedSummary);
    await visibleSummary(firstSummary, 1);
    assert.equal(new URL(page.url()).hash, new URL(savedSummary).hash);
    console.log("PASS captured a saved Summary URL with its first run ID");

    await go("setup/hidden");
    const hide = page.getByRole("group", { name: "Group visibility for Trial", exact: true })
      .getByRole("button", { name: "Hidden", exact: true });
    const [reply] = await Promise.all([
      page.waitForResponse(response => response.url() === vm.base + settings && response.request().method() === "PATCH"),
      hide.click(),
    ]);
    assert.equal(reply.status(), 200);
    assert.deepEqual(await hiddenCounts(), { groups: 1, hidden_groups: 1, projects: 2, hidden_projects: 2, agents: 3, hidden_agents: 3 });
    assert.deepEqual((await vm.json("/projects")).projects, []);
    assert.deepEqual((await vm.json("/agents")).agents, []);
    if (baseline) {
      await vm.json(route, "GET", undefined, 404);
      console.log("PASS pre-fix hidden active agent returned HTTP 404");
      return;
    }
    assert.deepEqual(await pickerProjects(), []);
    const setup = await vm.json(reference ? "/setup/summary" : "/setup/onboarding");
    assert.equal(setup.setup.onboarding.active, false);
    await waitForPinnedCatalog([]);
    await go("now");
    await page.getByRole("heading", { name: "Coding agent orchestrations using your own harness", exact: true })
      .filter({ visible: true }).first().waitFor();
    console.log("PASS Welcome shown with zero visible projects, agents and creation choices");
    // The pin's Welcome page covers Settings when the list is empty. Restore
    // Neighbor through the public API and check the live browser transition.
    await vm.json(settings, "PATCH", { scope: "project", key: "neighbor", hidden: false });
    await waitForPinnedCatalog(["neighbor"]);
    await go("agents");
    await display("Neighbor Agent").first().waitFor();
    assert.equal(await display("Alpha Agent").count(), 0);
    assert.deepEqual((await vm.json("/agents")).agents.map(agent => agent.key), [neighbor.key]);
    assert.deepEqual(await pickerProjects(), ["neighbor"]);
    console.log("PASS restored catalog shows Neighbor while Alpha remains hidden");
    await vm.json("/projects/alpha", "GET", undefined, 404);
    await vm.json(route);
    console.log("PASS hidden active agent returned HTTP 200, hidden project returned HTTP 404");
    await vm.json("/agents", "POST", newAgent("alpha", "Blocked creation", prompt), 404);
    await vm.json("/agents", "POST", { ...newAgent("alpha", "Blocked quick creation", prompt), quick_agent: true }, 400);

    const reads = ["", "/conversation?limit=1", promptBlock, "/focus", "/prompt-queue"];
    for (const suffix of reads) {
      await vm.json(route + suffix);
      for (const headers of [{}, { Authorization: "Bearer " + randomUUID() }]) {
        const denied = await fetch(vm.base + route + suffix, { headers, signal: AbortSignal.timeout(8000) });
        assert.equal(denied.status, 401);
        const body = await denied.text();
        assert(!body.includes(firstSummary) && !body.includes(focusItem));
      }
    }
    if (!reference) {
      for (const fragment of ["", "/focus"]) {
        const response = await fetch(vm.base + "/ui/fragments/agents/" + alpha.key + fragment,
          { signal: AbortSignal.timeout(8000) });
        assert.equal(response.status, 401);
      }
    }

    const assertBookmarks = async item => {
      await reopen(bookmark);
      await conversation.getByText(prompt, { exact: true }).last().waitFor({ state: "attached" });
      const toggle = page.locator(reference ? '.side-conversation-controls [data-side-conversation="focus"]' : "#task-focus-toggle");
      await toggle.waitFor();
      await toggle.evaluate(button => {
        if (button.getAttribute("aria-pressed") !== "true") button.click();
      });
      await focus.getByRole("checkbox", { name: "Complete item: " + item, exact: true }).waitFor();
      await reopen(savedSummary);
      await visibleSummary(firstSummary, 1);
      assert.equal(page.url(), savedSummary);
    };
    await assertBookmarks(focusItem);
    console.log("PASS authorized Conversation, Focus and saved Summary before restart");
    await page.goto("about:blank");
    await vm.stop();
    await vm.start();
    await waitForPinnedCatalog(["neighbor"]);
    await assertBookmarks(focusItem);
    assert.deepEqual((await vm.json("/agents")).agents.map(agent => agent.key), [neighbor.key]);
    console.log("PASS same saved Summary and Neighbor-only catalog after host restart");

    const restoreGroup = async () => {
      await go("setup/hidden");
      const show = page.getByRole("group", { name: "Group visibility for Trial", exact: true })
        .getByRole("button", { name: "Visible", exact: true });
      const [shown] = await Promise.all([
        page.waitForResponse(response => response.url() === vm.base + settings && response.request().method() === "PATCH"),
        show.click(),
      ]);
      assert.equal(shown.status(), 200);
      await waitForPinnedCatalog(["alpha", "neighbor"]);
      await go("agents");
      await display("Alpha Agent").first().waitFor();
      await display("Neighbor Agent").first().waitFor();
      console.log("PASS restored group shows Alpha and Neighbor in Agents");
    };
    if (mode === "--bookmark-only") {
      await restoreGroup();
      assert.deepEqual(errors, []);
      return;
    }

    await go("agents");
    await page.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    await page.getByRole("button", { name: "Options", exact: true }).click();
    const options = await page.getByRole("combobox", { name: "Project", exact: true }).locator("option").allTextContents();
    assert(options.some(option => option.includes("Neighbor")));
    assert(!options.some(option => option.includes("Alpha")));

    await vm.json(route + "/reading", "PUT", { run_id: first.current_run_id });
    assert.equal((await get(alpha)).unread, false);
    await vm.json(route + "/focus", "PUT", { revision: 1, sections: sections("Edited while hidden") });
    await vm.json(route, "PATCH", { name: "Blocked edit" }, 404);
    await vm.json(route + "/clone", "POST", {}, 404);
    await vm.json(route + "/delegation", "PATCH", { connected: false }, 404);
    await vm.json(route + "/messages", "POST", { prompt: followUp, start: true, client_request_id: randomUUID() });
    const second = await done(alpha, secondSummary);
    assert.equal(second.run_count, 2);
    assert.notEqual(second.current_run_id, first.current_run_id);
    assert.equal(second.unread, true);
    await go("now");
    await page.getByRole("button", { name: "Create", exact: true }).waitFor();
    assert.equal(await display("Alpha Agent").count(), 0);
    assert.equal(await display(secondSummary).count(), 0);

    const archiveRoute = apiFor(archived);
    await vm.json(archiveRoute + "/start", "POST", {});
    await until(() => get(archived), current => current.running, "hidden agent start");
    await vm.json(archiveRoute + "/stop", "POST", {});
    await until(() => get(archived), current => !current.running, "hidden agent stop");
    await vm.json("/agents/archive/preview", "POST", { keys: [archived.key] });
    await vm.json(archiveRoute + "/archive", "POST", {});
    await vm.json(archiveRoute, "GET", undefined, 404);

    await page.goto("about:blank");
    await vm.stop();
    await vm.start();
    await waitForPinnedCatalog(["neighbor"]);
    await assertBookmarks("Edited while hidden");
    const history = await vm.json(route + "/conversation?limit=1");
    const earlier = await vm.json(route + "/conversation?limit=1&before=" + (history.conversation_block_count - promptIndex - 1));
    assert.equal(earlier.conversation[0].content, prompt);
    assert.equal((await vm.json(route + promptBlock)).block.content, prompt);
    await page.goto(bookmark);
    await conversation.getByText(followUp, { exact: true }).last().waitFor({ state: "attached" });
    await reopen(await summaryBookmark(bookmark));
    await visibleSummary(secondSummary, 2);
    assert.deepEqual((await vm.json("/agents")).agents.map(agent => agent.key), [neighbor.key]);

    await restoreGroup();
    await vm.json(archiveRoute, "GET", undefined, 404);
    const regularArchive = (await vm.json("/agents", "POST", newAgent("neighbor", "Readable archive fixture", prompt), 201)).agent;
    await vm.json(apiFor(regularArchive) + "/archive", "POST", {});
    assert.equal((await get(regularArchive)).archived, true);
    await vm.json(apiFor(regularArchive) + "/focus", "PUT", { revision: 0, sections: sections(focusItem) }, 409);

    const deletion = "/projects/alpha/deletion";
    await vm.json(deletion, "POST", { confirmation: "alpha", request_id: "fixture-hidden-bookmark-purge", remove_data: true }, 202);
    await until(() => vm.json(deletion), payload => payload.deletion?.status === "completed", "confirmed purge");
    for (const suffix of reads) await vm.json(route + suffix, "GET", undefined, 404);
    await page.goto(bookmark);
    await page.reload();
    await page.getByText(/^Agent not found\.?$/).last().waitFor();
    assert.equal(await conversation.getByText(prompt, { exact: true }).count(), 0);
    assert.deepEqual((await vm.json("/agents")).agents.map(agent => agent.key), [neighbor.key]);
    vm.workspacesIntact();
    assert.deepEqual(errors, []);
    console.log("1440x1000 PASS Welcome to visible Agents, hidden bookmarks before/after restart, two saved summaries, paged history and Focus");
    console.log("PASS same bearer 200, missing and wrong bearer 401, hidden run/message/Focus/read/archive actions, visibility gates, retained archive and purge 404");
  } catch (error) {
    console.error((await page.locator("body").innerText()).slice(0, 1700));
    if (network.length) console.error("Browser request failures", network.slice(-15));
    console.error(vm.diagnostics());
    throw error;
  } finally {
    await context.close();
  }
}

async function main() {
  const ruby = target === "--ruby" ? process.argv[3] : process.env.TNEXT_REFERENCE_RUBY ||
    execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
  const toolPath = [path.dirname(path.resolve(ruby)), "/usr/bin", "/bin"].join(path.delimiter);
  const vm = await fixture({ codex: path.join(__dirname, "../fixtures/lifecycle_codex.rb"), prompt, toolPath });
  const browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" });
  console.log(target + " Chrome " + browser.version());
  try {
    await vm.start();
    await check(browser, vm);
  } finally {
    await browser.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
