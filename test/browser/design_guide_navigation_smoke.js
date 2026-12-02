const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async function guideNavigation({ browser, baseUrl, attachmentId, captureDir }) {
  const results = [];
  const failures = [];
  // One fresh context per desktop/mobile and Dark/Light case in the real viewer.
  // Controls on the same row must share a bottom edge within 1 CSS px.
  // Wrapped controls must share a left edge within 1 CSS px. Every main section
  // must have exactly one contents link that reaches and focuses its heading.
  for (const [device, width, height] of [["desktop", 1920, 1080], ["mobile", 390, 844]]) {
    for (const theme of ["dark", "light"]) {
      const context = await browser.newContext({ viewport: { width, height }, deviceScaleFactor: 1, reducedMotion: "reduce" });
      try {
        const page = await context.newPage();
        await page.goto(baseUrl + "/ui#attachment/" + attachmentId);
        const route = page.url();
        const guide = page.frameLocator('iframe[title="Design guide preview"]:visible');
        await guide.getByLabel("Appearance").selectOption(theme === "dark" ? "dracula" : "nord");
        await guide.locator("body").evaluate(() => document.fonts.ready);
        const controls = guide.locator("#guide-fill-draft").locator("..");
        await controls.evaluate(el => el.scrollIntoView({ block: "center" }));
        const alignment = await controls.evaluate(el => {
          const buttons = [...el.querySelectorAll("button")].map(node => node.getBoundingClientRect());
          const field = el.querySelector("select").getBoundingClientRect();
          const sameRow = field.top < buttons[0].bottom && field.bottom > buttons[0].top;
          return { sameRow, deltaPx: sameRow ? Math.max(...buttons.map(box => Math.abs(box.bottom - field.bottom))) : Math.abs(buttons[0].left - field.left),
            overflowPx: Math.max(0, el.scrollWidth - el.clientWidth) };
        });
        const result = { name: device + "-" + theme, browser: browser.version(), viewport: { width, height }, alignment, links: [] };
        results.push(result);
        if (captureDir) await page.screenshot({ path: path.join(captureDir, result.name + "-controls.png") });
        try {
          assert(alignment.deltaPx <= 1, result.name + " control alignment delta " + alignment.deltaPx);
          assert.equal(alignment.overflowPx, 0);
          assert.equal(alignment.sameRow, device === "desktop");
          const contents = guide.getByRole("navigation", { name: "Table of contents", exact: true });
          assert.equal(await contents.count(), 1, "Named contents navigation exists");
          const headings = await guide.locator("main > section > h2").evaluateAll(nodes => nodes.map(el => ({ id: el.id, title: el.textContent.trim() })));
          const links = contents.getByRole("link");
          assert.equal(await links.count(), headings.length);
          assert(headings.some(item => item.title === "Conversation form"));
          assert.equal(new Set(headings.map(item => item.id)).size, headings.length);
          await contents.evaluate(el => el.scrollIntoView({ block: "start" }));
          if (captureDir) await page.screenshot({ path: path.join(captureDir, result.name + "-contents-top.png") });
          await guide.locator("#prompt-input").fill("Keep this draft during contents navigation.");
          for (const [index, heading] of headings.entries()) {
            const link = links.nth(index);
            assert.equal(await link.innerText(), heading.title);
            assert.equal(await link.getAttribute("href"), "#" + heading.id);
            if (index === 0) await link.press("Enter");
            else await link.click();
            const target = guide.locator('[id="' + heading.id + '"]');
            assert.equal(await target.count(), 1);
            const reached = await target.evaluate(el => {
              const r = el.getBoundingClientRect();
              return el === document.activeElement && r.top >= -1 && r.top < innerHeight;
            });
            assert(reached, result.name + " contents link reaches and focuses " + heading.title);
            result.links.push(heading);
          }
          await contents.getByRole("link", { name: "Conversation form", exact: true }).click();
          if (captureDir) await page.screenshot({ path: path.join(captureDir, result.name + "-contents-conversation.png") });
          assert.equal(await guide.locator("#prompt-input").inputValue(), "Keep this draft during contents navigation.");
          assert.equal(page.url(), route, "Contents navigation stays inside the attachment");
          assert(await guide.locator("html").evaluate(el => el.scrollWidth <= el.clientWidth));
          result.passed = true;
        } catch (error) { result.passed = false; failures.push(error.message); }
      } finally { await context.close(); }
    }
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, "guide-navigation.json"), JSON.stringify(results, null, 2));
  assert.equal(failures.length, 0, failures.join("\n"));
};
