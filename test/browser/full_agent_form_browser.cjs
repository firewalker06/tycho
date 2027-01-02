"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { chromium } = require(process.env.TASK_PLAYWRIGHT || process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture, pin } = require("../support/attachment_fixture.cjs");

const [target, input, scope] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && input,
  "Use --reference REPO, --ruby SERVER_RB, or --binary EXECUTABLE, followed by optional --quick-only");
assert(scope === undefined || scope === "--quick-only");
const original = target === "--reference";
const fullHash = "#project/atlas/agent/new";
const projectHash = "#project/atlas";
const quickText = "Collect the attachment examples.";

async function exercise(browser, product, width, height) {
  const vm = await fixture(target, product, { configure({ root, state, workspace, env }) {
    const configured = { key: "atlas", name: "Atlas", path: workspace, agent: "codex", model: "gpt-5",
      reasoning_effort: "medium", response_style: "Use precise language.", sandbox_mode: "workspace-write",
      agent_templates: [{ key: "custom", name: "Custom", prompt: original ? "" : quickText, sandbox_mode: "workspace-write" }] };
    const config = JSON.stringify({ projects: [configured] });
    writeCatalog(path.join(state, "catalog.json"), config);
    if (original) {
      fs.writeFileSync(path.join(root, "hq.yml"), config);
    }
  } });
  const context = await browser.newContext({ viewport: { width, height }, isMobile: width === 390, hasTouch: width === 390,
    reducedMotion: "reduce", serviceWorkers: "block", extraHTTPHeaders: { Authorization: "Bearer " + vm.token } });
  context.setDefaultTimeout(12000);
  await context.route("**/*", route => new URL(route.request().url()).origin === vm.base ? route.continue() : route.abort());
  const page = await context.newPage();
  const posts = [];
  const errors = [];
  let loseReply = false;
  let lostKey;
  page.on("pageerror", error => errors.push(error.message));
  await page.route(vm.base + "/agents", async route => {
    if (route.request().method() !== "POST") return route.fallback();
    posts.push(route.request().postDataJSON());
    if (!loseReply) return route.continue();
    loseReply = false;
    const response = await route.fetch();
    assert.equal(response.status(), 201);
    lostKey = (await response.json()).agent.key;
    return route.abort("connectionfailed");
  });

  const form = page.locator(original ? "main #agent-form" : "main #task-full-entry #task-form");
  const prompt = form.locator("textarea[name=prompt]");
  const heading = text => page.getByRole("heading", { name: text, exact: true });
  const back = page.getByRole(original ? "button" : "link", { name: "Back", exact: true });
  const quick = original ? page.locator("dialog#quick-agent-dialog") : page.getByRole("dialog", { name: "New agent" });
  const quickPrompt = quick.locator("textarea[name=prompt]");
  const catalogCreate = original ? page.locator("#quick-agent-fab") : page.locator("#task-create > button");
  const catalogFilter = !original ? page.locator("#filter") : page.getByRole("searchbox", { name: "Filter agents and projects" });
  const count = async () => (await vm.json("/agents")).agents.length;
  const openOptions = async () => {
    const options = original ? form.locator(".agent-options > summary") : form.getByRole("button", { name: "Options", exact: true });
    if (original ? !(await options.evaluate(node => node.parentElement.open)) : (await options.getAttribute("aria-expanded")) !== "true") {
      await options.click();
    }
  };
  const openAdvanced = async () => {
    await openOptions();
    const summary = form.locator(original ? ".agent-advanced-config > summary" : "#task-advanced > summary");
    if (!(await summary.evaluate(node => node.parentElement.open))) await summary.click();
  };
  const submit = (parent, title) => Promise.all([
    page.waitForResponse(response => response.url() === vm.base + "/agents" && response.request().method() === "POST"),
    parent.getByRole("button", { name: title }).click(),
  ]).then(([response]) => response);
  const waitAt = hash => page.waitForURL(url => url.hash === hash);
  const openFromProject = async () => {
    const entry = original ? page.locator('[data-create-agent="atlas"]').filter({ visible: true }).first()
      : page.getByRole("link", { name: "New agent", exact: true });
    await entry.click();
    await waitAt(fullHash);
    await form.waitFor();
  };
  async function shortcutFromCatalog() {
    await catalogCreate.waitFor();
    await catalogFilter.press("c");
    assert.equal(await catalogFilter.inputValue(), "c");
    assert.equal(await quick.isVisible(), false);
    await catalogFilter.fill("");
    // The catalog focuses its search field. Send the shortcut to a page control outside the field.
    await catalogCreate.press("c");
    await quickPrompt.waitFor();
    assert.equal(await quickPrompt.evaluate(node => node === document.activeElement), true);
  }

  async function coldQuick() {
    const before = posts.length;
    await page.goto(vm.base + "/ui#agents");
    await shortcutFromCatalog();
    await quickPrompt.press("Escape");
    await quick.waitFor({ state: "hidden" });
    assert.equal(new URL(page.url()).hash, "#agents");
    assert.equal(posts.length, before);
  }

  async function warmQuick() {
    const before = posts.length;
    const agentCount = await count();
    await page.goto(vm.base + "/ui#agents");
    await shortcutFromCatalog();
    await quick.getByRole("button", { name: "Close", exact: true }).click();
    await quick.waitFor({ state: "hidden" });
    assert.equal(new URL(page.url()).hash, "#agents");
    assert.equal(posts.length, before);
    await catalogCreate.click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    await quickPrompt.waitFor();
    assert.equal(await quickPrompt.evaluate(node => node === document.activeElement), true);
    await quickPrompt.fill(quickText);
    if (!original) {
      const access = quick.locator('[name="sandbox_mode"]');
      await access.and(quick.locator("select:enabled")).waitFor();
      assert.equal(await access.inputValue(), "workspace-write");
      await access.selectOption("danger-full-access");
    }
    await quickPrompt.press("End");
    await quickPrompt.press("Shift+Enter");
    await page.keyboard.insertText("Return the fixture result.");
    assert.equal(await quickPrompt.inputValue(), quickText + "\nReturn the fixture result.");
    assert.equal(posts.length, before);
    await quick.getByRole("button", { name: /^Create and run$/i })
      .and(quick.locator("button:enabled")).waitFor();
    const quickReply = page.waitForResponse(response => response.url() === vm.base + "/agents" && response.request().method() === "POST");
    await quickPrompt.press("Enter");
    const reply = await quickReply;
    assert.equal(reply.status(), 201);
    const { agent: started } = await reply.json();
    if (!original) assert.equal(started.sandbox_mode, "danger-full-access");
    await waitAt("#agent/" + encodeURIComponent(started.key));
    assert.deepEqual([posts.length, posts[before].start, posts[before].project_key, await count()],
      [before + 1, true, "atlas", agentCount + 1]);
    await vm.completed(started.key);
    assert.deepEqual(errors, []);
    return { cold_shortcut: true, warm_shortcut: true, shortcut_target: "Create button", filter_typed_c: true,
      escape_and_close_posts: 0, create_menu: true, quick_shift_enter_posts: 0, quick_enter_posts: 1, quick_runs: 1, page_errors: 0 };
  }

  try {
    await vm.start();
    await coldQuick();
    await page.goto(vm.base + "/ui" + projectHash);
    if (scope === "--quick-only") {
      await heading("Atlas").waitFor();
      console.log(JSON.stringify({ target, width, height, ...await warmQuick() }));
      return;
    }
    await openFromProject();
    await heading("New agent").waitFor();
    assert.equal(await form.evaluate(node => Boolean(node.closest("dialog"))), false);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
    assert.equal(await form.evaluate(node => node.querySelector("textarea").rows), 9);
    await prompt.fill("First line");
    await prompt.press("End");
    await prompt.press("Enter");
    await page.keyboard.insertText("Second line");
    assert.equal(await prompt.inputValue(), "First line\nSecond line");
    assert.deepEqual([posts.length, await count()], [0, 0]);

    await openAdvanced();
    if (!original) {
      const positions = await Promise.all(["response_style_mode", "agent", "model", "reasoning_effort"].map(name =>
        form.locator("select[name=" + name + "]").evaluate(node => node.closest("label").getBoundingClientRect().toJSON())));
      if (width === 390) {
        assert(positions.every((rect, index) => !index || rect.top >= positions[index - 1].bottom));
      } else {
        assert(positions[1].left >= positions[0].right && positions[2].top >= positions[0].bottom);
        assert(positions[3].left >= positions[2].right);
      }
    }
    const name = form.getByLabel("Name (optional)", { exact: true });
    const style = form.locator('select[name="response_style_mode"]');
    if (!original) {
      const data = await vm.json("/quick-agent/options");
      const responseStyle = data.projects.find(item => item.key === "atlas").creation_defaults.response_style_options;
      assert.deepEqual(await style.locator("option").evaluateAll(items => items.map(item => [item.value, item.textContent])),
        responseStyle.choices);
      assert.equal(await style.inputValue(), responseStyle.default);
      assert.equal(responseStyle.default, "template");
      const access = form.locator('[name="sandbox_mode"]');
      assert.equal(await access.inputValue(), "workspace-write");
      await access.selectOption("read-only");
    }
    await name.fill("Saved draft");
    await style.selectOption("disabled");
    const model = original ? form.locator('[name="model"]') : form.getByRole("textbox", { name: "Custom model ID" });
    assert.equal(await model.inputValue(), "gpt-5");
    assert.equal(await form.locator('[name="reasoning_effort"]').inputValue(), "medium");
    assert((await form.innerText()).includes(vm.workspace));

    await back.click();
    await waitAt(projectHash);
    await openFromProject();
    assert.equal(await prompt.inputValue(), "First line\nSecond line");
    await page.reload();
    await prompt.waitFor();
    assert.equal(await prompt.inputValue(), "First line\nSecond line");
    await openAdvanced();
    assert.equal(await name.inputValue(), "Saved draft");
    assert.equal(await style.inputValue(), "disabled");
    if (!original) assert.equal(await form.locator('[name="sandbox_mode"]').inputValue(), "read-only");
    assert.equal(await model.inputValue(), "gpt-5");
    if (!original) {
      await form.locator('[name="agent"]').selectOption("claude");
      const choices = form.locator('[name="model"] option');
      await form.locator('option[value="claude-fable-5-2"]').waitFor({ state: "attached" });
      assert.deepEqual(await choices.evaluateAll(nodes => nodes.map(n => n.value).filter(s => s.startsWith("claude-"))),
        ["claude-fable-5-2", "claude-opus-5-6", "claude-opus-5-5", "claude-sonnet-5-6", "claude-haiku-5-5"]);
    }
    await form.getByRole("button", { name: "Cancel", exact: true }).click();
    await waitAt(projectHash);
    await openFromProject();
    await openOptions();
    assert.equal(await name.inputValue(), "");
    await page.waitForFunction(value => document.querySelector('main textarea[name="prompt"]')?.value === value,
      original ? "" : quickText);
    assert.deepEqual([posts.length, await count()], [0, 0]);

    if (width === 390 || original) {
      await prompt.fill("    " + quickText + "\nLast edi");
      await prompt.press("End");
      await prompt.press("t");
      await prompt.press("Enter");
    }
    const savedPrompt = await prompt.inputValue();
    assert.equal(savedPrompt, width === 390 || original ? "    " + quickText + "\nLast edit\n" : quickText);
    await name.fill("Idle fixture " + width);
    const idleResponse = await submit(form, /^Create$/);
    assert.equal(idleResponse.status(), 201);
    const { agent: idle } = await idleResponse.json();
    await waitAt("#agent/" + encodeURIComponent(idle.key));
    assert.equal(posts.length, 1);
    assert.deepEqual([posts[0].project_key, posts[0].start, posts[0].template_key, posts[0].sandbox_mode],
      ["atlas", false, "custom", "workspace-write"]);
    const storedIdle = (await vm.json("/agents/" + encodeURIComponent(idle.key))).agent;
    assert.equal(storedIdle.model, "gpt-5");
    if (!original) assert.equal(storedIdle.sandbox_mode, "workspace-write");
    assert.equal(storedIdle.running, false);
    assert.equal(storedIdle.run_count, 0);
    if (!original) {
      assert.equal(posts[0].prompt, savedPrompt);
      assert.equal(storedIdle.prompt, savedPrompt);
      await page.reload();
      await page.getByText(savedPrompt, { exact: true }).waitFor();
      assert.equal(await page.getByText(savedPrompt, { exact: true }).count(), 1);
      const start = page.getByRole("button", { name: "Run saved prompt", exact: true });
      await start.waitFor();
      const composer = page.locator("#task-turn-prompt");
      assert.equal(await composer.inputValue(), "");
      await composer.fill("A different instruction");
      await start.waitFor({ state: "hidden" });
      await composer.fill("");
      await start.waitFor();
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
      if (process.env.IDLE_CAPTURE) await page.screenshot({ path: path.join(process.env.IDLE_CAPTURE, width + ".png") });
      const route = "/agents/" + encodeURIComponent(idle.key);
      const [response] = await Promise.all([
        page.waitForResponse(reply => reply.url() === vm.base + route + "/start" && reply.request().method() === "POST"),
        start.click(),
      ]);
      assert.equal(response.status(), 200);
      const started = await vm.completed(idle.key);
      assert.equal(started.run_count, 1);
      const input = fs.readFileSync(path.join(vm.workspace, "fixture-input"), "utf8");
      assert.equal(input.split(savedPrompt).length - 1, 1);
      const { conversation } = await vm.json(route + "/conversation");
      assert.deepEqual(conversation.filter(block => block.role === "user").map(block => block.content), [savedPrompt]);
      await page.reload();
      await page.getByText(savedPrompt, { exact: true }).waitFor({ state: "attached" });
      assert.equal(await page.getByText(savedPrompt, { exact: true }).count(), 1);
      assert.equal(await start.count(), 0);
    }

    await page.goto(vm.base + "/ui" + fullHash);
    await prompt.fill(quickText);
    await openOptions();
    await name.fill("Recovered fixture " + width);
    loseReply = true;
    await form.getByRole("button", { name: /^Create and Run$/i }).click();
    await page.waitForURL(url => url.hash.startsWith("#agent-create/"));
    const pendingURL = page.url();
    const retry = page.getByRole("button", { name: "Try again", exact: true });
    await retry.waitFor();
    assert(lostKey);
    assert.equal(posts.length, 2);
    await page.reload();
    await retry.waitFor();
    assert.equal(page.url(), pendingURL);
    assert.deepEqual([posts.length, await count()], [2, 2]);
    await retry.click();
    await waitAt("#agent/" + encodeURIComponent(lostKey));
    assert.equal(posts.length, 3);
    assert.deepEqual(posts[2], posts[1]);
    assert.equal(posts[2].start, true);
    assert.equal(await count(), 2);
    const recovered = await vm.completed(lostKey);
    assert.equal(recovered.run_count, 1);
    assert.equal(recovered.prompt, quickText);

    console.log(JSON.stringify({ target, width, height, full_dialog: false, full_enter_posts: 0,
      back_and_reload_restore: true, cancel_posts: 0, idle_posts: 1, idle_runs: 0,
      lost_reply_posts: 1, reload_posts: 0, retry_posts: 1, same_request: true, recovered_runs: 1,
      ...await warmQuick(), agents: await count() }));
  } catch (error) {
    const visible = await page.locator("body").innerText({ timeout: 1000 }).catch(() => "");
    console.error(width, new URL(page.url()).hash, visible.slice(0, 1700), errors);
    throw error;
  } finally {
    await context.close();
    await vm.stop();
    fs.rmSync(vm.root, { recursive: true, force: true });
  }
}

async function main() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-full-agent-form-"));
  let browser;
  try {
    let product = path.resolve(input);
    if (original) {
      const archive = path.join(root, "reference.tar");
      execFileSync("git", ["-C", product, "archive", "-o", archive, pin, "bin", "lib", "config",
        "test/browser/project_creation_server.rb", "test/support/test_environment.rb", "Gemfile", "Gemfile.lock"]);
      product = fs.mkdtempSync(path.join(root, "reference-"));
      execFileSync("tar", ["-xf", archive, "-C", product]);
    }
    browser = await chromium.launch({ executablePath: process.env.CHROME_PATH || "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      env: { HOME: root, TMPDIR: root, PATH: "/usr/bin:/bin" } });
    console.log("Chrome " + browser.version());
    for (const [width, height] of [[1440, 900], [390, 844]]) await exercise(browser, product, width, height);
  } finally {
    await browser?.close();
    fs.rmSync(root, { recursive: true, force: true });
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
