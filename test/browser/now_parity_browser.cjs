"use strict";

const assert = require("node:assert/strict");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { browserContext, run } = require("./original_access.cjs");

const [mode, source] = process.argv.slice(2);
assert(["--original", "--ruby", "--binary"].includes(mode) && source,
  "Usage: now_parity_browser.cjs --original REPOSITORY | --ruby RUBY | --binary EXECUTABLE");
const output = process.env.NOW_EVIDENCE_DIR;
const cases = [[1440, 1000, "dark"], [390, 844, "dark"], [390, 844, "light"], [320, 844, "dark"]];
const names = {
  inquiry: "Deploy approval",
  blocked: "Release checklist",
  failed: "Invoice export",
  scheduled: "Morning dependency audit",
  running: "Search index rebuild",
};

async function until(label, read) {
  const deadline = Date.now() + 25000;
  do {
    const value = await read();
    if (value) return value;
    await delay(100);
  } while (Date.now() < deadline);
  throw Error(label);
}

async function api(base, token, route, body) {
  const method = body === undefined ? "GET" : "POST";
  const response = await fetch(base + route, {
    method,
    headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(8000),
  });
  const data = await response.json();
  assert(response.ok, method + " " + route + " → " + response.status + " " + JSON.stringify(data));
  return data;
}

async function releaseRunning(fixture, key) {
  fs.writeFileSync(path.join(fixture.workspace, "release-now-fixture"), "");
  if (!key) return;

  await until("The fixture worker did not settle after release", async () => {
    const { agent } = await api(fixture.base, fixture.token, "/agents/" + encodeURIComponent(key));
    return !agent.running;
  });
}

async function seed(fixture) {
  const request = (route, body) => api(fixture.base, fixture.token, route, body);
  const detail = async key => (await request("/agents/" + encodeURIComponent(key))).agent;
  async function add(name, outcome) {
    const { agent } = await request("/agents", { project_key: "atlas", name, prompt: "Now fixture outcome: " + outcome,
      agent: "codex", model: "gpt-6.2-sol", reasoning_effort: "high", template_key: "custom", start: true,
      client_request_id: randomUUID() });
    return until(name + " did not reach " + outcome, async () => {
      const current = await detail(agent.key);
      return ({ input_required: current.awaiting_input, blocked: current.blocked, failed: current.status === "failed",
        running: current.running }[outcome]) && current;
    });
  }
  const inquiry = await add(names.inquiry, "input_required");
  const blocked = await add(names.blocked, "blocked");
  const failed = await add(names.failed, "failed");
  // The original orders unread rows by whole seconds. Give the two runs distinct finish times.
  const finished = Date.parse(failed.finished_at);
  assert(Number.isFinite(finished), "The failed agent has a recorded finish time");
  await delay(Math.max(0, (Math.floor(finished / 1000) + 1) * 1000 - Date.now()));
  await request("/schedules", {
    key: "morning-audit", name: "Morning dependency check", agent_name: names.scheduled,
    project_key: "atlas", cron: "15 8 * * 1-5", timezone: "UTC",
    message: "Now fixture outcome: success", agent: "codex", model: "gpt-6.2-sol", reasoning_effort: "high",
  });
  const dispatched = await request("/schedules/morning-audit/run", { client_request_id: randomUUID() });
  const scheduled = await until("Scheduled session did not become unread", async () => {
    const schedule = (await request("/schedules/morning-audit")).schedule;
    const key = schedule.last_target_key || dispatched.agent?.key;
    if (!key) return;
    const current = await detail(key);
    return !current.running && current.unread && current;
  });
  const running = await add(names.running, "running");
  return { inquiry, blocked, failed, scheduled, running, detail };
}

const elements = {
  main: "main", title: "#title, #screen-title", summary: ".attention-summary, #now-agents > p",
  summaryCount: ".attention-summary strong, #now-agents > p strong",
  summaryHelp: ".attention-summary small", answer: "[data-first-waiting], #now-agents > p a",
  label: ".section-label, .catalog-now-section h2", labelTitle: ".section-label strong, .catalog-now-section h2",
  labelHelp: ".section-label > span", row: ".agent-row, .catalog-agent > a",
  name: ".agent-name-label, .catalog-agent-name strong", meta: ".agent-block-subtitle, .catalog-agent-name small",
  icon: ".agent-row-status > span", mascot: "[data-now-mascot] > img", caption: "[data-now-mascot] > p",
  nav: "#primary-nav, .bottom-nav",
};

async function measure(browser, fixture, populated) {
  const results = {};
  for (const [width, height, theme] of cases) {
    const context = await browserContext(browser, fixture.base, width, height, { colorScheme: theme, timezoneId: "UTC" });
    try {
      await context.addInitScript(({ token, theme, readySelector }) => {
        localStorage.setItem("hq.remote.token", token);
        localStorage.setItem("hq.remote.appearance", theme);
        Math.random = () => 0;
        // Clamp relative time labels at zero for screenshots of real persisted runs.
        Date.now = () => Date.UTC(2025, 0, 1);
        const first = () => {
          const item = document.querySelector(readySelector);
          if (item && item.offsetWidth && item.offsetHeight) {
            const { x, y, width, height } = item.getBoundingClientRect();
            window.nowFirstVisible = { x, y, width, height, time: performance.now() };
          } else requestAnimationFrame(first);
        };
        requestAnimationFrame(first);
      }, { token: fixture.token, theme, readySelector: populated ? elements.answer : elements.mascot });
      const page = await context.newPage();
      const errors = [];
      page.on("pageerror", error => errors.push(error.message));
      await page.goto(fixture.base + "/ui#now");
      if (populated) {
        for (const name of Object.values(names)) await page.getByText(name, { exact: true }).first().waitFor();
      } else {
        await page.locator(elements.mascot + ":visible").evaluate(img => img.decode());
      }
      await page.evaluate(async () => {
        await document.fonts.ready;
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      });
      const id = [width + "x" + height, theme, populated ? "populated" : "empty"].join("-");
      const sample = await page.evaluate(selectors => {
        const visible = node => Boolean(node.offsetWidth && node.offsetHeight);
        const items = Object.fromEntries(Object.entries(selectors).map(([name, selector]) => [name,
          [...document.querySelectorAll(selector)].filter(visible).map(node => {
            const rect = node.getBoundingClientRect();
            const css = getComputedStyle(node);
            const points = [rect.x + 6, rect.x + rect.width / 2, rect.right - 6];
            const hit = name === "row" || name === "answer"
              ? points.filter(x => node.contains(document.elementFromPoint(x, rect.y + rect.height / 2))).length
              : null;
            const properties = ["backgroundColor", "borderTopColor", "borderRadius", "color", "fontFamily", "fontSize",
              "fontWeight", "lineHeight", "paddingLeft", "paddingTop"];
            return {
              x: rect.x, y: rect.y, width: rect.width, height: rect.height,
              text: node.innerText?.trim().replace(/\s+/g, " "),
              label: node.getAttribute("aria-label"), hit, ...Object.fromEntries(properties.map(key => [key, css[key]])),
            };
          })]));
        return { ...items, overflow: document.documentElement.scrollWidth - innerWidth,
          firstVisible: window.nowFirstVisible, colorScheme: getComputedStyle(document.documentElement).colorScheme };
      }, elements);
      assert.deepEqual(errors, []);
      if (output) await page.screenshot({ path: path.join(output, id + ".png"), animations: "disabled" });
      if (!process.env.NOW_CAPTURE_ONLY) assertScene(sample, width, theme, populated);
      results[id] = sample;
    } finally { await context.close(); }
  }
  return results;
}

function assertScene(sample, width, theme, populated) {
  const within = (actual, expected, tolerance, description) => {
    assert(Math.abs(actual - expected) <= tolerance, `${description}: got ${actual}, expected ${expected} ± ${tolerance}`);
  };
  assert(sample.overflow <= 1);
  const [main] = sample.main;
  const [first] = populated ? sample.answer : sample.mascot;
  for (const key of ["x", "y", "width", "height"]) {
    within(sample.firstVisible[key], first[key], 2, "First visible " + key);
  }
  if (!populated) {
    const [mascot] = sample.mascot;
    const [caption] = sample.caption;
    assert.equal(caption.text, "All done. Hooray!");
    within(mascot.width, 192, 1, "Mascot width");
    within(mascot.height, 128, 1, "Mascot height");
    within(mascot.x + mascot.width / 2, main.x + main.width / 2, 1, "Mascot horizontal center");
    within(mascot.y + mascot.height / 2, main.y + main.height / 2, 1, "Mascot vertical center");
    within(caption.y - mascot.y - mascot.height, 8, 1, "Caption gap");
    return;
  }
  const [summary] = sample.summary;
  assert.equal(summary.text, "1 waiting Agent needs your input Answer next");
  assert.deepEqual(sample.labelTitle.map(item => item.text), ["NOW", "UNREAD", "RUNNING"]);
  assert.deepEqual(sample.labelHelp.map(item => item.text), ["highest priority", "new activity", "background"]);
  assert.deepEqual(sample.name.map(item => item.text), [names.inquiry, names.blocked, names.scheduled, names.failed, names.running]);
  assert.deepEqual(sample.icon.map(item => item.label), ["Answer required", "Blocked", "Unread", "Unread", "Running"]);
  const surface = theme === "light" ? "rgb(236, 239, 244)" : "rgb(40, 42, 54)";
  const border = theme === "light" ? "rgb(76, 86, 106)" : "rgb(98, 114, 164)";
  const muted = theme === "light" ? "rgb(76, 86, 106)" : "rgb(189, 194, 219)";
  assert.equal(summary.backgroundColor, surface);
  assert.equal(first.hit, 3);
  within(first.height, 44, 1, "Answer height");
  within(summary.y - main.y, 12, 2, "Summary top inset");
  within(summary.height, 66, 2, "Summary height");
  for (const [index, row] of sample.row.entries()) {
    const name = sample.name[index];
    const meta = sample.meta[index];
    within(row.width, width >= 1440 ? (summary.width - 24) / 3 : summary.width, 2, "Row width");
    within(row.height, mode === "--original" ? 66 : 60, 2, "Row height");
    const offsets = width >= 1440 ? [110, 110, 220, 220, 331] : [110, 188, 298, 376, 487];
    const previousRows = width >= 1440 ? Math.floor(index / 2) : index;
    within(row.y - summary.y, offsets[index] - (mode === "--original" ? 0 : previousRows * 6), 2, "Row start");
    within(name.x - row.x, (index === 2 ? 83 : 63) + (mode === "--original" ? 0 : 2), 2, "Name inset");
    assert.equal(row.hit, 3);
    assert.equal(row.backgroundColor, surface);
    assert.equal(row.borderTopColor, border);
    assert.equal(name.color, muted);
    assert.equal(name.fontSize, "13px");
    assert.equal(name.fontWeight, "700");
    assert.equal(meta.text, "0s / Atlas / codex / gpt-6.2-sol / high");
    assert.equal(meta.fontSize, "13px");
    assert.equal(meta.fontWeight, "400");
  }
}

async function compareAgentRows(page, agent) {
  const destination = "#agent/" + encodeURIComponent(agent.key);
  const selectors = {
    now: `.agent-row[data-open-agent="${agent.key}"]`,
    agents: `.catalog-agent > a[href="${destination}"]`,
    switcher: `[data-switcher-agent="${agent.key}"]`,
  };
  let reference;
  for (const [view, selector] of Object.entries(selectors)) {
    await page.goto(new URL(view === "agents" ? "#agents" : "#now", page.url()).href);
    if (view === "switcher") await page.locator("#agent-switcher-trigger").click();
    const row = page.locator(selector);
    await row.waitFor();
    await page.evaluate(() => document.fonts.ready);
    const layout = await row.evaluate(el => {
      const mark = el.querySelector(".catalog-row-mark");
      const card = el.closest("li") || el;
      const title = el.querySelector("strong > span:last-child");
      const subtitle = el.querySelector("small, .agent-block-subtitle");
      const bounds = node => node.getBoundingClientRect();
      const type = node => {
        const style = getComputedStyle(node);
        return [style.fontSize, style.fontWeight, style.lineHeight, style.color];
      };
      const result = {
        icon: mark.querySelector("svg").outerHTML,
        inset: bounds(mark).left - bounds(card).left,
        gap: bounds(title).left - bounds(mark).right,
        height: bounds(card).height,
        title: type(title), subtitle: type(subtitle),
        metadata: subtitle.innerText.replace(/^\S+ /, ""),
      };
      for (const lengths of [[true, false], [false, true], [true, true]]) {
        [title, subtitle].forEach((field, i) => {
          field.textContent = lengths[i] ? "Long agent field ".repeat(40) : "Short";
          const style = getComputedStyle(field);
          if (style.whiteSpace !== "nowrap" || style.textOverflow !== "ellipsis" ||
              (field.scrollWidth > field.clientWidth) !== lengths[i]) {
            throw Error("Expected independent single-line truncation");
          }
        });
        if (bounds(card).height !== result.height) throw Error("Agent row grew");
      }
      return result;
    });
    reference ||= layout;
    assert.deepEqual(layout, reference, selector);
    await row.click();
    await page.waitForURL(url => url.hash === destination);
  }
  await page.goto(new URL("#now", page.url()).href);
  await page.reload();
}

async function exercise(browser, fixture, agents, width, height, original) {
  const context = await browserContext(browser, fixture.base, width, height, { timezoneId: "UTC" });
  try {
    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), fixture.token);
    const page = await context.newPage();
    page.setDefaultTimeout(15000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    const open = hash => page.goto(fixture.base + "/ui#" + hash);
    const row = (name, state) => page.getByRole("button", { name: "Open " + name + ", " + state, exact: true });
    const answer = page.getByRole("button", { name: "Answer " + names.inquiry, exact: true });
    const destination = agent => "#agent/" + encodeURIComponent(agent.key);
    const waitAgent = async agent => {
      await page.waitForURL(url => url.hash === destination(agent));
      await page.locator(elements.title).filter({ hasText: agent.name }).waitFor();
    };

    await open("now");
    if (!original && width === 390) await compareAgentRows(page, agents.blocked);
    await answer.waitFor();
    await row(names.running, "Running").waitFor();
    fs.writeFileSync(path.join(fixture.workspace, "release-now-fixture"), "");
    await row(names.running, "Running").waitFor({ state: "hidden" });
    assert.equal((await agents.detail(agents.running.key)).running, false);

    if (width === 1440) {
      await answer.focus();
      await page.keyboard.press("Tab");
      assert.equal(await row(names.inquiry, "Answer required").evaluate(node => node === document.activeElement), true);
      await page.keyboard.press("Shift+Tab");
      assert.equal(await answer.evaluate(node => node.matches(":focus-visible")), true);
    }
    const answerBounds = await answer.boundingBox();
    assert(answerBounds.height >= 44);
    await answer.press("Enter");
    await waitAgent(agents.inquiry);
    if (width === 390) await page.locator(original ? ".mobile-inquiry > summary" : "#inquiry-disclosure").press("Enter");
    const form = page.locator("#inquiry-form");
    await form.getByRole("textbox", { name: /^Region/ }).fill("West Europe");
    let answers = 0;
    const answerPath = "/inquiries/" + agents.inquiry.latest_inquiry.id + "/answer";
    const isAnswer = request => request.method() === "POST" && request.url().endsWith(answerPath);
    page.on("request", request => { if (isAnswer(request)) answers++; });
    const reply = page.waitForResponse(response => isAnswer(response.request()));
    await form.getByRole("button", { name: "Send answer", exact: true }).click();
    assert.equal((await reply).status(), 200);
    await until("Inquiry still awaits input after answer", async () => !(await agents.detail(agents.inquiry.key)).awaiting_input);
    assert.equal(answers, 1);
    await open("now");
    await answer.waitFor({ state: "hidden" });
    await row(names.blocked, "Blocked").waitFor();
    assert.equal(await row(names.inquiry, "Answer required").count(), 0);

    async function readFromNow(agent, name) {
      const item = row(name, "Unread");
      await item.waitFor();
      if (width === 390) await item.tap();
      else await item.click();
      await waitAgent(agent);
      await until(name + " stayed unread after its conversation opened", async () => !(await agents.detail(agent.key)).unread);
    }

    await readFromNow(agents.failed, names.failed);
    await open("now");
    await row(names.failed, "Unread").waitFor({ state: "hidden" });
    await readFromNow(agents.scheduled, names.scheduled);
    const menu = page.locator("header").locator("[data-header-schedule-menu], [data-local-schedule-control]");
    await menu.locator("summary").click();
    await menu.getByText("Edit schedule", { exact: true }).click();
    await page.waitForURL(url => url.hash === "#schedule/morning-audit/edit");
    await page.getByRole("heading", { name: "Edit schedule", exact: true }).waitFor();
    assert.equal(await page.locator("#schedule-form [name=name]").inputValue(), "Morning dependency check");

    await open("now");
    await row(names.scheduled, "Unread").waitFor({ state: "hidden" });
    await row(names.blocked, "Blocked").waitFor();
    const nav = page.getByRole("navigation", { name: "Primary navigation" });
    await nav.getByRole("link", { name: "Schedules" }).or(nav.getByRole("button", { name: "Schedules" })).click();
    await page.waitForURL(url => url.hash === "#schedules");
    const schedule = page.locator('[data-live-row="schedule:morning-audit"]');
    await schedule.getByText("Morning dependency check", { exact: true }).waitFor();
    await schedule.getByLabel("Open scheduled session").click();
    await waitAgent(agents.scheduled);
    assert.deepEqual(errors, []);

    return {
      viewport: [width, height], answerHeight: answerBounds.height, acceptedAnswerRequests: answers,
      inquiryCleared: true, blockedRetained: true, unreadFailedCleared: true, unreadScheduleCleared: true,
      scheduledEdit: "#schedule/morning-audit/edit", scheduledListRoundTrip: true, runningClearedLive: true,
    };
  } finally { await context.close(); }
}

async function delegation(browser, fixture) {
  const context = await browserContext(browser, fixture.base, 390, 844);
  const request = (route, body) => api(fixture.base, fixture.token, route, body);
  const params = { project_key: "atlas", agent: "codex", template_key: "custom" };
  const { agent: owner } = await request("/agents", { ...params, name: "Search rollout",
    prompt: "Coordinate the search update.", start: false, client_request_id: randomUUID() });
  const { agent: child } = await request("/agents", { ...params, name: "Index verification",
    prompt: "Now fixture outcome: running", parent_agent_key: owner.key, start: true, client_request_id: randomUUID() });
  try {
    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), fixture.token);
    const page = await context.newPage();
    page.setDefaultTimeout(15000);
    await page.goto(fixture.base + "/ui#now");
    const toggle = page.getByRole("button", { name: "Show Search rollout with 1 delegated agent", exact: true });
    const childRow = page.getByRole("button", { name: "Open Index verification, Running, delegated agent", exact: true });
    await toggle.waitFor();
    assert.equal(await childRow.isVisible(), false);
    if (mode !== "--original") {
      const parent = page.getByRole("button", { name: "Open Search rollout, Never run", exact: true });
      await parent.getByRole("img", { name: "Never run" }).waitFor();
    }
    await page.getByLabel("1 delegated agents running").waitFor();
    await toggle.press("Enter");
    await childRow.waitFor();
    await page.goto(fixture.base + "/ui#agents");
    await page.getByRole("heading", { name: "Agents", exact: true }).first().waitFor();
    await page.goto(fixture.base + "/ui#now");
    await page.getByRole("button", { name: "Hide Search rollout with 1 delegated agent", exact: true }).waitFor();
    await childRow.press("Enter");
    await page.waitForURL(url => url.hash === "#agent/" + encodeURIComponent(child.key));
    return { collapsed: true, keyboardToggle: true, persistsThroughNavigation: true, opensChild: true };
  } finally {
    await context.close();
    await releaseRunning(fixture, child.key);
  }
}

async function unavailable(browser, fixture) {
  const context = await browserContext(browser, fixture.base, 1440, 1000);
  try {
    await context.addInitScript(token => localStorage.setItem("hq.remote.token", token), fixture.token);
    let reject = true;
    let release;
    const held = new Promise(resolve => { release = resolve; });
    await context.route("**/ui/fragments/catalog?view=now*", async route => {
      if (!reject) return route.continue();
      await held;
      return route.fulfill({ status: 503, json: { error: "Fixture lost activity" } });
    });
    const page = await context.newPage();
    await page.goto(fixture.base + "/ui#now");
    try {
      await page.getByText("Loading agents", { exact: true }).waitFor();
      assert.equal(await page.locator("[data-now-mascot]").count(), 0);
    } finally { release(); }
    await page.getByText("Cannot confirm all clear", { exact: true }).waitFor();
    assert.equal(await page.locator("[data-now-mascot]").count(), 0);
    reject = false;
    await page.reload();
    await page.locator("[data-now-mascot]:visible").waitFor();
    assert.equal(await page.getByText("Cannot confirm all clear", { exact: true }).isVisible(), false);
    return { loading: true, failure: true, recoversOnReload: true };
  } finally { await context.close(); }
}

run([mode, source], async (browser, create, original) => {
  const worker = path.join(__dirname, "../fixtures/now_fixture_codex.rb");
  if (!process.env.NOW_ONLY_ACTIONS) {
    await create(true, async fixture => {
      const empty = await measure(browser, fixture, false);
      let agents;
      try {
        agents = await seed(fixture);
        const populated = await measure(browser, fixture, true);
        if (output) fs.writeFileSync(path.join(output, "metrics.json"),
          JSON.stringify({ browser: browser.version(), mode, source, ...empty, ...populated }, null, 2) + "\n");
        console.log(JSON.stringify(Object.entries(populated).map(([id, sample]) =>
          [id, sample.name.map(item => item.text), sample.overflow])));
      } finally { await releaseRunning(fixture, agents?.running.key); }
    }, 1, worker);
  }
  if (process.env.NOW_CAPTURE_ONLY) return;
  const results = { actions: [] };
  for (const [width, height] of cases.slice(0, 2)) {
    await create(true, async fixture => {
      let agents;
      try {
        agents = await seed(fixture);
        results.actions.push(await exercise(browser, fixture, agents, width, height, original));
      } finally { await releaseRunning(fixture, agents?.running.key); }
    }, 1, worker);
  }
  await create(true, async fixture => { results.delegation = await delegation(browser, fixture); }, 1, worker);
  if (!original) await create(true, async fixture => { results.unavailable = await unavailable(browser, fixture); });
  if (output) fs.writeFileSync(path.join(output, "actions.json"), JSON.stringify(results, null, 2) + "\n");
  console.log(JSON.stringify(results));
}, true).catch(error => { console.error(error); process.exitCode = 1; });
