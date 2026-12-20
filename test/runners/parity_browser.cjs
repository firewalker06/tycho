"use strict";

const assert = require("node:assert/strict");
const { execFileSync, spawn } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { parseArgs } = require("node:util");
const repo = path.resolve(__dirname, "../..");
const fixtures = require("./parity_browser_fixtures.json");

function runFixture(fixture, args, env, timeoutMs) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [fixture.entry, ...args], {
      cwd: repo, env, detached: true, stdio: ["ignore", "pipe", "pipe"],
    });
    let stdout = "";
    let stderr = "";
    let timedOut = false;
    let killTimer;
    const timeout = setTimeout(() => {
      timedOut = true;
      try { process.kill(-child.pid, "SIGTERM"); } catch (error) {
        if (error.code !== "ESRCH") console.error(error);
      }
      killTimer = setTimeout(() => {
        try { process.kill(-child.pid, "SIGKILL"); } catch (error) {
          if (error.code !== "ESRCH") console.error(error);
        }
      }, 2000);
    }, timeoutMs);
    child.stdout.setEncoding("utf8").on("data", data => { stdout += data; });
    child.stderr.setEncoding("utf8").on("data", data => { stderr += data; });
    child.once("error", reject);
    child.once("close", (code, signal) => {
      clearTimeout(timeout);
      if (!timedOut) clearTimeout(killTimer);
      resolve({ code, signal, timedOut, stdout: stdout.trim(), stderr: stderr.trim() });
    });
  });
}

function verifyPass(fixture, result) {
  assert(!result.timedOut, "Fixture timed out");
  assert.equal(result.code, 0, result.signal ? "Fixture signal " + result.signal : "Fixture exit status");
  const lines = result.stdout.split("\n");
  for (const marker of fixture.passes) {
    assert(lines.some(line => line.includes(marker)), "Missing fixture observation " + marker);
  }
  return lines.filter(line => fixture.passes.some(marker => line.includes(marker)));
}

async function main() {
  const { values } = parseArgs({
    options: {
      "check-map": { type: "boolean" },
      fixture: { type: "string", multiple: true },
      receipt: { type: "string" },
    },
  });
  if (values["check-map"]) {
    assert(Object.keys(fixtures).length);
    for (const [name, fixture] of Object.entries(fixtures)) {
      assert(fixture.passes.length, name);
      fs.accessSync(path.join(repo, fixture.entry), fs.constants.R_OK);
    }
    console.log(Object.keys(fixtures).length + " browser fixtures available");
    return;
  }

  assert(["darwin", "linux"].includes(process.platform), "Use a macOS or Linux host");
  const names = [...new Set(values.fixture ?? Object.keys(fixtures))];
  for (const name of names) assert(Object.hasOwn(fixtures, name), "Unknown fixture " + name);

  const cwd = process.cwd();
  const playwright = require.resolve(process.env.ENTRY_PLAYWRIGHT || "playwright", { paths: [cwd] });
  const playwrightVersion = require(path.join(path.dirname(playwright), "package.json")).version;
  const candidates = ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/usr/bin/google-chrome",
    require(playwright).chromium.executablePath()];
  const chrome = process.env.CHROME_PATH || candidates.find(file => fs.existsSync(file));
  assert(chrome && path.isAbsolute(chrome), "Set CHROME_PATH to an absolute Chrome or Chromium executable");
  fs.accessSync(chrome, fs.constants.X_OK);
  const ruby = fs.realpathSync(process.env.RUBY_PATH || execFileSync("ruby",
    ["-rrbconfig", "-e", "print RbConfig.ruby"], { encoding: "utf8" }));

  const git = (...args) => execFileSync("git", args, { cwd: repo, encoding: "utf8" }).trim();
  const receipt = {
    commit: git("rev-parse", "HEAD"),
    tracked_inputs_clean: git("status", "--porcelain", "--untracked-files=normal", "--",
      "app", "test") === "",
    platform: `${os.type()} ${os.release()} ${os.arch()}`,
    node: process.version, playwright: playwrightVersion, fixtures: [],
  };

  const scratch = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), "tnp-"));
  try {
    const env = {
      HOME: scratch, TMPDIR: scratch, XDG_CONFIG_HOME: path.join(scratch, "config"),
      XDG_CACHE_HOME: path.join(scratch, "cache"),
      PATH: [path.dirname(ruby), "/usr/bin", "/bin"].join(path.delimiter),
      LANG: "en_US.UTF-8", GIT_CONFIG_NOSYSTEM: "1",
      CHROME_PATH: chrome, ENTRY_PLAYWRIGHT: playwright,
    };
    receipt.ruby = execFileSync(ruby, ["--version"], { env, encoding: "utf8" }).trim();

    for (const name of names) {
      const fixture = fixtures[name];
      const args = ["--ruby", fixture.input === "server" ? path.join(repo, "app/server.rb") : ruby];
      console.log(`\n== ${name} ==`);
      const result = await runFixture(fixture, args, env, 180000);
      if (result.stdout) console.log(result.stdout);
      if (result.stderr) console.error(result.stderr);
      try {
        const observations = verifyPass(fixture, result);
        const browser = result.stdout.match(/\bChrome ([0-9.]+)/)?.[1];
        assert(browser, "Fixture must report the browser version");
        const entry = { fixture: name, status: "passed", chrome: browser, observations };

        if (fixture.control) {
          const { flag, failure, code } = fixture.control;
          const control = await runFixture(fixture, [...args, flag], env, 45000);
          const failureLine = control.stderr.split("\n").find(line => line === failure);
          assert(!control.timedOut && control.code === code && failureLine &&
            fixture.passes.every(marker => !control.stdout.includes(marker)),
          "Negative control did not produce the expected rejection\n" + control.stdout + "\n" + control.stderr);
          console.log(`Negative control rejected (exit ${code})\n${failureLine}`);
          entry.negative_control = { exit: code, observed: failureLine };
        }

        receipt.fixtures.push(entry);
      } catch (error) {
        console.error(`${name}: ${error.message}`);
        receipt.fixtures.push({ fixture: name, status: "failed", reason: error.message });
      }
    }
  } finally {
    fs.rmSync(scratch, { recursive: true, force: true });
  }
  if (values.receipt) fs.writeFileSync(values.receipt, JSON.stringify(receipt, null, 2) + "\n");
  const failed = receipt.fixtures.filter(entry => entry.status === "failed").length;
  console.log(`\n${names.length - failed}/${names.length} fixtures passed.`);
  if (failed) process.exitCode = 1;
}

main().catch(error => { console.error(error.message); process.exitCode = 1; });
