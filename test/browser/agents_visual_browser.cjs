"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { randomUUID } = require("node:crypto");
const root = process.env.AGENTS_CAPTURE_REPO || path.resolve(__dirname, "../..");
const { run, browserContext } = require(path.join(root, "test/browser/original_access.cjs"));
const output = process.env.AGENTS_CAPTURE_OUTPUT || fs.mkdtempSync(path.join(os.tmpdir(), "agents-visual-"));
fs.mkdirSync(output, { recursive: true });
const preview = process.env.AGENTS_CAPTURE_PREVIEW === "1";
const detailOnly = process.env.AGENTS_CAPTURE_DETAIL === "1";
const prefix = process.env.AGENTS_CAPTURE || "candidate";
const results = {};
const saveResults = () => fs.writeFileSync(path.join(output, prefix + ".json"), JSON.stringify(results, null, 2) + "\n");
const selectors = {
  reference: {
    catalog: '[aria-label="Managed agents"].resource-grid-page', search: "#agent-filter",
    toolbar: ".ui-collection-toolbar", sort: ".agent-sort-trigger,.agent-mobile-toolbar-trigger",
    result: "#agent-results-summary", collection: ".agent-flat-list,.agent-ledger,.ui-collection-results > *", agent: "[data-open-agent].agent-row",
    name: ".agent-name-label", meta: ".agent-block-subtitle", mark: ".agent-row-status",
    project: '[data-open-project="atlas"].agent-group-project-title', group: ".agent-group .group-title",
    projectPage: ".project-overview-list", projectRow: ".project-overview-row", projectAgents: ".project-agent-group",
    conversation: "[data-agent-conversation-pane]", summary: '[data-side-kind="summary"]', focus: '[data-side-kind="focus"]',
    tabs: '[aria-label="Side Conversations"]',
    tab: '.side-conversation-controls [data-side-conversation]',
    dock: '[data-agent-dock]', actionRail: '#composer .send-row', prompt: '#prompt-input', send: '#composer button[type="submit"]',
    upload: '#composer [data-add-prompt-attachment]', resources: '#composer [data-toggle-attachments]',
    skill: '#composer [data-toggle-skills]', speech: '#composer [data-toggle-speech-mode]', expand: '#composer .composer-full-screen-button',
    focusHeading: '.agent-focus-panel-heading', focusCard: '.agent-focus-section',
    summaryHeading: '.agent-summary-heading', metrics: '.summary-outcome-grid', metric: '.summary-outcome-grid > *',
    assistantCard: '.message-list .message.assistant', resultCard: '.message-list .message:has([data-open-agent-summary-id])',
    savedCard: ".message.run_summary",
    activity: ".message-group > summary", end: '[data-conversation-marker="complete"]',
    summaryHead: ".agent-summary-heading", summaryMetrics: ".summary-outcome-grid .kv", summaryText: ".summary-section-text"
  },
  ruby: {
    catalog: "#catalog", search: "#filter", toolbar: ".project-toolbar",
    sort: ".project-sort summary", result: "#results", collection: "#catalog-results > ul,#catalog-results > section",
    agent: ".catalog-agent", agentLink: ".catalog-agent > a", name: ".catalog-agent-name strong > span,.catalog-agent-name strong:not(:has(span))", meta: ".catalog-agent-name small", mark: ".catalog-row-mark,.catalog-agent-state",
    project: '.catalog-project-link[href="#project/atlas"]', group: ".catalog-project",
    projectPage: "#project-details", projectRow: ".project-summary-row", projectAgents: ".catalog-project-managed,#project-agents",
    conversation: '[data-agent-pane="conversation"]', summary: '[data-agent-pane="summary"]', focus: '[data-agent-pane="focus"]',
    tabs: '[aria-label="Side Conversations"]',
    tab: '.task-side-controls [data-panel-toggle]',
    dock: '#task-agent-dock', actionRail: '#task-composer [aria-label="Prompt actions"]', prompt: '#task-turn-prompt', send: '#task-send-prompt',
    upload: '#task-upload', resources: '#task-editor-attachments summary', skill: '#task-skill-button', speech: '#task-speech', expand: '#task-editor-open',
    focusHeading: '.focus-heading', focusCard: '[data-focus-group]',
    summaryHeading: '.agent-summary-heading', metrics: '#task-metrics', metric: '#task-metrics > div',
    assistantCard: '[data-message-role="assistant"]',
    resultCard: '.task-message:has([href*="/summary/"])',
    savedCard: '[data-message-role="summary"]',
    activity: ".task-event-group > summary", end: ".task-conversation-end",
    summaryHead: ".agent-summary-heading", summaryMetrics: "#task-metrics > div", summaryText: ".task-summary-text"
  }
};
async function api(vm, route, method = "GET", payload) {
  const headers = { Authorization: "Bearer " + vm.token };
  if (payload) headers["Content-Type"] = "application/json";
  const response = await fetch(vm.base + route, { headers, method, body: payload && JSON.stringify(payload), signal: AbortSignal.timeout(4000) });
  assert(response.ok, method + " " + route + " " + response.status + " " + await response.clone().text());
  return response.json();
}
async function seed(vm) {
  for (const [name, start] of [["Atlas queue audit", false], ["Atlas release review", true]]) {
    const { agent } = await api(vm, "/agents", "POST", { project_key: "atlas", name, template_key: "custom",
      prompt: "Verify Atlas shipping and prepare the delivery report.", start, client_request_id: randomUUID() });
    if (!start) { await new Promise(resolve => setTimeout(resolve, 1150)); continue; }
    for (let n = 0; n < 100; n++) {
      const { agent: value } = await api(vm, "/agents/" + agent.key);
      if (value.finished_at && !value.running && value.run_count >= 1) break;
      assert(n < 99, "fixture harness completes");
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    await api(vm, "/agents/" + agent.key + "/focus", "PUT", { revision: 0, sections: [
      { title: "Release inspection", items: [{ title: "Check the export totals" }] },
      { title: "Handoff", items: [{ title: "Send the delivery report" }] }
    ] });
    return agent;
  }
}
async function capture(page, tag, s, region, metrics, screenshots = true) {
  await page.locator(s[region]).first().waitFor();
  if (screenshots) await page.screenshot({ path: path.join(output, prefix + "-" + tag + ".png"), animations: "disabled" });
  results[tag] = await page.evaluate(({ s, region, metrics }) => {
    const visible = element => {
      const { width, height } = element.getBoundingClientRect();
      return width > 0 && height > 0 && getComputedStyle(element).visibility !== "hidden";
    };
    const anchor = region === "projectPage" ? "projectRow" : region;
    const base = document.querySelector(s[anchor]).getBoundingClientRect();
    const round = value => Math.round(value * 100) / 100;
    return {
      viewport: [innerWidth, innerHeight, devicePixelRatio], overflow: document.documentElement.scrollWidth - document.documentElement.clientWidth,
      nodes: Object.fromEntries(metrics.map(key => [key, Array.from(document.querySelectorAll(s[key])).filter(node => {
        if (!visible(node)) return false;
        if (key === "assistantCard" && s[key].includes("task-messages")) {
          return node.dataset.messageRole === "assistant" || node.querySelector(":scope > p > strong")?.textContent === "Assistant";
        }
        return true;
      }).map(node => {
        const box = node.getBoundingClientRect(), style = getComputedStyle(node);
        const hit = document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2);
        let clip = [0, 0, innerWidth, innerHeight];
        for (let parent = node.parentElement; parent; parent = parent.parentElement) {
          const overflow = getComputedStyle(parent);
          const rect = parent.getBoundingClientRect();
          if (/^(scroll|auto|clip|hidden)$/.test(overflow.overflowX)) {
            clip[0] = Math.max(clip[0], rect.left);
            clip[2] = Math.min(clip[2], rect.right);
          }
          if (/^(scroll|auto|clip|hidden)$/.test(overflow.overflowY)) {
            clip[1] = Math.max(clip[1], rect.top);
            clip[3] = Math.min(clip[3], rect.bottom);
          }
        }
        const clipped = [Math.max(box.left, clip[0]), Math.max(box.top, clip[1]),
          Math.min(box.right, clip[2]), Math.min(box.bottom, clip[3])];
        return {
          hook: s[key], tag: node.tagName, role: node.getAttribute("role"),
          visibleBox: [clipped[0], clipped[1], Math.max(0, clipped[2] - clipped[0]), Math.max(0, clipped[3] - clipped[1])].map(round),
          selected: node.getAttribute("aria-current") || node.getAttribute("aria-pressed"),
          box: [box.x, box.y, box.width, box.height].map(round), offset: [box.x - base.x, box.y - base.y].map(round),
          text: node.innerText.replace(/\s+/g, " ").trim().slice(0, 760), font: style.fontFamily,
          size: parseFloat(style.fontSize), weight: Number(style.fontWeight), line: style.lineHeight, color: style.color,
          background: style.backgroundColor, border: style.borderTopColor, radius: style.borderTopLeftRadius, padding: style.padding,
          centerHit: Number(node.contains(hit)), label: node.getAttribute("aria-label")
        };
      })]))
    };
  }, { s, region, metrics });
}
async function sample(browser, vm, original, size, theme, empty) {
  const s = selectors[original ? "reference" : "ruby"];
  const [width, height] = size;
  const context = await browserContext(browser, vm.base, width, height, { colorScheme: theme });
  const page = await context.newPage();
  const tag = theme + "-" + width;
  await page.addInitScript(({ search, agent }) => {
    function sample() {
      const input = document.querySelector(search);
      const card = document.querySelector(agent);
      const box = input?.getBoundingClientRect();
      if (!box?.width || !card?.getBoundingClientRect().width) {
        if (performance.now() < 10000) requestAnimationFrame(sample);
        return;
      }
      window.agentsFirstReady = {
        search: box.toJSON(), viewport: [innerWidth, innerHeight],
        clearance: Math.min(box.left, box.top, innerWidth - box.right, innerHeight - box.bottom)
      };
    }
    requestAnimationFrame(sample);
  }, { search: s.search, agent: s.agent });
  await context.addInitScript(({ mode, token }) => {
    sessionStorage.setItem("hq.remote.agentSort", "relevancy");
    localStorage.setItem("hq.remote.appearance", mode);
    localStorage.setItem("hq.remote.token", token);
  }, { mode: theme, token: vm.token });
  page.setDefaultTimeout(9000);
  const browserErrors = [];
  let featured;
  page.on("pageerror", error => browserErrors.push(error.message));
  const artifacts = (region, keys) => capture(page, tag + "-" + region, s, s[region] ? region : "catalog", keys);
  const locate = key => page.locator(key === "agent" ? s.agentLink || s.agent : s[key]).filter({ visible: true }).first();
  const search = original ? page.getByRole("searchbox", { name: "Filter agents and projects" }) : page.locator("#filter");
  const catalogMetrics = ["catalog", "search", "toolbar", "sort", "result", "collection", "agent", "name", "meta", "mark", "project", "group"];
  const step = async (name, next) => {
    try { await next(); results[tag + "-flow"][name] = 1; }
    catch (error) { results[tag + "-flow"][name] = 0; console.warn(prefix, tag, name, error.message); }
  };
  try {
    if (!empty) {
      featured = await seed(vm);
      if (original) {
        await api(vm, "/servers/resources/refresh", "POST", { force: true, tokens: {} });
        for (let attempt = 0; ; attempt++) {
          const catalog = await api(vm, "/servers/resources");
          if (catalog.servers[0]?.agents.length >= 2) break;
          assert(attempt < 60, "reference resource broker sees seeded agents");
          await new Promise(resolve => setTimeout(resolve, 100));
        }
      }
    }
    await page.goto(vm.base + "/ui#agents");
    if (empty && !original) await page.locator('[data-catalog-tab="projects"]').click();
    await documentReady();
    async function documentReady() {
      await search.waitFor();
      await locate("collection").waitFor();
      await page.evaluate(() => document.fonts.ready.then(() => new Promise(resolve => requestAnimationFrame(resolve))));
    }
    if (empty) {
      if (original) {
        if (prefix !== "before") await page.getByText("No projects configured", { exact: true }).waitFor();
      } else {
        const projects = page.getByRole("list", { name: "Project list", exact: true });
        for (const [name, href] of [["Atlas", "#project/atlas"], ["Fixture project 01", "#project/fixture-01"]]) {
          const link = projects.getByRole("link", { name, exact: true });
          await link.waitFor();
          assert.equal(await link.getAttribute("href"), href);
        }
        const ordered = await projects.locator(".catalog-project-link").evaluateAll(links =>
          links.map(link => link.getAttribute("href")));
        assert.deepEqual(ordered, ["#project/atlas", "#project/fixture-01"]);
        assert.equal(await locate("agent").count(), 0);
      }
      await capture(page, tag + "-empty", s, "catalog", catalogMetrics);
      return;
    }
    await locate("agent").waitFor();
    await artifacts("catalog", catalogMetrics);
    if (process.env.AGENTS_MEASURE_CONTROL) {
      await page.addScriptTag({ path: process.env.AGENTS_MEASURE_CONTROL });
      results[tag + "-catalog"].settledSearch = await page.evaluate(selector => measureFrontendControl(selector), s.search);
    }
    results[tag + "-catalog"].firstReady = await page.evaluate(() => window.agentsFirstReady);
    const metrics = results[tag + "-catalog"];
    if (!preview) {
      const badge = page.locator(original ? "#header-mark .logo-alert-badge" : "#agent-switcher-badge");
      await badge.waitFor();
      metrics.unreadBadge = await badge.evaluate(node => ({
        height: node.getBoundingClientRect().height, color: getComputedStyle(node).backgroundColor
      }));
      assert.equal(metrics.unreadBadge.height, 18);
      assert.equal(metrics.unreadBadge.color, theme === "dark" ? "rgb(255, 121, 198)" : "rgb(76, 86, 106)");
    }
    if (!original && !preview) {
      assert.equal(metrics.viewport[0], width);
      assert(metrics.overflow <= 1, "catalog fits the viewport");
      const tabs = page.locator(".catalog-tabs button");
      assert.deepEqual(await tabs.allTextContents(), ["Agents", "Projects", "Archived"]);
      assert(await tabs.evaluateAll(buttons => buttons.every(button =>
        button.offsetTop === buttons[0].offsetTop && button.offsetHeight >= 44 && button.offsetWidth >= 44 &&
        button.scrollWidth <= button.clientWidth && button.querySelector('svg[aria-hidden="true"]')
      )), "catalog tabs fit in one row with 44px targets and decorative icons");
      assert.equal(metrics.nodes.catalog[0].text.includes("2 agents in 1 project"), true);
      assert(!metrics.nodes.project.length, "the flat sort displays the agent grid");
      assert.equal(metrics.nodes.agent.length, 2);
      assert.match(metrics.nodes.name[0].text, /Atlas release review/);
      assert.match(metrics.nodes.name[1].text, /Atlas queue audit/);
      for (const card of metrics.nodes.agent) {
        assert.equal(card.centerHit, 1);
        assert(card.box[3] >= 56 && card.box[3] <= (width === 320 ? 84 : 64), "Agent row fits its name");
      }
      assert.equal(metrics.nodes.name[0].size, 13);
      assert.equal(metrics.nodes.name[0].weight, 700);
      assert.equal(metrics.nodes.name[0].color, theme === "dark" ? "rgb(189, 194, 219)" : "rgb(76, 86, 106)");
      const sort = locate("sort");
      const selection = page.getByRole("button", { name: "Select agents", exact: true });
      assert.equal(await sort.innerText(), "");
      assert.equal(await sort.getAttribute("title"), "Relevancy");
      assert.equal(await sort.getAttribute("aria-label"), "Sort agents: Relevancy");
      assert.equal(await selection.getAttribute("aria-pressed"), "false");
      assert.equal(await page.locator("[data-agent-select]:visible").count(), 0);
      const controls = await page.locator(".project-filter, .project-sort summary, #agent-select-toggle")
        .evaluateAll(nodes => nodes.map(node => [node.getBoundingClientRect().top, node.offsetWidth, node.offsetHeight]));
      assert(controls.every(([top, w, h]) => top === controls[0][0] && w >= 44 && h === 44));
      assert.deepEqual(controls.slice(1).map(([, w]) => w), [44, 44]);
      assert.equal(metrics.nodes.collection[0].offset[1], width >= 900 ? 154 : 150);
      if (width >= 1440) {
        assert.equal(metrics.nodes.agent[0].box[1], metrics.nodes.agent[1].box[1]);
        assert(Math.abs(metrics.nodes.agent[0].box[2] - (metrics.nodes.collection[0].box[2] - 50) / 3) <= 1);
      } else {
        assert(Math.abs(metrics.nodes.agent[1].box[1] - metrics.nodes.agent[0].box[1] - metrics.nodes.agent[0].box[3] - 12) <= 4);
      }
    }
    results[tag + "-flow"] = {};
    if (!detailOnly && (theme !== "dark" || width === 320)) return;
    await step("sort", async () => {
      await locate("sort").click();
      await capture(page, tag + "-sort", s, "catalog", catalogMetrics);
      if (original) await page.locator('[data-agent-sort-choice="project_asc"]:visible').click();
      else await page.locator('[data-catalog-tab="projects"]').click();
      await locate("project").waitFor();
      await page.mouse.move(0, 0);
      await capture(page, tag + "-grouped", s, "catalog", catalogMetrics);
    });
    await step("no-matches", async () => {
      await search.fill("no such audit 931");
      await page.getByText("No matches", { exact: true }).waitFor();
      await capture(page, tag + "-no-matches", s, "catalog", catalogMetrics);
    });
    await step("keyboard-filter", async () => {
      if (!original) await page.locator('[data-catalog-tab="agents"]').click();
      await search.fill("Atlas release");
      await locate("agent").waitFor();
      await search.press("Enter");
      await page.waitForURL(/#agent\//);
      await locate("conversation").waitFor();
    });
    if (!(await locate("conversation").isVisible())) {
      await page.goto(vm.base + "/ui#agents");
      if (!original) await page.locator('[data-catalog-tab="agents"]').click();
      await search.fill("Atlas release");
      await locate("agent").click();
    }
    const shellMetrics = ["tabs", "tab", "dock", "actionRail", "prompt", "send", "upload", "resources", "skill", "speech", "expand"];
    const agentUrl = page.url();
    async function restoreConversation() {
      await page.goto(agentUrl);
      await locate("tabs").waitFor();
      if (!(await locate("conversation").isVisible())) {
        const selector = original ? '[data-side-conversation="conversation"]' : '[data-panel-toggle="conversation"]';
        await locate("tabs").locator(selector).click();
      }
      await locate("conversation").waitFor();
    }
    await artifacts("conversation", [...shellMetrics, "conversation", "assistantCard", "savedCard", "resultCard", "activity", "end"]);
    await step("editor-keyboard", async () => {
      const control = page.getByRole("button", { name: /Expand editor to panel height|Open full-screen editor/ });
      await control.press("Enter");
      const prompt = locate("prompt");
      await page.waitForFunction(selector => document.activeElement.matches(selector), s.prompt);
      await prompt.press("Escape");
      await control.waitFor();
    });
    await step("summary", async () => {
      const tab = original ? page.locator('[data-side-conversation="summary"]') : locate("tabs").getByRole("link", { name: "Summary", exact: true });
      if (!(await locate("summary").isVisible())) await tab.click();
      await locate("summary").getByText("Atlas delivery report", { exact: false }).first().waitFor();
      if (!original && !preview) await page.getByRole("textbox", { name: "Prompt", exact: true }).filter({ visible: true }).first().waitFor();
      const summary = locate("summary");
      assert.match(await summary.locator(s.summaryHead).innerText(), /Run #1\s*\/\s*success/i);
      assert.equal((await summary.locator(s.summaryMetrics).last().innerText()).replace(/\s+/g, " "), "Attachments 2");
      await artifacts("summary", [...shellMetrics, "summary", "summaryHeading", "metrics", "metric", "summaryHead", "summaryMetrics", "summaryText"]);
      await restoreConversation();
      const card = locate("conversation").locator(s.savedCard).last();
      await card.getByRole(original ? "button" : "link", { name: "Open full summary" }).press("Enter");
      await summary.getByText("Atlas delivery report", { exact: false }).first().waitFor();
    });
    await step("conversation-content", async () => {
      await restoreConversation();
      const conversation = locate("conversation");
      await conversation.getByText("You have reached the end.", { exact: true }).waitFor();
      if (original) {
        const group = conversation.locator(".message-group").first();
        const control = group.locator("summary").first();
        await control.press("Enter");
        assert.equal(await group.getAttribute("open"), "");
        await control.press("Space");
        assert.equal(await group.getAttribute("open"), null);
      } else {
        const group = conversation.locator(".task-event-group").first();
        const control = group.locator(":scope > summary");
        await control.press("Enter");
        await group.getByText(/Key: atlas/).first().waitFor();
        const originalPrompt = group.locator('[data-message-role="user"]').getByText(
          "Verify Atlas shipping and prepare the delivery report.", { exact: true });
        await originalPrompt.waitFor();
        await control.press("Space");
        assert.equal(await group.getAttribute("open"), null);
        await originalPrompt.waitFor({ state: "hidden" });
      }
      const card = conversation.locator(s.savedCard).last();
      await card.getByText("Success", { exact: true }).waitFor();
      await card.getByLabel("Choose summary attachment", { exact: true }).press("Enter");
      const menu = (original ? page : card).getByRole("region", { name: "Summary attachments" });
      await menu.waitFor();
      const guide = menu.locator('a[href="https://example.test/atlas-shipping"]');
      assert.equal(await guide.getAttribute("href"), "https://example.test/atlas-shipping");
      await menu.getByRole("link", { name: /Shipping checklist/ }).click();
      const preview = page.locator(original ? '[data-side-kind="attachment"]' : '[data-agent-pane="attachment"]');
      await preview.getByText(/Compare the export totals\./).filter({ visible: true }).first().waitFor();
    });
    await step("focus", async () => {
      await page.goto(vm.base + "/ui#agents");
      if (!original) await page.locator('[data-catalog-tab="agents"]').click();
      await search.fill("Atlas release");
      await locate("agent").click();
      const tab = original ? page.locator('[data-side-conversation="focus"]') : locate("tabs").getByRole("button", { name: "Focus", exact: true });
      const button = tab.filter({ visible: true }).first();
      const item = locate("focus").getByText("Check the export totals", { exact: false }).first();
      const ready = await item.waitFor({ timeout: 1000 }).then(() => true, () => false);
      if (!ready) await button.press("Enter");
      await item.waitFor();
      await artifacts("focus", [...shellMetrics, "focus", "focusHeading", "focusCard"]);
      if (!original && width >= 900 && await locate("summary").isVisible()) {
        assert.equal(await page.locator("[data-panel-layout]").count(), 0);
      }
    });
    if (detailOnly) {
      try {
        const history = await api(vm, "/agents/" + featured.key + "/conversation");
        const blocks = history.conversation || history.blocks || [];
        results[tag + "-conversation"].fixtureRecords = (Array.isArray(blocks) ? blocks : []).map(({ kind, role }) => ({ kind, role }));
      } catch (error) {
        results[tag + "-conversation"].fixtureRecordsError = error.message;
      }
      if (!original && !preview) {
        await step("conversation-actions", async () => {
          if (!(await locate("conversation").isVisible())) {
            await page.locator(s.tabs).getByRole("link", { name: "Conversation", exact: true }).click();
          }
          await page.locator("#task-conversation-actions > summary").press("Enter");
          await page.getByRole("menuitem", { name: "Open project", exact: true }).waitFor();
          await page.keyboard.press("Escape");
        });
        assert.deepEqual(browserErrors, []);
        for (const [name, outcome] of Object.entries(results[tag + "-flow"])) assert.equal(outcome, 1, name);
      }
      return;
    }
    await page.goto(vm.base + "/ui#agents");
    await search.fill("");
    await step("project-entry", async () => {
      if (!original) await page.locator('[data-catalog-tab="projects"]').click();
      await locate("project").click();
      await page.waitForURL(/#project\/atlas$/);
      await locate("projectRow").waitFor();
      if (prefix !== "before") await page.getByText("Revision", { exact: true }).filter({ visible: true }).waitFor();
      await artifacts("projectPage", ["projectPage", "projectRow", "projectAgents", "agent", "name", "meta"]);
    });
    await step("create", async () => {
      await page.getByRole("button", { name: "New agent", exact: true }).or(page.getByRole("link", { name: "New agent", exact: true })).filter({ visible: true }).first().click();
      const prompt = page.getByRole("textbox", { name: "Prompt", exact: true }).filter({ visible: true }).first();
      await prompt.waitFor();
      await page.screenshot({ path: path.join(output, prefix + "-" + tag + "-create.png"), animations: "disabled" });
      if (!preview) {
        const form = original ? page.locator("main #agent-form") : page.locator("#task-full-entry #task-form");
        const option = original ? form.locator("summary").filter({ hasText: "Options" })
          : form.getByRole("button", { name: "Options", exact: true });
        await option.click();
        await form.getByRole("textbox", { name: "Name (optional)" }).fill("Atlas inventory handoff");
        await prompt.fill("Check the Atlas inventory handoff.");
        const created = page.waitForResponse(response =>
          response.url() === vm.base + "/agents" && response.request().method() === "POST");
        await form.getByRole("button", { name: /^create and run$/i }).click();
        const response = await created;
        assert(response.ok());
        const { agent } = await response.json();
        assert.equal(agent.project_key, "atlas");
        await page.getByRole("heading", { name: "Atlas inventory handoff", exact: true }).waitFor();
      }
    });
    if (!preview || original) await step("switcher", async () => {
      await page.goto(vm.base + "/ui#agents");
      await search.waitFor();
      await page.locator(original ? "#header-mark" : "#agent-switcher-trigger").click();
      const input = page.getByRole("searchbox", { name: "Search agents", exact: true });
      await input.fill("Atlas queue audit");
      const entry = page.getByText("Atlas queue audit", { exact: true }).filter({ visible: true }).last();
      await entry.waitFor();
      await input.press("Enter");
      await page.getByRole("heading", { name: "Atlas queue audit", exact: true }).waitFor();
    });
    if (!original && !preview) await step("archive", async () => {
      await page.goto(vm.base + "/ui#agents");
      await page.locator('[data-catalog-tab="agents"]').click();
      await search.fill("Atlas queue audit");
      await locate("agent").waitFor();
      await page.getByRole("button", { name: "Select agents", exact: true }).press("Space");
      await page.getByRole("checkbox", { name: "Select Atlas queue audit", exact: true }).press("Space");
      await page.locator('[data-lifecycle="preview"]').press("Enter");
      const confirmation = page.getByRole("dialog", { name: "Archive selected agents?" });
      await confirmation.getByRole("button", { name: "Archive agents", exact: true }).press("Enter");
      await confirmation.waitFor({ state: "hidden" });
      await page.getByText("No matches", { exact: true }).waitFor();
      assert(await page.locator("#agent-select-toggle").evaluate(node => node === document.activeElement));

      await page.getByRole("button", { name: "Archived", exact: true }).filter({ visible: true }).click();
      await page.getByText("Atlas queue audit", { exact: true }).filter({ visible: true }).waitFor();
      await capture(page, tag + "-archive", s, "catalog", catalogMetrics);
      await locate("agent").click();
      await page.getByRole("heading", { name: "Atlas queue audit", exact: true }).waitFor();
      assert.equal(await page.getByRole("button", { name: "Send prompt", exact: true }).isVisible(), false);

      await page.goto(vm.base + "/ui#agents");
      await page.locator('[data-catalog-tab="agents"]').click();
      await page.getByRole("button", { name: "Select agents", exact: true }).press("Space");
      await page.getByRole("button", { name: "Select all visible", exact: true }).click();
      await page.locator('[data-lifecycle="preview"]').press("Enter");
      await confirmation.getByRole("button", { name: "Archive agents", exact: true }).press("Enter");
      await page.getByText("No agents", { exact: true }).waitFor();
      assert(await search.evaluate(node => node === document.activeElement));
    });
    results[tag + "-flow"].pageErrors = browserErrors;
    if (!preview) {
      assert.deepEqual(browserErrors, []);
      for (const [name, verdict] of Object.entries(results[tag + "-flow"])) {
        if (name !== "pageErrors") assert.equal(verdict, 1, name + " passed");
      }
    }
  } catch (error) {
    const body = await page.locator("body").innerText();
    console.error(tag, error.message, body.slice(0, 500), browserErrors);
    await page.screenshot({ path: path.join(output, prefix + "-" + tag + "-error.png") });
    throw error;
  } finally { saveResults(); await context.close(); }
}
(async () => {
  try {
    await run(process.argv.slice(2), async (browser, fixture, original) => {
      const worker = path.join(root, "test/fixtures/agent_panels_worker.rb");
      const sizes = [[1440,1000,"dark"],[390,844,"dark"],[390,844,"light"],[320,844,"dark"]];
      const selectedWidth = Number(process.env.AGENTS_CAPTURE_WIDTH);
      for (const [width, height, theme] of sizes) {
        if (selectedWidth && width !== selectedWidth) continue;
        console.log(prefix, width, height, theme);
        await fixture(true, vm => sample(browser, vm, original, [width,height], theme, false), 2, worker);
      }
      if (detailOnly) return;
      for (const [width, height] of [[1440,1000],[390,844]]) {
        if (selectedWidth && width !== selectedWidth) continue;
        console.log(prefix, width, "empty");
        await fixture(true, vm => sample(browser, vm, original, [width,height], "dark", true), 2, worker);
      }
    }, { trackWorkers: true });
  } finally {
    console.log("Evidence " + output);
    saveResults();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
