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
const database = path.join(backup, "state.sqlite3");
const temporary = path.join(root, "tmp");
const launches = path.join(root, "launches");
const server = path.join(__dirname, "../../app/server.rb");
const ruby = mode === "--ruby" ? executable : "ruby";

function snapshot(directory) {
  return fs.readdirSync(directory, { recursive: true }).sort().map(file => {
    const name = path.join(directory, file);
    const stat = fs.lstatSync(name);
    return [file, stat.mode, stat.mtimeMs, stat.isFile() ? fs.readFileSync(name) : null];
  });
}

function run(action, error) {
  const args = mode === "--ruby" ? [server] : [];
  const before = snapshot(state);
  const source = action === "restore" && snapshot(backup);
  const flags = action === "restore" ? ["--verify-only"] : [];
  const result = spawnSync(executable, [...args, "backup", action, ...flags, backup], {
    env: { HOME: root, TYCHO_STATE_DIR: state, TMPDIR: temporary, TYCHO_CODEX: path.join(root, "codex"),
      PATH: "/usr/bin:/bin" }, encoding: "utf8", timeout: 10000,
  });
  if (action !== "create") assert.deepEqual(snapshot(state), before);
  if (source) assert.deepEqual(snapshot(backup), source);
  assert.deepEqual(fs.readdirSync(temporary), []);
  assert.equal(fs.existsSync(launches), false);
  assert.equal(result.status, error ? 1 : 0, result.stderr);
  assert.equal(result.stderr.trim(), error || "");
}

function damage(sql) {
  const result = spawnSync(ruby, ["-r", path.join(__dirname, "../../app/sqlite_database"), "-e",
    "db = TnextSQLiteDatabase.new(ARGV[0]); db.statement_rows(ARGV[1]); db.close", database, sql],
    { encoding: "utf8" });
  assert.equal(result.status, 0, result.stderr);
}

try {
  fs.mkdirSync(state);
  fs.mkdirSync(temporary);
  fs.writeFileSync(path.join(root, "codex"), '#!/bin/sh\necho run >> "$HOME/launches"\n', { mode: 0o700 });
  const image = png();
  const message = Buffer.from("Message upload");
  const seed = spawnSync(ruby, [
    "-r", path.join(__dirname, "../../app/attachments"),
    "-r", path.join(__dirname, "../../app/backdrop_library"),
    "-r", path.join(__dirname, "../../app/result_schema"),
    "-e", `
      state = ARGV.first
      db = TnextLocalState.new(state)
      db.prepare
      TnextResultSchema.new(state).prepare
      db.write("settings", "catalog", {
        "projects" => [{ "key" => "fixture", "path" => state }],
        "archived_projects" => [{ "project" => { "key" => "old", "path" => state }, "agent_keys" => ["archived"] }]
      })
      TnextBackdropLibrary.new(state).put("sky", { "name" => "Sky", "data" => STDIN.read })
      upload = TnextAttachments.new(state).store_uploads({ "key" => "agent" }, "entry", [["message.txt", "Message upload"]])
      entry = { "id" => "entry", "source" => "user", "state" => "queued", "message_uploads" => upload }
      db.save_agent({ "key" => "agent", "project_key" => "fixture", "phase" => "idle", "queue_entries" => [entry] })
      db.save_agent({ "key" => "parent", "project_key" => "fixture", "delegation_outbox" => [{ "id" => "reply" }] })
      db.save_schedule({ "key" => "daily", "project_key" => "fixture", "next_due_at" => "2000-01-01T00:00:00Z" })
      db.save_agent({ "key" => "archived", "project_key" => "old", "archived" => true })
      db.save_schedule({ "key" => "past", "project_key" => "old", "archived" => true })
      puts upload.first.fetch("id")
    `, state,
  ], { input: image.toString("base64"), encoding: "utf8" });
  assert.equal(seed.status, 0, seed.stderr);
  const upload = "message-attachments/agent/" + seed.stdout.trim();
  const backdrop = "backdrop_images/" + fs.readdirSync(path.join(state, "backdrop_images")).find(name => name.endsWith(".png"));
  const storedImage = fs.readFileSync(path.join(state, backdrop));
  run("create");
  run("verify");
  run("restore");
  const manifestFile = path.join(backup, "manifest.json");
  const savedManifest = fs.readFileSync(manifestFile);
  fs.unlinkSync(manifestFile);
  run("restore", "Missing manifest.json");
  fs.writeFileSync(manifestFile, "{");
  run("restore", "Invalid manifest.json");
  fs.writeFileSync(manifestFile, savedManifest);
  const original = fs.readFileSync(database);
  for (const [sql, error] of [
    ["DELETE FROM agent_work WHERE agent_key = 'agent'", "Missing agent_work/agent"],
    ["DELETE FROM delegation_work WHERE agent_key = 'parent'", "Missing delegation_work/parent"],
    ["DELETE FROM schedule_work WHERE schedule_key = 'daily'", "Missing schedule_work/daily"],
    [`UPDATE documents SET body = '{"projects":[1]}' WHERE key = 'catalog'`, "Invalid settings/catalog"],
    [`UPDATE documents SET body = '{"projects":[]}' WHERE key = 'catalog'`, "Missing project/fixture"],
    [`UPDATE documents SET body = '{"key":"daily","project_key":"missing"}' WHERE key = 'daily'`, "Missing project/missing"],
    [`UPDATE documents SET body = '{"key":"daily","project_key":"old"}' WHERE key = 'daily'`, "Missing project/old"],
  ]) {
    damage(sql);
    run("restore", error);
    fs.writeFileSync(database, original);
  }
  fs.writeFileSync(database, "corrupt");
  run("restore", "Invalid state.sqlite3");
  fs.unlinkSync(database);
  run("restore", "Missing state.sqlite3");
  fs.writeFileSync(database, original);
  damage("DELETE FROM documents WHERE kind = 'agent'");
  run("restore", "Missing agent/agent");
  fs.writeFileSync(database, original);
  damage("DELETE FROM documents WHERE kind = 'schedule'");
  run("restore", "Missing schedule/daily");
  fs.writeFileSync(database, original);
  damage("UPDATE documents SET body = '{' WHERE kind = 'agent'");
  run("restore", "Invalid agent/agent");
  fs.writeFileSync(database, original);
  damage("DELETE FROM documents WHERE kind = 'settings' AND key = 'catalog'");
  run("restore", "Missing settings/catalog");
  fs.writeFileSync(database, original);
  damage("DELETE FROM documents WHERE kind = 'settings' AND key = 'result-schema'");
  run("restore", "Missing settings/result-schema");
  fs.writeFileSync(database, original);
  damage("DROP TABLE logs");
  run("restore", "Missing table logs");
  fs.writeFileSync(database, original);
  const manifest = JSON.parse(savedManifest);
  for (const [file, bytes] of [[backdrop, storedImage], [upload, message]]) {
    assert.deepEqual(manifest[file], { bytes: bytes.length, sha256: createHash("sha256").update(bytes).digest("hex") });
  }
  fs.unlinkSync(path.join(backup, backdrop));
  run("verify", "Missing " + backdrop);
  run("restore", "Missing " + backdrop);
  fs.writeFileSync(manifestFile, JSON.stringify({ [upload]: manifest[upload] }));
  run("restore", "Missing " + backdrop);
  fs.writeFileSync(manifestFile, savedManifest);
  fs.writeFileSync(path.join(backup, backdrop), storedImage);
  message[0] ^= 1;
  fs.writeFileSync(path.join(backup, upload), message);
  run("verify", "Changed " + upload);
  run("restore", "Changed " + upload);
  fs.unlinkSync(path.join(backup, upload));
  delete manifest[upload];
  fs.writeFileSync(manifestFile, JSON.stringify(manifest));
  run("restore", "Missing " + upload);
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
