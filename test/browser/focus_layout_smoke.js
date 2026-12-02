const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

module.exports = async ({ browser, baseUrl, captureDir }) => {
  const results = [];
  const baseline = process.env.TYCHO_FOCUS_LAYOUT_BASELINE === '1';
  for (const width of [390, 1440]) for (const theme of ['light', 'dark']) {
    const context = await browser.newContext({ viewport: { width, height: 1000 }, hasTouch: true, deviceScaleFactor: 1 });
    try {
      await context.route('https://example.test/**', route => route.fulfill({ contentType: 'text/html', body: '<h1>Attachment opened</h1>' }));
      const created = await context.request.post(`${baseUrl}/agents`, { data: { project_key: 'web', name: 'Focus layout fixture', prompt: 'Fixture only', agent: 'codex' } });
      assert(created.ok());
      const key = (await created.json()).agent.key;
      const sections = [
        { title: 'Tycho design system', icon: 'note', items: [{ title: 'Await review on Conversation composer', subtitle: 'PR 416 approved. Card 947 is In Review.', attachments: [{ type: 'link', title: 'Card 947', url: 'https://example.test/card/947' }, { type: 'link', title: 'PR 416', url: 'https://example.test/pr/416' }] }] },
        { title: 'Queue', icon: 'todo_working', items: [{ title: 'Queued work' }] },
        { title: 'Ready', icon: 'todo_pending', items: [] },
        { title: 'Blocked', icon: 'blocked', items: [] },
        { title: 'Done', icon: 'todo_done', completed: true, items: [] },
      ];
      assert((await context.request.put(`${baseUrl}/agents/${key}/focus`, { data: { revision: 0, sections } })).ok());
      const page = await context.newPage();
      await page.goto(`${baseUrl}/ui#agent/${key}`, { waitUntil: 'networkidle' });
      await page.evaluate(theme => window.TychoAppearance.setPreference(theme), theme);
      if (!await page.locator('[data-agent-focus]').isVisible()) await page.locator('[data-side-conversation="focus"]').click();
      const group = page.locator('.agent-focus-section').first();
      const measure = async stateName => {
        const facts = await group.evaluate(section => {
          const rect = e => e.getBoundingClientRect();
          const box = rect(section), rail = getComputedStyle(section, '::before');
          const text = section.querySelector('.agent-focus-item-text');
          const title = text && rect(text.querySelector('strong'));
          const subtitle = text && rect(text.querySelector('span'));
          const card = section.querySelector('.agent-focus-attachments > li');
          const marker = rect(section.querySelector('[data-focus-add-item]'));
          const toggle = section.querySelector('.agent-focus-section-toggle');
          const caret = toggle.querySelector('.agent-focus-caret svg');
          const path = caret?.querySelector('path');
          const caretBox = caret && rect(caret);
          const caretStyle = caret && getComputedStyle(caret);
          const pathStyle = path && getComputedStyle(path);
          const toggleBox = rect(toggle);
          return { titleX: title?.x, subtitleX: subtitle?.x, attachmentX: card && rect(card).x,
            railX: box.x + parseFloat(rail.left) + parseFloat(rail.width), railBottom: box.bottom - parseFloat(rail.bottom),
            lastMarkerCenter: marker.y + marker.height / 2, railDisplay: rail.display,
            caretPath: path?.getAttribute('d') || '',
            caretVisible: Boolean(path && caretBox.width > 0 && caretBox.height > 0 && caretStyle.visibility === 'visible' && caretStyle.display !== 'none' && Number(caretStyle.opacity) > 0 && pathStyle.stroke !== 'none' && Number(pathStyle.strokeWidth.replace('px', '')) > 0),
            caretInsideIcon: Boolean(caretBox && caretBox.left >= toggleBox.left && caretBox.right <= toggleBox.right && caretBox.top >= toggleBox.top && caretBox.bottom <= toggleBox.bottom),
            expanded: toggle?.getAttribute('aria-expanded'), icon: toggle?.dataset.focusIcon,
            toggleWidth: toggle && rect(toggle).width, toggleHeight: toggle && rect(toggle).height,
            overflow: document.documentElement.scrollWidth - innerWidth };
        });
        results.push({ width, theme, state: stateName, ...facts });
        if (!baseline) {
          assert.equal(facts.overflow, 0);
          assert.equal(facts.icon, 'note');
          assert(facts.caretVisible, `${width}/${theme}/${stateName}: visible caret path required`);
          assert(facts.caretInsideIcon, 'caret stays inside the group icon control');
          assert.equal(facts.caretPath, stateName === 'expanded' ? 'm6 9 6 6 6-6' : 'm9 6 6 6-6 6');
          assert(facts.toggleWidth >= 44 && facts.toggleHeight >= 44);
          if (stateName === 'expanded') {
            assert(Math.abs(facts.attachmentX - facts.titleX) <= 1, JSON.stringify(facts));
            assert(Math.abs(facts.attachmentX - facts.subtitleX) <= 1);
            assert(facts.attachmentX - facts.railX >= 12);
            assert(Math.abs(facts.railBottom - facts.lastMarkerCenter) <= 1);
          } else assert.equal(facts.railDisplay, 'none');
        }
        if (captureDir) await page.screenshot({ path: path.join(captureDir, `${baseline ? 'before' : 'after'}-${width}-${theme}-${stateName}.png`) });
      };
      if (captureDir) fs.mkdirSync(captureDir, { recursive: true });
      await measure('expanded');
      if (baseline) {
        await group.locator('summary').click();
        await group.locator('[data-focus-section]').click();
      } else {
        const toggle = group.locator('.agent-focus-section-toggle');
        assert.equal(await toggle.getAttribute('aria-label'), 'Collapse group: Tycho design system');
        await toggle.focus();
        await toggle.press('Enter');
        assert.equal(await toggle.getAttribute('aria-expanded'), 'false');
        assert(await toggle.evaluate(e => e === document.activeElement));
      }
      await measure('collapsed');
      if (!baseline) {
        const toggle = group.locator('.agent-focus-section-toggle');
        await toggle.press('Space');
        assert.equal(await toggle.getAttribute('aria-expanded'), 'true');
        await toggle.tap();
        assert.equal(await toggle.getAttribute('aria-expanded'), 'false');
        await page.evaluate(() => refresh({ force: true }));
        assert.equal(await toggle.getAttribute('aria-expanded'), 'false');
        await toggle.tap();
        const target = await toggle.getAttribute('aria-controls');
        assert.equal(await page.locator(`[id="${target}"]`).getAttribute('hidden'), null);
        const popupPromise = page.waitForEvent('popup');
        await group.locator('.agent-focus-attachments a').first().tap();
        const popup = await popupPromise;
        await popup.waitForLoadState();
        assert.match(popup.url(), /example.test\/card\/947/);
        await popup.close();
        for (const icon of ['note', 'todo_working', 'todo_pending', 'blocked', 'todo_done']) {
          assert.equal(await page.locator(`.agent-focus-icon[data-focus-icon="${icon}"] > span:first-child > svg`).count(), 1);
        }
      }
    } finally { await context.close(); }
  }
  if (captureDir) fs.writeFileSync(path.join(captureDir, baseline ? 'before.json' : 'after.json'), JSON.stringify({ browser: browser.version(), results }, null, 2));
};
