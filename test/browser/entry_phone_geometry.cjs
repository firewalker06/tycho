"use strict";

function phoneOffset() {
  return Math.max(Math.abs(window.scrollX), Math.abs(visualViewport.pageLeft));
}

async function swipeHorizontally(page, input, start, end) {
  const y = 323;
  let maxOffset = 0;
  await input.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x: start, y }] });
  try {
    for (let step = 1; step <= 10; step++) {
      const x = start + (end - start) * step / 10;
      await input.send("Input.dispatchTouchEvent", { type: "touchMove", touchPoints: [{ x, y }] });
      maxOffset = Math.max(maxOffset, await page.evaluate(phoneOffset));
    }
  } finally {
    await input.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
  }
  return Math.max(maxOffset, await page.evaluate(async () => {
    let offset = 0;
    for (let frame = 0; frame < 8; frame++) {
      await new Promise(requestAnimationFrame);
      offset = Math.max(offset, Math.abs(window.scrollX), Math.abs(visualViewport.pageLeft));
    }
    return offset;
  }));
}

async function readAction(control) {
  await control.scrollIntoViewIfNeeded();
  await control.focus();
  return control.evaluate(element => {
    const { left, right, top, bottom } = element.getBoundingClientRect();
    const viewport = visualViewport;
    const hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2);
    return {
      left, right, focused: document.activeElement === element, hit: element.contains(hit),
      fitsHorizontally: left >= viewport.offsetLeft && right <= viewport.offsetLeft + viewport.width,
      enabled: !element.matches(":disabled"),
    };
  });
}

async function readPhoneOnboarding(page, card, workspace, actions) {
  const pageWidth = await card.evaluate(cardElement => {
    const root = document.documentElement;
    const outside = [...cardElement.querySelectorAll("*")].filter(element => {
      if (!element.checkVisibility()) return false;
      const { left, right, width } = element.getBoundingClientRect();
      return width > 0 && (left < 0 || right > root.clientWidth);
    }).map(element => {
      const { left, right } = element.getBoundingClientRect();
      return { tag: element.localName, id: element.id, left, right, focusable: element.tabIndex >= 0 };
    });
    return { clientWidth: root.clientWidth, scrollWidth: root.scrollWidth, bodyScrollWidth: document.body.scrollWidth,
      rootOverflowX: getComputedStyle(root).overflowX, visualWidth: visualViewport.width,
      visualScale: visualViewport.scale, outside };
  });
  const path = await workspace.evaluate(element => {
    const text = new Range();
    text.selectNodeContents(element);
    const { left, right } = text.getBoundingClientRect();
    const { overflowWrap, overflowX } = getComputedStyle(element);
    return { left, right, overflowWrap, overflowX };
  });
  // A short stroke in the middle of the card exercises content panning
  // without completing Chrome's touchscreen history gesture.
  const center = page.viewportSize().width / 2;
  const left = center - 42;
  const right = center + 42;
  const input = await page.context().newCDPSession(page);
  let swipeLeft, swipeRight;
  try {
    swipeLeft = await swipeHorizontally(page, input, right, left);
    await page.evaluate(() => window.scrollTo(0, 0));
    swipeRight = await swipeHorizontally(page, input, left, right);
  } finally {
    await input.detach();
  }
  await page.evaluate(() => window.scrollTo(250, 0));
  const scrollTo = await page.evaluate(phoneOffset);
  await page.evaluate(() => window.scrollTo(0, 0));

  const controls = {};
  for (const [name, control] of Object.entries(actions)) controls[name] = await readAction(control);
  return { document: pageWidth, path, offsets: { swipeLeft, swipeRight, scrollTo }, controls };
}

module.exports = { readPhoneOnboarding };
