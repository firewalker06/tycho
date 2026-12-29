"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");
const { fixture, pin } = require("../support/attachment_fixture.cjs");

const [target, input] = process.argv.slice(2);
assert(["--reference", "--ruby", "--binary"].includes(target) && input,
  "Use --reference REPO, --ruby SERVER_RB, or --binary EXECUTABLE");
const original = target === "--reference";
const evidenceDir = process.env.PROJECT_ACTIONS_EVIDENCE;
const templateNames = ['A "quoted" & <β>, café', "Z 'single' \\ 日本語"];
const suppliedPrompt = "Inspect the supplied review.\nReturn the result.";
const editedPrompt = "Report my edited task.\nKeep this second line.";

function failureMessage(error, token) {
  const message = error instanceof Error ? error.name + ": " + error.message : String(error);
  const redacted = token ? message.replaceAll(token, "[redacted]") : message;
  return redacted.split(/\r?\nCall log:/, 1)[0]
    .replace(/\b(?:proxy-authorization|authorization|set-cookie|cookie|x-api-key)\b["']?\s*:[^\r\n]*/gi, "[redacted]");
}

async function clean(fail, action, operation) {
  try {
    await operation();
  } catch (error) {
    fail(action, error);
  }
}

async function exercise(browser, product, width, height, failures) {
  let vm, vmRoot, context;
  const fail = (action, error) => failures.push(`${width}×${height} ${action}: ${failureMessage(error, vm?.token)}`);
  const activeRoutes = new Set();
  let closing = false;
  const trackRoute = (scope, handler) => async route => {
    // Leave new requests intercepted until close while active callbacks finish.
    if (closing) return;
    const work = Promise.resolve().then(() => handler(route)).catch(error => fail(scope + " route", error));
    activeRoutes.add(work);
    try {
      await work;
    } finally {
      activeRoutes.delete(work);
    }
  };
  try {
    let oddPath;
    vm = await fixture(target, product, { configure({ root, state, workspace, env }) {
      vmRoot = root;
      oddPath = path.join(root, `Boreal  # dir "quoted" & <β> 'single' \\ café\nline`);
      fs.mkdirSync(oddPath);
      const projects = [
        { key: "atlas", name: "Atlas", path: workspace },
        { key: "boreal", name: "Boreal", path: oddPath, agent_templates: [
          { key: "custom", name: templateNames[0], prompt: suppliedPrompt, sandbox_mode: "workspace-write" },
          { key: "review", name: templateNames[1], prompt: "Review the project.", sandbox_mode: "read-only" },
        ] },
        { key: "empty", name: "Empty fields", path: workspace, agent_templates: [] },
      ];
      const catalog = JSON.stringify({ projects });
      fs.writeFileSync(path.join(root, "hq.yml"), catalog);
      writeCatalog(path.join(state, "catalog.json"), catalog);
      if (original) {
        env.TYCHO_SYSTEM_PROMPTS_PATH = path.join(root, "prompts.yml");
        fs.writeFileSync(env.TYCHO_SYSTEM_PROMPTS_PATH, "{}\n");
      }
    } });
    const mobile = width === 390;
    context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1,
      isMobile: mobile, hasTouch: mobile, colorScheme: "dark", reducedMotion: "reduce",
      serviceWorkers: "block", extraHTTPHeaders: { Authorization: "Bearer " + vm.token } });
    await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin: vm.base });
    // Keep one interceptor through close. Removing a page route can release a request already in the context handler.
    let overrideEmptyProject = false;
    await context.route("**/*", trackRoute("Context", async route => {
      const url = new URL(route.request().url());
      if (url.origin !== vm.base) return route.abort();
      const matchesEmptyProject = original ? ["/projects", "/projects/empty", "/servers/resources"].includes(url.pathname)
        : url.pathname === "/ui/fragments/catalog" && url.searchParams.get("key") === "empty";
      if (!overrideEmptyProject || !matchesEmptyProject) return route.continue();

      // A configured project requires a path. Simulate details with an unavailable path at the response boundary.
      // The reference supplies a fallback template even for an empty list in the stored config.
      const response = await route.fetch();
      const data = await response.json();
      if (original) {
        for (const project of [data.project, ...(data.projects || []),
          ...(data.servers || []).flatMap(server => server.projects || [])]) {
          if (project?.key === "empty") Object.assign(project, { path: "", agent_template_summaries: [] });
        }
      } else {
        assert.equal(data.project_overview.templates, "");
        data.project_overview.path = "";
      }
      await route.fulfill({ response, json: data });
    }));
    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), vm.token);
    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));

    const details = page.getByText("Templates and workspace", { exact: true });
    const copyTemplates = page.getByRole("button", { name: "Copy Templates", exact: true });
    const copyPath = page.getByRole("button", { name: "Copy Path", exact: true });
    const form = page.locator(original ? "main #agent-form" : "main #task-full-entry #task-form");
    const prompt = form.getByRole("textbox", { name: "Prompt", exact: true });
    const screenshot = name => evidenceDir && page.screenshot({ path: path.join(evidenceDir, `${original ? "reference" : "candidate"}-${width}-${name}.png`) });
    const clipboard = () => page.evaluate(() => navigator.clipboard.readText());
    const openProject = async key => {
      await page.goto(vm.base + "/ui#project/" + key);
      await details.waitFor();
    };
    const expandDetails = async () => {
      if (!await details.evaluate(node => node.parentElement.open)) await details.click();
    };
    const openNewAgent = async expected => {
      await page.locator("main").getByText("New agent", { exact: true }).filter({ visible: true }).first().click();
      await prompt.waitFor();
      await page.waitForFunction(value => document.querySelector('main textarea[name="prompt"]')?.value === value, expected);
    };
    const createIdle = async expected => {
      const create = form.getByRole("button", { name: "Create", exact: true });
      const [response] = await Promise.all([
        page.waitForResponse(reply => reply.url() === vm.base + "/agents" && reply.request().method() === "POST"),
        create.click(),
      ]);
      assert.equal(response.status(), 201);
      const request = response.request().postDataJSON();
      assert.deepEqual([request.prompt, request.start], [expected, false]);
      const { agent } = await response.json();
      await page.waitForURL(url => url.hash === "#agent/" + encodeURIComponent(agent.key));
      const { agent: saved } = await vm.json("/agents/" + encodeURIComponent(agent.key));
      assert.deepEqual([saved.prompt, saved.running, saved.run_count], [expected, false, 0]);
      return { prompt: saved.prompt, project: request.project_key, status: response.status(), runs: saved.run_count,
        template: request.template_key, sandbox: request.sandbox_mode };
    };
    const readCopy = async (button, expected, key) => {
      await button.and(page.locator(":enabled")).waitFor();
      const size = await button.boundingBox();
      assert(size && size.width > 0 && size.height > 0);
      if (mobile) await button.tap();
      else {
        await page.keyboard.press("Tab");
        assert(await button.evaluate(node => node === document.activeElement && node.matches(":focus-visible")));
        await page.keyboard.press(key);
      }
      await page.waitForFunction(async text => await navigator.clipboard.readText() === text, expected);
      return { value: await clipboard(), width: size.width, height: size.height };
    };

    await vm.start();
    await openProject("atlas");
    await expandDetails();
    if (!mobile) await details.focus();
    const defaultTemplates = await readCopy(copyTemplates, "Default", "Enter");
    const starter = "Work inside " + vm.workspace + ". Inspect the repository, identify the highest-value next task, implement it if safe, run the relevant checks, and summarize the result.";
    await openNewAgent(starter);
    await screenshot("starter");
    const immediate = await createIdle(starter);
    assert.equal(immediate.project, "atlas");

    await openProject("boreal");
    await expandDetails();
    if (!mobile) await details.focus();
    const names = await readCopy(copyTemplates, templateNames.join(", "), "Enter");
    const workspace = await readCopy(copyPath, oddPath, "Space");
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    assert.equal(overflow, 0);
    if (!original) assert([names, workspace].every(button => button.width >= 44 && button.height >= 44));
    await screenshot("details");
    await openNewAgent(suppliedPrompt);
    await prompt.fill(editedPrompt);
    const edited = await createIdle(editedPrompt);
    assert.deepEqual([edited.project, edited.template], ["boreal", "custom"]);

    overrideEmptyProject = true;
    await openProject("empty");
    await expandDetails();
    if (!original) await page.locator("#project-path").getByText("workspace n/a", { exact: true }).waitFor();
    await copyTemplates.and(page.locator(":disabled")).waitFor();
    await copyPath.and(page.locator(":disabled")).waitFor();
    await details.locator("..").getByText("n/a", { exact: true }).nth(1).waitFor();
    const empty = [await copyTemplates.isDisabled(), await copyPath.isDisabled()];
    assert.deepEqual(empty, [true, true]);
    if (mobile) {
      for (const button of [copyTemplates, copyPath]) {
        await button.scrollIntoViewIfNeeded();
        const { x, y, width, height } = await button.boundingBox();
        await page.touchscreen.tap(x + width / 2, y + height / 2);
      }
    } else {
      await details.focus();
      await page.keyboard.press("Tab");
      for (const button of [copyTemplates, copyPath]) assert(!await button.evaluate(node => node === document.activeElement));
    }
    await page.bringToFront();
    await details.focus();
    assert.equal(await clipboard(), oddPath);
    if (!original) assert.equal(await page.locator("#task-create > button").isVisible(), false);
    await screenshot("empty");
    overrideEmptyProject = false;

    await page.goto(vm.base + "/ui#agents");
    await page.locator(original ? "#quick-agent-fab" : "#task-create > button").click();
    await page.getByRole("menuitem", { name: "New agent", exact: true }).click();
    const quick = page.getByRole("dialog", { name: "New agent", exact: true });
    const quickPrompt = quick.getByRole("textbox", { name: "Prompt", exact: true });
    await quickPrompt.waitFor();
    assert.equal(await quickPrompt.inputValue(), "");
    assert.equal(await quickPrompt.getAttribute("rows"), "4");
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ width, height, input: mobile ? "touch" : "keyboard", immediate, suppliedPrompt,
      edited, clipboard: { defaultTemplates, names, workspace, empty, unchangedWhenEmpty: true }, overflow, quickStartsBlank: true }));
  } catch (error) {
    fail("UI or setup", error);
  } finally {
    closing = true;
    await Promise.allSettled(activeRoutes);
    await clean(fail, "Close context", () => context?.close());
    await clean(fail, "Stop host", () => vm?.stop());
    await clean(fail, "Remove host scratch", () => vmRoot && fs.rmSync(vmRoot, { recursive: true, force: true }));
  }
}

async function main() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-project-actions-"));
  let browser;
  const failures = [];
  const fail = (action, error) => failures.push(action + ": " + failureMessage(error));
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
    console.log(JSON.stringify({ target, pin: original ? pin : null, browser: "Chrome " + browser.version(), scale: 1, theme: "dark" }));
    if (evidenceDir) fs.mkdirSync(evidenceDir, { recursive: true });
    for (const [width, height] of [[390, 844], [1440, 1000]]) {
      await exercise(browser, product, width, height, failures);
      if (failures.length) break;
    }
  } catch (error) {
    fail("Project Actions setup", error);
  } finally {
    await clean(fail, "Close browser", () => browser?.close());
    await clean(fail, "Remove browser scratch", () => fs.rmSync(root, { recursive: true, force: true }));
  }
  if (failures.length) throw new Error(failures.join("\n"));
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
