const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

module.exports = async function designGuideSmoke({ browser, baseUrl, agentKey, captureDir }) {
  const page = await browser.newPage();
  const agent = (await (await page.request.get(`${baseUrl}/agents/${agentKey}`)).json()).agent;
  const id = agent.attachments.find(item => item.title === "Design guide").id;
  const { attachment } = await (await page.request.get(`${baseUrl}/attachments/${id}`)).json();
  const file = fs.readFileSync(path.resolve(__dirname, "../../docs/design-system/guide.html"));
  assert(file.length <= 5_000_000);
  assert(!attachment.content_truncated, "The guide must render in the attachment preview");
  assert.equal(attachment.content, file.toString());
  await require("./design_guide_attachment_badge_parity")({ browser, baseUrl, agentKey, attachmentId: id, captureDir });
  await require("./design_guide_navigation_smoke")({ browser, baseUrl, attachmentId: id, captureDir });
  await require("./design_guide_inquiry_menu_parity")({ browser, baseUrl, agentKey, attachmentId: id, captureDir });
  for (const [device, width, height] of [["desktop", 1920, 1080], ["tablet", 1180, 820], ["wide", 1680, 960], ["mobile", 390, 844]]) {
    await page.goto("about:blank");
    await page.setViewportSize({ width, height });
    if (device === "desktop") {
      await page.goto(`${baseUrl}/ui#agent/${agentKey}/summary/preview-current`);
      await page.locator(`.agent-detail-pane [data-preview-summary-attachment="${id}"]`).first().click();
    } else if (["tablet", "wide"].includes(device)) {
      await page.goto(`${baseUrl}/ui#attachment/${id}`);
    } else {
      await page.goto(`${baseUrl}/ui#agent/${agentKey}/attachment/${id}`);
    }
    const guide = page.frameLocator('iframe[title="Design guide preview"]:visible');
    await guide.getByRole("heading", { name: "Tycho Design System" }).waitFor();
    const composer = guide.locator('.guide-composer #composer');
    const draft = composer.getByRole('textbox', { name: 'Prompt', exact: true });
    const send = composer.getByRole('button', { name: 'Send prompt', exact: true });
    await guide.getByRole('button', { name: 'Reset', exact: true }).click();
    assert.equal(await draft.inputValue(), '');
    assert(await send.isEnabled(), 'Product permits empty draft submission for validation');
    await send.click();
    assert.match(await guide.locator('#guide-composer-feedback').innerText(), /Enter a prompt/);
    await guide.getByRole('button', { name: 'Use sample draft' }).click();
    assert.match(await draft.inputValue(), /release notes/);
    await composer.getByRole('button', { name: 'Upload file', exact: true }).click();
    assert(await composer.getByText('release-notes.txt', { exact: true }).isVisible());
    await composer.getByRole('button', { name: 'Remove attachment' }).click();
    assert(!await composer.locator('.pending-attachments').isVisible());
    await composer.getByRole('button', { name: 'Insert skill' }).click();
    assert.match(await draft.inputValue(), /\$review$/);
    await composer.locator('summary[aria-label="Inquiry actions"]').press('ArrowDown');
    await composer.getByRole('menuitem', { name: 'Restore inquiry' }).click();
    assert.match(await guide.locator('#guide-composer-feedback').innerText(), /Mock inquiry restored/);
    await composer.getByRole('button', { name: 'Expand editor', exact: true }).click();
    assert(await composer.getByRole('button', { name: 'Collapse editor', exact: true }).isVisible());
    await guide.locator('#guide-composer-state').selectOption('sending');
    assert(await send.isDisabled());
    await guide.locator('#guide-composer-state').selectOption('running');
    await composer.getByRole('button', { name: 'Queue', exact: true }).click();
    assert.equal(await draft.inputValue(), '');
    assert.equal(await guide.locator('#guide-composer-feedback').innerText(), 'Prompt queued locally.');
    await guide.getByRole('button', { name: 'Reset', exact: true }).click();
    await guide.getByRole('button', { name: 'Use sample draft' }).click();
    await composer.getByRole('button', { name: 'Upload file', exact: true }).click();
    await composer.scrollIntoViewIfNeeded();
    assert(await composer.evaluate(el => el.scrollWidth <= el.clientWidth));
    if (captureDir) await page.screenshot({ path: path.join(captureDir, device + '-conversation-form-top.png') });
    await send.evaluate(el => el.scrollIntoView({ block: 'center', inline: 'nearest' }));
    const sendBox = await send.boundingBox();
    const frameBox = await page.locator('iframe[title="Design guide preview"]:visible').boundingBox();
    assert(sendBox.y >= frameBox.y - 1 && sendBox.y + sendBox.height <= frameBox.y + frameBox.height + 1,
      'Send fits inside the visible attachment frame');
    assert(await send.evaluate(el => {
      const r = el.getBoundingClientRect();
      return r.top >= 0 && r.bottom <= innerHeight + 1 &&
        el.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
    }), 'Send is visible and reachable inside the preview');
    if (captureDir) await page.screenshot({ path: path.join(captureDir, device + '-conversation-form.png') });
    await send.click();
    assert.equal(await guide.locator('#guide-composer-feedback').innerText(), 'Prompt sent locally.');
    const layout = guide.locator("#guide-layout");
    for (const button of await guide.locator(".ui-detail-header :is(#back-button,#header-detail-close,#header-more-button,summary)").all()) {
      assert.equal(await button.evaluate(el => getComputedStyle(el).borderTopWidth), "0px");
    }
    const trigger = layout.locator("summary");
    async function checkLayoutPaint(active) {
      const matches = await trigger.evaluate((el, active) => {
        const sample = document.createElement("span");
        sample.style.backgroundColor = active ? "var(--panel-soft)" : "transparent";
        sample.style.color = active ? "var(--text)" : "var(--muted)";
        el.append(sample);
        const style = getComputedStyle(el);
        const icon = getComputedStyle(el.querySelector("svg"));
        const expected = getComputedStyle(sample);
        const valid = style.borderTopWidth === "0px" && style.backgroundColor === expected.backgroundColor &&
          icon.stroke === expected.color && icon.width === "17px";
        sample.remove();
        return valid;
      }, active);
      assert(matches, "Layout trigger paint must match the product state");
    }
    await page.mouse.move(0, 0);
    await checkLayoutPaint(false);
    await trigger.hover();
    await checkLayoutPaint(true);
    await page.mouse.move(0, 0);
    await trigger.focus();
    await page.keyboard.press("Shift+Tab");
    await page.keyboard.press("Tab");
    assert(await trigger.evaluate(el => el.matches(":focus-visible")));
    await checkLayoutPaint(true);
    for (const menu of [layout, guide.locator(".guide-create")]) {
      const summary = menu.locator("summary");
      await summary.press("ArrowDown");
      const items = menu.locator("button");
      await page.keyboard.press("End");
      assert(await items.last().evaluate(el => el === document.activeElement));
      if (menu === layout) await checkLayoutPaint(true);
      await page.keyboard.press("Home");
      assert(await items.first().evaluate(el => el === document.activeElement));
      await page.keyboard.press("Escape");
      assert(await summary.evaluate(el => el === document.activeElement && !el.parentElement.open));
    }
    await layout.locator("summary").click();
    await layout.getByRole("menuitemradio", { name: "Detail only" }).click();
    await layout.locator("summary").click();
    assert.equal(await layout.getByRole("menuitemradio", { checked: true }).innerText(), "Detail only");
    if (captureDir) await page.screenshot({ path: path.join(captureDir, device + "-layout.png") });
    await layout.getByRole("menuitemradio", { name: "Conversation and detail" }).click();
    const panels = guide.getByRole("group", { name: "Side Conversations" });
    await panels.getByRole("button", { name: "Focus" }).click();
    await panels.getByRole("button", { name: "PRs" }).click();
    assert.deepEqual(await panels.locator('[aria-pressed=true]').allTextContents().then(labels => labels.map(label => label.trim())), ["Focus", "PRs"]);
    const mobile = await panels.evaluate(el => el.ownerDocument.defaultView.innerWidth < 900);
    const wide = await panels.evaluate(el => el.ownerDocument.defaultView.innerWidth >= 1440);
    assert.equal(await guide.locator("#example-conversation").isVisible(), !mobile);
    assert.equal(await guide.locator("#example-focus").isVisible(), wide);
    assert(await guide.locator("#example-pull-requests").isVisible());
    assert(await guide.locator("#example-summary").isHidden());
    if (captureDir) {
      await guide.locator(".guide-panel-workspace").scrollIntoViewIfNeeded();
      await page.screenshot({ path: path.join(captureDir, device + "-panels.png") });
    }
    if (mobile) {
      await panels.getByRole("button", { name: "Conversation" }).click();
      assert(await guide.locator("#example-conversation").isVisible());
      assert(await guide.locator("#example-pull-requests").isHidden());
      for (const name of ["Focus", "PRs", "Conversation"]) {
        assert.equal(await panels.getByRole("button", { name }).getAttribute("aria-pressed"), "true");
      }
    }
    await panels.getByRole("button", { name: "PRs" }).click();
    assert(await guide.locator("#example-focus").isVisible());
    await panels.getByRole("button", { name: "Focus" }).click();
    assert(await guide.locator("#example-conversation").isVisible());
    assert(await guide.locator("#example-focus").isHidden());
    await panels.getByRole("button", { name: "Summary" }).click();
    assert(await guide.locator("#example-summary").isVisible());
    await guide.getByRole("button", { name: "Show attachments" }).click();
    assert(await guide.locator("#guide-files").isVisible());
    const branch = guide.locator(".delegation-tree-toggle");
    await branch.click();
    assert(await guide.locator("#guide-children").isHidden());
    await branch.click();
    const create = guide.locator(".guide-create");
    await create.locator("summary").click();
    await create.getByRole("menuitem", { name: "New project" }).click();
    assert.equal(await guide.locator("#guide-create-choice").innerText(), "New project");
    if (captureDir) {
      await guide.locator("#guide-tree").scrollIntoViewIfNeeded();
      await page.screenshot({ path: path.join(captureDir, device + "-agents.png") });
    }
    const measurements = await guide.locator("body").evaluate(body => {
      const rect = el => el.getBoundingClientRect();
      const controls = [...body.querySelectorAll('[data-ds-form="lifecycle"] .ui-grid .ui-input')];
      const group = body.querySelector('[data-ds-form="inquiry"] [role="group"]');
      const choices = group.querySelectorAll('label');
      return {
        configurationColumns: getComputedStyle(body.querySelector(".configuration-fields")).gridTemplateColumns.split(/\s+/).length,
        menu: [...body.querySelectorAll(".more-menu-item strong")].map(el => [el.clientWidth, el.scrollWidth]),
        controls: controls.map(el => [rect(el).x, rect(el).y, rect(el).height, rect(el.labels[0]).y]),
        choiceGap: rect(choices[1]).top - rect(choices[0]).bottom,
        errorGap: rect(body.querySelector("#preview-environments-error")).top - rect(group).bottom
      };
    });
    console.log(device, JSON.stringify(measurements));
    assert(measurements.menu.every(([available, text]) => available >= text), "Menu action label is clipped");
    // The sidebar changes the available form width independently of the
    // outer viewport. Verify the responsive grid and each physical row.
    const columnCount = Math.min(measurements.configurationColumns, measurements.controls.length);
    assert.equal(new Set(measurements.controls.map(([x]) => x)).size, columnCount);
    const rows = [];
    for (const control of measurements.controls) {
      const row = rows.find(items => Math.abs(items[0][1] - control[1]) <= 1);
      if (row) row.push(control);
      else rows.push([control]);
    }
    assert.equal(rows.length, Math.ceil(measurements.controls.length / columnCount));
    for (const [index, row] of rows.entries()) {
      assert.equal(row.length, Math.min(columnCount, measurements.controls.length - index * columnCount));
      for (const coordinate of [1, 2, 3]) {
        const values = row.map(control => control[coordinate]);
        assert(Math.max(...values) - Math.min(...values) <= 1, "Configuration rows are misaligned");
      }
    }
    assert(measurements.choiceGap <= 4 && measurements.errorGap <= 6);
    const inquiry = guide.locator("#guide-inquiry");
    assert.deepEqual(await inquiry.locator("select, textarea, input:not([type=checkbox])").evaluateAll(elements =>
      elements.map(el => [el.name, el.type])), [
      ["strategy", "select-one"], ["pause", "select-one"], ["tag", "text"],
      ["rollback", "textarea"], ["error_rate", "number"], ["batch_size", "number"]
    ]);
    const choices = inquiry.getByRole("checkbox");
    assert.equal(await choices.count(), 2);
    await choices.first().check();
    await choices.last().check();
    assert(await choices.first().isChecked() && await choices.last().isChecked());
    assert(await inquiry.locator("#preview-environments-error").isHidden());
    assert(await inquiry.getByRole("button").isEnabled());
    await choices.first().uncheck();
    await choices.last().uncheck();
    assert.equal(await inquiry.getByRole("group").getAttribute("aria-invalid"), "true");
    assert(await inquiry.getByRole("button").isDisabled());
    if (captureDir) {
      for (const [name, selector] of [["menu", ".more-menu"], ["configuration", '[data-ds-form="lifecycle"]'], ["choices", '[data-ds-form="inquiry"] [role="group"]']]) {
        const target = guide.locator(selector);
        await target.scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(captureDir, device + "-" + name + ".png") });
      }
    }
    const themes = await page.evaluate(() => [
      { id: "dracula", canvas: "#282a36" }, { id: "nord", canvas: "#e5e9f0" },
      ...TychoAppearance.getThemeState().examples.map(t => ({ id: t.id, canvas: t.colors.canvas, photo: t.photo }))
    ]);
    assert.equal(await guide.locator("#appearance option").count(), themes.length);
    for (const { id: theme, canvas, photo } of themes) {
      await guide.getByLabel("Appearance").selectOption(theme);
      const observed = await guide.locator("body").evaluate(el => {
        const backdrop = getComputedStyle(el, "::before");
        return { canvas: getComputedStyle(el).backgroundColor, image: backdrop.backgroundImage,
          position: backdrop.backgroundPosition, opacity: backdrop.opacity, vignette: getComputedStyle(el, "::after").opacity };
      });
      const rgb = canvas.slice(1).match(/../g).map(pair => parseInt(pair, 16)).join(", ");
      assert.equal(observed.canvas, `rgb(${rgb})`);
      if (photo) {
        const bytes = await (await page.request.get(new URL(photo, baseUrl).href)).body();
        assert(observed.image === `url("data:image/webp;base64,${bytes.toString("base64")}")`, "Photo must match the active product artwork");
        assert.equal(observed.position, "50% 50%");
        assert.equal(observed.opacity, "0.2");
        assert.equal(observed.vignette, "0.5");
      } else assert.equal(observed.image, "none");
      assert(await create.locator("summary").evaluate(el => {
        const sample = document.createElement("span");
        sample.style.color = document.documentElement.dataset.appearance === "light" ?
          "var(--nord3)" : "color-mix(in srgb,var(--accent) 68%,var(--border))";
        el.append(sample);
        const style = getComputedStyle(el);
        const valid = style.borderTopWidth === "1px" && style.borderTopStyle === "solid" &&
          style.borderTopColor === getComputedStyle(sample).color;
        sample.remove();
        return valid;
      }), "Create trigger must retain the product border");
      const title = guide.locator(".ui-detail-header__title .agent-name-label");
      assert(await title.evaluate(el => getComputedStyle(el).textOverflow === "ellipsis" && getComputedStyle(el).whiteSpace === "nowrap"));
      const icons = await guide.locator("[aria-labelledby=preview-status] .agent-status-icon").evaluateAll(nodes => nodes.map(el => el.outerHTML));
      assert.equal(icons.length, 14);
      const expectedIcons = await page.evaluate(() => [
        ["unread", "Unread"], ["running", "Running"], ["awaiting-input", "Answer required"], ["paused", "Paused"],
        ["stopped", "Stopped"], ["idle", "Idle"], ["no_action_needed", "No action needed"], ["completed", "Completed"],
        ["succeeded", "Succeeded"], ["partial", "Partial"], ["blocked", "Blocked"], ["cancelled", "Cancelled"],
        ["failed", "Failed"], ["error", "Error"]
      ].map(([status, label]) => agentStatusIcon(status, label)));
      assert.deepEqual(icons, expectedIcons);
      assert.equal(await guide.locator(".ui-status").count(), 6);
      assert.equal(await guide.locator(".ui-alert").count(), 5);
      assert(await guide.locator("html").evaluate(el => el.scrollWidth <= el.clientWidth));
      assert(await guide.locator(".tycho-loading-logo").evaluate(el => el.complete && el.naturalWidth > 0));
      if (captureDir) await page.screenshot({ path: path.join(captureDir, `design-guide-${device}-${theme}.png`) });
      console.log(`Design guide attachment: ${device}, ${theme}, ${canvas}`);
    }
  }
  await page.close();
  await require("./design_guide_parity")({ browser, baseUrl, agentKey, captureDir });
};
