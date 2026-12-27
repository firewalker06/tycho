"use strict";

const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const { createHash } = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const png = require("./backdrop_png.cjs");

const [mode, executable] = process.argv.slice(2);
assert(["--ruby", "--binary"].includes(mode) && executable);
const root = fs.mkdtempSync(path.join(os.tmpdir(), "tnext-backup-"));
const state = path.join(root, "state");
const backup = path.join(root, "backup");
const server = path.join(__dirname, "../../app/server.rb");

function run(action, error) {
  const args = mode === "--ruby" ? [server] : [];
  const result = spawnSync(executable, [...args, "backup", action, backup], {
    env: { HOME: root, TYCHO_STATE_DIR: state, PATH: "/usr/bin:/bin" }, encoding: "utf8",
  });
  assert.equal(result.status, error ? 1 : 0, result.stderr);
  assert.equal(result.stderr.trim(), error || "");
}

try {
  fs.mkdirSync(state);
  const image = png();
  const message = Buffer.from("Message upload");
  const seed = spawnSync(mode === "--ruby" ? executable : "ruby", [
    "-r", path.join(__dirname, "../../app/attachments"),
    "-r", path.join(__dirname, "../../app/backdrop_library"),
    "-e", `
      state = ARGV.first
      TnextLocalState.new(state).prepare
      TnextBackdropLibrary.new(state).put("sky", { "name" => "Sky", "data" => STDIN.read })
      upload = TnextAttachments.new(state).store_uploads({ "key" => "agent" }, "entry", [["message.txt", "Message upload"]])
      puts upload.first.fetch("id")
    `, state,
  ], { input: image.toString("base64"), encoding: "utf8" });
  assert.equal(seed.status, 0, seed.stderr);
  const upload = "message-attachments/agent/" + seed.stdout.trim();
  const backdrop = "backdrop_images/" + fs.readdirSync(path.join(state, "backdrop_images")).find(name => name.endsWith(".png"));
  const storedImage = fs.readFileSync(path.join(state, backdrop));
  run("create");
  run("verify");
  const manifest = JSON.parse(fs.readFileSync(path.join(backup, "manifest.json")));
  for (const [file, bytes] of [[backdrop, storedImage], [upload, message]]) {
    assert.deepEqual(manifest[file], { bytes: bytes.length, sha256: createHash("sha256").update(bytes).digest("hex") });
  }
  fs.unlinkSync(path.join(backup, backdrop));
  run("verify", "Missing " + backdrop);
  fs.writeFileSync(path.join(backup, backdrop), storedImage);
  message[0] ^= 1;
  fs.writeFileSync(path.join(backup, upload), message);
  run("verify", "Changed " + upload);
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
