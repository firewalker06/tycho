"use strict";

const assert = require("node:assert/strict");
const { run, browserContext } = require("./original_access.cjs");

const agyDefault = "gemini-3.8-flash-medium";
const agyOverride = "gemini-3.8-flash-high";
const baseline = process.env.SCHEDULE_MODEL_BASELINE === "1";

async function exercise(browser, { base, token }, original) {
  const context = await browserContext(browser, base, 1440, 1000);
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const open = hash => page.goto(base + "/ui" + hash);
  const form = page.locator("#schedule-form");
  const field = name => form.locator('[name="' + name + '"]');
  const model = field("model");
  const button = name => page.getByRole("button", { name, exact: true });
  const catalog = base + "/harnesses/agy/catalog";
  const discovered = () => model.locator('option[value="' + agyDefault + '"]')
    .filter({ hasText: "(" + agyDefault + ")" }).waitFor({ state: "attached" });
  const selectAgy = () => field("agent").selectOption("agy");
  const observedDefault = baseline ? "" : agyDefault;

  async function newSchedule(key) {
    await open("#schedule/new");
    await field("key").fill(key);
    await field("message").fill("Disposable schedule model fixture.");
  }

  async function savedModel(key) {
    const read = await fetch(base + "/schedules/" + key, { headers: { Authorization: "Bearer " + token } });
    assert.equal(read.status, 200);
    return (await read.json()).schedule.model ?? "";
  }

  async function save(key, expected, edit = false) {
    const path = base + "/schedules" + (edit ? "/" + key : "");
    const reply = page.waitForResponse(response => response.url() === path &&
      response.request().method() === (edit ? "PATCH" : "POST"));
    await button(edit ? "Save schedule" : "Create schedule").click();
    const response = await reply;
    assert.equal(response.status(), edit ? 200 : 201);
    const posted = response.request().postDataJSON().model;
    const persisted = await savedModel(key);
    assert.deepEqual({ posted, persisted }, { posted: expected, persisted: expected }, key);
    await page.waitForURL(url => url.hash === "#schedules");
    console.log(JSON.stringify({ case: key, status: response.status(), posted, persisted }));
  }

  async function holdCatalog(status) {
    const gate = Promise.withResolvers();
    await page.route(catalog, async route => {
      await gate.promise;
      if (status === 503) await route.fulfill({ status, json: { error: "Disposable catalog failure" } });
      else await route.continue();
    }, { times: 1 });
    return {
      requested: page.waitForRequest(catalog),
      async release() {
        const response = page.waitForResponse(catalog);
        gate.resolve();
        assert.equal((await response).status(), status);
      },
    };
  }

  try {
    await open("#schedules");
    await page.getByLabel("Remote token", { exact: true }).fill(token);
    await button("Save").click();
    await page.getByLabel("Remote token", { exact: true }).waitFor({ state: "hidden" });
    if (original) {
      const setup = page.waitForResponse(response => response.url() === base + "/setup" && response.ok());
      await open("#settings");
      await setup;
    }

    await newSchedule("codex-untouched");
    assert.equal(await model.inputValue(), "");
    await save("codex-untouched", "");

    await newSchedule("agy-held");
    const held = original ? null : await holdCatalog(200);
    await selectAgy();
    await held?.requested;
    assert.equal(await model.inputValue(), observedDefault);
    await save("agy-held", observedDefault);
    await held?.release();

    await newSchedule("agy-discovered");
    await selectAgy();
    if (!original) await discovered();
    assert.equal(await model.inputValue(), agyDefault);
    await save("agy-discovered", agyDefault);

    if (!original) {
      await newSchedule("agy-failed");
      const failure = await holdCatalog(503);
      await selectAgy();
      await failure.requested;
      await failure.release();
      assert.equal(await model.inputValue(), observedDefault);
      await save("agy-failed", observedDefault);
    }

    await newSchedule("agy-explicit-project-default");
    const late = original ? null : await holdCatalog(200);
    await selectAgy();
    await late?.requested;
    await model.selectOption({ label: "Project default" });
    await late?.release();
    if (!original) await discovered();
    await save("agy-explicit-project-default", baseline ? agyDefault : "");

    const reopenDefault = original ? null : await holdCatalog(200);
    await open("#schedule/agy-explicit-project-default/edit");
    await reopenDefault?.requested;
    assert.equal(await model.inputValue(), agyDefault);
    await reopenDefault?.release();
    if (!original) await discovered();
    assert.equal(await model.inputValue(), agyDefault);
    assert.equal(await savedModel("agy-explicit-project-default"), baseline ? agyDefault : "");

    await open("#schedule/agy-discovered/edit");
    assert.equal(await model.inputValue(), agyDefault);
    await field("agent").selectOption("codex");
    assert.equal(await model.inputValue(), agyDefault);
    await selectAgy();
    await model.selectOption(agyOverride);
    await save("agy-discovered", agyOverride, true);
    const reopenOverride = original ? null : await holdCatalog(200);
    await open("#schedule/agy-discovered/edit");
    await reopenOverride?.requested;
    assert.equal(await model.inputValue(), agyOverride);
    await reopenOverride?.release();
    if (!original) await discovered();
    assert.equal(await model.inputValue(), agyOverride);
    console.log(JSON.stringify({ case: "reopen-edited-model", model: await model.inputValue() }));
    assert.deepEqual(errors, []);
  } finally {
    await context.close();
  }
}

run(process.argv.slice(2), (browser, fixture, original) => fixture(true, host => exercise(browser, host, original)))
  .catch(error => {
    console.error(error);
    process.exitCode = 1;
  });
