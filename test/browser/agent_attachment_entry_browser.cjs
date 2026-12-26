"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { setTimeout: delay } = require("node:timers/promises");
const root = process.env.AGENTS_CAPTURE_REPO || path.resolve(__dirname, "../..");
const { run, browserContext, VIEWPORTS } = require(path.join(root, "test/browser/original_access.cjs"));

const output = process.env.ATTACHMENT_ENTRY_OUTPUT;
const label = process.env.ATTACHMENT_ENTRY_BUILD || "candidate";
const observe = process.env.ATTACHMENT_ENTRY_OBSERVE === "1";
const skill = process.env.ATTACHMENT_ENTRY_MEASURE;
const cases = [...VIEWPORTS.map(size => [...size, "dark"]), [390, 844, "light"]];
const data = {};

const title = "Atlas release review";
const fileName = "Shipping checklist";
const fileText = "Compare the export totals.";
const read = async (vm, route, method = "GET", body) => {
  const response = await fetch(vm.base + route, {
    method, headers: { Authorization: "Bearer " + vm.token, "Content-Type": "application/json" },
    body: JSON.stringify(body), signal: AbortSignal.timeout(5000)
  });
  assert(response.ok, method + " " + route + " returned " + response.status);
  const raw = await response.text();
  return raw ? JSON.parse(raw) : null;
};

async function create(vm, name, start) {
  return (await read(vm, "/agents", "POST", { name, start, project_key: "atlas", template_key: "custom",
    client_request_id: randomUUID(),
    prompt: "Verify Atlas shipping and prepare the delivery report. Save the shipping guide as an attachment." })).agent.key;
}

async function seed(vm) {
  const key = await create(vm, title, true);
  for (let attempt = 0; attempt < 100; attempt++) {
    const { agent } = await read(vm, "/agents/" + key);
    if (agent.finished_at && !agent.running && agent.run_count >= 1) break;
    assert(attempt < 99, "the local worker completed the run");
    await delay(100);
  }
  await read(vm, "/agents/" + key + "/focus", "PUT", { revision: 0, sections: [
    { title: "Release inspection", items: [{ title: "Check the export totals" }] },
    { title: "Handoff", items: [{ title: "Send the delivery report" }] }
  ] });
  return key;
}

async function initialize(browser, vm, size, original) {
  const [width, height, theme] = size;
  const context = await browserContext(browser, vm.base, width, height, { colorScheme: theme });
  await context.addInitScript(({ theme, token }) => {
    localStorage.setItem("hq.remote.appearance", theme);
    localStorage.setItem("hq.remote.token", token);
  }, { theme, token: vm.token });
  if (skill) {
    await context.addInitScript({ content: fs.readFileSync(skill, "utf8") + "\nwindow.measureFrontendControl = measureFrontendControl;" });
  }
  const composer = original ? "#composer" : "#task-composer";
  const picker = original ? "[data-toggle-attachments]" : '#task-editor-attachments summary';
  const flyout = original ? "[data-attachment-flyout]" : '#task-editor-attachments .attachment-collection-panel';
  const pane = original ? "[data-agent-conversation-pane]" : '[data-agent-pane="conversation"]';
  const prompt = original ? "#prompt-input" : "#task-turn-prompt";
  const tabs = '[aria-label="Side Conversations"]';
  const tab = original ? "[data-side-conversation]" : "[data-panel-toggle]";
  const attachmentTab = original ? '[data-side-conversation="attachment"]' : '[data-panel-toggle="attachment"]';
  const attachmentPane = original ? ".agent-attachment-viewer" : '[data-agent-pane="attachment"]';
  const selectors = { composer, picker, flyout, pane, prompt, tabs, tab, attachmentTab, attachmentPane };
  await context.addInitScript(s => {
    const visible = node => Boolean(node?.getBoundingClientRect().width && node.getBoundingClientRect().height);
    const box = node => {
      const { x, y, width, height } = node.getBoundingClientRect();
      return [x, y, width, height];
    };
    window.attachmentEntrySample = () => {
      const node = document.querySelector(s.picker);
      const rail = document.querySelector(s.tabs);
      const marked = role => document.querySelector(s[role]);
      const hit = (x, y) => node.contains(document.elementFromPoint(x, y));
      const picker = visible(node) && (() => {
        const [x, y, w, h] = box(node);
        const points = [0.1, 0.5, 0.9];
        const style = getComputedStyle(node);
        return { box: [x, y, w, h], label: node.getAttribute("aria-label"), text: node.innerText.trim(),
          color: style.color, font: style.font, inComposer: Boolean(node.closest(s.composer)),
          hitCount: points.flatMap(i => points.map(j => hit(x + i * w, y + j * h))).filter(Boolean).length,
          clearance: Math.min(x, y, visualViewport.width - x - w, visualViewport.height - y - h),
          skill: typeof measureFrontendControl === "function" ? measureFrontendControl(s.picker) : null };
      })();
      return { viewport: [visualViewport.width, visualViewport.height], timeMs: performance.now(),
        overflow: document.documentElement.scrollWidth - innerWidth, picker,
        pane: visible(marked("pane")) ? box(marked("pane")) : null,
        prompt: visible(marked("prompt")) ? box(marked("prompt")) : null,
        tabs: visible(rail) ? box(rail) : null,
        children: Array.from(rail?.querySelectorAll(s.tab) || []).filter(visible)
          .map(node => ({ box: box(node), text: node.textContent.trim() })) };
    };
    const firstReady = () => {
      const sample = window.attachmentEntrySample();
      if (sample.picker && sample.pane && sample.prompt && sample.tabs) window.attachmentEntryFirst = sample;
      else requestAnimationFrame(firstReady);
    };
    requestAnimationFrame(firstReady);
  }, selectors);
  return { context, selectors };
}

function checkBox(actual, expected, tolerance, description) {
  assert(actual && expected && actual.length === expected.length, description);
  for (let i = 0; i < expected.length; i++) {
    assert(Math.abs(actual[i] - expected[i]) <= tolerance, description + " " + JSON.stringify({ actual, expected }));
  }
}

function inside(box, width, height) {
  const [x, y, w, h] = box;
  return Math.min(x, y, width - x - w, height - y - h) >= -1;
}

async function sample(browser, vm, key, size, original) {
  const [width, height, theme] = size;
  const tag = theme + "-" + width;
  const shell = await initialize(browser, vm, size, original);
  const { context, selectors: s } = shell;
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const snap = stage => output && page.screenshot({ path: path.join(output, label + "-" + tag + "-" + stage + ".png"),
    animations: "disabled" });
  try {
    page.setDefaultTimeout(8000);
    const route = vm.base + "/ui#agent/" + encodeURIComponent(key);
    const picker = page.locator(s.picker);
    const flyout = page.locator(s.flyout);
    const pane = page.locator(s.attachmentPane);
    const tab = page.locator(s.attachmentTab);
    const activate = target => width < 400 ? target.tap() : target.click();
    const action = data[tag] = { errors };
    await page.goto(route);
    await picker.waitFor();
    await page.waitForFunction(() => window.attachmentEntryFirst && document.documentElement.dataset.appearance);
    action.first = await page.evaluate(() => window.attachmentEntryFirst);
    await snap("first");
    await page.locator(s.pane).getByText("You have reached the end.", { exact: true }).waitFor();
    await page.evaluate(() => document.fonts.ready);
    action.settled = await page.evaluate(() => window.attachmentEntrySample());
    action.initialAttachmentTab = await tab.isVisible();
    const controls = page.locator(s.tabs).filter({ visible: true }).first();
    action.initialTabs = await controls.locator(s.tab).filter({ visible: true }).allTextContents();
    await snap("settled");
    if (!observe) {
      assert.deepEqual(action.initialTabs.map(text => text.trim()), original ?
        ["Conversation", "Review", "Focus", "Summary"] : ["Conversation", "Summary", "Focus", "Review"]);
      for (const view of original ? [action.settled] : [action.first, action.settled]) {
        assert(view.picker.inComposer);
        assert.equal(view.picker.label, "Show attachments");
        assert.equal(view.picker.hitCount, 9);
        assert.equal(view.picker.text, "2");
        assert(view.picker.clearance >= -1);
        if (view.picker.skill) assert(view.picker.skill.minClearancePx >= -1);
        assert(view.overflow <= 1);
        const desktop = original ? [169, 68, 411.33, 759.61] : [83, 68, 440, 760];
        const conversation = width === 1440 ? desktop :
          width === 390 ? [12, 84, 366, 529] : [8, 84, 304, 529];
        checkBox(view.pane, conversation, 8, tag + " Conversation");
      }
    }
    await activate(picker);
    await flyout.waitFor();
    const bounds = await flyout.boundingBox();
    action.pickerBounds = [bounds.x, bounds.y, bounds.width, bounds.height];
    action.pickerOpenedOnFirstClick = true;
    const open = await page.evaluate(() => window.attachmentEntrySample());
    if (!observe) {
      assert(inside(action.pickerBounds, width, height));
      checkBox(open.pane, action.settled.pane, 1, "picker preserves Conversation");
      checkBox(open.prompt, action.settled.prompt, 1, "picker preserves prompt");
    }
    await snap("picker");
    await activate(flyout.getByRole("button", { name: /^Files \(1\)/ }));
    await activate(flyout.getByText(fileName, { exact: true }).first());
    if (original) {
      await page.locator(".attachment-nav-drawer").getByText(fileName, { exact: true }).filter({ visible: true }).first().waitFor();
    } else await pane.getByRole("heading", { name: fileName, exact: true }).waitFor();
    const contents = pane.getByText(fileText, { exact: false }).filter({ visible: true }).first();
    await contents.waitFor();
    action.previewFromPicker = true;
    await snap("picker-preview");

    if (!original && !observe) {
      await pane.getByRole("button", { name: "Close preview", exact: true }).click();
      await page.locator(s.pane).waitFor();
      await tab.waitFor();
      assert(!await pane.isVisible());
      await activate(tab);
      await pane.getByRole("heading", { name: fileName, exact: true }).waitFor();
      await contents.waitFor();
      assert.equal(await tab.getAttribute("aria-pressed"), "true");
      action.previewFromFirstTabClick = true;
      action.firstTabHash = new URL(page.url()).hash;
      await snap("tab-preview");
      await pane.getByRole("button", { name: "Close preview", exact: true }).click();
      await page.locator(s.pane).waitFor();
      assert.equal(await tab.getAttribute("aria-pressed"), "false");
      assert(await tab.evaluate(node => node === document.activeElement));
      action.closedAndReturnedFocus = true;
      await tab.press("Enter");
      await contents.waitFor();
      action.reopenedFromKeyboard = true;
    }
    assert.deepEqual(errors, []);
    console.log(tag + " opened picker and saved file" + (action.previewFromFirstTabClick ? " from the first tab click, too" : ""));
  } catch (error) {
    data[tag].failure = error.message;
    await snap("failure");
    if (!observe) throw error;
    console.log(tag + " observed: " + error.message);
  } finally { await context.close(); }
}

async function withoutFile(browser, vm, key, inactive) {
  const { context, selectors: s } = await initialize(browser, vm, [320, 844, "dark"], false);
  const page = await context.newPage();
  try {
    await page.goto(vm.base + "/ui#agent/" + encodeURIComponent(key));
    await page.locator(s.pane).waitFor();
    assert(!await page.locator(s.attachmentTab).isVisible());
    if (inactive) assert(!await page.locator(s.picker).isVisible());
    else {
      await page.locator(s.picker).press("Enter");
      await page.locator(s.flyout).getByRole("link", { name: "Shipping guide", exact: true }).waitFor();
    }
    data[inactive ? "empty" : "link-only"] = { hiddenFileTab: true, picker: !inactive };
  } finally { await context.close(); }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  const worker = path.join(__dirname, "../fixtures/agent_panels_worker.rb");
  await fixture(true, async vm => {
    const key = await seed(vm);
    for (const size of cases) await sample(browser, vm, key, size, original);
    if (!original && !observe) {
      const inactive = await create(vm, "Atlas audit follow-up", false);
      await withoutFile(browser, vm, inactive, true);
      const { agent } = await read(vm, "/agents/" + key);
      const file = agent.attachments.find(item => item.title === fileName);
      await read(vm, "/attachments/" + encodeURIComponent(file.id), "DELETE");
      await withoutFile(browser, vm, key, false);
    }
  }, 1, worker);
}, { trackWorkers: true }).catch(error => {
  console.error(error);
  process.exitCode = 1;
}).finally(() => {
  if (output) fs.writeFileSync(path.join(output, label + ".json"), JSON.stringify(data, null, 2) + "\n");
});
