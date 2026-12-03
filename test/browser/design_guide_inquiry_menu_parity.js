const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

async function snapshot(menu) {
  return menu.evaluate(element => {
    const popover = element.querySelector('[role="menu"]');
    const origin = popover.getBoundingClientRect();
    const trigger = element.querySelector("summary").getBoundingClientRect();
    const nodes = [popover, popover.querySelector("button"), popover.querySelector("strong, span"), popover.querySelector("svg")];
    return {
      offset: [origin.x - trigger.x, origin.bottom - trigger.top],
      nodes: nodes.map(node => {
        const rect = node.getBoundingClientRect();
        const style = getComputedStyle(node);
        return {
          box: [rect.x - origin.x, rect.y - origin.y, rect.width, rect.height],
          paint: Object.fromEntries(["color", "backgroundColor", "boxShadow", "borderTopWidth", "borderTopColor", "borderRadius",
            "fontSize", "fontWeight", "lineHeight", "paddingTop", "paddingBottom", "paddingLeft", "paddingRight"].map(key => [key, style[key]])),
        };
      }),
    };
  });
}

module.exports = async function inquiryMenuParity({ browser, baseUrl, agentKey, attachmentId, captureDir }) {
  const results = [];
  const failures = [];
  // Same synthetic suspended inquiry, component width, viewport, font, and theme.
  // One cold context per desktop/mobile and Dark/Light case. Geometry budget: 2 CSS px.
  for (const [device, width, height] of [["desktop", 1920, 1080], ["mobile", 390, 844]]) {
    for (const theme of ["dark", "light"]) {
      const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1, reducedMotion: "reduce" });
      try {
        const product = await context.newPage();
        const preview = await context.newPage();
        await product.goto(baseUrl + "/ui#agent/" + agentKey);
        await product.locator("#composer").waitFor();
        await product.evaluate(theme => TychoAppearance.setPreference(theme), theme);
        await preview.goto(baseUrl + "/ui#attachment/" + attachmentId);
        const frame = preview.frameLocator('iframe[title="Design guide preview"]:visible');
        await frame.getByLabel("Appearance").selectOption(theme === "dark" ? "dracula" : "nord");
        await frame.locator("body").evaluate(() => document.fonts.ready);
        const example = frame.locator(".guide-composer .composer-action-menu");
        await example.locator("summary").evaluate(el => el.scrollIntoView({ block: "center" }));
        const componentWidth = await frame.locator(".guide-composer").evaluate(el => el.getBoundingClientRect().width);
        await product.evaluate(({ key, componentWidth }) => {
          const host = document.createElement("div");
          host.id = "inquiry-menu-comparison";
          host.style.cssText = "position:fixed;left:12px;top:220px;z-index:999;background:var(--panel);width:" + componentWidth + "px";
          host.innerHTML = renderAgentComposer({ ...findAgent(key), running: false, attachments: [], delegation: {}, suspended_inquiry: { id: "mock-inquiry" } }, []);
          document.body.append(host);
        }, { key: agentKey, componentWidth });
        await product.evaluate(() => document.fonts.ready);
        const live = product.locator("#inquiry-menu-comparison .composer-action-menu");
        for (const menu of [live, example]) await menu.locator("summary").click();
        for (const state of ["open", "hover", "focus"]) {
          const name = device + "-" + theme + "-inquiry-menu-" + state;
          if (state === "open") {
            for (const menu of [live, example]) await menu.locator("button").evaluate(el => el.blur());
            await product.mouse.move(0, 0);
            await preview.mouse.move(0, 0);
          } else if (state === "hover") {
            for (const menu of [live, example]) await menu.locator("button").hover();
          } else {
            await product.mouse.move(0, 0);
            await preview.mouse.move(0, 0);
            for (const menu of [live, example]) await menu.locator("button").press("ArrowDown");
          }
          const expected = await snapshot(live);
          const observed = await snapshot(example);
          const geometry = (value) => [...value.offset, ...value.nodes.flatMap(node => node.box)];
          const target = geometry(expected);
          const delta = Math.max(...geometry(observed).map((value, index) => Math.abs(value - target[index])));
          const item = { name, browser: browser.version(), viewport: { width, height }, componentWidth, state, expected, observed, maxGeometryDeltaPx: delta };
          results.push(item);
          if (captureDir) {
            await preview.screenshot({ path: path.join(captureDir, name + "-preview.png") });
            await live.locator('[role="menu"]').screenshot({ path: path.join(captureDir, name + "-product.png") });
          }
          try {
            assert(delta <= 2, name + " geometry delta " + delta + " exceeds 2 CSS px");
            assert.deepEqual(observed.nodes.map(node => node.paint), expected.nodes.map(node => node.paint), name + " surface, row, label, and icon paint");
            const menuBox = await example.locator('[role="menu"]').boundingBox();
            const frameBox = await preview.locator('iframe[title="Design guide preview"]:visible').boundingBox();
            assert(menuBox.y >= frameBox.y - 1 && menuBox.y + menuBox.height <= frameBox.y + frameBox.height + 1, name + " fits visible preview");
            assert(await example.locator("button").evaluate(el => {
              const r = el.getBoundingClientRect();
              return el.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
            }), name + " item is reachable");
            if (state === "focus") assert(await example.locator("button").evaluate(el => el === document.activeElement && el.matches(":focus-visible")));
            item.passed = true;
          } catch (error) { item.passed = false; failures.push(error.message); }
        }
        await example.locator("button").press("Escape");
        assert(await example.locator("summary").evaluate(el => !el.parentElement.open && el === document.activeElement));
        console.log("Open inquiry menu: " + device + " " + theme);
      } finally { await context.close(); }
    }
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "inquiry-menu-parity.json"), JSON.stringify(results, null, 2));
  assert.equal(failures.length, 0, failures.join("\n"));
};
