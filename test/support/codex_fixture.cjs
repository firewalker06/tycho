"use strict";

const { writeSetting } = require("./local_state.cjs");

const fs = require("node:fs");
const path = require("node:path");

// Windows needs an explicit interpreter for the Ruby worker's shebang.
function codexFixture(state, ruby, script, env) {
  if (process.platform !== "win32") return "codex";
  Object.assign(env, { SystemRoot: process.env.SystemRoot, USERPROFILE: env.HOME, TEMP: env.TMPDIR, TMP: env.TMPDIR });
  const key = "fixture-codex";
  writeSetting(path.join(state, "harnesses.json"), JSON.stringify({
    custom_harnesses: [{ key, adapter: "codex", execution_command: [ruby, script] }],
  }));
  return key;
}

module.exports = { codexFixture };
