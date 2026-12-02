const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { pathToFileURL } = require("node:url");

module.exports = async function guideNavigation({ browser, baseUrl, attachmentId, captureDir }) {
  const results = [];
  const failures = [];
  const file = pathToFileURL(path.resolve(__dirname, "../../docs/design-system/guide.html")).href;
  // One cold context per surface, viewport, and theme. Check all 18 links and
  // focus targets, zero overflow, a non-overlapping sticky desktop sidebar, and
  // a <=80px closed mobile disclosure with keyboard open/close and focus return.
  for (const surface of ["standalone", "preview"]) {
    for (const [device, width, height] of [["desktop", 1920, 1080], ["mobile", 390, 844]]) {
      for (const theme of ["dark", "light"]) {
        const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1, reducedMotion: "reduce" });
        try {
          const page = await context.newPage();
          await page.goto(surface === "standalone" ? file : baseUrl + "/ui#attachment/" + attachmentId);
          const route = page.url();
          const guide = surface === "standalone" ? page : page.frameLocator('iframe[title="Design guide preview"]:visible');
          await guide.getByLabel("Appearance").selectOption(theme === "dark" ? "dracula" : "nord");
          await guide.locator("body").evaluate(() => document.fonts.ready);
          const result = { name: surface + "-" + device + "-" + theme, browser: browser.version(), viewport: { width, height }, links: [] };
          results.push(result);
          await guide.locator("body").evaluate(() => window.scrollTo(0, 0));
          result.layout = await guide.locator("body").evaluate(() => {
            const sidebar = document.querySelector(".guide-sidebar");
            const main = document.querySelector("main");
            const box = sidebar?.getBoundingClientRect();
            const content = main.getBoundingClientRect();
            return { compact: matchMedia("(max-width:899px)").matches,
              outsideMain: !!sidebar && !main.contains(sidebar),
              besideMain: !!box && box.right <= content.left - 8,
              sidebarHeightPx: box?.height || 0,
              overflowPx: Math.max(0, document.documentElement.scrollWidth - document.documentElement.clientWidth) };
          });
          if (captureDir) await page.screenshot({ path: path.join(captureDir, result.name + "-sidebar.png") });
          try {
            const { compact } = result.layout;
            assert(result.layout.outsideMain, result.name + " contents sidebar is outside main");
            assert.equal(result.layout.overflowPx, 0);
            const disclosure = guide.locator(".guide-contents-disclosure");
            const toggle = disclosure.locator(":scope > summary");
            const contents = guide.getByRole("navigation", { name: "Table of contents", exact: true });
            if (compact) {
              assert(result.layout.sidebarHeightPx <= 80, "Closed contents control stays compact");
              assert(!await disclosure.evaluate(el => el.open));
              await toggle.press("Enter");
              await contents.getByRole("link").first().press("Escape");
              assert(await toggle.evaluate(el => !el.parentElement.open && el === document.activeElement));
              await toggle.press("Enter");
            } else {
              assert(result.layout.besideMain, "Wide contents sit beside the guide");
              assert(await disclosure.evaluate(el => el.open));
              assert(!await toggle.isVisible());
            }
            const headings = await guide.locator("main > section > h2").evaluateAll(nodes => nodes.map(el => ({ id: el.id, title: el.textContent.trim() })));
            const links = contents.getByRole("link");
            assert.equal(headings.length, 18);
            assert.equal(await links.count(), 18);
            assert(headings.some(item => item.title === "Conversation form"));
            assert.equal(new Set(headings.map(item => item.id)).size, 18);
            if (captureDir) await page.screenshot({ path: path.join(captureDir, result.name + "-contents-open.png") });
            await guide.locator("#prompt-input").fill("Keep this draft during contents navigation.");
            for (const [index, heading] of headings.entries()) {
              if (compact && !await disclosure.evaluate(el => el.open)) await toggle.press("Enter");
              const link = links.nth(index);
              assert.equal(await link.innerText(), heading.title);
              assert.equal(await link.getAttribute("href"), "#" + heading.id);
              if (index === 0) await link.press("Enter");
              else await link.click();
              const target = guide.locator('[id="' + heading.id + '"]');
              assert.equal(await target.count(), 1);
              const reached = await target.evaluate(el => {
                const r = el.getBoundingClientRect();
                const sidebar = document.querySelector(".guide-sidebar").getBoundingClientRect();
                const compact = matchMedia("(max-width:899px)").matches;
                return el === document.activeElement && r.top >= -1 && r.top < innerHeight &&
                  (compact ? r.top >= sidebar.bottom - 1 : r.left >= sidebar.right + 8) &&
                  el.contains(document.elementFromPoint(r.left + 2, r.top + r.height / 2));
              });
              assert(reached, result.name + " reaches and focuses unobscured " + heading.title);
              assert.equal(await disclosure.evaluate(el => el.open), !compact);
              result.links.push(heading);
            }
            if (compact) await toggle.press("Enter");
            await contents.getByRole("link", { name: "Conversation form", exact: true }).click();
            if (captureDir) await page.screenshot({ path: path.join(captureDir, result.name + "-conversation.png") });
            result.sticky = await guide.locator(".guide-sidebar").evaluate(el => {
              const r = el.getBoundingClientRect();
              return { topPx: r.top, bottomPx: r.bottom, viewportHeightPx: innerHeight };
            });
            assert(result.sticky.topPx >= 0 && result.sticky.topPx <= 24);
            assert(result.sticky.bottomPx <= result.sticky.viewportHeightPx + 1);
            const controls = guide.locator("#guide-fill-draft").locator("..");
            result.alignmentDeltaPx = await controls.evaluate(el => {
              const buttons = [...el.querySelectorAll("button")].map(node => node.getBoundingClientRect());
              const field = el.querySelector("select").getBoundingClientRect();
              return field.top < buttons[0].bottom ? Math.max(...buttons.map(box => Math.abs(box.bottom - field.bottom))) : Math.abs(buttons[0].left - field.left);
            });
            assert(result.alignmentDeltaPx <= 1);
            assert.equal(await guide.locator("#prompt-input").inputValue(), "Keep this draft during contents navigation.");
            assert.equal(page.url(), route, "Navigation stays in the same guide document");
            assert(await guide.locator("html").evaluate(el => el.scrollWidth <= el.clientWidth));
            result.passed = true;
          } catch (error) { result.passed = false; failures.push(error.message); }
        } finally { await context.close(); }
      }
    }
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "guide-navigation.json"), JSON.stringify(results, null, 2));
  assert.equal(failures.length, 0, failures.join("\n"));
};
