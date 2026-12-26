"use strict";

const { readAgent, readCatalog, writeAgent, writeCatalog, writeDocument } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { once } = require("node:events");
const { mkdir, mkdtemp, readFile, rm, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { execFileSync, spawn } = require("node:child_process");
const { createInterface } = require("node:readline");
const { dirname, join } = require("node:path");
const { createServer } = require("node:net");
const { setTimeout: delay } = require("node:timers/promises");
const { chromium } = require(process.env.TASK_PLAYWRIGHT || "playwright");

const command = process.argv.slice(2).filter(arg => arg !== "--");
const actualHost = command.length > 0;
const legacyServer = process.env.TASK_LEGACY_SERVER;
const original = process.env.TASK_ORIGINAL_EXPORT;
const validationOnly = original || process.env.TASK_VALIDATION_ONLY;
const validationBaseline = process.env.TASK_VALIDATION_BASELINE === "1";
const capture = process.env.TASK_SCREENSHOTS;
const plan = [];
const observations = {};
const projectKey = "atlas";
const name = "Atlas Research";
const promptText = "Check the workspace.\nReturn the result.";
const resultURL = "https://example.com/report?view=full&tab=files#answer";
const reportBody = "# Report preview proof\n\nRead from the disposable workspace.\n";
const fileAttachment = { type: "file", title: "Local report", path: "report.md", url: null,
  description: null, mime_type: "text/markdown" };
const linkAttachment = (title, url) => ({ type: "link", title, path: null, url, description: null, mime_type: null });
const textSection = text => ({ type: "text", text, url: null, attachment: null });
const linkSection = (text, url) => ({ type: "link", text, url, attachment: null });
const attachmentSection = attachment => ({ type: "attachment", text: null, url: null, attachment });
const richSections = [
  textSection("## Result from the fixture\n\n- Workspace proof PROOF\n\nExact   spaces.\n\n~~~text\n\n  line with padding  \n~~~\n\n<i>Literal provider HTML</i>"),
  linkSection("Result reference", resultURL),
  attachmentSection(fileAttachment),
  textSection("| Result | Source |\n| --- | --- |\n| **Ready** | [Named reference][ref] |\n\n[ref]: https://example.com/a_(b)?part=1&part=2#row"),
  attachmentSection(linkAttachment("Attached link", "https://example.com/attachment")),
];
const invalidSections = [
  { type: "text", url: null, attachment: null },
  { type: "attachment", text: null, url: null, attachment: { ...fileAttachment, mime_type: 1, description: undefined } },
  linkSection("Invalid target", "/fixture/report.md"),
  { ...attachmentSection(null), unexpected: true },
  textSection("A [local document][local].\n\n[local]: /fixture/report.md"),
];
const richAttachments = [
  fileAttachment,
  linkAttachment("Duplicate result reference", resultURL),
  linkAttachment("Extra link", "https://example.com/extra"),
];
const fakeCodex = `#!/usr/bin/env ruby
require "json"
exit 0 if ARGV == %w[auth status] || ARGV == ["--version"]
abort "Expected Codex CLI invocation" unless ARGV.first == "exec" && ARGV.include?("--json")
abort "Wrong project workspace" unless Dir.pwd.end_with?("/atlas")
input = STDIN.read
feedback = begin
  JSON.parse(input)
rescue JSON::ParserError
  nil
end
correcting = feedback.is_a?(Hash) && feedback["type"] == "structured_output_validation_error"
prompt = [${JSON.stringify(promptText)}, "Plain result", "Empty result", "Failed result", "Malformed result",
  "Custom result"].find { |value| input.include?(value) }
abort "Wrong prompt" unless correcting || prompt
$stdout.sync = true
session = correcting ? ARGV[-3] : "task-browser-thread"
abort "Correction changed the native session" if correcting && session != "task-browser-thread"
puts JSON.generate("type" => "thread.started", "thread_id" => session)
deadline = Time.now + 20
until File.exist?("../state/release")
  abort "Fixture release timed out" if Time.now >= deadline
  sleep 0.03
end
proof = File.read("../state/proof").strip
if prompt == "Failed result"
  puts JSON.generate("type" => "turn.failed", "error" => { "message" => "Fixture run failed." })
  exit 9
end
schema = JSON.parse(File.read(ARGV.fetch(ARGV.index("--output-schema") + 1)))
default = { "status" => "success", "summary" => nil, "inquiry" => nil, "attachments" => nil,
  "summary_sections" => nil, "agent_title_suggestion" => nil }
result = schema.fetch("required").each_with_object({}) { |key, values| values[key] = default[key] }
result["agent_title_suggestion"] = nil if schema["properties"].key?("agent_title_suggestion")
if correcting
  File.write("../state/feedback.json", JSON.generate(feedback))
  result["summary"] = "Corrected result"
  result["measurement"] = { "samples" => ["proof"] } if schema["properties"].key?("measurement")
else
  case prompt
  when "Plain result"
    result["summary"] = "Plain result with **emphasis**."
  when "Empty result"
    result["summary"] = "  "
  when "Custom result"
    result["summary"] = "Rejected custom result"
    result["measurement"] = { "samples" => [], "extra-value" => true }
  when "Malformed result"
    result["summary"] = "Rejected result"
    result["summary_sections"] = JSON.parse(<<~'JSON')
    ${JSON.stringify(invalidSections)}
    JSON
  else
    result["summary"] = "Preview with #{proof}"
    result["summary_sections"] = JSON.parse(<<~'JSON').map { |section| section["text"] ? section.merge("text" => section["text"].sub("PROOF", proof)) : section }
    ${JSON.stringify(richSections)}
    JSON
    result["attachments"] = JSON.parse(<<~'JSON')
    ${JSON.stringify(richAttachments)}
    JSON
  end
end
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(result))
puts JSON.generate("type" => "turn.completed")
`;

function observe(caseName, metric, actual, expected) {
  const check = `${caseName}:${metric}`;
  plan.push({ check, samples: 1, op: "eq", expect: expected });
  observations[check] = [actual];
  assert.equal(actual, expected, check);
}

async function launch(fixture, port = "0", host = command) {
  const [file, ...args] = host.length ? host : ["ruby", join(__dirname, "../fixtures/task_endpoint_fixture.rb")];
  const processEnv = {
    PATH: process.env.PATH, HOME: fixture.home, TMPDIR: fixture.home,
    TYCHO_STATE_DIR: fixture.state, TYCHO_CODEX: fixture.codex, TYCHO_PORT: port,
  };
  const child = spawn(file, args, { env: processEnv, stdio: ["ignore", "pipe", "inherit"] });
  const closed = once(child, "exit");
  const lines = createInterface({ input: child.stdout });
  try {
    const origin = await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error("Host startup timed out")), 5000);
      function ready(line) {
        clearTimeout(timer);
        resolve(line.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0]);
      }
      lines.once("line", ready);
      child.once("error", error => { clearTimeout(timer); reject(error); });
      child.once("exit", code => { clearTimeout(timer); reject(new Error(`Host exited (${code})`)); });
    });
    assert(origin, "loopback host must report an origin");
    return { origin, stop: async () => { child.kill(); await closed; } };
  } catch (error) {
    child.kill();
    throw error;
  } finally {
    lines.close();
    child.stdout.resume();
  }
}

async function createFixture(root) {
  const fixture = {
    state: join(root, "state"), home: join(root, "home"),
    codex: join(root, "fake-codex"), proof: randomUUID(), token: randomUUID(),
  };
  const atlas = join(root, "atlas");
  const other = join(root, "other");
  for (const dir of [fixture.state, fixture.home, atlas, other]) await mkdir(dir, { mode: 0o700 });
  await writeFile(fixture.codex, fakeCodex, { mode: 0o700 });
  await writeFile(join(atlas, "report.md"), reportBody);
  await writeFile(join(fixture.state, "proof"), fixture.proof);
  await writeFile(join(fixture.state, "remote-token"), fixture.token + "\n", { mode: 0o600 });
  const catalogPath = join(fixture.state, "catalog.json");
  writeCatalog(catalogPath, JSON.stringify({ projects: [
    { key: projectKey, name, path: atlas }, { key: "other", name: "Zeta Notes", path: other },
  ] }));
  await writeFile(catalogPath, readCatalog(catalogPath));
  return fixture;
}

async function run(browser, label, viewport) {
  const root = await mkdtemp(join(tmpdir(), "task-browser-"));
  let server;
  let context;
  try {
    const fixture = await createFixture(root);
    server = await launch(fixture);
    const { origin } = server;
    context = await browser.newContext({
      viewport, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce",
      serviceWorkers: "block", isMobile: label === "narrow", hasTouch: label === "narrow",
    });
    context.setDefaultTimeout(12000);
    context.setDefaultNavigationTimeout(12000);
    let dropReply = false;
    const submissions = [];
    await context.route("**/*", async route => {
      const request = route.request();
      const url = new URL(request.url());
      if (url.origin !== origin) return route.abort();
      if (url.pathname !== "/agents" || request.method() !== "POST") return route.continue();
      submissions.push(request.postDataJSON());
      if (dropReply) {
        dropReply = false;
        const response = await route.fetch();
        assert.equal(response.status(), 201);
        return route.abort();
      }
      return route.continue();
    });
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const dialog = page.getByRole("dialog", { name: "New agent" });
    await page.goto(origin + "/ui#agents");
    const tokenInput = page.getByLabel("Remote token");
    await tokenInput.fill(fixture.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();

    const create = page.getByRole("button", { name: "Create", exact: true });
    await create.press("ArrowDown");
    await page.getByRole("menuitem", { name: "New agent" }).press("Enter");
    const quickPrompt = dialog.getByRole("textbox", { name: "Prompt" });
    await quickPrompt.waitFor();
    observe(label, "quick-agent:prompt-focused", await dialog.evaluate(node => document.activeElement === node.querySelector("textarea")), true);
    await dialog.getByRole("button", { name: "Options" }).click();
    await quickPrompt.fill("Keep the quick prompt");
    const quickName = dialog.getByRole("textbox", { name: "Name (optional)" });
    await quickName.fill("Keep the quick name");
    const project = dialog.getByRole("combobox", { name: "Project" });
    await project.selectOption("other");
    await dialog.getByText("Zeta Notes · Host", { exact: true }).first().waitFor();
    await project.selectOption(projectKey);
    assert.equal(await quickPrompt.inputValue(), "Keep the quick prompt");
    assert.equal(await quickName.inputValue(), "Keep the quick name");
    await page.keyboard.press("Escape");
    await dialog.waitFor({ state: "hidden" });
    await page.waitForFunction(() => document.activeElement?.getAttribute("aria-label") === "Create");

    await page.locator(`a[href="#project/${projectKey}"]`).filter({ hasText: name, visible: true }).click();
    await page.getByRole("heading", { name, exact: true }).waitFor();
    await page.getByRole("link", { name: "New agent", exact: true }).click();
    const form = page.locator("#task-full-entry #task-form");
    const prompt = form.getByRole("textbox", { name: "Prompt" });
    const runButton = form.getByRole("button", { name: "Create and run" });
    await prompt.fill("   ");
    await runButton.click();
    await form.getByText("Prompt is required.").waitFor();
    observe(label, "blank-prompt:post-count", submissions.length, 0);
    await prompt.fill("Check the workspace.");
    await prompt.press("Enter");
    await prompt.press("End");
    await page.keyboard.insertText("Return the result.");
    assert.equal(await prompt.inputValue(), promptText);
    observe(label, "full-form:multiline-post-count", submissions.length, 0);
    await form.getByRole("button", { name: "Options" }).click();
    const nameInput = form.getByRole("textbox", { name: "Name (optional)" });
    await nameInput.fill("Daily check");
    await form.locator("#task-advanced > summary").click();

    const model = form.getByRole("combobox", { name: "Model", exact: true });
    const progress = page.getByRole("region", { name: "New agent", exact: true });
    await model.selectOption({ label: "Custom ID…" });
    await form.getByRole("textbox", { name: "Custom model ID" }).fill("bad model");
    await runButton.click();
    await progress.getByRole("alert").getByText("Invalid Codex model").waitFor();
    await progress.getByRole("button", { name: "Edit request" }).click();
    await prompt.waitFor();
    assert.equal(await prompt.inputValue(), promptText);
    await model.selectOption({ label: "Default" });
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    observe(label, "expanded-form:horizontal-overflow-css-px", overflow, 0);
    if (capture) await page.screenshot({ path: join(capture, `${label}-form.png`) });

    dropReply = true;
    await runButton.click();
    await progress.getByRole("button", { name: "Try again" }).waitFor();
    await page.reload();
    await progress.getByRole("button", { name: "Try again" }).click();
    await page.waitForURL(url => /^#agent\//.test(url.hash));
    const conversationURL = page.url();
    const key = decodeURIComponent(new URL(conversationURL).hash.slice("#agent/".length));
    await page.getByRole("heading", { name: "Daily check" }).waitFor();
    await page.getByText("Run in progress.", { exact: true }).waitFor();
    assert.equal(submissions[1].project_key, projectKey);
    assert.equal(submissions[1].start, true);
    assert.deepEqual(submissions[2], submissions[1]);
    const headers = { Authorization: `Bearer ${fixture.token}` };
    const listed = await (await context.request.get(origin + "/agents", { headers })).json();
    observe(label, "uncertain-create:job-count", listed.agents.length, 1);
    assert.equal(listed.agents[0].key, key);
    const summaryLink = page.getByRole("link", { name: "Summary", exact: true });
    await summaryLink.click();
    await page.waitForURL(conversationURL + "/summary");
    await page.locator("#task-summary").getByText("Run in progress.").waitFor();
    await writeFile(join(fixture.state, "release"), "");
    try {
      await page.getByRole("heading", { name: "Result from the fixture" }).waitFor();
    } catch (error) {
      if (actualHost) {
        const response = await page.request.get(`${origin}/agents/${encodeURIComponent(key)}/conversation`, { headers });
        const { conversation } = await response.json();
        const validation = conversation.filter(block => block.kind === "validation_retry").map(block => block.metadata);
        console.error(`${label}: worker validation ${JSON.stringify(validation)}`);
      }
      throw error;
    }
    observe(label, "polling:same-summary-alias", page.url() === conversationURL + "/summary", true);
    await page.getByRole("link", { name: "Conversation", exact: true }).click();
    await page.waitForURL(conversationURL);

    await page.waitForFunction(() => document.querySelector("#task-summary-link")?.getAttribute("href")?.split("/").length === 4);
    const messages = page.getByRole("region", { name: "Conversation" });
    const assistant = messages.getByText("Assistant", { exact: true });
    const pending = messages.getByRole("button", { name: /^Load (?:\d+ new messages?|conversation update)$/ });
    try {
      await assistant.or(pending).first().waitFor();
      if (await pending.isVisible()) {
        console.log(`${label}: Conversation offered ${await pending.textContent()}`);
        await pending.click();
      }
      await assistant.waitFor();
    } catch (error) {
      if (actualHost) {
        const response = await page.request.get(`${origin}/agents/${encodeURIComponent(key)}/conversation`, { headers });
        const { conversation } = await response.json();
        const blocks = conversation.map(({ kind, role }) => [kind, role]);
        const panels = await page.locator("[data-agent-pane]").evaluateAll(nodes => nodes.map(node => ({
          pane: node.dataset.agentPane, hidden: node.hidden, text: node.innerText.slice(0, 240),
        })));
        console.error(`${label}: Conversation blocks ${JSON.stringify(blocks)} and panels ${JSON.stringify(panels)}`);
      }
      throw error;
    }
    assert.deepEqual(await messages.locator("li > p > strong").allTextContents(),
      actualHost ? ["You", "Assistant", "Summary"] : ["You", "Summary", "Assistant", "Summary"]);
    const runLink = messages.getByRole("link", { name: "Open full summary" }).last();
    const savedHash = actualHost ? new URL(conversationURL).hash + "/summary/" + listed.agents[0].current_run_id : null;
    if (actualHost) observe(label, "new-run:card-href", await runLink.getAttribute("href"), savedHash);
    await runLink.click();
    await page.waitForURL(url => /\/summary\/[^/]+$/.test(url.hash));
    const summaryURL = page.url();
    await page.getByRole("heading", { name: "Result from the fixture" }).waitFor();
    await page.getByText(`Workspace proof ${fixture.proof}`, { exact: true }).waitFor();
    await page.getByText("success", { exact: true }).waitFor();
    const link = page.getByRole("link", { name: "Result reference", exact: true });
    assert.equal(await link.getAttribute("href"), actualHost ? resultURL : "https://example.com/report");
    assert.equal(await link.getAttribute("target"), "_blank");
    assert.equal(await link.getAttribute("rel"), "noopener noreferrer");
    assert.equal(await page.getByRole("link", { name: "Unsafe reference" }).count(), 0);
    if (actualHost) await checkRichResult(page, origin, key, headers, label);
    if (capture) await page.screenshot({ path: join(capture, `${label}-summary.png`) });
    await page.goBack();
    await page.waitForURL(conversationURL);
    await page.getByRole("region", { name: "Conversation" }).waitFor();
    await page.goForward();
    await page.waitForURL(summaryURL);

    await server.stop();
    server = await launch(fixture, new URL(origin).port);
    await page.reload();
    await page.getByText(`Workspace proof ${fixture.proof}`, { exact: true }).waitFor();
    observe(label, "restart:same-summary-url", page.url() === summaryURL, true);
    if (actualHost) await checkRichResult(page, origin, key, headers, label + "-restart");
    await page.goto(summaryURL.replace(/\/[^/]+$/, "/missing"));
    await page.getByText("Summary not found.", { exact: true }).waitFor();
    await page.goto(conversationURL);
    await page.getByRole("region", { name: "Conversation" }).getByText("Assistant", { exact: true }).waitFor();
    if (actualHost) {
      observe(label, "new-run:card-href-after-restart", await runLink.getAttribute("href"), savedHash);
      await runLink.click();
      await page.waitForURL(summaryURL);
      const desktop = viewport.width >= 900;
      const backId = desktop ? "detail-close" : "project-back";
      await page.waitForFunction(({ id, hash }) => {
        const link = document.getElementById(id);
        return link && !link.hidden && new URL(link.href).hash === hash;
      }, { id: backId, hash: new URL(conversationURL).hash });
      await page.getByRole("link", { name: desktop ? "Close detail view" : "Back", exact: true }).click();
      await page.waitForURL(conversationURL);
    }
    await page.getByRole("link", { name: "Project: " + name, exact: true }).click();
    await page.getByRole("link", { name: "New agent", exact: true }).click();
    await prompt.fill("Save for later.");
    await form.getByRole("button", { name: "Options", exact: true }).click();
    await nameInput.fill("Saved task");
    await form.getByRole("button", { name: "Create", exact: true }).click();
    await page.getByRole("heading", { name: "Saved task" }).waitFor();
    await page.locator(".task-event-group:not([open]) > summary").filter({ hasText: "System context" }).waitFor();
    observe(label, "create-idle:start", submissions.at(-1).start, false);
    await page.getByRole("link", { name: "Summary", exact: true }).click();
    await page.getByText("No summary yet.", { exact: true }).waitFor();
    if (actualHost) {
      await checkTerminalResults(page, origin, headers);
    } else {
      await page.goto(summaryURL);
      await page.getByRole("link", { name: "Previous summary" }).click();
      await page.getByText("Earlier saved result.", { exact: true }).waitFor();
      assert.equal(decodeURIComponent(new URL(page.url()).hash.split("/").at(-1)), "older/run #1");
      await page.getByText("partial", { exact: true }).waitFor();
      await page.getByRole("link", { name: "Next summary" }).click();
      await page.getByRole("heading", { name: "Result from the fixture" }).waitFor();
      assert.equal(page.url(), summaryURL);
    }
    assert.deepEqual(errors, []);
    console.log(`${label}: create idle and run, one receipt after lost reply, conversation and stable summary after restart`);
  } finally {
    await context?.close();
    await server?.stop();
    await rm(root, { recursive: true, force: true });
  }
}

async function checkRichResult(page, origin, key, headers, label) {
  const runId = new URL(page.url()).hash.split("/").at(-1);
  const fragmentPath = origin + "/ui/fragments/agents/" + encodeURIComponent(key) + "?summary=" + runId;
  assert.equal((await page.request.get(fragmentPath)).status(), 401);
  const response = await page.request.get(fragmentPath, { headers });
  assert.equal(response.status(), 200);
  assert.equal(response.headers()["cache-control"], "no-store");
  assert.match(response.headers()["content-type"], /^text\/html/);
  assert((await response.text()).includes("Literal provider HTML"), "HTML response contains saved content");
  const result = page.locator("#task-result");
  const sections = result.locator(".task-summary-sections > div");
  observe(label, "rich:section-count", await sections.count(), 5);
  assert.match(await sections.nth(0).textContent(), /Exact {3}spaces\./);
  assert.equal(await sections.nth(0).locator("pre code").textContent(), "\n  line with padding  \n");
  assert.equal(await result.locator("i").count(), 0);
  await result.getByText("<i>Literal provider HTML</i>", { exact: true }).waitFor();
  assert.equal(await sections.nth(1).getByRole("link").getAttribute("href"), resultURL);
  const report = sections.nth(2).getByRole("link", { name: "Local report", exact: true });
  const summaryURL = page.url();
  await report.click();
  const preview = page.getByRole("region", { name: "Attachment preview", exact: true });
  await preview.getByRole("heading", { name: "Report preview proof", exact: true }).waitFor();
  observe(label, "rich:file-preview", await preview.getByText("Read from the disposable workspace.", { exact: true }).isVisible(), true);
  await page.getByRole("button", { name: "Close preview", exact: true }).click();
  await preview.waitFor({ state: "hidden" });
  assert.equal(page.url(), summaryURL);
  assert.equal(await sections.nth(3).getByRole("link", { name: "Named reference" }).getAttribute("href"),
    "https://example.com/a_(b)?part=1&part=2#row");
  assert.equal(await sections.nth(4).getByRole("link", { name: "Attached link", exact: true }).count(), 1);
  assert.equal(await result.getByRole("link", { name: "Extra link", exact: true }).count(), 1);
  assert.equal(await result.getByRole("link", { name: "Credential reference" }).count(), 0);
  assert.equal(await result.getByRole("link", { name: "Duplicate result reference" }).count(), 0);
  assert.equal(await result.getByText("Local report", { exact: true }).count(), 1);
  assert.equal(await result.getByText(/Preview with/).count(), 0);
  observe(label, "rich:horizontal-overflow-css-px", await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
}

async function checkTerminalResults(page, origin, headers) {
  for (const [prompt, visible, outcome] of [
    ["Plain result", "Plain result with emphasis.", "success"],
    ["Empty result", "No summary text was saved.", "success"],
    ["Failed result", "Fixture run failed.", "failed"],
  ]) {
    const response = await page.request.post(origin + "/agents", { headers, data: {
      project_key: projectKey, prompt, start: true, client_request_id: randomUUID(),
    } });
    assert.equal(response.status(), 201);
    const { agent } = await response.json();
    const hash = "#agent/" + encodeURIComponent(agent.key) + "/summary";
    await page.goto(origin + "/ui" + hash);
    const summary = page.locator("#task-summary");
    await summary.getByText(visible, { exact: true }).waitFor();
    assert.equal(await summary.locator("#task-outcome").textContent(), outcome);
    assert.equal(new URL(page.url()).hash, hash, "polling preserves the selected hash");
  }
}

async function runLegacy(browser, label, viewport) {
  const root = await mkdtemp(join(tmpdir(), "legacy-summary-browser-"));
  let server;
  let context;
  try {
    const fixture = await createFixture(root);
    // Create completed runs before converting them to the pre-history record shape.
    await writeFile(join(fixture.state, "release"), "");
    server = await launch(fixture, "0", legacyServer ? ["ruby", legacyServer] : command);
    const { origin } = server;
    const headers = { Authorization: "Bearer " + fixture.token, "Content-Type": "application/json" };
    const response = await fetch(origin + "/agents", {
      method: "POST", headers, signal: AbortSignal.timeout(5000),
      body: JSON.stringify({ project_key: projectKey, prompt: "Plain result", start: true }),
    });
    assert.equal(response.status, 201);
    const { agent } = await response.json();
    const key = encodeURIComponent(agent.key);
    const deadline = Date.now() + 12000;
    let saved;
    do {
      assert(Date.now() < deadline, "Legacy server did not save the completed run");
      const detail = await fetch(origin + "/agents/" + key, { headers, signal: AbortSignal.timeout(3000) });
      assert.equal(detail.status, 200);
      saved = (await detail.json()).agent;
      if (saved.running) await new Promise(resolve => setTimeout(resolve, 100));
    } while (saved.running);
    assert.equal(saved.status, "succeeded");
    assert.equal(saved.current_run_id, agent.current_run_id);
    assert.equal(saved.summary, "Plain result with **emphasis**.");
    const stored = await fetch(origin + "/agents", {
      method: "POST", headers, signal: AbortSignal.timeout(5000),
      body: JSON.stringify({ project_key: projectKey, name: "Older rich result", prompt: "Plain result", start: true }),
    });
    assert.equal(stored.status, 201);
    const older = (await stored.json()).agent;
    await pollResult(async () => {
      const response = await fetch(origin + "/agents/" + encodeURIComponent(older.key), { headers });
      assert.equal(response.status, 200);
      return (await response.json()).agent;
    });
    await server.stop();
    // Keep the original run IDs but omit the ledger and rich result fields.
    for (const completed of [agent, older]) {
      const path = join(fixture.state, "agent-runs", completed.key + ".json");
      const plain = JSON.parse(readAgent(path));
      assert.equal(plain.current_run_id, completed.current_run_id);
      delete plain.history;
      delete plain.result_details;
      writeAgent(path, JSON.stringify(plain));
    }
    const storedPath = join(fixture.state, "agent-runs", older.key + ".json");
    const record = JSON.parse(readAgent(storedPath, "utf8"));
    assert.equal(record.current_run_id, older.current_run_id);
    record.result_details = {
      summary_sections: [
        { type: "text", text: "## Older saved rich result\n\n[Safe saved link](https://example.com/saved) and [Unsafe Markdown link](javascript:void(0))." },
        { type: "link", text: "Unsafe reference", url: "javascript:void(0)" },
        { type: "link", text: "Credential reference", url: "https://fixture-user@example.com/" },
        { type: "attachment", attachment: { type: "file", title: "Older report", path: "report.md" } },
      ],
      attachments: [{ type: "link", title: "Unsafe saved attachment", url: "file:///fixture/report.md" }],
    };
    writeAgent(storedPath, JSON.stringify(record));
    server = await launch(fixture, new URL(origin).port);

    context = await browser.newContext({
      viewport, deviceScaleFactor: 1, colorScheme: "dark", reducedMotion: "reduce",
      serviceWorkers: "block", isMobile: label === "narrow", hasTouch: label === "narrow",
    });
    context.setDefaultTimeout(12000);
    context.setDefaultNavigationTimeout(12000);
    await context.route("**/*", route => new URL(route.request().url()).origin === origin ?
      route.continue() : route.abort());
    const page = await context.newPage();
    const rootURL = origin + "/ui#agent/" + key;
    await page.goto(rootURL);
    await page.getByLabel("Remote token").fill(fixture.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    const conversation = page.getByRole("region", { name: "Conversation" });
    const runLink = conversation.getByRole("link", { name: "Open full summary", exact: true });
    await runLink.waitFor();
    const expected = new URL(rootURL + "/summary/" + saved.current_run_id);
    observe(label, "legacy-run:card-href", await runLink.getAttribute("href"), expected.hash);
    await runLink.click();
    await page.waitForURL(expected.href);
    await page.getByRole("region", { name: "Summary" }).getByText("Plain result with emphasis.", { exact: true }).waitFor();
    await page.reload();
    await page.getByRole("region", { name: "Summary" }).getByText("Plain result with emphasis.", { exact: true }).waitFor();
    observe(label, "legacy-run:summary-href-after-reload", page.url(), expected.href);
    await page.goto(origin + "/ui#agent/" + encodeURIComponent(older.key));
    const olderSummary = conversation.getByRole("link", { name: "Open full summary", exact: true });
    await olderSummary.click();
    const oldHash = "#agent/" + encodeURIComponent(older.key) + "/summary/" + older.current_run_id;
    await page.waitForURL(origin + "/ui" + oldHash);
    observe(label, "legacy-rich:preserved-run-id", new URL(page.url()).hash, oldHash);
    const oldResult = page.getByRole("region", { name: "Summary", exact: true });
    await oldResult.getByRole("heading", { name: "Older saved rich result", exact: true }).waitFor();
    assert.equal(await oldResult.getByRole("link", { name: "Safe saved link", exact: true }).getAttribute("href"), "https://example.com/saved");
    await oldResult.getByText(/Unsafe Markdown link/).waitFor();
    observe(label, "legacy-rich:unsafe-link-count", await oldResult.getByRole("link", { name: /Unsafe|Credential/ }).count(), 0);
    await oldResult.getByRole("link", { name: "Older report", exact: true }).click();
    const preview = page.getByRole("region", { name: "Attachment preview", exact: true });
    await preview.getByRole("heading", { name: "Report preview proof", exact: true }).waitFor();
    await page.getByRole("button", { name: "Close preview", exact: true }).click();
    await page.reload();
    await oldResult.getByRole("heading", { name: "Older saved rich result", exact: true }).waitFor();
    assert.equal(new URL(page.url()).hash, oldHash);
    console.log(label + ": opened the same saved run from the completed card after a host upgrade");
  } finally {
    await context?.close();
    await server?.stop();
    await rm(root, { recursive: true, force: true });
  }
}

const schemaErrors = [
  ["missing_field", "$.summary_sections[0].text"],
  ["missing_field", "$.summary_sections[1].attachment.description"],
  ["wrong_type", "$.summary_sections[1].attachment.mime_type", ["string", "null"]],
  ["unexpected_field", "$.summary_sections[3].unexpected"],
];
const semanticErrors = [
  ["too_short", "$.summary_sections[0].text"],
  ["local_link_not_allowed", "$.summary_sections[2].url"],
  ["wrong_type", "$.summary_sections[3].attachment", ["object"]],
  ["local_link_not_allowed", "$.summary_sections[4].text.link[0]"],
];
const customErrors = [
  ["unexpected_field", '$.measurement["extra-value"]'],
  ["no_matching_schema", "$.measurement.samples"],
];
const customSchema = { type: "object", additionalProperties: false,
  required: ["status", "summary", "measurement"],
  properties: {
    status: { type: "string" }, summary: { type: "string" },
    measurement: { type: "object", additionalProperties: false, required: ["samples"],
      properties: { samples: { anyOf: [{ type: "array", minItems: 1, items: { type: "string" } }, { type: "null" }] } } },
  },
};

async function pollResult(read) {
  const deadline = Date.now() + 12000;
  while (Date.now() < deadline) {
    const value = await read();
    if (value && value.running !== true) return value;
    await delay(100);
  }
  assert.fail("The fixture worker did not reach its terminal result");
}

async function launchOriginal(fixture) {
  const socket = createServer().listen(0, "127.0.0.1");
  await once(socket, "listening");
  const { port } = socket.address();
  await new Promise(resolve => socket.close(resolve));
  const origin = "http://127.0.0.1:" + port;
  const ruby = execFileSync("ruby", ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" });
  const gemPath = execFileSync(ruby, ["-e", "print Gem.path.join(File::PATH_SEPARATOR)"], { encoding: "utf8" });
  const schedules = join(fixture.state, "schedules.yml");
  await writeFile(schedules, "schedules: []\n");
  const child = spawn(ruby, ["test/browser/project_creation_server.rb", "serve", "--host", "127.0.0.1", "--port", String(port)], {
    cwd: original, stdio: ["ignore", "ignore", "inherit"],
    env: {
      PATH: [dirname(ruby), "/usr/bin", "/bin"].join(":"), GEM_PATH: gemPath,
      HOME: fixture.home, TMPDIR: fixture.home, TYCHO_PROJECT_TEST_HOME: fixture.home,
      TYCHO_HOME: fixture.state, TYCHO_LOGS_ROOT: join(fixture.state, "logs"),
      TYCHO_CONFIG_PATH: join(fixture.state, "catalog.json"), TYCHO_SCHEDULES_PATH: schedules,
      TYCHO_REMOTE_TOKEN: fixture.token, TYCHO_CODEX_BIN: fixture.codex, TYCHO_GH_BIN: "/usr/bin/false",
    },
  });
  const closed = once(child, "exit");
  const stop = async () => { child.kill(); await closed; };
  try {
    await pollResult(async () => {
      assert.equal(child.exitCode, null);
      const response = await fetch(origin + "/projects", {
        headers: { Authorization: "Bearer " + fixture.token }, signal: AbortSignal.timeout(1000),
      }).catch(() => null);
      return response?.ok;
    });
    return { origin, stop };
  } catch (error) {
    await stop();
    throw error;
  }
}

async function checkValidation(browser, label, viewport, custom) {
  const root = await mkdtemp(join(tmpdir(), "summary-validation-"));
  let server, context;
  try {
    const fixture = await createFixture(root);
    await writeFile(join(fixture.state, "release"), "");
    if (custom) {
      writeDocument(fixture.state, "settings", "result-schema", customSchema);
    }
    server = original ? await launchOriginal(fixture) : await launch(fixture);
    const { origin } = server;
    const headers = { Authorization: "Bearer " + fixture.token };
    context = await browser.newContext({ viewport, isMobile: label === "narrow", hasTouch: label === "narrow",
      colorScheme: "dark", reducedMotion: "reduce", serviceWorkers: "block" });
    context.setDefaultTimeout(12000);
    await context.route("**/*", route => new URL(route.request().url()).origin === origin ? route.continue() : route.abort());
    const prompt = custom ? "Custom result" : "Malformed result";
    const response = await context.request.post(origin + "/agents", {
      headers, data: { project_key: projectKey, name: prompt, prompt, start: true, agent: "codex" },
    });
    assert.equal(response.status(), 201);
    const { agent } = await response.json();
    const route = "/agents/" + encodeURIComponent(agent.key);
    const saved = await pollResult(async () => {
      const response = await context.request.get(origin + route, { headers });
      assert.equal(response.status(), 200);
      const { agent: current } = await response.json();
      return current.finished_at && current;
    });
    assert.equal(saved.status, "succeeded", saved.summary);
    assert.equal(saved.summary, "Corrected result");
    const history = await context.request.get(origin + route + "/conversation", { headers });
    assert.equal(history.status(), 200);
    const { conversation } = await history.json();
    const event = conversation.find(block => block.kind === "validation_retry");
    const feedback = JSON.parse(await readFile(join(fixture.state, "feedback.json"), "utf8"));
    const errors = feedback.errors.map(error => [error.code, error.path, ...(error.expected ? [error.expected] : [])]);
    console.log(JSON.stringify({ viewport: label, custom, correction: feedback.correction_attempt, errors: feedback.errors }));
    assert(event, JSON.stringify(conversation.map(block => block.kind)));
    assert.deepEqual(event.metadata.errors, feedback.errors);
    assert.equal(feedback.correction_attempt, 1);
    if (validationBaseline) {
      assert(!errors.some(([code]) => code === "local_link_not_allowed"), JSON.stringify(errors));
      return;
    }
    assert.deepEqual(errors, custom ? customErrors : schemaErrors.concat(semanticErrors));

    const page = await context.newPage();
    await page.goto(origin + "/ui#agent/" + encodeURIComponent(agent.key));
    await page.getByLabel("Remote token").fill(fixture.token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    const retry = page.getByText(/Structured output failed/).filter({ visible: true });
    await retry.click();
    const path = custom ? "$.measurement.samples" : "$.summary_sections[2].url";
    await page.getByText(path, { exact: true }).waitFor();
    await (original ? page.getByRole("button", { name: "Open full summary", exact: true }) :
      page.getByRole("link", { name: "Open full summary", exact: true })).last().click();
    await page.waitForURL(url => /\/summary\/[^/]+$/.test(url.hash));
    const summary = page.getByRole("region", { name: "Summary", exact: true });
    const corrected = summary.getByText("Corrected result", { exact: true });
    await corrected.waitFor();
    assert.equal(await summary.getByText(/^Rejected (custom )?result$/).count(), 0);
    observe(label, custom ? "custom:corrected-summary" : "malformed:corrected-summary", await corrected.isVisible(), true);
  } finally {
    await context?.close();
    await server?.stop();
    await rm(root, { recursive: true, force: true });
  }
}

(async () => {
  assert(!legacyServer || actualHost, "TASK_LEGACY_SERVER requires a candidate host command");
  if (capture) await mkdir(capture, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.TASK_CHROME || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    headless: true,
  });
  try {
    console.log(`Chrome ${browser.version()} / ${original ? "pinned original" : actualHost ? "integrated host" : "HTTP endpoint fixture"}`);
    for (const [label, viewport] of [["desktop", { width: 1440, height: 900 }], ["narrow", { width: 390, height: 844 }]]) {
      if (!validationOnly) await run(browser, label, viewport);
      if (actualHost && !validationOnly) await runLegacy(browser, label, viewport);
      if (actualHost || original) {
        await checkValidation(browser, label, viewport, false);
        if (!validationBaseline) await checkValidation(browser, label, viewport, true);
      }
    }
    if (capture) {
      await writeFile(join(capture, "plan.json"), JSON.stringify(plan, null, 2));
      await writeFile(join(capture, "observations.json"), JSON.stringify(observations, null, 2));
    }
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
