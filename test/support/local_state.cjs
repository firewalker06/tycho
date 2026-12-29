const path = require("node:path");
const fs = require("node:fs");
const { spawnSync } = require("node:child_process");
const { DatabaseSync } = require("node:sqlite");

const ruby = process.env.RUBY_PATH || "ruby";
const support = path.join(__dirname, "local_state.rb");

function database(root) {
  const file = path.join(root, "state.sqlite3");
  if (!fs.existsSync(file)) {
    const result = spawnSync(ruby, ["-r", support, "-e", "TnextStateFixture.open(ARGV.fetch(0))", root],
      { encoding: "utf8" });
    if (result.status !== 0) throw new Error(result.error?.message || result.stderr);
  }
  const db = new DatabaseSync(file);
  db.exec("PRAGMA busy_timeout = 5000");
  return db;
}

function documentKeys(root, kind) {
  const db = database(root);
  try {
    return db.prepare("SELECT key FROM documents WHERE kind = ? ORDER BY key").all(kind).map(row => row.key);
  } finally {
    db.close();
  }
}

function writeDocument(root, kind, key, value) {
  const db = database(root);
  try {
    db.exec("BEGIN IMMEDIATE");
    db.prepare("REPLACE INTO documents (kind, key, body) VALUES (?, ?, ?)").run(kind, key, JSON.stringify(value));
    db.prepare("INSERT INTO revisions (kind, revision) VALUES (?, 1) ON CONFLICT (kind) DO UPDATE SET revision = revision + 1").run(kind);
    db.exec("COMMIT");
  } finally {
    db.close();
  }
}

function deleteDocument(root, kind, key) {
  const db = database(root);
  try {
    db.exec("BEGIN IMMEDIATE");
    db.prepare("DELETE FROM documents WHERE kind = ? AND key = ?").run(kind, key);
    db.prepare("UPDATE revisions SET revision = revision + 1 WHERE kind = ?").run(kind);
    db.exec("COMMIT");
  } finally {
    db.close();
  }
}

function readDocument(root, kind, key) {
  const db = database(root);
  try {
    const row = db.prepare("SELECT body FROM documents WHERE kind = ? AND key = ?").get(kind, key);
    return row ? JSON.parse(row.body) : undefined;
  } finally {
    db.close();
  }
}

function writeSetting(file, text) {
  writeDocument(path.dirname(file), "settings", path.basename(file, ".json"), JSON.parse(text));
}

function readSetting(file) {
  return JSON.stringify(readDocument(path.dirname(file), "settings", path.basename(file, ".json")));
}

function writeLog(root, key, body) {
  const db = database(root);
  try {
    db.exec("BEGIN IMMEDIATE");
    db.prepare("INSERT INTO logs (key, length) VALUES (?, ?)").run(key, Buffer.byteLength(body));
    db.prepare("INSERT INTO log_chunks (log_key, offset, body) VALUES (?, 0, ?)").run(key, Buffer.from(body).toString("base64"));
    db.exec("COMMIT");
  } finally {
    db.close();
  }
}

function writeCatalog(file, text) {
  writeDocument(path.dirname(file), "settings", "catalog", JSON.parse(text));
}

function readCatalog(file) {
  return JSON.stringify(readDocument(path.dirname(file), "settings", "catalog"));
}

function writeAgent(file, text) {
  const root = path.dirname(path.dirname(file));
  const result = spawnSync(ruby, ["-r", support, "-e", "TnextStateFixture.open(ARGV.fetch(0)).save_agent(JSON.parse(STDIN.read))", root],
    { encoding: "utf8", input: text });
  if (result.status !== 0) throw new Error(result.error?.message || result.stderr);
}

function readAgent(file) {
  return JSON.stringify(readDocument(path.dirname(path.dirname(file)), "agent", path.basename(file, ".json")));
}

function writeSchedules(file, text) {
  const result = spawnSync(ruby, ["-r", support, "-e", 'data = JSON.parse(STDIN.read); rows = data.delete("schedules"); TnextStateFixture.open(ARGV.fetch(0)).save_schedules(rows, data)', path.dirname(file)],
    { encoding: "utf8", input: text });
  if (result.status !== 0) throw new Error(result.error?.message || result.stderr);
}

function readSchedules(file) {
  const root = path.dirname(file);
  const db = database(root);
  try {
    const rows = db.prepare("SELECT body FROM documents WHERE kind = 'schedule' ORDER BY rowid").all();
    return JSON.stringify({ ...readDocument(root, "scheduler", "definitions"), schedules: rows.map(row => JSON.parse(row.body)) });
  } finally {
    db.close();
  }
}

module.exports = { deleteDocument, documentKeys, readAgent, readCatalog, readDocument, readSchedules, writeAgent, writeCatalog, writeDocument, writeLog, writeSchedules, readSetting, writeSetting };
