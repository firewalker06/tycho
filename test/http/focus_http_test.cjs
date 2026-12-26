"use strict";

const { writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const launcher = process.argv[2];
if (!launcher) throw Error("Pass the Ruby or native executable, then any host arguments.");
const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), "tnext-focus-api-")));
const args = process.argv.slice(3);
const workspace = root + "/atlas";
fs.mkdirSync(workspace);
writeCatalog(root + "/catalog.json", JSON.stringify({ projects: [{ key: "atlas", name: "Atlas", path: workspace }] }));
let child;
let closed;
let base;
async function boot() {
  child = spawn(launcher, args, { env: { PATH: "/usr/bin:/bin", HOME: root, TYCHO_STATE_DIR: root, TYCHO_PORT: "0" } });
  child.stderr.pipe(process.stderr);
  closed = once(child, "exit");
  const log = String((await once(child.stdout, "data"))[0]);
  base = log.match(/http:\/\/127\.0\.0\.1:\d+/)[0];
}
async function stop() { child.kill(); await closed; }
async function request(path, verb = "GET", body, expected = 200) {
  const result = await fetch(base + path, { method: verb, body: JSON.stringify(body), headers: { "Content-Type": "application/json" } });
  const data = await result.json();
  assert.equal(result.status, expected, JSON.stringify(data));
  return data;
}

async function verifyConcurrentFocusEdits() {
  const { agent } = await request("/agents", "POST", {
    name: "Packing review", project_key: "atlas", prompt: "Check packing.", start: false,
  }, 201);
  const path = "/agents/" + agent.key + "/focus";
  const fragment = "/ui/fragments" + path;
  await request(path, "PUT", {
    revision: 0, sections: [{ title: "Parcels", items: [
      { title: "Weigh parcel" }, { title: "Print label" }, { title: "Seal box" },
    ] }],
  });
  const view = await request(fragment);
  const apply = (snapshot, kind, item, value, status = 200) => request(path + "/operation", "PUT", {
    revision: snapshot.focus.revision,
    operation: { kind, group: 0, item, value, guard: snapshot.groups[0].guard },
  }, status);

  await Promise.all([apply(view, "check", 0, true), apply(view, "check", 1, true)]);
  const { focus } = await request(path);
  assert.equal(focus.revision, view.focus.revision + 2);
  assert.deepEqual(focus.sections[0].items.map(item => item.completed), [true, true, undefined]);
  assert.equal(focus.sections[0].completed, undefined);
  await apply(view, "check", 0, false, 409);
  assert.deepEqual((await request(path)).focus, focus);
  await stop();
  await boot();
  assert.deepEqual((await apply(view, "check", 0, true)).focus, focus);

  const beforeEdit = await request(fragment);
  const firstEdit = await apply(beforeEdit, "edit", 1, { title: "Print shipping label" });
  await apply(beforeEdit, "edit", 1, { title: "Print return label" }, 409);
  assert.deepEqual((await request(path)).focus, firstEdit.focus);
}

(async () => {
  try {
    await boot();
    await verifyConcurrentFocusEdits();
    const { agent } = await request("/agents", "POST", { name: "Export review", project_key: "atlas", prompt: "Review Atlas export.", start: false }, 201);
    const path = "/agents/" + agent.key + "/focus";
    const init = await request(path);
    assert.equal(init.focus.revision, 0);
    const sections = [{ title: "Release checks", items: [{ title: "Confirm totals" }] }];
    const saved = await request(path, "PUT", { revision: 0, sections });
    assert.equal(saved.focus.revision, 1);
    assert.deepEqual(await request(path, "PUT", { revision: 0, sections }), saved);
    await request(path, "PUT", { revision: 0, sections: [] }, 409);
    await request(path, "PUT", { revision: 1, sections: [{ title: "📄".repeat(41), items: [] }] }, 422);
    const item = { title: "Confirm totals" };
    const link = { type: "link", title: "Report", url: "https://example.test/report" };
    const oversized = [
      [{ title: "Checks", subtitle: "📄".repeat(61), items: [] }],
      Array.from({ length: 21 }, () => ({ title: "Checks", items: [] })),
      [{ title: "Checks", items: Array.from({ length: 101 }, () => item) }],
      [{ title: "Checks", items: [{ ...item, attachments: Array.from({ length: 11 }, () => link) }] }],
      [{ title: "Checks", items: [{ ...item, attachments: [{ ...link, url: "https://user@example.test/report" }] }] }],
      [{ title: "Checks", items: Array.from({ length: 40 }, () => ({ ...item, attachments: [
        { ...link, url: "https://example.test/" + "x".repeat(3500) },
      ] })) }],
    ];
    for (const proposal of oversized) await request(path, "PUT", { revision: 1, sections: proposal }, 422);
    assert.deepEqual(await request(path), saved);
    await request(path, "PUT", { revision: 1, sections: [{ title: "Publish", items: [{ title: "Export", attachments: [{ type: "file", title: "Unregistered", path: "/tmp/unregistered" }] }] }] }, 422);
    const fragment = "/ui/fragments" + path;
    assert.match((await request(fragment)).html, /Confirm totals/);
    await stop();
    await boot();
    assert.deepEqual(await request(path), saved);

    const identical = { title: "Duplicate" };
    const duplicates = [
      { title: "Checks", items: [identical, identical] },
      { title: "Notes", items: [{ title: "Existing" }] },
    ];
    await request(path, "PUT", { revision: saved.focus.revision, sections: duplicates });
    const before = await request(fragment);
    const operationPath = path + "/operation";
    const apply = (kind, snapshot, group, item, value, expected) => request(operationPath, "PUT", {
      revision: snapshot.focus.revision, operation: { kind, group, item, value, guard: snapshot.groups[group]?.guard },
    }, expected);
    const checked = await apply("check", before, 0, 1, true);
    assert.deepEqual(checked.target, { group: 0, item: 1 });
    assert.equal(checked.focus.sections[0].items[0].completed, undefined);
    assert.equal(checked.focus.sections[0].items[1].completed, true);
    await apply("check", before, 0, 0, true, 409);
    await apply("delete-item", before, 0, 1, null, 409);
    await apply("clear", before, null, null, null, 409);
    await apply("edit", checked, 1, 0, { title: "📄".repeat(41), subtitle: null }, 422);
    assert.deepEqual((await request(path)).focus, checked.focus);
    const deleted = await apply("delete-item", before, 1, 0, null);
    assert.deepEqual(deleted.focus.sections[1].items, []);
    assert.equal(deleted.focus.sections[0].items[1].completed, true);
    const completed = await apply("check", deleted, 0, 0, true);
    assert.equal(completed.focus.sections[0].completed, true);
    assert.equal(completed.groups[0].completed, true);
    const retry = await apply("group-toggle", completed, 0, null, true);
    assert.equal(retry.focus.revision, completed.focus.revision);

    await request("/schedules", "POST", { key: "archive-export", name: "Export closure", project_key: "atlas", cron: "0 9 * * 1",
      timezone: "local", agent: "codex", agent_key: agent.key, message: "Confirm export." }, 201);
    assert.equal((await request("/schedules/archive-export/archive-session", "POST", {})).archived, true);
    await request(path, "PUT", { revision: completed.focus.revision, sections: [] }, 409);
    await apply("group-toggle", completed, 0, null, false, 409);
    assert.deepEqual(await request(path), { focus: completed.focus });
    assert.doesNotMatch((await request(fragment)).html, /data-focus-action="edit"/);
    console.log("Focus HTTP passed: document compatibility, limits and restart; intent completion, duplicate identity, stale deletion, and archived read-only");
  } finally {
    if (child && child.exitCode == null && !child.signalCode) await stop();
    fs.rmSync(root, { recursive: true, force: true });
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
