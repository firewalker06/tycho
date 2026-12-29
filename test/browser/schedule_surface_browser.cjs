"use strict";

const { readSchedules, writeSchedules } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const fs = require("node:fs/promises");
const path = require("node:path");
const { setTimeout: delay } = require("node:timers/promises");
const { run, browserContext } = require("./original_access.cjs");

const fakeAgent = path.join(__dirname, "../fixtures/schedule_codex.rb");
const destination = process.env.SCHEDULE_PROOF;
const label = process.env.SCHEDULE_BUILD || "candidate";
const baseline = label === "before";
const cases = [
  [1440, 1000, "dark"],
  [390, 844, "dark"],
  [390, 844, "light"],
  [320, 844, "dark"],
].filter(([width, , theme]) => !process.env.SCHEDULE_CASE || process.env.SCHEDULE_CASE === width + "-" + theme);
const emptyTitle = "Create your first schedule";
const weekly = "Weekly cost review";
const inventory = "Inventory snapshot";
const dependency = "Dependency audit";
const rows = ["weekly-cost", "inventory", "dependency-audit"];
const captured = {};

async function until(test) {
  for (let index = 0; index < 100; index++) {
    const value = await test();
    if (value) return value;
    await delay(100);
  }
  throw Error("Fixture did not reach its expected persisted state.");
}

async function exercise(browser, fixture, original, width, height, theme) {
  const { base, root, token } = fixture;
  const context = await browserContext(browser, base, width, height, {
    colorScheme: theme, locale: "en-US", timezoneId: "UTC",
  });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  page.setDefaultTimeout(12000);
  await context.addInitScript(theme => localStorage.setItem("hq.remote.appearance", theme), theme);
  const controlScript = process.env.SCHEDULE_MEASURE_CONTROL;
  if (controlScript) {
    await context.addInitScript({ content: (await fs.readFile(controlScript, "utf8")) + `
      const scheduleFirstFrames = window.scheduleFirstFrames = { empty: [], populated: [] };
      const scheduleControls = {
        empty: ".schedule-empty-state :is(a, button), #schedule-view .empty-panel .schedule-primary",
        populated: ".schedule-create-button, #schedule-create"
      };
      function sampleSchedules() {
        if (location.hash !== "#schedules" || performance.now() > 15000) return;
        for (const [view, selector] of Object.entries(scheduleControls)) {
          const samples = scheduleFirstFrames[view];
          if (samples.length < 3 && document.querySelector(selector)?.checkVisibility()) {
            samples.push(measureFrontendControl(selector));
          }
        }
        if (!Object.values(scheduleFirstFrames).some(samples => samples.length >= 3)) requestAnimationFrame(sampleSchedules);
      }
      requestAnimationFrame(sampleSchedules);
    ` });
  }
  const name = width + "-" + theme;
  const exerciseDaemon = !baseline && theme === "dark" && width >= 390;
  const results = captured[name] = {};
  const go = hash => page.goto(base + "/ui" + hash);
  const row = key => page.locator(`[data-live-row="schedule:${key}"]:visible`);
  const menu = (scope, text) => scope.getByRole("menuitem", { name: text }).or(scope.getByRole("button", { name: text, exact: true })).or(scope.getByRole("link", { name: text, exact: true }));
  const trigger = () => row("inventory").locator("summary");
  const sharedHeader = !original && !baseline;
  const slot = page.locator("#schedule-header-items");
  const slotCommands = () => slot.locator(":scope > [data-schedule-command]").evaluateAll(
    buttons => buttons.map(button => button.getAttribute("aria-label"))
  );
  const stoppedActions = ["Start daemon", "Archive all sessions"];
  const waitForFocus = control => until(() => control.evaluate(el => el === document.activeElement));
  const enterTab = name => page.getByRole("navigation", { name: "Primary navigation" })
    .getByRole("link", { name, exact: true }).click();
  const more = () => baseline ? page.getByLabel("Schedules More", { exact: true }) :
    page.getByRole("button", { name: "Schedules actions", exact: true });
  const field = key => page.locator(`#schedule-form [name="${key}"]`);

  async function api(route, method = "GET", payload) {
    const response = await fetch(base + route, { method, headers: {
      Authorization: "Bearer " + token, "Content-Type": "application/json",
    }, body: payload === undefined ? undefined : JSON.stringify(payload) });
    const data = await response.json();
    assert.ok(response.ok, method + " " + route + " " + JSON.stringify(data));
    return data;
  }

  async function capture(stage, selectors) {
    await page.evaluate(async () => {
      await document.fonts.ready;
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    });
    const values = await page.evaluate(entries => {
      const result = {};
      for (const [key, selector] of Object.entries(entries)) {
        const el = [...document.querySelectorAll(selector)].find(el => el.getClientRects().length);
        if (!el) { result[key] = null; continue; }
        const box = el.getBoundingClientRect();
        const style = getComputedStyle(el);
        const hit = document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2);
        result[key] = {
          rect: [box.x, box.y, box.width, box.height].map(value => Math.round(value * 100) / 100),
          fontSize: style.fontSize, weight: style.fontWeight, line: style.lineHeight,
          color: style.color, background: style.backgroundColor, border: style.borderTopColor, radius: style.borderRadius,
          hit: Boolean(hit && el.contains(hit)),
          text: (el.matches("input,textarea,select") ? el.value : el.innerText).trim().replace(/\s+/g, " "),
        };
      }
      result.overflow = document.documentElement.scrollWidth - innerWidth;
      return result;
    }, selectors);
    results[stage] = values;
    if (!baseline) assert.ok(values.overflow <= 1, stage + " overflow " + values.overflow);
    if (!original && !baseline) {
      for (const key of ["card", "next", "third", "menu", "dialog", "submit"]) {
        if (!values[key]) continue;
        const [x, , w] = values[key].rect;
        assert.ok(x >= -1 && x + w <= width + 1, stage + "/" + key + " clips at " + [x, w]);
      }
    }
    if (destination) await page.screenshot({ path: path.join(destination, label + "-" + name + "-" + stage + ".png") });
  }

  async function firstVisible(stage) {
    if (!controlScript) return;
    if (destination) await page.screenshot({ path: path.join(destination, label + "-" + name + "-early-" + stage + ".png") });
    await page.waitForFunction(stage => window.scheduleFirstFrames?.[stage].length === 3, stage);
    const frames = await page.evaluate(stage => window.scheduleFirstFrames[stage], stage);
    results["first-visible-" + stage] = frames;
    if (!baseline) {
      assert.ok(frames.every(frame => frame.hitCount === 9 && frame.minClearancePx >= -1), JSON.stringify(frames));
    }
  }

  try {
    await go("#schedules");
    await page.getByLabel("Remote token", { exact: true }).fill(token);
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await page.getByRole("heading", { name: emptyTitle }).waitFor();
    await firstVisible("empty");
    await capture("empty", {
      origin: original ? ".schedule-list" : "#schedule-view",
      card: original ? ".schedule-empty-state" : "#schedule-view .schedule-empty-state, #schedule-view .empty-panel",
      title: original ? ".schedule-empty-state h2" : "#schedule-view h2",
      description: original ? ".schedule-empty-state p" : "#schedule-view section p",
      create: original ? ".schedule-empty-state button" : "#schedule-view .schedule-primary",
    });

    if (!baseline) assert.ok(results.empty.create.hit);
    if (sharedHeader) {
      assert.deepEqual(await slot.evaluate(el => ({
        parent: el.parentElement.id, first: el.parentElement.firstElementChild === el,
        settings: el.nextElementSibling.id,
        hostEntries: [...el.parentElement.querySelectorAll("[data-shell-host]")].map(entry => entry.dataset.shellHost),
        children: el.childElementCount,
      })), { parent: "shell-more-items", first: true, settings: "more-settings", hostEntries: ["update", "restart"], children: 0 });
    }
    const common = { project_key: "atlas", timezone: "UTC", agent: "codex", message: "Check the Atlas fixture and report its state." };
    await api("/schedules", "POST", { ...common, key: rows[0], name: weekly, cron: "0 14 * * 1-5" });
    await api("/schedules/" + rows[0] + "/pause", "POST", {});
    await api("/schedules", "POST", { ...common, key: rows[1], name: inventory, cron: "5 14 * * *", ends_at: "2030-05-17T18:00:00Z" });
    const run = await api("/schedules/" + rows[1] + "/run", "POST", {});
    assert.ok(run.agent?.key);
    await until(async () => {
      const { schedule } = await api("/schedules/" + rows[1]);
      return schedule.session_run_count === 1 && schedule.last_target_key;
    });
    const messageDir = original ? path.join(root, ".tycho", "schedules") : path.join(root, "schedules");
    const messageFile = path.join(messageDir, "dependency-audit.md");
    await fs.mkdir(messageDir, { recursive: true });
    await fs.writeFile(messageFile, "Read the dependency inventory.\n");
    const fileDefinition = { ...common, key: rows[2], name: dependency, cron: "10 14 * * *",
      message_source: "file", message_file: "schedules/dependency-audit.md" };
    delete fileDefinition.message;
    await api("/schedules", "POST", fileDefinition);
    await page.reload();
    await row("dependency-audit").waitFor();
    await firstVisible("populated");
    await capture("populated", {
      origin: ".schedule-list",
      card: '[data-live-row="schedule:weekly-cost"]',
      next: '[data-live-row="schedule:inventory"]',
      third: '[data-live-row="schedule:dependency-audit"]',
      title: ".schedule-row-title strong",
      paused: ".schedule-row-title :is(.pill,.schedule-pill)",
      metadata: ".schedule-row-main > span, .schedule-row p",
      archive: '.schedule-row [aria-label="Archive Weekly cost review session"]',
      toggle: '.schedule-row [aria-label="Resume schedule"]',
      actions: ".schedule-row summary",
    });
    assert.deepEqual(await page.locator(".schedule-row-title strong").allTextContents(), [weekly, inventory, dependency]);
    if (!baseline) {
      assert.match(results.populated.card.text, /Paused 0 runs atlas \/ next .* \/ weekdays at 14:00 Resume Archive/);
      assert.match(results.populated.next.text, /Scheduled 1 run atlas \/ next .* \/ ends .* \/ daily at 14:05 Pause Session Archive/);
      assert.ok(results.populated.toggle.hit);
      if (!original) {
        const expectedOrigin = width >= 1100 ? 169 : width < 381 ? 8 : 12;
        assert.equal(Math.round(results.populated.card.rect[0]), expectedOrigin);
        assert.equal(Math.round(results.populated.title.rect[0] - expectedOrigin), 39);
        assert.equal(results.populated.title.fontSize, "16px");
        assert.equal(results.populated.title.weight, "700");
        assert.equal(results.populated.paused.fontSize, "13px");
        assert.equal(Math.round(results.populated.toggle.rect[3]), 44);
        assert.ok(Math.abs(results.populated.card.rect[3] - (width === 320 ? 170.75 : 120.38)) < 4);
      }
    }

    await trigger().press("Enter");
    await menu(page, "Run now").waitFor();
    await capture("row-menu", {
      trigger: '[data-live-row="schedule:inventory"] summary',
      menu: '[data-live-row="schedule:inventory"] :is(.schedule-action-popover, .schedule-menu)',
      item: '[data-live-row="schedule:inventory"] :is(.schedule-action-popover .more-menu-item, .schedule-menu button)',
    });
    await page.keyboard.press("Escape");
    await menu(page, "Run now").waitFor({ state: "hidden" });
    if (!baseline && !original) assert.ok(await trigger().evaluate(el => el === document.activeElement));

    if (sharedHeader) await more().press("Enter");
    else await more().click();
    await menu(page, "Start daemon").waitFor();
    await capture("header-menu", {
      menu: original ? ".header-more-panel" : "#shell-more-items, .schedule-daemon .schedule-menu",
      item: original ? ".header-more-panel .more-menu-item" : '[data-schedule-command="/schedules/daemon/start"]',
    });
    if (sharedHeader) {
      const daemonSummary = slot.getByRole("status");
      await daemonSummary.getByText("Scheduler daemon is stopped", { exact: true }).waitFor();
      assert.deepEqual(await slotCommands(), stoppedActions);
      const settings = page.locator("#shell-more-items > #more-settings");
      await settings.waitFor();
      assert.equal(await settings.getAttribute("href"), "#settings");
      await page.locator("#shell-host-actions [data-shell-host=restart]").waitFor();
      await waitForFocus(menu(slot, "Start daemon"));
      await page.keyboard.press("ArrowDown");
      await waitForFocus(menu(slot, "Archive all sessions"));
      const { rect, hit } = results["header-menu"].item;
      assert.ok(rect[3] >= 42 && hit, "Start daemon must be reachable in the shared panel");
      if (width === 390 && theme === "light") {
        const catalog = path.join(root, "schedules.json");
        const previous = readSchedules(catalog);
        const replaceCatalog = body => writeSchedules(catalog, body);
        try {
          await page.keyboard.press("Home");
          await waitForFocus(menu(slot, "Start daemon"));
          const stale = JSON.parse(previous);
          stale.daemon = { status: "stale" };
          await replaceCatalog(JSON.stringify(stale));
          await daemonSummary.getByText("Scheduler daemon heartbeat is stale", { exact: true }).waitFor();
          await menu(slot, "Restart daemon").waitFor();
          await menu(slot, "Stop daemon").waitFor();
          await waitForFocus(more());
          assert.ok(await more().evaluate(el => el.matches(":focus-visible")));
          await more().press("ArrowDown");
          await waitForFocus(menu(slot, "Restart daemon"));
        } finally {
          await replaceCatalog(previous);
        }
        await daemonSummary.getByText("Scheduler daemon is stopped", { exact: true }).waitFor();
        await waitForFocus(more());
        assert.ok(await more().evaluate(el => el.matches(":focus-visible")));
        await more().press("ArrowDown");
        await waitForFocus(menu(slot, "Start daemon"));
      }
    }
    await page.keyboard.press("Escape");
    await menu(page, "Start daemon").waitFor({ state: "hidden" });
    if (sharedHeader) {
      await waitForFocus(more());
      await enterTab("Now");
      await page.waitForURL(url => url.hash === "#now");
      await page.getByRole("heading", { name: "Needs attention", level: 1 }).waitFor();
      await until(async () => (await slotCommands()).length === 0);
      await enterTab("Schedules");
      await row("inventory").waitFor();
      await more().press("Enter");
      await waitForFocus(menu(slot, "Start daemon"));
      assert.deepEqual(await slotCommands(), stoppedActions);
      await page.keyboard.press("Escape");
      await waitForFocus(more());
      results.headerSlot = { empty: true, ordered: true, siblingControls: true, keyboard: true, roundTrip: true };
    }

    if (exerciseDaemon) {
      const daemon = async () => (await api("/schedules")).daemon;
      let restartRequests = 0;
      page.on("request", request => {
        if (request.method() === "POST" && request.url() === base + "/schedules/daemon/restart") restartRequests++;
      });
      const daemonAction = async (label, response) => {
        if (!await menu(page, label).isVisible()) await more().click();
        await menu(page, label).click();
        if (!response) return;
        const dialog = page.getByRole("dialog");
        await dialog.waitFor();
        if (response === "Cancel" || label === "Stop daemon") {
          await capture(response === "Cancel" ? "restart-daemon" : "stop-daemon", {
            dialog: "dialog[open]", title: "dialog[open] h2", message: "dialog[open] p",
          });
        }
        if (sharedHeader && response === "Cancel") await page.keyboard.press("Escape");
        else await dialog.getByRole("button", { name: response, exact: true }).click();
        await dialog.waitFor({ state: "hidden" });
      };
      await daemonAction("Start daemon");
      const firstPid = await until(async () => {
        const state = await daemon();
        return state.status === "running" && state.pid;
      });
      await daemonAction("Restart daemon", "Cancel");
      assert.equal((await daemon()).pid, firstPid);
      assert.equal(restartRequests, 0);
      if (sharedHeader) {
        assert.deepEqual(await slotCommands(), ["Restart daemon", "Stop daemon", "Archive all sessions"]);
        await slot.getByText("Scheduler daemon is running", { exact: true }).waitFor();
        await waitForFocus(menu(slot, "Restart daemon"));
        results.headerSlot.cancelRestoresFocus = true;
      }
      await daemonAction("Restart daemon", "Restart daemon");
      const secondPid = await until(async () => {
        const state = await daemon();
        return state.status === "running" && state.pid !== firstPid && state.pid;
      });
      assert.equal(restartRequests, 1);
      await daemonAction("Stop daemon", "Stop daemon");
      await until(async () => (await daemon()).status === "stopped");
      results.daemon = { started: true, canceledRestartRetainedPID: true, restarted: secondPid !== firstPid, stopped: true };
    }

    const add = page.getByRole("button", { name: "New schedule" }).or(page.getByRole("link", { name: "New schedule" }));
    await add.click();
    await field("key").waitFor();
    if (sharedHeader) {
      assert.deepEqual(await slotCommands(), []);
      assert.equal(await add.isVisible(), false);
      results.headerSlot.createRoute = true;
    }
    const formSelectors = {
      origin: "#schedule-form",
      section: "#schedule-form .form-section-heading, #schedule-form legend",
      keyCard: "#schedule-form :is(.field-card,.schedule-field):has(#schedule-key)",
      key: "#schedule-key",
      name: "#schedule-name",
      project: "#schedule-project",
      cron: "#schedule-cron",
      system: "#schedule-system-message",
      submit: "#schedule-form button[type=submit]",
    };
    await capture("create", formSelectors);
    assert.equal(await field("cron").inputValue(), "0 9 * * 1-5");
    await field("message").scrollIntoViewIfNeeded();
    await capture("recurring", {
      system: "#schedule-system-message", message: "#schedule-message", submit: "#schedule-form button[type=submit]",
    });
    if (!baseline) {
      await field("name").fill("Canceled schedule");
      const cancel = page.getByRole("button", { name: "Cancel", exact: true });
      await cancel.click();
      await row("inventory").waitFor();
      assert.ok((await api("/schedules")).schedules.every(schedule => schedule.name !== "Canceled schedule"));
      await add.click();
      await field("name").waitFor();
      assert.equal(await field("name").inputValue(), "");
      await field("key").fill("release-check");
      await field("name").fill("Release readiness");
      await field("cron").fill("*/10 * * * 1-5");
      assert.equal(await page.locator("#schedule-cron-help").innerText(), "weekdays at 09:00");
      await field("message").fill("Review the fixture release checklist.");
      await page.getByRole("button", { name: "Create schedule", exact: true }).click();
      await row("release-check").waitFor();
      const created = (await api("/schedules/release-check")).schedule;
      assert.deepEqual([created.name, created.cron, created.message],
        ["Release readiness", "*/10 * * * 1-5", "Review the fixture release checklist."]);
    } else {
      await go("#schedules");
    }
    await trigger().click();
    await menu(page, "Edit schedule").click();
    await field("key").waitFor();
    await capture("edit", formSelectors);
    assert.equal(await field("key").getAttribute("readonly"), "");
    if (!baseline) {
      await field("name").fill("Warehouse inventory snapshot");
      await page.getByRole("button", { name: "Save schedule", exact: true }).click();
      await row("inventory").getByText("Warehouse inventory snapshot").waitFor();
      assert.equal((await api("/schedules/inventory")).schedule.name, "Warehouse inventory snapshot");
    } else {
      await go("#schedules");
    }

    if (!baseline) {
      const originalInventory = await api("/schedules/inventory");
      await row("inventory").getByLabel("Open scheduled session", { exact: true }).click();
      await page.waitForURL(url => url.hash === "#agent/" + encodeURIComponent(originalInventory.schedule.last_target_key));
      await go("#schedules");
      await row("weekly-cost").getByLabel("Resume schedule", { exact: true }).click();
      await until(async () => (await api("/schedules/weekly-cost")).schedule.status === "scheduled");
      await row("weekly-cost").getByLabel("Pause schedule", { exact: true }).click();
      await until(async () => (await api("/schedules/weekly-cost")).schedule.status === "paused");
    }

    await trigger().click();
    if (baseline) {
      page.once("dialog", async dialog => { results.deleteNativePrompt = dialog.message(); await dialog.dismiss(); });
      await menu(page, "Delete schedule").click();
    } else {
      await menu(page, "Delete schedule").click();
      const dialog = page.getByRole("dialog");
      await dialog.waitFor();
      await capture("delete", {
        dialog: "dialog[open]", title: "dialog[open] h2",
        message: "dialog[open] p", confirm: 'dialog[open] button:last-child',
      });
      assert.equal(await dialog.getByRole("button", { name: "Cancel", exact: true }).evaluate(el => el === document.activeElement), true);
      await page.keyboard.press("Escape");
      await dialog.waitFor({ state: "hidden" });
      assert.ok((await api("/schedules/inventory")).schedule);
      if (!await menu(page, "Delete schedule").isVisible()) await trigger().click();
      await menu(page, "Delete schedule").click();
      await dialog.getByRole("button", { name: "Delete schedule", exact: true }).click();
      await row("inventory").waitFor({ state: "hidden" });
      assert.ok((await api("/schedules")).schedules.every(schedule => schedule.key !== "inventory"));
    }
    if (!original && !baseline) {
      await row(rows[2]).locator("summary").click();
      await menu(page, "Edit schedule").click();
      await page.getByRole("link", { name: "Edit message file" }).click();
    } else {
      await go("#schedule/dependency-audit/message");
    }
    const message = page.getByRole("textbox", { name: "Message sent each run" });
    await message.waitFor();
    await capture("message", {
      card: original ? "#schedule-message-form .detail-card" : "#schedule-message-form .schedule-file",
      message: "#schedule-message-content",
      submit: "#schedule-message-form button[type=submit]",
    });
    if (!baseline) {
      assert.equal(await message.inputValue(), "Read the dependency inventory.\n");
      await message.fill("Check release dependencies and report drift.\n");
      await page.getByRole("button", { name: "Save message" }).click();
      await row(rows[2]).waitFor();
      assert.equal(await fs.readFile(messageFile, "utf8"), "Check release dependencies and report drift.\n");
      await go("#schedule/dependency-audit/message");
      await message.waitFor();
      assert.equal(await message.inputValue(), "Check release dependencies and report drift.\n");
      results.persisted = { create: true, edit: true, pauseResume: true, sessionRoute: true, delete: true, file: true };
    }
    if (exerciseDaemon && !original) {
      await go("#schedules");
      const release = row("release-check");
      await release.locator("summary").press("Enter");
      await menu(page, "Run now").press("Enter");
      const target = await until(async () => (await api("/schedules/release-check")).schedule.last_target_key);
      await release.getByLabel("Open scheduled session", { exact: true }).waitFor();
      await release.getByLabel("Archive Release readiness session", { exact: true }).click();
      const dialog = page.getByRole("dialog");
      await dialog.getByRole("button", { name: "Cancel", exact: true }).click();
      assert.equal((await api("/schedules/release-check")).schedule.last_target_key, target);
      await release.getByLabel("Archive Release readiness session", { exact: true }).click();
      await dialog.getByRole("button", { name: "Archive session", exact: true }).click();
      await until(async () => !(await api("/schedules/release-check")).schedule.last_target_key);
      assert.equal((await api("/agents/" + encodeURIComponent(target))).agent.archived, true);
      results.persisted.runArchive = true;
    }
    assert.deepEqual(errors, []);
    console.log(name + " passed " + (baseline ? "baseline capture" : "browser schedule cases"));
  } finally {
    await context.close();
  }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  if (destination) await fs.mkdir(destination, { recursive: true });
  try {
    for (const [width, height, theme] of cases) {
      await fixture(true, sample => exercise(browser, sample, original, width, height, theme), 1, fakeAgent);
    }
  } finally {
    if (destination) await fs.writeFile(path.join(destination, label + "-measurements.json"), JSON.stringify({
      build: process.env.SCHEDULE_COMMIT, browser: browser.version(), cases: captured,
    }, null, 2) + "\n");
  }
}, { trackWorkers: true }).catch(error => { console.error(error); process.exitCode = 1; });
