const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

module.exports = async ({ browser, baseUrl, captureDir }) => {
  const results = [];
  const baseline = process.env.TYCHO_FOCUS_LAYOUT_OBSERVE_ONLY === '1';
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
      const measure = async (stateName, focusState) => {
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
          const toggleStyle = getComputedStyle(toggle);
          const badge = toggle.querySelector('.agent-focus-caret');
          const badgeBox = rect(badge);
          const badgeStyle = getComputedStyle(badge);
          const symbol = toggle.querySelector('span:first-child > svg');
          const symbolBox = rect(symbol);
          const focusMark = getComputedStyle(toggle, '::after');
          const glyph = path && rect(path);
          const panel = section.closest('.agent-focus-panel');
          const reference = rect(panel.querySelector('[data-focus-edit-item="1:0"] strong'));
          const empty = panel.querySelector('.agent-focus-empty');
          const range = document.createRange();
          range.selectNodeContents(empty);
          const emptyText = range.getBoundingClientRect();
          const emptySection = empty.closest('.agent-focus-section');
          const emptyRail = getComputedStyle(emptySection, '::before');
          const canvas = document.createElement('canvas').getContext('2d');
          const luminance = color => {
            canvas.clearRect(0, 0, 1, 1);
            canvas.fillStyle = color;
            canvas.fillRect(0, 0, 1, 1);
            const channels = [...canvas.getImageData(0, 0, 1, 1).data].slice(0, 3).map(v => {
              const c = v / 255;
              return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
            });
            return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722;
          };
          const ink = luminance(pathStyle.stroke);
          const surface = luminance(badgeStyle.backgroundColor === 'rgba(0, 0, 0, 0)' ? toggleStyle.backgroundColor : badgeStyle.backgroundColor);
          const fill = luminance(toggleStyle.backgroundColor);
          const focusFillContrast = (Math.max(fill, surface) + 0.05) / (Math.min(fill, surface) + 0.05);
          const symbolInk = luminance(getComputedStyle(symbol).stroke);
          const symbolContrast = (Math.max(fill, symbolInk) + 0.05) / (Math.min(fill, symbolInk) + 0.05);
          const hitPoints = glyph && [[glyph.left, glyph.top], [glyph.right, glyph.top], [glyph.left, glyph.bottom], [glyph.right, glyph.bottom], [glyph.x + glyph.width / 2, glyph.y + glyph.height / 2]];

          return { titleX: title?.x, subtitleX: subtitle?.x, attachmentX: card && rect(card).x,
            railX: box.x + parseFloat(rail.left) + parseFloat(rail.width), railBottom: box.bottom - parseFloat(rail.bottom),
            lastMarkerCenter: marker.y + marker.height / 2, railDisplay: rail.display,
            emptyTextX: emptyText.x, populatedTextX: reference.x,
            emptyRailClearance: emptyText.x - (rect(emptySection).x + parseFloat(emptyRail.left) + parseFloat(emptyRail.width)),
            glyphWidth: glyph?.width, glyphHeight: glyph?.height,
            glyphEdgeClearance: glyph && Math.min(glyph.left - toggleBox.left, toggleBox.right - glyph.right, glyph.top - toggleBox.top, toggleBox.bottom - glyph.bottom),
            paintedStrokeWidth: parseFloat(pathStyle.strokeWidth) * caretBox.width / 24,
            caretContrast: (Math.max(ink, surface) + 0.05) / (Math.min(ink, surface) + 0.05),
            caretHitCount: hitPoints.filter(([x, y]) => toggle.contains(document.elementFromPoint(x, y))).length,
            focusFillContrast, symbolContrast,
            focusVisible: toggle.matches(':focus-visible'),
            mainBorder: parseFloat(toggleStyle.borderTopWidth), mainRadius: toggleStyle.borderRadius,
            outlineStyle: toggleStyle.outlineStyle, shadow: toggleStyle.boxShadow,
            symbolCenterError: Math.abs(symbolBox.x + symbolBox.width / 2 - (toggleBox.x + toggleBox.width / 2)),
            badgeWidth: badgeBox.width, badgeHeight: badgeBox.height,
            badgeBorder: parseFloat(badgeStyle.borderTopWidth), badgeRadius: badgeStyle.borderRadius,
            badgeCenterX: badgeBox.x + badgeBox.width / 2 - toggleBox.x,
            badgeCenterY: badgeBox.y + badgeBox.height / 2 - toggleBox.y,
            badgeRight: badgeBox.right - toggleBox.right, badgeBottom: badgeBox.bottom - toggleBox.bottom,
            focusMarkWidth: parseFloat(focusMark.width) || 0, focusMarkHeight: parseFloat(focusMark.height) || 0,
            focusMarkContent: focusMark.content, focusMarkLeft: parseFloat(focusMark.left) || 0,
            nestedControls: toggle.querySelectorAll('button, a, input, [tabindex]').length,
            caretPath: path?.getAttribute('d') || '',
            caretVisible: Boolean(path && caretBox.width > 0 && caretBox.height > 0 && caretStyle.visibility === 'visible' && caretStyle.display !== 'none' && Number(caretStyle.opacity) > 0 && pathStyle.stroke !== 'none' && Number(pathStyle.strokeWidth.replace('px', '')) > 0),
            caretInsideIcon: Boolean(caretBox && caretBox.left >= toggleBox.left && caretBox.right <= toggleBox.right && caretBox.top >= toggleBox.top && caretBox.bottom <= toggleBox.bottom),
            expanded: toggle?.getAttribute('aria-expanded'), icon: toggle?.dataset.focusIcon,
            toggleWidth: toggle && rect(toggle).width, toggleHeight: toggle && rect(toggle).height,
            overflow: document.documentElement.scrollWidth - innerWidth };
        });
        results.push({ width, theme, state: stateName, focusState, ...facts });
        if (captureDir) {
          const stem = `${baseline ? 'before' : 'after'}-${width}-${theme}-${stateName}-${focusState}`;
          await page.screenshot({ path: path.join(captureDir, `${stem}.png`) });
          const box = await group.locator('.agent-focus-section-toggle').boundingBox();
          await page.screenshot({ path: path.join(captureDir, `${stem}-icon.png`), clip: { x: box.x - 10, y: box.y - 6, width: box.width + 20, height: box.height + 16 } });
        }
        if (!baseline) {
          assert.equal(facts.overflow, 0);
          assert.equal(facts.icon, 'note');
          assert.equal(facts.focusVisible, focusState === 'focused');
          assert(stateName === 'collapsed' ? facts.glyphWidth >= 4 && facts.glyphHeight >= 8 : facts.glyphWidth >= 8 && facts.glyphHeight >= 4, 'caret glyph is large enough to read');
          assert.equal(facts.mainBorder, 2, 'one main icon border');
          assert.equal(facts.mainRadius, '50%');
          assert.equal(facts.outlineStyle, 'none', 'no second focus ring');
          assert.equal(facts.shadow, 'none', 'no shadow ring');
          assert(facts.symbolCenterError <= 0.5, 'group symbol stays centered');
          assert.equal(facts.badgeWidth, 18);
          assert.equal(facts.badgeHeight, 18);
          assert.equal(facts.badgeBorder, 1, 'thin badge border');
          assert.equal(facts.badgeRadius, '50%');
          assert(facts.badgeCenterX > 30 && facts.badgeCenterY > 30, 'badge occupies bottom-right quadrant');
          assert(facts.badgeRight > 0 && facts.badgeRight <= 4 && facts.badgeBottom > 0 && facts.badgeBottom <= 4, 'badge straddles bottom-right edge');
          assert.equal(facts.nestedControls, 0, 'one accessible button');
          assert.equal(facts.focusMarkContent, 'none', 'no left-side focus mark');
          assert(facts.symbolContrast >= 4.5, 'group symbol has clear contrast in both focus states');
          if (focusState === 'focused') assert(facts.focusFillContrast >= 4.5, 'keyboard focus uses a clear fill change');
          else assert(Math.abs(facts.focusFillContrast - 1) < 0.01, 'unfocused circle keeps its normal fill');
          assert(facts.paintedStrokeWidth >= 1.5, 'caret has a clear painted stroke');
          assert(facts.caretContrast >= 4.5, 'caret has strong contrast');
          assert.equal(facts.caretHitCount, 5, 'caret is not clipped or covered');
          assert(Math.abs(facts.emptyTextX - facts.populatedTextX) <= 1, 'No items aligns with populated text');
          assert(facts.emptyRailClearance >= 12, 'No items clears the rail');
          assert(facts.caretVisible, `${width}/${theme}/${stateName}: visible caret path required`);
          assert(facts.glyphEdgeClearance >= 0, 'drawn caret stays in the button hit area');
          assert.equal(facts.caretPath, stateName === 'expanded' ? 'm6 9 6 6 6-6' : 'm9 6 6 6-6 6');
          assert(facts.toggleWidth >= 44 && facts.toggleHeight >= 44);
          if (stateName === 'expanded') {
            assert(Math.abs(facts.attachmentX - facts.titleX) <= 1, JSON.stringify(facts));
            assert(Math.abs(facts.attachmentX - facts.subtitleX) <= 1);
            assert(facts.attachmentX - facts.railX >= 12);
            assert(Math.abs(facts.railBottom - facts.lastMarkerCenter) <= 1);
          } else assert.equal(facts.railDisplay, 'none');
        }

      };
      if (captureDir) fs.mkdirSync(captureDir, { recursive: true });
      const toggle = group.locator('.agent-focus-section-toggle');
      const measureFocusStates = async disclosure => {
        await toggle.focus();
        await page.keyboard.press('Tab');
        await page.keyboard.press('Shift+Tab');
        await measure(disclosure, 'focused');
        await toggle.evaluate(e => e.blur());
        await measure(disclosure, 'unfocused');
      };
      await measureFocusStates('expanded');
      assert.equal(await toggle.getAttribute('aria-label'), 'Collapse group: Tycho design system');
      await toggle.focus();
      await toggle.press('Enter');
      assert.equal(await toggle.getAttribute('aria-expanded'), 'false');
      assert(await toggle.evaluate(e => e === document.activeElement));
      await measureFocusStates('collapsed');
      {
        const toggle = group.locator('.agent-focus-section-toggle');
        await toggle.press('Space');
        assert.equal(await toggle.getAttribute('aria-expanded'), 'true');
        await toggle.locator('.agent-focus-caret').tap();
        assert.equal(await toggle.getAttribute('aria-expanded'), 'false', 'badge touch toggles the same button');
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
