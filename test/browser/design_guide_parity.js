const assert = require("node:assert/strict");
const path = require("node:path");
const fs = require("node:fs");
const { pathToFileURL } = require("node:url");

async function installAgents(page, key) {
  await page.evaluate(key => {
    const base = findAgent(key);
    const updated = new Date(Date.now() - 120000).toISOString();
    const root = { ...base, name: "Design System Audit and Release Verification", updated_at: updated,
      running: false, last_result: "success", status: "succeeded", unread: true };
    const children = [["guide-review", "Review changes", true], ["guide-tests", "Check tests", false]].map(
      ([id, name, running]) => ({ ...root, key: id, name, running, status: running ? "running" : "idle",
        delegation: { parent: { key, owner: "parent" } } }));
    root.delegation = { children };
    state.agents = [root, ...children];
    state.agentDetails = Object.fromEntries(state.agents.map(agent => [agent.key, agent]));
    setHeader(root.name, "Paused / Succeeded / Host / Web / codex", "squareSlash", { agentTitle: root });
  }, key);
}

async function geometry(root, selectors) {
  return root.evaluate((element, selectors) => {
    const origin = element.getBoundingClientRect();
    return selectors.map(selector => {
      const node = selector ? element.querySelector(selector) : element;
      if (!node || !node.getClientRects().length) return null;
      const box = node.getBoundingClientRect();
      return [box.x - origin.x, box.y - origin.y, box.width, box.height];
    });
  }, selectors);
}

async function compare(live, guide, selectors, label) {
  const expected = await geometry(live, selectors);
  const observed = await geometry(guide, selectors);
  selectors.forEach((selector, i) => {
    if (!expected[i]) return assert.equal(observed[i], null, label + " " + selector);
    assert(observed[i] && observed[i].every((value, index) => Math.abs(value - expected[i][index]) <= 2),
      label + " " + selector + " expected " + expected[i] + ", got " + observed[i]);
  });
  return Math.max(0, ...expected.flatMap((box, i) => box ? box.map((value, j) => Math.abs(value - observed[i][j])) : []));
}

async function capturePair(browser, live, guide, filename, label) {
  const images = await Promise.all([live, guide].map(node => node.screenshot({ animations: "disabled" })));
  const width = Math.ceil((await live.boundingBox()).width);
  const sheet = await browser.newPage({ viewport: { width: Math.max(360, width * 2 + 24), height: 500 } });
  await sheet.setContent('<style>*{box-sizing:border-box}body{margin:0;background:#eee;color:#222;font:16px system-ui}main{display:flex;gap:8px;padding:8px;width:max-content}figure{margin:0}img{display:block}figcaption{padding:0 0 6px}</style><main></main>');
  await sheet.locator("main").evaluate((main, data) => {
    data.forEach(({ title, image }) => {
      const figure = document.createElement("figure");
      const caption = document.createElement("figcaption");
      caption.textContent = title;
      const img = document.createElement("img");
      img.src = image;
      figure.append(caption, img);
      main.append(figure);
    });
  }, images.map((img, i) => ({ title: (i ? "Guide" : "Remote UI") + " · " + label,
    image: "data:image/png;base64," + img.toString("base64") })));
  await sheet.evaluate(() => Promise.all([...document.images].map(img => img.decode())));
  await sheet.locator("main").screenshot({ path: filename });
  await sheet.close();
}

module.exports = async function designGuideParity({ browser, baseUrl, agentKey, captureDir }) {
  const observations = {};
  const plan = [];
  const guideFile = pathToFileURL(path.resolve(__dirname, "../../docs/design-system/guide.html")).href;
  for (const [device, width, height] of [["mobile", 390, 844], ["tablet", 1180, 820], ["desktop", 1920, 1080]]) {
    for (const theme of ["dark", "light"]) {
      const context = await browser.newContext({ viewport: { width, height }, reducedMotion: "reduce" });
      try {
        const livePage = await context.newPage();
        const guidePage = await context.newPage();
        await livePage.goto(baseUrl + "/ui#agent/" + agentKey + "/summary/preview-current");
        await livePage.locator("#screen-title").filter({ hasText: "Smoke Agent" }).waitFor();
        await livePage.evaluate(theme => TychoAppearance.setPreference(theme), theme);
        await guidePage.goto(guideFile);
        await guidePage.getByLabel("Appearance").selectOption(theme === "dark" ? "dracula" : "nord");
        await livePage.evaluate(() => document.fonts.ready);
        await guidePage.evaluate(() => document.fonts.ready);
        // These are static geometry comparisons. Let startup reads finish and
        // pause periodic reads before installing synthetic header/tree data.
        await livePage.evaluate(() => {
          Object.defineProperty(document, "hasFocus", { configurable: true, value: () => false });
          syncPollingWindow();
        });
        await livePage.waitForFunction(() => state.initialRouteLoaded && !state.refreshInFlight && !state.activityInFlight);
        await installAgents(livePage, agentKey);
        const label = device + " " + theme;
        async function fit(live, guide, host) {
          const width = (await live.boundingBox()).width;
          // The attachment frame and the product column have different gutters.
          // Give the sample the same component width before comparing the two.
          await host.evaluate((node, width) => {
            node.style.width = width + "px";
            node.style.maxWidth = "none";
            node.style.position = "relative";
            node.style.left = -node.getBoundingClientRect().left + "px";
          }, width);
          await guide.scrollIntoViewIfNeeded();
        }
        async function capture(live, guide, kind) {
          if (captureDir) await capturePair(browser, live, guide,
            path.join(captureDir, [device, theme, kind].join("-") + ".png"), label);
        }
        await livePage.evaluate(key => {
          const host = document.createElement('div');
          host.id = 'guide-composer-comparison';
          host.style.cssText = 'position:fixed;inset:100px auto auto 0;width:' + Math.min(600, innerWidth - 24) + 'px;z-index:999;background:var(--panel)';
          const agent = { ...findAgent(key), running: false, attachments: [], delegation: {}, suspended_inquiry: { id: 'mock-inquiry' } };
          host.innerHTML = renderAgentComposer(agent, []);
          document.body.append(host);
        }, agentKey);
        const productComposer = livePage.locator('#guide-composer-comparison .composer');
        const guideComposer = guidePage.locator('.guide-composer .composer');
        await fit(productComposer, guideComposer, guidePage.locator('.guide-composer'));
        async function compareComposer(selectors, mode) {
          const check = label + ':composer:' + mode + ':max-geometry-delta-px';
          observations[check] = [await compare(productComposer, guideComposer, selectors, check)];
          plan.push({ check, samples: 1, op: 'le', expect: 2 });
        }
        const composerSelectors = ['', '.composer-content', '.composer-editor-shell', '#prompt-input',
          '.composer-full-screen-button', '.composer-speech-control', '.send-row', '.send-tools',
          '.attachment-upload-button', '.attachment-upload-button svg', '.skill-toggle-button', '.skill-toggle-button svg', '.composer-action-menu', '.send-actions', '[type=submit]'];
        await compareComposer(composerSelectors, 'empty');
        await productComposer.locator('textarea').fill('Check the release notes and report the test results.');
        await guidePage.getByRole('button', { name: 'Use sample draft' }).click();
        await compareComposer(composerSelectors, 'filled');
        for (const selector of ['textarea', '.attachment-upload-button', '.skill-toggle-button', '[type=submit]']) {
          const paint = el => { const style = getComputedStyle(el); return ['color', 'backgroundColor', 'borderTopColor', 'outlineColor', 'outlineWidth'].map(key => style[key]); };
          assert.deepEqual(await guideComposer.locator(selector).evaluate(paint), await productComposer.locator(selector).evaluate(paint), label + ' composer paint ' + selector);
        }
        await capture(productComposer, guideComposer, 'composer-filled');
        for (const mode of ['running', 'sending']) {
          await livePage.evaluate(({ key, mode }) => {
            const agent = { ...findAgent(key), running: mode === 'running', attachments: [], delegation: {}, suspended_inquiry: { id: 'mock-inquiry' } };
            if (mode === 'sending') state.pendingPullRequestCommentKeys.add(key);
            document.querySelector('#guide-composer-comparison').innerHTML = renderAgentComposer(agent, []);
            state.pendingPullRequestCommentKeys.delete(key);
          }, { key: agentKey, mode });
          await guidePage.locator('#guide-composer-state').selectOption(mode);
          await guideComposer.locator('textarea').fill('');
          await compareComposer([...composerSelectors, '.agent-running-indicator'], mode);
          assert.equal(await guideComposer.locator('[type=submit]').isDisabled(), mode === 'sending');
          await capture(productComposer, guideComposer, 'composer-' + mode);
        }
        console.log('Composer parity: ' + label + ' empty, filled, running, sending (2px tolerance)');
        await livePage.locator('#guide-composer-comparison').evaluate(el => el.remove());
        const header = livePage.locator(".app-header");
        const example = guidePage.locator(".guide-header header");
        await fit(header, example, guidePage.locator(".guide-header"));
        await compare(header, example, ["", ".brand-logo", ".logo-alert-badge", "#back-button", "#header-detail-close",
          ".agent-name-role-icon", ".agent-name-label", ".subtitle-icon", ".subtitle-status-text", "#header-more-button",
          ".focused-view-toolbar", "#header-side-conversations .side-conversation-controls"], label + " header");
        assert.equal(await header.locator(".logo-alert-badge").innerText(), "3");
        const clipped = node => node.scrollWidth > node.clientWidth;
        for (const selector of [".agent-name-label", ".subtitle-status-text"]) {
          const expected = await header.locator(selector).evaluate(clipped);
          assert.equal(await example.locator(selector).evaluate(clipped), expected);
          if (device === "mobile") assert(expected, "Long mobile header text must truncate");
        }
        await capture(header, example, "header");

        await livePage.evaluate(() => navigate({ type: "tab", tab: "agents" }));
        await livePage.getByRole("heading", { name: "Agents", exact: true }).first().waitFor();
        await livePage.evaluate(key => {
          state.expandedAgentTreeKeys.add(key);
          for (const agent of currentAgents()) agent.unread = false;
          state.agentSort = "agent_name_asc";
          renderAgents();
        }, agentKey);
        const tree = livePage.locator(".agent-delegation-tree").first();
        const sample = guidePage.locator(".guide-tree .agent-delegation-tree");
        await fit(tree, sample, guidePage.locator(".guide-tree"));
        for (const state of ["expanded", "collapsed"]) {
          if (state === "collapsed") {
            await tree.locator(".delegation-tree-toggle").click();
            await sample.locator(".delegation-tree-toggle").click();
            await livePage.mouse.move(0, 0);
            await guidePage.mouse.move(0, 0);
          }
          await compare(tree, sample, ["", ".agent-delegation-parent-row", ".agent-row-status", ".delegated-running-count",
            ".delegation-tree-toggle", ".row-title", ".agent-block-subtitle", ".delegated-agent-row", ".delegated-agent-row .row-title"], label + " " + state);
          const statusIcons = element => Array.from(element.querySelectorAll(".agent-status-icon svg"), svg => svg.innerHTML.trim());
          if (state === "expanded") assert.deepEqual(await sample.evaluate(statusIcons), await tree.evaluate(statusIcons));
          await capture(tree, sample, state);
        }

        const { agent } = await (await livePage.request.get(baseUrl + "/agents/" + agentKey)).json();
        const attachment = agent.attachments.find(item => item.title === "Design guide");
        await guidePage.goto(baseUrl + "/ui#attachment/" + attachment.id);
        const frame = guidePage.frameLocator('iframe[title="Design guide preview"]:visible');
        await frame.getByLabel("Appearance").selectOption(theme === "dark" ? "dracula" : "nord");
        const productCreate = livePage.locator("#quick-agent-fab");
        const exampleCreate = frame.locator(".guide-create summary");
        const iconStyles = trigger => Array.from(trigger.querySelectorAll("svg"), svg => {
          const style = getComputedStyle(svg);
          return [style.width, style.height, style.strokeWidth, style.stroke, style.transform];
        });
        for (const state of ["closed", "open"]) {
          if (state === "open") {
            await productCreate.click();
            await exampleCreate.click();
          }
          assert.equal(await exampleCreate.evaluate(el => el.parentElement.open), state === "open");
          assert.equal(await productCreate.evaluate(el => el.parentElement.open), state === "open");
          const expected = await productCreate.evaluate(iconStyles);
          assert.deepEqual(await exampleCreate.evaluate(iconStyles), expected, label + " Create " + state);
          if (captureDir) await capturePair(browser, productCreate, exampleCreate,
            path.join(captureDir, [device, theme, "create", state].join("-") + ".png"), theme + " " + state);
        }
      } finally { await context.close(); }
    }
  }
  if (captureDir) {
    fs.writeFileSync(path.join(captureDir, 'composer-plan.json'), JSON.stringify(plan, null, 2));
    fs.writeFileSync(path.join(captureDir, 'composer-observations.json'), JSON.stringify(observations, null, 2));
  }
};
