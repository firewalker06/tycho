'use strict'

const assert = require('node:assert/strict')
const {pathToFileURL} = require('node:url')
const {chromium} = require(process.env.ENTRY_PLAYWRIGHT || 'playwright')
const url = pathToFileURL(__dirname + '/index.html').href

async function check(browser, width, height, variant) {
  const page = await browser.newPage({viewport: {width, height}, hasTouch: width < 1000})
  page.setDefaultTimeout(8000)
  const click = async selector => {
    const control = page.locator(selector + ':visible').first()
    if (width < 1000) await control.tap()
    else await control.click()
  }
  const action = name => click('[data-action="' + name + '"]')
  await page.goto(url)
  await page.keyboard.press(String(variant))
  await page.waitForSelector('#results strong')
  await page.reload()
  await page.waitForSelector('#results strong')
  assert.equal(await page.locator('#results strong').count(), 7)
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width)
  await page.screenshot({path: 'build/agents-' + variant + '-' + width + '.png'})
  if (variant === 2) {
    const studio = page.locator('[data-project=Studio]')
    await click('[data-project=Studio] summary')
    assert.equal(await studio.evaluate(el => el.open), false)
    assert.equal(await studio.locator('summary').evaluate(el => el === document.activeElement), true)
    await page.keyboard.press('Enter')
    assert.equal(await studio.evaluate(el => el.open), true)
    await page.keyboard.press('Space')
    assert.equal(await studio.evaluate(el => el.open), false)
    await page.fill('#query', 'Search audit')
    assert.equal(await studio.locator('article:visible').count(), 1)
    await action('select')
    await action('all')
    assert.equal(await page.textContent('footer b'), '1 selected')
    await action('clear')
    await page.fill('#query', '')
    assert.equal(await studio.evaluate(el => el.open), false)
    await action('select')
    await action('all')
    assert.equal(await page.textContent('footer b'), '5 selected')
    await action('clear')
    await click('[data-project=Studio] summary')
  }
  await page.selectOption('#order', {label: 'Name'})
  await page.fill('#query', 'Search audit')
  assert.equal(await page.locator('#results strong').count(), 1)
  await page.fill('#query', '')
  if (variant === 1) await click('[data-value=projects]')
  if (variant === 2) await action('empty')
  if (variant === 3 && width < 741) await action('navigate')
  await click('[aria-label="Actions for Project 01"]')
  await action('create')
  await page.fill('dialog input', 'New check')
  await page.keyboard.press('Enter')
  await page.waitForSelector('text=New check')
  if (variant === 3) await click('#navigation [data-action=scope]')
  assert.equal(await page.locator('#results strong').count(), 8)
  await action('select')
  await action('all')
  assert.equal(await page.textContent('footer b'), '8 selected')
  await action('clear')
  await action('select')
  await click('[data-action=select][aria-pressed=false]')
  await action('archive')
  for (const key of ['ArrowRight', 'ArrowLeft', '1', '2', '3', 'r']) {
    await page.keyboard.press(key)
    assert.equal(await page.locator('dialog[open]').count(), 1)
    assert.equal(await page.textContent('footer b'), '2 selected')
  }
  await action('cancel')
  await action('archive')
  await action('confirm')
  await page.selectOption('#filter', {label: 'Archived'})
  assert.equal(await page.locator('#results strong').count(), 2)
  await page.reload()
  await page.waitForSelector('#results strong')
  assert.equal(await page.locator('#results strong').count(), 7)
  await page.close()
}

async function run() {
  const browser = await chromium.launch({executablePath: process.env.TASK_CHROME})
  try {
    const guide = await browser.newPage()
    await guide.goto(pathToFileURL('docs/design-system/guide.html').href)
    await guide.locator('button').first().hover()
    const checks = []
    for (const [width, height] of [[390, 844], [768, 1024], [1280, 900]]) {
      for (const variant of [1, 2, 3]) {
        checks.push(check(browser, width, height, variant).then(() => console.log(width, variant, 'passed')))
      }
    }
    await Promise.all(checks)
  } finally {
    await browser.close()
  }
}
run().catch(error => { console.error(error); process.exitCode = 1 })
