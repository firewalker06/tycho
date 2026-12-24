"use strict";

const { readDocument, writeCatalog } = require("../support/local_state.cjs");

const assert = require("node:assert/strict");
const { spawn } = require("node:child_process");
const { once } = require("node:events");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const { createInterface } = require("node:readline");
const { setTimeout: delay } = require("node:timers/promises");

// A client that loses the reply to an accepted prompt retries with the same request ID.
async function checkArchivedReplay({ root, workspace, request, accepted, send }) {
  const launches = async prompt => (await fs.readFile(path.join(workspace, "launches"), "utf8").catch(error => {
    if (error.code !== "ENOENT") throw error;
    return "";
  })).split("\n").filter(line => line && JSON.parse(line).includes(prompt)).length;
  async function until(label, check) {
    for (let i = 0; i < 330; i++) {
      if (await check()) return;
      await delay(30);
    }
    assert.fail("Timed out waiting for " + label);
  }
  // Accept one prompt, drop the reply unread, and read the original delivery from its receipt.
  async function loseReply(name) {
    const { agent } = await accepted("/agents", "POST", {
      name, project_key: "archive-replay", prompt: "Saved initial instruction", start: false,
    }, 201);
    const agentPath = "/agents/" + agent.key;
    const body = { prompt: name + " instruction", client_request_id: "client-" + agent.key, start: true };
    const lost = await send(agentPath + "/messages", "POST", body);
    assert.equal(lost.status, 200);
    await lost.body.cancel();
    const receipt = await accepted(agentPath + "/message-receipts/" + body.client_request_id);
    assert(receipt.run_id && receipt.queue_entry.id, "Expected the original delivery and run IDs");
    await until("the provider launch", () => launches(body.prompt));
    return { key: agent.key, agentPath, body, delivery: receipt.queue_entry.id, runId: receipt.run_id,
      retry: () => request(agentPath + "/messages", "POST", body) };
  }
  async function readBack({ key, agentPath, body }) {
    const { agent } = await accepted(agentPath);
    const conversation = await accepted(agentPath + "/conversation");
    const record = readDocument(root, "agent", key);
    return {
      archived: agent.archived, running: agent.running, runCount: agent.run_count,
      prompts: conversation.conversation.filter(item => item.content === body.prompt).length,
      runs: conversation.run_summaries.map(item => item.metadata.run_id),
      deliveries: record.queue_entries.map(item => item.id),
      pending: agent.prompt_queue.entries.length, launches: await launches(body.prompt),
    };
  }
  const finish = item => until("the first run", async () => (await accepted(item.agentPath)).agent.summary === "Fixture done");
  const replayOf = (item, reply) => ({
    status: reply.status, replayed: reply.data.replayed, archived: reply.data.agent?.archived,
    sameDelivery: reply.data.queue_entry?.id === item.delivery, sameRun: reply.data.run_id === item.runId,
  });

  const active = await loseReply("Active control");
  assert.equal((await accepted(active.agentPath)).agent.running, true);
  assert.deepEqual(replayOf(active, await active.retry()),
    { status: 200, replayed: true, archived: false, sameDelivery: true, sameRun: true });
  await fs.writeFile(path.join(workspace, "release"), "");
  await finish(active);

  const archived = await loseReply("Archived replay");
  await finish(archived);
  await accepted(archived.agentPath + "/archive", "POST", {});
  const before = await readBack(archived);
  assert.deepEqual(before, {
    archived: true, running: false, runCount: 1, prompts: 1, runs: [archived.runId],
    deliveries: [archived.delivery], pending: 0, launches: 1,
  });
  // Tycho rejects this retry with 409. Next returns the receipt of the original delivery.
  // The archived flag in that receipt tells the client that no more work will start.
  assert.deepEqual(replayOf(archived, await archived.retry()),
    { status: 200, replayed: true, archived: true, sameDelivery: true, sameRun: true });
  const unsent = await request(archived.agentPath + "/messages", "POST",
    { ...archived.body, client_request_id: archived.body.client_request_id + "-new" });
  assert.equal(unsent.status, 409);
  assert.match(unsent.data.error, /archived/);

  // A later prompt completes on another agent, so the host has had time to start queued work.
  await finish(await loseReply("Later control"));
  assert.deepEqual(await readBack(archived), before);
  assert.equal((await readBack(active)).launches, 1);
}

async function run(ruby, entry) {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "tnext-predicate-queue-"));
  let host, exited, lines;
  const token = "isolated-predicate-fixture";
  const observations = {};

  try {
    const workspace = path.join(root, "workspace");
    await fs.mkdir(workspace);
    const archiveWorkspace = path.join(root, "archive-workspace");
    await fs.mkdir(archiveWorkspace);
    writeCatalog(path.join(root, "catalog.json"), JSON.stringify({
      projects: [
        { key: "atlas", name: "Atlas", path: workspace },
        { key: "archive-replay", name: "Archive replay", path: archiveWorkspace },
      ],
    }));
    await fs.writeFile(path.join(root, "remote-token"), token, { mode: 0o600 });
    const worker = path.join(root, "codex");
    await fs.writeFile(worker, `#!${ruby}
require "json"
prompt = STDIN.read
File.open("launches", "a") { |file| file.puts(JSON.generate(prompt)) }
File.write("launch", "started")
puts JSON.generate(type: "thread.started", thread_id: "predicate-queue-session")
puts JSON.generate(type: "turn.started")
STDOUT.flush
abort "No release" unless 1200.times.any? { File.exist?("release") || (sleep 0.025; false) }
File.write(ARGV.fetch(ARGV.index("-o") + 1), JSON.generate(status: "success", summary: "Fixture done"))
puts JSON.generate(type: "turn.completed")
`, { mode: 0o700 });
    host = spawn(ruby, [entry], { cwd: root, env: {
      HOME: root, TMPDIR: root, PATH: process.env.PATH, TNEXT_STATE_DIR: root, TNEXT_PORT: "0", TNEXT_CODEX: worker,
    } });
    exited = once(host, "exit");
    lines = createInterface({ input: host.stdout });
    const [line] = await once(lines, "line", { signal: AbortSignal.timeout(8000) });
    const origin = line.match(/http:\/\/127\.0\.0\.1:\d+/)?.[0];
    assert(origin, "Expected the fixture loopback origin");

    const send = (route, method, body) => fetch(origin + route, { method, body: JSON.stringify(body),
      headers: { Authorization: "Bearer " + token, "Content-Type": "application/json" },
      signal: AbortSignal.timeout(8000),
    });
    async function request(route, method, body) {
      const response = await send(route, method, body);
      return { status: response.status, data: await response.json() };
    }
    async function accepted(route, method, body, expected = 200) {
      const reply = await request(route, method, body);
      assert.equal(reply.status, expected, method + " " + route);
      return reply.data;
    }

    const { agent } = await accepted("/agents", "POST", {
      name: "Predicate queue fixture", project_key: "atlas", prompt: "Saved initial instruction", start: false,
    }, 201);
    const agentPath = "/agents/" + agent.key;
    const message = agentPath + "/messages";
    const queue = agentPath + "/prompt-queue";
    const held = await request(message, "POST", { prompt: "Hold the native turn", start: true });
    observations.idleSend = { status: held.status, runIdIssued: typeof held.data.run_id === "string" };
    const latch = path.join(workspace, "launch");
    for (let i = 0; i < 330; i++) {
      const started = await fs.readFile(latch, "utf8").catch(error => {
        if (error.code !== "ENOENT") throw error;
        return null;
      });
      if (started) break;
      await delay(30);
    }
    observations.idleSend.running = (await accepted(agentPath)).agent.running;
    observations.idleSend.worker = await fs.readFile(latch, "utf8");

    const text = { prompt: "An immediate instruction", client_request_id: "client-predicate-immediate", start: false };
    const immediate = await request(message, "POST", text);
    observations.accepted = { status: immediate.status, prompt: immediate.data.queue_entry.prompt };
    const receipt = agentPath + "/message-receipts/" + text.client_request_id;
    observations.unknownReceipt = (await request(receipt + "-missing")).status;
    const replay = await request(message, "POST", text);
    observations.exactReplay = {
      status: replay.status, replayed: replay.data.replayed, sameId: replay.data.queue_entry.id === immediate.data.queue_entry.id,
    };
    observations.changedReplay = (await request(message, "POST", { ...text, prompt: "Changed instruction" })).status;
    const second = await accepted(message, "POST", { prompt: "Second instruction", start: false }, 202);
    const now = Date.now();
    const delayed = await accepted(message, "POST", { prompt: "A later instruction", delay: 120, start: false }, 202);
    const dueTime = Date.parse(delayed.queue_entry.not_before);
    observations.delayInSeconds = dueTime >= now + 119999 && dueTime <= Date.now() + 120000;
    const read = await accepted(queue + "/read", "POST", {});
    const repeat = await accepted(queue + "/read", "POST", {});
    const state = (await accepted(queue)).prompt_queue;
    observations.read = {
      whileRunning: (await accepted(agentPath)).agent.running,
      sameId: typeof read.read_id === "string" && repeat.read_id === read.read_id,
      entries: read.entries.map(item => item.prompt),
      protectedCount: read.delegated_reply_count,
      batchState: read.batch.state,
      futurePending: state.entries.some(item => item.id === delayed.queue_entry.id && !item.batch_id),
    };

    const entryId = immediate.data.queue_entry.id;
    const complete = agentPath + "/queue-work/" + read.batch.batch_id + "/complete";
    const dispositions = [{ entry_id: entryId, outcome: "declined_with_reason", reason: "Fixture declines" }];
    const resolved = await accepted(complete, "POST", { dispositions });
    const resolvedAgain = await accepted(complete, "POST", { dispositions });
    const conflict = await accepted(complete, "POST", { dispositions: [{ entry_id: entryId, outcome: "completed" }] });
    observations.disposition = {
      onlySecondUnresolved: resolved.unresolved_entry_ids.length === 1 &&
        resolved.unresolved_entry_ids[0] === second.queue_entry.id,
      idempotent: resolvedAgain.idempotent,
      conflict: conflict.errors[0]?.code,
      conflictBoundToEntry: conflict.errors[0]?.entry_id === entryId,
    };
    await fs.writeFile(path.join(workspace, "release"), "");
    for (let i = 0; i < 100; i++) {
      if ((await accepted(agentPath)).agent.summary === "Fixture done") break;
      await delay(30);
    }
    const conversation = await accepted(agentPath + "/conversation");
    const readBlocks = conversation.conversation.filter(item => item.metadata?.read_id === read.read_id);
    observations.read.blocks = readBlocks.length;
    observations.disposition.saved = Object.values(readBlocks[0].metadata.queue_work_dispositions).map(row => row.outcome);
    assert.deepEqual(observations, {
      idleSend: { status: 200, runIdIssued: true, running: true, worker: "started" },
      accepted: { status: 202, prompt: text.prompt },
      unknownReceipt: 404,
      exactReplay: { status: 202, replayed: true, sameId: true },
      changedReplay: 409,
      delayInSeconds: true,
      read: {
        whileRunning: true, sameId: true, entries: [text.prompt, "Second instruction"],
        protectedCount: 0, batchState: "in_progress", futurePending: true, blocks: 1,
      },
      disposition: {
        onlySecondUnresolved: true, idempotent: true, conflict: "conflicting_outcome",
        conflictBoundToEntry: true, saved: ["declined_with_reason", "completed"],
      },
    });
    console.log("Queue delivery, replay and completion passed");
    await checkArchivedReplay({ root, workspace: archiveWorkspace, request, accepted, send });
    console.log("Prompt replay before and after archive passed");
  } finally {
    for (const folder of ["workspace", "archive-workspace"]) {
      await fs.writeFile(path.join(root, folder, "release"), "").catch(() => {});
    }
    if (lines) lines.close();
    if (host && host.exitCode == null && host.signalCode == null) {
      host.kill();
      await exited;
    }
    await fs.rm(root, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
  }
}

run(...process.argv.slice(2)).catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});
