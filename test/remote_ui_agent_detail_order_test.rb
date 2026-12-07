# frozen_string_literal: true

require "open3"

script = <<~'JS'
  const assert = require("node:assert/strict");
  const fs = require("node:fs");
  const vm = require("node:vm");
  const app = fs.readFileSync("lib/hq/remote_ui/assets/app.js", "utf8");
  const helpers = fs.readFileSync("lib/hq/remote_ui/assets/app_helpers.js", "utf8");
  const source = name => app.match(new RegExp(`^(?:async )?function ${name}\\([^]*?^}`, "m"))[0];

  async function check({ responseRevision, catalogRevision, startRevision = "1", newest = false, change = true }) {
    const old = { key: "agent", running: true, status: "running", revision: startRevision, name: "Agent" };
    const stopped = { ...old, running: false, status: "stopped", revision: catalogRevision, last_exit_code: 143 };
    const state = { agents: [old], agentDetails: { agent: old }, servers: [], activityAgents: new Map(),
      activityReadyServerKeys: new Set(), archivedAgentKeys: new Set(), archivedAgentCatalogConfirmedKeys: new Set(),
      agentDetailGenerations: new Map(), agentDetailRequestSequences: new Map(), filters: {}, projectDetails: {} };
    let release;
    const c = { state, window: {}, apiGet: () => new Promise(resolve => { release = resolve; }),
      reconcileOptimisticPromptQueue() {}, reconcilePromptSubmissions() {},
      prunePullRequestDiffState() {}, syncQuickAgentOptions() {} };
    vm.createContext(c);
    vm.runInContext(helpers + "\nconst REMOTE_HELPERS = window.TychoRemoteHelpers;", c);
    for (const name of ["ensureAgentDetail", "agentDetailGeneration", "findAgent", "applyResourceCatalog",
      "normalizeAgentResource", "normalizeProjectResource", "resourceClientKey", "mergeAgentActivity"]) {
      vm.runInContext(source(name), c);
    }

    const inFlight = c.ensureAgentDetail("agent", true);
    if (change) {
      c.applyResourceCatalog({ servers: [{ key: "local", local: true, agents: [stopped], projects: [] }] });
      assert.equal(c.findAgent("agent").running, false, "catalog commits the stop before detail completes");
    }
    release({ agent: { ...old, revision: responseRevision, run_count: 8, pid: 738,
      prompt: "Detail-only text", focus: { revision: 3 }, attachments: [{ id: "log" }] } });
    await inFlight;
    const detail = c.findAgent("agent");
    assert.equal(detail.running, newest || !change);
    assert.equal(detail.status, newest || !change ? "running" : "stopped");
    assert.equal(detail.revision, newest || !change ? responseRevision : catalogRevision);
    assert.equal(detail.prompt, "Detail-only text");
    assert.equal(detail.focus.revision, 3);
    assert.equal(detail.attachments[0].id, "log");
    if (change) assert.equal(state.agents[0].running, false, "a detail read does not mutate the list");
  }

  (async () => {
    await check({ responseRevision: "1", catalogRevision: "2" });
    await check({ responseRevision: "3", catalogRevision: "2", newest: true });
    await check({ responseRevision: "1", catalogRevision: "1" });
    await check({ responseRevision: "legacy", catalogRevision: "legacy", startRevision: "legacy" });
    await check({ responseRevision: "legacy", catalogRevision: "legacy", startRevision: "legacy", change: false });
  })().catch(error => { console.error(error); process.exitCode = 1; });
JS
out, err, status = Open3.capture3("node", "-e", script)
raise "Agent detail ordering regression failed: #{out}#{err}" unless status.success?

puts "remote_ui_agent_detail_order_test: ok"
