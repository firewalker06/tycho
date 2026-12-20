"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const { browserContext, run } = require("./original_access.cjs");

const [mode, ruby, control] = process.argv.slice(2);
assert(mode === "--ruby" && ruby && (control === undefined || control === "--wrong-project"),
  "Use --ruby RUBY [--wrong-project]");

async function check(browser, { base }, width, height) {
  const context = await browserContext(browser, base, width, height);
  await context.addInitScript(() => sessionStorage.setItem("hq.remote.agentSort", "project_asc"));
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(10000);
    const title = name => page.getByRole("heading", { name, exact: true, level: 1 });
    const focused = async (control, action) => {
      try {
        await control.and(page.locator(":focus")).waitFor();
      } catch (error) {
        const active = await page.evaluate(() => document.activeElement?.outerHTML.slice(0, 250));
        throw Error(`${action}: focus was ${active}\n${error.message}`);
      }
    };
    const go = hash => page.goto(base + "/ui#" + hash);
    const filter = page.getByRole("searchbox", { name: "Filter agents and projects" });
    const project = page.locator("a.catalog-project-link").filter({ hasText: "Atlas" });
    const neighbor = page.locator("a.catalog-project-link").filter({ hasText: "Fixture project 01" });
    const open = width < 400 ? item => item.tap() : item => item.click();

    if (control) {
      // Use the real fragment and change only the destination of its Atlas link.
      await page.route(url => url.pathname === "/ui/fragments/catalog" &&
        url.searchParams.get("view") === "agents" && url.searchParams.get("sort") === "project_asc", async route => {
        const response = await route.fetch();
        assert.equal(response.status(), 200);
        const data = await response.json();
        assert(data.html.includes('href="#project/atlas"'));
        data.html = data.html.replace('href="#project/atlas"', 'href="#project/fixture-01"');
        await route.fulfill({ response, json: data });
      });
    }

    await go("agents");
    await open(page.locator(".project-sort summary"));
    await open(page.getByRole("radio", { name: "Projects ascending", exact: false }));
    await page.locator(".project-sort[open]").waitFor({ state: "hidden" });
    await neighbor.waitFor();
    await filter.fill("Atlas");
    await project.waitFor();
    await neighbor.waitFor({ state: "hidden" });
    await open(project);
    await page.waitForURL(url => url.hash.startsWith("#project/"));
    const visible = await title("Atlas").or(title("Fixture project 01")).innerText();
    const hash = new URL(page.url()).hash;
    if (visible !== "Atlas" || hash !== "#project/atlas") {
      throw Error(`Project selection expected Atlas (#project/atlas), observed ${visible} (${hash})`);
    }
    await page.reload();
    await title("Atlas").waitFor();
    assert.equal(new URL(page.url()).hash, "#project/atlas");
    console.log(`${width}x${height} found Atlas in Agents, opened its project, and retained the deep link on reload`);

    const created = await page.request.post(base + "/agents", { data: {
      project_key: "atlas", agent: "codex", name: "Project entry fixture",
      prompt: "Keep this agent idle.", start: false, client_request_id: randomUUID(),
    } });
    assert.equal(created.status(), 201);
    const agent = encodeURIComponent((await created.json()).agent.key);
    await go("agent/" + agent);
    await title("Project entry fixture").waitFor();
    await page.getByRole("button", { name: "Agent resources", exact: true }).click();
    await open(page.getByRole("link", { name: "Project: Atlas" }));
    await page.waitForURL(url => url.hash.startsWith("#project/atlas?back_to="));
    await title("Atlas").waitFor();
    await open(page.getByRole("link", { name: "Back", exact: true }));
    await page.waitForURL(url => url.hash === "#agent/" + agent);
    await title("Project entry fixture").waitFor();
    console.log(`${width}x${height} returned from the project to the originating agent`);

    await go("agents");
    await neighbor.waitFor();
    const create = page.getByRole("button", { name: "Create", exact: true });
    const menu = page.getByRole("menu", { name: "Create", exact: true });
    const newAgent = menu.getByRole("menuitem", { name: "New agent", exact: true });
    const newProject = menu.getByRole("menuitem", { name: "New project", exact: true });
    const dialog = page.getByRole("dialog", { name: "New agent", exact: true });
    const prompt = dialog.getByRole("textbox", { name: "Prompt", exact: true });
    await open(create);
    await focused(newAgent, "Create click");
    await open(newAgent);
    await prompt.waitFor();
    await page.keyboard.press("Escape");
    await dialog.waitFor({ state: "hidden" });
    await focused(create, "Escape from New agent");
    await create.press("ArrowDown");
    await focused(newAgent.or(newProject), "Create ArrowDown");
    await page.keyboard.press("Escape");
    await menu.waitFor({ state: "hidden" });
    await create.press("ArrowUp");
    await focused(newAgent.or(newProject), "Create ArrowUp");
    await page.keyboard.press("End");
    await focused(newProject, "End in Create menu");
    await page.keyboard.press("Enter");
    await page.waitForURL(url => url.hash === "#projects/new");
    await page.getByLabel("Project Name").waitFor();

    await go("agents");
    await neighbor.waitFor();
    await create.focus();
    await page.keyboard.press("c");
    await focused(prompt, "bare c");
    const options = dialog.getByRole("button", { name: "Options", exact: true });
    assert.equal(await options.getAttribute("aria-expanded"), "false");
    await open(options);
    assert.equal(await options.getAttribute("aria-expanded"), "true");
    for (const label of ["Project", "Harness", "Effort"]) {
      await dialog.getByRole("combobox", { name: label, exact: true }).waitFor();
    }
    for (const label of ["Name (optional)", "Model"]) {
      await dialog.getByRole("textbox", { name: label, exact: true }).waitFor();
    }
    const projectOptions = dialog.getByRole("combobox", { name: "Project", exact: true });
    await projectOptions.locator("option").filter({ hasText: "Atlas" }).waitFor({ state: "attached" });
    await page.keyboard.press("Escape");
    await dialog.waitFor({ state: "hidden" });
    await focused(create, "Escape after Options");
    console.log(`${width}x${height} opened Create by pointer and arrow keys, chose both forms, and used bare c, Options, and Escape with focus return`);
  } finally {
    await context.close();
  }
}

run([mode, ruby], async (browser, fixture) => {
  await fixture(false, sample => check(browser, sample, 1440, 1000), 2);
  if (!control) await fixture(false, sample => check(browser, sample, 390, 844), 2);
}).catch(error => { console.error(error.message); process.exitCode = 1; });
