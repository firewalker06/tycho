"use strict";

const { mkdirSync } = require("node:fs");
const { join } = require("node:path");

function fixtureChromeEnvironment(root, path) {
  const env = { HOME: root, TMPDIR: root, PATH: path };
  if (process.platform === "darwin") {
    const crashpad = join(root, "crashpad");
    mkdirSync(crashpad, { mode: 0o700, recursive: true });
    // Chrome on macOS also uses these paths for its singleton socket and crash reports.
    env.MAC_CHROMIUM_TMPDIR = root;
    env.BREAKPAD_DUMP_LOCATION = crashpad;
    env.CFFIXED_USER_HOME = root;
  }
  return env;
}

module.exports = { fixtureChromeEnvironment };
