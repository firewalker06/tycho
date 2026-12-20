"use strict";

const assert = require("node:assert/strict");
const { once } = require("node:events");
const { mkdir, writeFile } = require("node:fs/promises");
const { spawn } = require("node:child_process");
const { join } = require("node:path");
const { createInterface } = require("node:readline/promises");
const { chromium } = require(process.env.ENTRY_PLAYWRIGHT || "playwright");

const root = join(__dirname, "..");
const capturePath = process.env.ENTRY_SCREENSHOTS;
const originalDir = process.env.ENTRY_REFERENCE_DIR;
const tokenKey = "hq.remote.token";
const catalogNames = ["Alpha & <Beta>", "Zeta Notes"];
const viewports = {
  desktop: { width: 1440, height: 900 },
  narrow: { width: 390, height: 844 },
};
const projectViewports = { ...viewports, desktop: { width: 1440, height: 1000 } };
const plan = [];
const observations = {};

async function startFixture(reference) {
  const fixture = spawn("ruby", ["test/fixtures/entry_fixture.rb"], {
    cwd: root,
    env: { ...process.env, ENTRY_REFERENCE_DIR: reference || "" },
    stdio: ["ignore", "pipe", "inherit"],
  });
  const closed = once(fixture, "exit");
  const lines = createInterface({ input: fixture.stdout });
  const { value: origin } = await lines[Symbol.asyncIterator]().next();
  lines.close();
  assert.match(origin, /^http:\/\/127\.0\.0\.1:\d+$/);
  return { origin, close: async () => { fixture.kill(); await closed; } };
}

function observe(check, value, op, expect) {
  plan.push({ check, samples: 1, op, expect });
  observations[check] = [value];
  if (op === "ge") assert(value >= expect, `${check}: ${value} < ${expect}`);
  else if (op === "le") assert(value <= expect, `${check}: ${value} > ${expect}`);
  else assert.equal(value, expect, check);
}

async function newPage(browser, origin, name, directProject = false) {
  const context = await browser.newContext({
    viewport: (directProject ? projectViewports : viewports)[name], deviceScaleFactor: 1,
    colorScheme: "dark", reducedMotion: "reduce", serviceWorkers: "block",
    isMobile: !directProject && name === "narrow", hasTouch: !directProject && name === "narrow",
  });
  await context.route("**/*", route => {
    if (new URL(route.request().url()).origin === origin) return route.continue();
    return route.abort();
  });
  await context.addInitScript(() => { Math.random = () => 0.75; });
  return { context, page: await context.newPage() };
}

async function capture(page, name) {
  await page.evaluate(() => document.fonts.ready);
  if (capturePath) await page.screenshot({ path: join(capturePath, `${name}.png`), animations: "disabled" });
}

async function geometry(page, target) {
  return page.locator(target).evaluate(node => {
    const rect = node.getBoundingClientRect();
    const { width, height } = visualViewport;
    return {
      x: rect.x, y: rect.y, width: rect.width, height: rect.height,
      clearance: Math.min(rect.left, rect.top, width - rect.right, height - rect.bottom),
      overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
    };
  });
}

async function settledGeometry(page, target) {
  await page.locator(target).evaluate(async node => {
    await document.fonts.ready;
    const start = performance.now();
    let previous, stableSince = start;
    while (performance.now() - start < 2500) {
      await new Promise(requestAnimationFrame);
      const { x, y, width, height } = node.getBoundingClientRect();
      const position = [x, y, width, height].join(",");
      if (position !== previous) {
        previous = position;
        stableSince = performance.now();
      } else if (performance.now() - stableSince >= 120) {
        return;
      }
    }
    throw new Error("The element continued to move for 2.5 seconds");
  });
  return geometry(page, target);
}

async function visibleText(locator, expected) {
  const exact = locator.and(locator.page().getByText(expected, { exact: true }));
  await exact.waitFor({ state: "visible" });
  assert.equal(await exact.innerText(), expected);
}

async function checkBlankForm(page, name, kind, compareClearance = true) {
  const input = page.getByLabel("Remote token");
  const save = page.getByRole("button", { name: "Save", exact: true });
  await input.waitFor({ state: "visible" });
  assert.equal(await input.getAttribute("type"), "password");
  assert.equal(await input.getAttribute("placeholder"), "Bearer token");
  assert.equal(await input.inputValue(), "");
  await page.evaluate(() => document.fonts.ready);
  const inputGeometry = await geometry(page, 'input[type="password"]');
  const saveGeometry = await geometry(page, kind === "reference" ? "#save-token-button" : "#auth button");
  if (compareClearance) {
    observe(`${kind}:${name}:login-input-clearance-css-px`, inputGeometry.clearance, "ge", 0);
    observe(`${kind}:${name}:login-save-clearance-css-px`, saveGeometry.clearance, "ge", 0);
  }
  observe(`${kind}:${name}:login-horizontal-overflow-css-px`, inputGeometry.overflow, "eq", 0);
  await capture(page, `${kind}-${name}-login`);
  return { input, save, inputGeometry, saveGeometry };
}

async function startWithProjectSort(page) {
  await page.addInitScript(() => {
    const key = "hq.remote.agentSort";
    if (sessionStorage.getItem(key) === null) sessionStorage.setItem(key, "project_asc");
  });
}

async function proofCandidate(browser, origin, name) {
  const { context, page } = await newPage(browser, origin, name);
  try {
    await startWithProjectSort(page);
    const requests = [];
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.on("response", response => {
      if (new URL(response.url()).pathname === "/projects") requests.push(response.status());
    });

    let release;
    const held = new Promise(resolve => { release = resolve; });
    await page.route("**/projects", async route => {
      await held;
      await route.continue();
    }, { times: 1 });

    await page.goto(origin);
    await visibleText(page.locator("#boot-message"), "Orchestrating the orchestrator");
    assert.equal(await page.getByLabel("Remote token").isVisible(), false);
    await capture(page, `candidate-${name}-loading`);
    const bootGeometry = await geometry(page, "#boot-message");
    observe(`candidate:${name}:startup-clearance-css-px`, bootGeometry.clearance, "ge", 0);
    const nextResponse = () => page.waitForResponse(response => new URL(response.url()).pathname === "/projects");
    let response = nextResponse();
    release();
    let reply = await response;
    assert.equal(reply.status(), 401);
    assert.equal(await reply.request().headerValue("authorization"), null);

    await visibleText(page.locator("#connection-text"), "Token required");
    const login = await checkBlankForm(page, name, "candidate");
    await visibleText(page.locator("#unavailable strong"), "Cannot confirm all clear");
    assert.equal(await page.evaluate(key => localStorage.getItem(key), tokenKey), null);

    await login.input.fill("  entry-proof-wrong  ");
    response = nextResponse();
    await login.save.click();
    reply = await response;
    assert.equal(reply.status(), 401);
    assert.equal(await reply.request().headerValue("authorization"), "Bearer entry-proof-wrong");
    await visibleText(page.locator("#connection-text"), "Token required");
    assert.equal(await page.evaluate(key => localStorage.getItem(key), tokenKey), "entry-proof-wrong");

    response = nextResponse();
    await page.reload();
    reply = await response;
    assert.equal(reply.status(), 401);
    assert.equal(await reply.request().headerValue("authorization"), "Bearer entry-proof-wrong");
    await visibleText(page.locator("#connection-text"), "Token required");
    assert.equal(await login.input.inputValue(), "entry-proof-wrong");

    await login.input.fill("  entry-proof-valid  ");
    response = nextResponse();
    await login.input.press("Enter");
    assert.equal((await response).status(), 200);
    await visibleText(page.locator("#connection-text"), "Connected / refreshed just now");
    await visibleText(page.locator("#all-clear p"), "And… relax. All done.");
    assert(await page.locator("#all-clear img").evaluate(img => img.complete && img.naturalWidth > 0));
    assert.equal(await login.input.isVisible(), false);
    assert.equal(await page.evaluate(key => localStorage.getItem(key), tokenKey), "entry-proof-valid");
    await capture(page, `candidate-${name}-now`);

    await page.getByRole("link", { name: "Agents", exact: true }).click();
    await visibleText(page.locator("#connection-text"), "0 managed / 2 projects / 0 unread");
    const rows = page.getByRole("list", { name: "Project list" }).getByRole("listitem");
    await rows.first().waitFor();
    assert.deepEqual(await rows.allTextContents(), catalogNames);
    const filter = page.getByRole("searchbox", { name: "Filter agents and projects" });
    assert.equal(await filter.inputValue(), "");
    const active = page.getByRole("radio", { name: "Active", exact: true });
    const archived = page.getByRole("radio", { name: "Archived", exact: true });
    assert.equal(await active.isChecked(), true);
    await archived.waitFor({ state: "visible" });
    const listGeometry = await settledGeometry(page, "#projects");
    observe(`candidate:${name}:project-list-clearance-css-px`, listGeometry.clearance, "ge", 0);
    observe(`candidate:${name}:project-list-horizontal-overflow-css-px`, listGeometry.overflow, "eq", 0);
    await capture(page, `candidate-${name}-projects`);

    await filter.fill("Fixtures");
    await visibleText(page.locator("#results"), "1 project shown");
    assert.deepEqual(await rows.allTextContents(), [catalogNames[0]]);
    await filter.fill("no matching project");
    await visibleText(page.locator("#no-matches strong"), "No matches");
    assert.equal(await rows.count(), 0);
    await filter.fill("");
    await page.getByLabel("Sort agents", { exact: true }).click();
    await page.getByRole("radio", { name: "Projects descending" }).check();
    await rows.first().filter({ hasText: catalogNames[1] }).waitFor();
    assert.deepEqual(await rows.allTextContents(), [...catalogNames].reverse());

    response = nextResponse();
    await page.reload();
    assert.equal((await response).status(), 200);
    await rows.first().waitFor();
    assert.deepEqual(await rows.allTextContents(), [...catalogNames].reverse());
    assert.equal(await login.input.isVisible(), false);

    await archived.check();
    await visibleText(page.locator("#catalog-empty strong"), "No archived agents");
    assert.equal(await rows.count(), 0);
    await active.check();
    await rows.first().waitFor();
    assert.deepEqual(await rows.allTextContents(), [...catalogNames].reverse());

    assert.deepEqual(requests, [401, 401, 401, 200, 200]);
    assert.deepEqual(errors, []);

    return { bootGeometry, login, listGeometry };
  } finally {
    await context.close();
  }
}

async function proofEmpty(browser, origin, name, reference = false) {
  const kind = reference ? "reference" : "candidate";
  const { context, page } = await newPage(browser, origin, name);
  try {
    await page.goto(origin);
    const input = page.getByLabel("Remote token");
    await input.fill("entry-proof-empty");
    await page.getByRole("button", { name: "Save", exact: true }).click();
    const heading = page.getByRole("heading", {
      name: "Coding agent orchestrations using your own harness", exact: true,
    });
    await heading.waitFor({ state: "visible" });
    assert.equal(await input.isVisible(), false);
    if (reference) {
      await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    } else {
      await page.getByRole("button", { name: "Create Welcome Sandbox", exact: true }).waitFor();
      await page.getByText("/fixture/welcome", { exact: true }).waitFor();
      assert.equal(await page.getByRole("link", { name: "New project", exact: true }).getAttribute("href"), "#projects/new");
      assert.equal(await page.getByRole("navigation").count(), 0);
    }
    await page.getByText("New project", { exact: true }).filter({ visible: true }).waitFor();
    const target = reference ? ".onboarding-panel" : ".onboarding";
    const measured = await geometry(page, target);
    observe(`${kind}:${name}:empty-card-clearance-css-px`, measured.clearance, "ge", 0);
    await capture(page, `${kind}-${name}-empty`);
    return measured;
  } finally {
    await context.close();
  }
}

async function proofRetry(browser, origin) {
  const { context, page } = await newPage(browser, origin, "desktop");
  try {
    await page.route("**/projects", route => route.fulfill({
      status: 503, json: { error: "Fixture unavailable" },
    }), { times: 1 });
    await page.goto(origin);
    await visibleText(page.locator("#boot-message"), "Tycho could not finish loading: 503 Service Unavailable");
    await page.getByRole("button", { name: "Retry", exact: true }).click();
    await visibleText(page.locator("#connection-text"), "Token required");
  } finally {
    await context.close();
  }
}

async function proofProjectAccess(browser, origin, name, reference = false) {
  const kind = reference ? "reference" : "candidate";
  const label = `${kind}-${name}-direct-project`;
  const { context, page } = await newPage(browser, origin, name, true);
  page.setDefaultTimeout(10000);
  try {
    const url = `${origin}/ui#project/atlas`;
    const missingUrl = `${origin}/ui#project/missing`;
    const title = page.getByRole("heading", { name: "Atlas", exact: true });
    const missing = page.getByRole("heading", { name: "Project not found", exact: true });
    const guidance = page.getByText("Return to the Agents tab and choose an active project.", { exact: true });
    const api = reference ? "/servers/resources" : "/projects";
    const nextCatalog = () => page.waitForResponse(response => response.url() === origin + api);
    let response = nextCatalog();
    assert.equal((await page.goto(url)).status(), 200);
    let reply = await response;
    assert.equal(reply.status(), 401);
    assert.equal(await reply.request().headerValue("authorization"), null);
    if (reference) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    const { input, save, inputGeometry, saveGeometry } = await checkBlankForm(
      page, `${name}-direct-project`, kind, !reference,
    );

    await input.fill("entry-proof-wrong");
    await input.press("Tab");
    assert.equal(await save.evaluate(node => node === document.activeElement), true);
    response = nextCatalog();
    await save.press("Enter");
    reply = await response;
    assert.equal(reply.status(), 401);
    assert.equal(await reply.request().headerValue("authorization"), "Bearer entry-proof-wrong");
    await input.waitFor({ state: "visible" });
    assert.equal(await title.isVisible(), false);
    assert.equal(page.url(), url);

    await input.fill("entry-proof-project");
    response = nextCatalog();
    await save.click();
    assert.equal((await response).status(), 200);
    await title.waitFor();
    await input.waitFor({ state: "hidden" });
    assert.equal(page.url(), url);

    response = nextCatalog();
    await page.reload();
    reply = await response;
    assert.equal(reply.status(), 200);
    assert.equal(await reply.request().headerValue("authorization"), "Bearer entry-proof-project");
    await title.waitFor();
    if (reference) await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    assert.equal(await input.isVisible(), false);
    assert.equal(page.url(), url);
    await page.getByText("/fixture/atlas", { exact: true }).filter({ visible: true }).waitFor();
    await capture(page, `${label}-atlas`);
    const atlasGeometry = await settledGeometry(page, reference ? "#screen-title" : "#title");
    observe(`${kind}:${name}:direct-atlas-heading-clearance-css-px`, atlasGeometry.clearance, "ge", 0);
    observe(`${kind}:${name}:direct-atlas-horizontal-overflow-css-px`, atlasGeometry.overflow, "eq", 0);

    await page.goto(missingUrl);
    await missing.waitFor();
    await guidance.waitFor();
    assert.equal(await input.isVisible(), false);
    assert.equal(page.url(), missingUrl);
    if (!reference) {
      await page.reload();
      await missing.waitFor();
      await guidance.waitFor();
      assert.equal(await input.isVisible(), false);
      assert.equal(page.url(), missingUrl);
    }
    await capture(page, `${label}-missing`);
    const missingGeometry = await settledGeometry(page, reference ? "#screen-title" : "#title");
    observe(`${kind}:${name}:direct-missing-heading-clearance-css-px`, missingGeometry.clearance, "ge", 0);
    observe(`${kind}:${name}:direct-missing-horizontal-overflow-css-px`, missingGeometry.overflow, "eq", 0);

    if (!reference) {
      await page.getByRole("link", { name: "Back", exact: true }).click();
      await page.getByRole("link", { name: "Atlas", exact: true }).click();
      await title.waitFor();
      assert.equal(page.url(), url);
    }
    return { input: inputGeometry, save: saveGeometry, atlas: atlasGeometry, missing: missingGeometry };
  } finally {
    await context.close();
  }
}

async function proofReference(browser, origin, name) {
  const { context, page } = await newPage(browser, origin, name);
  try {
    await startWithProjectSort(page);
    let release;
    const held = new Promise(resolve => { release = resolve; });
    await page.route("**/servers/resources", async route => {
      await held;
      await route.continue();
    }, { times: 1 });
    await page.goto(origin);
    await visibleText(page.locator("#tycho-boot-message"), "Orchestrating the orchestrator");
    await capture(page, `reference-${name}-loading`);
    const bootGeometry = await geometry(page, "#tycho-boot-message");
    release();
    await page.locator("#auth-panel").waitFor();
    await page.locator("#tycho-boot-shell").waitFor({ state: "hidden" });
    const login = await checkBlankForm(page, name, "reference");
    await visibleText(page.locator(".subtitle-status-text"), "Token required");
    await visibleText(page.locator(".empty-state strong"), "Cannot confirm all clear");

    const nextCatalogResponse = () => page.waitForResponse(response => new URL(response.url()).pathname === "/servers/resources");
    await login.input.fill("  entry-proof-wrong  ");
    let response = nextCatalogResponse();
    await login.save.click();
    assert.equal((await response).status(), 401);
    assert.equal(await page.evaluate(key => localStorage.getItem(key), tokenKey), "entry-proof-wrong");
    await page.reload();
    await page.locator("#auth-panel").waitFor();
    assert.equal(await login.input.inputValue(), "entry-proof-wrong");

    await login.input.fill("  entry-proof-valid  ");
    response = nextCatalogResponse();
    await login.save.click();
    assert.equal((await response).status(), 200);
    await page.locator(".now-empty").waitFor();
    await capture(page, `reference-${name}-now`);
    await page.getByRole("button", { name: "Agents", exact: true }).click();
    await page.locator(".agent-ledger").waitFor();
    await visibleText(page.locator(".subtitle-status-text"), "0 managed / 2 projects / 0 unread");
    assert.deepEqual(await page.locator(".agent-group-project-title > span").allTextContents(), catalogNames);
    assert.equal(await page.evaluate(key => localStorage.getItem(key), tokenKey), "entry-proof-valid");
    const filter = page.getByRole("searchbox", { name: "Filter agents and projects" });
    assert.equal(await filter.inputValue(), "");
    const listGeometry = await settledGeometry(page, ".agent-ledger");
    await capture(page, `reference-${name}-projects`);
    return { bootGeometry, login, listGeometry };
  } finally {
    await context.close();
  }
}

function compare(name, candidate, reference, edges) {
  for (const key of edges) {
    const delta = Math.abs(candidate[key] - reference[key]);
    observe(`comparison:${name}:${key}-difference-css-px`, delta, "le", 2);
  }
}

async function main() {
  if (capturePath) await mkdir(capturePath, { recursive: true });
  const browser = await chromium.launch({ channel: "chrome" });
  let fixture;
  let original;
  try {
    fixture = await startFixture();
    if (originalDir) original = await startFixture(originalDir);
    const measurements = {};
    for (const name of Object.keys(viewports)) {
      const candidate = await proofCandidate(browser, fixture.origin, name);
      const candidateEmpty = await proofEmpty(browser, fixture.origin, name);
      const geometryEvidence = ({ bootGeometry, login, listGeometry }, empty) => ({
        boot: bootGeometry, input: login.inputGeometry, save: login.saveGeometry, list: listGeometry, empty,
      });
      measurements[name] = { candidate: geometryEvidence(candidate, candidateEmpty) };
      measurements[name].candidate.directProject = await proofProjectAccess(browser, fixture.origin, name);
      if (original) {
        const reference = await proofReference(browser, original.origin, name);
        const referenceEmpty = await proofEmpty(browser, original.origin, name, true);
        measurements[name].reference = geometryEvidence(reference, referenceEmpty);
        measurements[name].reference.directProject = await proofProjectAccess(browser, original.origin, name, true);
        compare(`${name}:startup-message`, candidate.bootGeometry, reference.bootGeometry, ["x", "y", "width", "height"]);
        compare(`${name}:login-input`, candidate.login.inputGeometry, reference.login.inputGeometry, ["x", "y", "width", "height"]);
        compare(`${name}:login-save`, candidate.login.saveGeometry, reference.login.saveGeometry, ["x", "y", "height"]);
        compare(`${name}:project-list`, candidate.listGeometry, reference.listGeometry, ["x", "y", "width", "height"]);
        compare(`${name}:empty-card`, candidateEmpty, referenceEmpty, ["x", "y", "width"]);
      }
    }
    await proofRetry(browser, fixture.origin);
    if (capturePath) {
      await writeFile(join(capturePath, "plan.json"), JSON.stringify(plan, null, 2));
      await writeFile(join(capturePath, "observations.json"), JSON.stringify(observations, null, 2));
    }
    console.log(JSON.stringify({ chrome: browser.version(), viewports, projectViewports, measurements, passed: plan.length }, null, 2));
  } finally {
    await browser.close();
    await original?.close();
    await fixture?.close();
  }
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
