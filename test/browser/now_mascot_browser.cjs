"use strict";

const assert = require("node:assert/strict");
const { browserContext, run } = require("./original_access.cjs");

const captions = { d: "All done. Hooray!", e: "Nothing left? Thought so.", f: "And… relax. All done." };

async function check(browser, { base, token }, width, height, colorScheme, original) {
  const context = await browserContext(browser, base, width, height, { colorScheme, reducedMotion: "no-preference" });
  try {
    await context.addInitScript(({ token, colorScheme, width }) => {
      localStorage.setItem("hq.remote.token", token);
      localStorage.setItem("hq.remote.appearance", colorScheme);
      Math.random = () => width === 390 ? 0.99 : 0;
    }, { token, colorScheme, width });
    const page = await context.newPage();
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    await page.clock.install();
    await page.goto(base + "/ui#now");
    const mascot = page.locator("[data-now-mascot]:visible");
    async function pair() {
      await mascot.waitFor();
      const result = await mascot.evaluate(async el => {
        const img = el.querySelector("img");
        await img.decode();
        return { id: el.dataset.nowMascot, text: el.querySelector("p").textContent,
          src: new URL(img.src).pathname, size: [img.naturalWidth, img.naturalHeight] };
      });
      assert.equal(result.text, captions[result.id]);
      assert.equal(result.src, `/now-mascot/${result.id}.webp`);
      assert.deepEqual(result.size, [384, 256]);
      return result.id;
    }

    const visible = await pair();
    await page.clock.runFor(25000);
    assert.equal(await pair(), visible, "Polling does not replace the selected image");
    await page.clock.runFor(5000);
    const foreground = await pair();
    assert.notEqual(foreground, visible, "An eligible 30-second interval changes the pair");

    await page.emulateMedia({ reducedMotion: "reduce" });
    await page.clock.runFor(60000);
    assert.equal(await pair(), foreground, "Reduced motion keeps the current pair");
    await page.emulateMedia({ reducedMotion: "no-preference" });
    async function setHidden(hidden) {
      await page.evaluate(hidden => {
        Object.defineProperty(document, "hidden", { configurable: true, value: hidden });
        document.dispatchEvent(new Event("visibilitychange"));
      }, hidden);
    }
    await setHidden(true);
    await page.clock.runFor(60000);
    assert.equal(await pair(), foreground, "A hidden page keeps the current pair");
    await setHidden(false);
    await page.clock.runFor(30000);
    const resumed = await pair();
    assert.notEqual(resumed, foreground, "Returning to the foreground restarts rotation");

    await page.evaluate(() => dispatchEvent(new PageTransitionEvent("pagehide")));
    // The pinned original disposes its current pair on pagehide. A pending render can select one more pair.
    await page.clock.runFor(30000);
    const pageHidden = await pair();
    if (!original) assert.equal(pageHidden, resumed, "Page hide keeps the current pair");
    await page.clock.runFor(30000);
    assert.equal(await pair(), pageHidden, "Page hide stops the rotation cadence");
    await page.evaluate(() => dispatchEvent(new PageTransitionEvent("pageshow")));
    await page.clock.runFor(30000);
    const restored = await pair();
    assert.notEqual(restored, pageHidden, "Page show restarts rotation");

    await page.goto(base + "/ui#agents");
    await page.getByRole("heading", { name: "Agents", exact: true }).first().waitFor();
    await mascot.waitFor({ state: "hidden" });
    await page.clock.runFor(60000);
    assert.equal(await mascot.count(), 0, "Mascot stays absent on Agents");
    await page.goto(base + "/ui#now");
    const returned = await pair();
    assert.notEqual(returned, restored, "Returning to Now chooses a different pair");
    assert.deepEqual(errors, []);
    console.log(JSON.stringify({ width, height, colorScheme, visible, foreground, resumed, pageHidden, restored, returned }));
    return [visible, foreground, resumed, pageHidden, restored, returned];
  } finally {
    await context.close();
  }
}

run(process.argv.slice(2), async (browser, fixture, original) => {
  await fixture(true, async vm => {
    const variants = new Set();
    for (const [width, height, colorScheme] of [[1440, 900, "dark"], [390, 844, "light"]]) {
      for (const variant of await check(browser, vm, width, height, colorScheme, original)) variants.add(variant);
    }
    assert.deepEqual([...variants].sort(), Object.keys(captions), "Every shipped image and caption pair is visible");
  }, 1);
}).catch(error => { console.error(error); process.exitCode = 1; });
