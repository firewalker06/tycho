const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { pathToFileURL } = require("node:url");

async function measure(button) {
  return button.evaluate(el => {
    const control = el.getBoundingClientRect();
    const icon = el.querySelector("svg");
    const badge = el.querySelector(".attachment-count");
    const paperclip = icon.getBoundingClientRect();
    const count = badge.getBoundingClientRect();
    const paint = node => {
      const style = getComputedStyle(node);
      return Object.fromEntries(["color", "backgroundColor", "borderTopWidth", "borderTopColor", "borderRadius", "fontSize", "fontWeight", "lineHeight", "paddingTop", "paddingRight", "paddingBottom", "paddingLeft", "stroke", "strokeWidth"].map(key => [key, style[key]]));
    };
    return { control: [control.width, control.height],
      icon: [paperclip.left - control.left, paperclip.top - control.top, paperclip.width, paperclip.height],
      badge: [count.left - control.left, count.top - control.top, count.width, count.height],
      offsets: [count.left - paperclip.left, count.top - paperclip.top, count.right - paperclip.right, count.bottom - paperclip.bottom],
      paint: [paint(el), paint(icon), paint(badge)], svg: icon.innerHTML.trim() };
  });
}

module.exports = async function attachmentBadgeParity({ browser, baseUrl, agentKey, attachmentId, captureDir }) {
  const results = [];
  const failures = [];
  const file = pathToFileURL(path.resolve(__dirname, "../../docs/design-system/guide.html")).href;
  // Equal synthetic counts from the production renderer; one cold context per
  // surface/viewport/theme. Compare size and all badge edges relative to the
  // paperclip within 1 CSS px, exact paint/SVG, and the local keyboard toggle.
  for (const surface of ["standalone", "preview"]) {
    for (const [device, width, height] of [["desktop", 1920, 1080], ["mobile", 390, 844]]) {
      for (const theme of ["dark", "light"]) {
        const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1, reducedMotion: "reduce" });
        try {
          const product = await context.newPage();
          const page = await context.newPage();
          await product.goto(baseUrl + "/ui#agent/" + agentKey);
          await product.locator("#composer").waitFor();
          await product.evaluate(theme => TychoAppearance.setPreference(theme), theme);
          await page.goto(surface === "standalone" ? file : baseUrl + "/ui#attachment/" + attachmentId);
          const guide = surface === "standalone" ? page : page.frameLocator('iframe[title="Design guide preview"]:visible');
          await guide.getByLabel("Appearance").selectOption(theme === "dark" ? "dracula" : "nord");
          await guide.locator("body").evaluate(() => document.fonts.ready);
          await product.evaluate(() => document.fonts.ready);
          const example = guide.locator(".guide-attachments");
          await example.evaluate(el => el.scrollIntoView({ block: "center" }));
          const live = product.locator("#attachment-badge-comparison .attachment-toggle-button");
          for (const state of ["count-2", "count-12", "expanded"]) {
            const count = state === "count-12" ? 12 : 2;
            await product.evaluate(count => {
              let host = document.getElementById("attachment-badge-comparison");
              if (!host) {
                host = document.createElement("div");
                host.id = "attachment-badge-comparison";
                host.className = "send-tools";
                host.style.cssText = "position:fixed;left:24px;top:160px;z-index:999;background:var(--panel)";
                document.body.append(host);
              }
              host.innerHTML = renderAttachmentToggle({ attachments: Array.from({ length: count }, (_, i) => ({ type: "file", path: "/mock/attachment-" + i + ".txt", title: "Mock file " + i })) });
            }, count);
            await example.locator(".attachment-count").evaluate((el, count) => { el.textContent = String(count); }, count);
            if (state === "expanded") {
              await example.press("Enter");
              assert.equal(await example.getAttribute("aria-expanded"), "true");
              assert(await guide.locator("#guide-files").isVisible());
            }
            const expected = await measure(live);
            const observed = await measure(example);
            const geometry = value => [...value.control, ...value.icon, ...value.badge, ...value.offsets];
            const target = geometry(expected);
            const delta = Math.max(...geometry(observed).map((value, i) => Math.abs(value - target[i])));
            const name = surface + "-" + device + "-" + theme + "-" + state;
            const result = { name, browser: browser.version(), viewport: { width, height }, expected, observed, maxGeometryDeltaPx: delta };
            results.push(result);
            if (captureDir) {
              for (const [targetPage, button, kind] of [[page, example, "guide"], [product, live, "production"]]) {
                await targetPage.screenshot({ path: path.join(captureDir, name + "-" + kind + ".png") });
                const box = await button.boundingBox();
                await targetPage.screenshot({ path: path.join(captureDir, name + "-" + kind + "-detail.png"),
                  clip: { x: Math.max(0, box.x - 12), y: Math.max(0, box.y - 12), width: box.width + 24, height: box.height + 24 } });
              }
            }
            try {
              assert(delta <= 1, name + " geometry delta " + delta + " exceeds 1 CSS px");
              assert.deepEqual(observed.paint, expected.paint, name + " control/icon/badge paint");
              assert.equal(observed.svg, expected.svg, name + " paperclip path");
              result.passed = true;
            } catch (error) { result.passed = false; failures.push(error.message); }
            if (state === "expanded") {
              await example.press("Enter");
              assert.equal(await example.getAttribute("aria-expanded"), "false");
              assert(await guide.locator("#guide-files").isHidden());
              assert(await example.evaluate(el => el === document.activeElement));
            }
          }
        } finally { await context.close(); }
      }
    }
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "attachment-badge-parity.json"), JSON.stringify(results, null, 2));
  assert.equal(failures.length, 0, failures.join("\n"));
};
