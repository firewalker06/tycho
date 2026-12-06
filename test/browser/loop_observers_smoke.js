const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");

// Real activity/catalog timers and an isolated server. No Loop submission or live writes.
module.exports = async ({ browser, baseUrl, agentKey, captureDir }) => {
  const baseline = process.env.TYCHO_REMOTE_UI_LOOP_BASELINE === "1";
  const asset = process.env.TYCHO_REMOTE_UI_LOOP_ASSET || path.resolve(__dirname, "../../lib/hq/remote_ui/assets/app.js");
  const results = [], plan = [], observations = {};
  for (const device of ["desktop", "mobile"]) for (const change of ["agent-stop", "schedule-removed"]) {
    const viewport = { width: device === "mobile" ? 390 : 1440, height: device === "mobile" ? 844 : 900 };
    const context = await browser.newContext({ viewport, deviceScaleFactor: 1, isMobile: device === "mobile", hasTouch: device === "mobile" });
    const page = await context.newPage();
    let eligible = false, unrelated = 0, renamed = false;
    const errors = [], requests = [];
    page.on("pageerror", e => errors.push(e.message));
    page.on("request", r => { if (["fetch", "xhr"].includes(r.resourceType())) requests.push({ method: r.method(), path: new URL(r.url()).pathname }); });
    // One selected fixture revision across detail/catalog/activity responses.
    // Live cache revision changes would be relevant data in the unrelated window.
    const fields = () => ({ revision: "loop-fixture-selected", running: change === "agent-stop" && !eligible, status: change === "agent-stop" && !eligible ? "running" : "idle",
      name: renamed ? "Loop fixture B" : "Loop fixture A", schedule_key: change === "schedule-removed" ? "loop-fixture" : null,
      scheduled: change === "schedule-removed", unread: false, awaiting_input: false, blocked: false });
    if (process.env.TYCHO_REMOTE_UI_LOOP_ASSET) await page.route("**/ui.js?*", async route => {
      const response = await route.fetch(), bundle = await response.text();
      const start = bundle.indexOf('void globalThis.TychoNotificationTrace?.record("app.started"');
      assert(start > 0);
      await route.fulfill({ response, body: bundle.slice(0, start) + fs.readFileSync(asset, "utf8") });
    });
    await page.route("**/setup{,/summary}", async route => {
      const response = await route.fetch(), data = await response.json();
      data.setup.refresh_intervals = { active_ms: 300, idle_ms: 300, hidden_ms: 300 };
      await route.fulfill({ response, json: data });
    });
    await page.route("**/schedules", async route => {
      if (route.request().method() !== "GET") return route.continue();
      const response = await route.fetch(), data = await response.json();
      data.schedules = [
        ...(change === "schedule-removed" && !eligible ? [{ key: "loop-fixture", name: "Existing Loop", project_key: "web", status: "scheduled" }] : []),
        { key: "unrelated-loop", name: `Other schedule ${unrelated}`, project_key: "web", status: "scheduled" },
      ];
      await route.fulfill({ response, json: data });
    });
    await page.route(/\/servers\/(resources|activity)$/, async route => {
      const response = await route.fetch(), data = await response.json();
      for (const server of data.servers || []) {
        const agent = server.agents?.find(a => a.key === agentKey);
        if (!agent) continue;
        Object.assign(agent, fields());
        server.agents.push({ ...agent, key: "loop-unrelated-agent", name: `Other agent ${unrelated}`, running: false, status: "idle", schedule_key: null });
      }
      data.revision = `${data.revision}:loop:${eligible}:${unrelated}:${renamed}`;
      await route.fulfill({ response, json: data });
    });
    await page.route(`**/agents/${agentKey}`, async route => {
      if (route.request().method() !== "GET") return route.continue();
      const response = await route.fetch(), data = await response.json();
      Object.assign(data.agent, fields());
      await route.fulfill({ response, json: data });
    });
    await page.addInitScript(() => {
      window.loopTicks = 0;
      const timer = window.setTimeout;
      window.setTimeout = (fn, ms, ...args) => timer(() => {
        if (["refresh", "pollAgentActivity"].includes(fn.name)) window.loopTicks++;
        return fn(...args);
      }, fn.name === "pollAgentActivity" ? 300 : ms);
    });
    const id = `${device}:${change}`;
    const add = (suffix, op, expect, unit) => plan.push({ check: `${id}:${suffix}`, samples: 1, op, expect, unit,
      entry: "/ui#agent/fixture/loop", fixture: change, action: "native timed data delivery", viewport, theme: "dark", deviceScaleFactor: 1 });
    add("eligible-form", "eq", true, "boolean");
    add("blocking-message-gone", "eq", true, "boolean");
    add("header-focus", "eq", true, "boolean");
    for (const phase of ["unrelated", "renamed"]) {
      for (const key of ["sameForm", "sameInput", "focus", "draft", "selection", "route"]) add(`${phase}:${key}`, "eq", true, "boolean");
      add(`${phase}:scroll-px`, "le", 1, "CSS px");
      add(`${phase}:input-scroll-px`, "le", 1, "CSS px");
    }
    add("catalog-settled", "eq", true, "boolean");
    add("unrelated:selected-stable", "eq", true, "boolean");
    add("unrelated:renders", "eq", 0, "route renders");
    const save = () => {
      if (!captureDir) return;
      fs.writeFileSync(path.join(captureDir, "plan.json"), JSON.stringify(plan, null, 2));
      fs.writeFileSync(path.join(captureDir, "observations.json"), JSON.stringify(observations, null, 2));
      fs.writeFileSync(path.join(captureDir, "loop-results.json"), JSON.stringify({ baseline, browser: browser.version(),
        assetSha256: crypto.createHash("sha256").update(fs.readFileSync(asset)).digest("hex"),
        testSha256: crypto.createHash("sha256").update(fs.readFileSync(__filename)).digest("hex"), results }, null, 2));
    };
    save();
    await page.goto(`${baseUrl}/ui#agent/${encodeURIComponent(agentKey)}/loop`);
    const message = change === "agent-stop" ? "Stop before looping" : "Already in a schedule";
    await page.getByText(message, { exact: true }).waitFor();
    await page.waitForFunction(() => state.initialRouteLoaded && !state.refreshInFlight && !state.activityInFlight);
    await page.evaluate(() => TychoAppearance.setPreference("dark"));
    await page.locator("#back-button").focus();
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `${device}-${change}-before.png`) });
    const before = await page.evaluate(() => {
      window.loopHeaderFocus = document.activeElement;
      window.loopRouteRenders = 0;
      const original = render;
      render = (...args) => { window.loopRouteRenders++; return original(...args); };
      return { tick: window.loopTicks, hash: location.hash };
    });
    // Isolate fast activity delivery in the stop case. The schedule case uses
    // the normal shell read on the next native refresh, without refresh()/render().
    await page.evaluate(stop => {
      if (stop) { clearTimeout(state.timer); state.timer = null; }
      else state.lastShellUpdatedAt = null;
    }, change === "agent-stop");
    eligible = true;
    await page.waitForFunction(({ key, change }) => change === "agent-stop" ? !findAgent(key).running : !state.schedules.some(s => s.key === "loop-fixture"), { key: agentKey, change });
    await page.waitForFunction(tick => window.loopTicks >= tick + 3 && !state.activityInFlight && !state.refreshInFlight, before.tick);
    const transition = await page.evaluate(() => ({ form: !!document.querySelector("#agent-loop-form"),
      text: document.querySelector("#view").textContent, headerFocus: document.activeElement === window.loopHeaderFocus,
      renders: window.loopRouteRenders, hash: location.hash }));
    if (captureDir) await page.screenshot({ path: path.join(captureDir, `${device}-${change}-after.png`) });
    const row = { device, change, viewport, before, transition, requests };
    results.push(row);
    observations[`${id}:eligible-form`] = [transition.form];
    observations[`${id}:blocking-message-gone`] = [!transition.text.includes(message)];
    observations[`${id}:header-focus`] = [transition.headerFocus];
    save();
    if (!baseline) assert(transition.form && !transition.text.includes(message), `${id}: old blocking message remains after eligibility changed`);
    if (transition.form) {
      // Activity ticks can precede the catalog fields merged into cached detail.
      // Require the selected value to settle across completed catalog reads,
      // before typing activates the normal form polling quiet period.
      await page.evaluate(() => {
        window.loopReadiness = { start: performance.now(), sequence: state.resourceAppliedSequence, samples: [], stableReads: 0 };
        state.lastShellUpdatedAt = null;
        schedule(300);
      });
      try {
        await page.waitForFunction(key => {
          const readiness = window.loopReadiness;
          if (state.refreshInFlight || state.activityInFlight || state.resourceAppliedSequence <= readiness.sequence) return false;
          readiness.sequence = state.resourceAppliedSequence;
          const agent = findAgent(key), catalog = state.agents.find(a => a.key === key);
          const catalogFields = ["resource_kind", "prompt_queue_count", "prompt_queue_delegation_callback_count", "prompt_queue_dispatch_error"];
          const complete = agent && catalog && catalog.resource_kind === "agent" && !catalog.running && catalog.status === "idle" && agent.revision === catalog.revision &&
            catalogFields.every(field => Object.hasOwn(agent, field) && Object.hasOwn(catalog, field) && agent[field] === catalog[field]);
          const selected = JSON.stringify(REMOTE_HELPERS.stableConversationValue([agent, scheduleForAgent(agent)]));
          readiness.stableReads = complete ? (selected === readiness.selected ? readiness.stableReads + 1 : 1) : 0;
          readiness.selected = selected;
          readiness.samples.push({ sequence: readiness.sequence, complete: Boolean(complete), selected,
            catalog: Object.fromEntries(["revision", "running", "status", ...catalogFields].map(field => [field, catalog?.[field]])), stableReads: readiness.stableReads,
            elapsedMs: performance.now() - readiness.start });
          return readiness.stableReads >= 3;
        }, agentKey, { polling: 50, timeout: 15_000 });
      } finally {
        row.readiness = await page.evaluate(() => window.loopReadiness);
        observations[`${id}:catalog-settled`] = [row.readiness.stableReads >= 3];
        save();
      }
      const draft = "Keep this Loop draft.\n".repeat(50);
      const input = page.locator("#agent-loop-message");
      await input.fill(draft); await input.focus();
      const stable = await page.evaluate(() => {
        window.loopForm = document.querySelector("#agent-loop-form");
        window.loopInput = document.querySelector("#agent-loop-message");
        loopInput.setSelectionRange(7, 19); loopInput.scrollTop = 80;
        window.scrollTo(0, 150);
        window.loopRouteRenders = 0;
        return { scroll: scrollY, inputScroll: loopInput.scrollTop, catalogSequence: state.resourceAppliedSequence, hash: location.hash,
          selected: JSON.stringify(REMOTE_HELPERS.stableConversationValue([findAgent(parseRoute().key), scheduleForAgent(findAgent(parseRoute().key))])) };
      });
      await page.evaluate(() => { state.lastShellUpdatedAt = null; schedule(300); });
      const stableSnap = () => page.evaluate(({ stable, draft }) => ({ sameForm: document.querySelector("#agent-loop-form") === loopForm,
        sameInput: document.querySelector("#agent-loop-message") === loopInput, focus: document.activeElement === loopInput,
        draft: loopInput.value === draft, selection: loopInput.selectionStart === 7 && loopInput.selectionEnd === 19,
        route: location.hash === stable.hash, scroll: Math.abs(scrollY - stable.scroll), inputScroll: Math.abs(loopInput.scrollTop - stable.inputScroll),
        renders: loopRouteRenders, selectedStable: JSON.stringify(REMOTE_HELPERS.stableConversationValue([findAgent(parseRoute().key), scheduleForAgent(findAgent(parseRoute().key))])) === stable.selected }), { stable, draft });
      unrelated++;
      await page.waitForFunction(n => state.schedules.some(s => s.name === `Other schedule ${n}`) && state.agents.some(a => a.name === `Other agent ${n}`), unrelated);
      await page.waitForFunction(sequence => state.resourceAppliedSequence >= sequence + 3 && !state.refreshInFlight && !state.activityInFlight, stable.catalogSequence, { timeout: 15_000, polling: 50 });
      row.unrelated = await stableSnap();
      renamed = true;
      await page.waitForFunction(key => findAgent(key).name === "Loop fixture B", agentKey);
      await page.waitForFunction(() => document.querySelector("#agent-loop-form")?.textContent.includes("Loop fixture B"));
      row.renamed = await stableSnap();
      for (const phase of ["unrelated", "renamed"]) {
        const observed = row[phase];
        for (const key of ["sameForm", "sameInput", "focus", "draft", "selection", "route"]) observations[`${id}:${phase}:${key}`] = [observed[key]];
        observations[`${id}:${phase}:scroll-px`] = [observed.scroll];
        observations[`${id}:${phase}:input-scroll-px`] = [observed.inputScroll];
        if (!baseline) assert(observed.sameForm && observed.sameInput && observed.focus && observed.draft && observed.selection && observed.route && observed.scroll <= 1 && observed.inputScroll <= 1, `${id}/${phase}: lost form state`);
      }
      observations[`${id}:unrelated:renders`] = [row.unrelated.renders];
      observations[`${id}:unrelated:selected-stable`] = [row.unrelated.selectedStable];
      save();
      if (!baseline) {
        assert(row.unrelated.selectedStable, "selected agent changed during the unrelated update window");
        assert.equal(row.unrelated.renders, 0, "unrelated resources rendered Loop");
      }
    }
    save();
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ device, change, transition, unrelated: row.unrelated, renamed: row.renamed }));
    await page.unrouteAll({ behavior: "wait" });
    await context.close();
  }
};
