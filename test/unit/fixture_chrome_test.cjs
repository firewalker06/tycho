"use strict";

const assert = require("node:assert/strict");
const { mkdtempSync, rmSync, statSync } = require("node:fs");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { test } = require("node:test");
const { fixtureChromeEnvironment } = require("../support/fixture_chrome.cjs");

test("Chrome fixture launch uses a private home and temp paths", () => {
  const root = mkdtempSync(join(tmpdir(), "tnext-chrome-env-"));
  try {
    const path = "/usr/bin:/bin";
    const env = fixtureChromeEnvironment(root, path);
    const expected = { HOME: root, TMPDIR: root, PATH: path };
    if (process.platform === "darwin") {
      const crashpad = join(root, "crashpad");
      expected.MAC_CHROMIUM_TMPDIR = root;
      expected.BREAKPAD_DUMP_LOCATION = crashpad;
      expected.CFFIXED_USER_HOME = root;
      assert.equal(statSync(crashpad).mode & 0o777, 0o700);
      assert.deepEqual(fixtureChromeEnvironment(root, path), expected);
    }
    assert.deepEqual(env, expected);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
