# frozen_string_literal: true

require "open3"

script = <<~'JS'
  const assert = require("node:assert/strict");
  const fs = require("node:fs");
  const vm = require("node:vm");
  const app = fs.readFileSync("lib/hq/remote_ui/assets/app.js", "utf8");
  const helpers = fs.readFileSync("lib/hq/remote_ui/assets/app_helpers.js", "utf8");
  const source = name => app.match(new RegExp(`^(?:async )?function ${name}\\([^]*?^}`, "m"))[0];

  async function check({ responseRevision, catalogRevision, responseState, catalogState, newest = false, change = true, serverKey = "local" }) {
    const key = serverKey === "local" ? "agent" : `${serverKey}/agent`;
    const old = { key, server_key: serverKey, running: true, status: "running", revision: "1", state_revision: "1000000000000000001", name: "Agent" };
    const stopped = { ...old, running: false, status: "stopped", revision: catalogRevision, state_revision: catalogState, last_exit_code: 143 };
    const state = { agents: [old], agentDetails: { [key]: old }, servers: [], activityAgents: new Map(),
      activityReadyServerKeys: new Set(), archivedAgentKeys: new Set(), archivedAgentCatalogConfirmedKeys: new Set(),
      agentDetailGenerations: new Map(), agentDetailRequestSequences: new Map(), filters: {}, projectDetails: {} };
    let release;
    const c = { state, window: {}, apiGet: () => new Promise(resolve => { release = resolve; }),
      reconcileOptimisticPromptQueue() {}, reconcilePromptSubmissions() {},
      prunePullRequestDiffState() {}, syncQuickAgentOptions() {}, syncUnreadAlert() {} };
    vm.createContext(c);
    vm.runInContext(helpers + "\nconst REMOTE_HELPERS = window.TychoRemoteHelpers;", c);
    vm.runInContext(app.match(/const AGENT_ACTIVITY_FIELDS = \[[^]*?\];/)[0], c);
    for (const name of ["preferNewerAgentActivity", "activityFields", "mergeAgentActivityFields", "mergeAgentDelegation",
      "applyAgentActivity", "upsertAgent", "ensureAgentDetail", "agentDetailGeneration", "findAgent", "applyResourceCatalog",
      "normalizeAgentResource", "normalizeProjectResource", "resourceClientKey", "mergeAgentActivity"]) {
      vm.runInContext(source(name), c);
    }

    const catalog = agent => ({ servers: [{ key: serverKey, local: serverKey === "local", ready: true,
      agents: [{ ...agent, key: "agent" }], projects: [] }] });
    const inFlight = c.ensureAgentDetail(key, true);
    if (change) {
      c.applyResourceCatalog(catalog(stopped));
      assert.equal(c.findAgent(key).running, false, "catalog commits the stop before detail completes");
    }
    release({ agent: { ...old, revision: responseRevision, state_revision: responseState, run_count: 8, pid: 738,
      prompt: "Detail-only text", focus: { revision: 3 }, attachments: [{ id: "log" }] } });
    await inFlight;
    const detail = c.findAgent(key);
    assert.equal(detail.running, newest || !change);
    assert.equal(detail.status, newest || !change ? "running" : "stopped");
    assert.equal(detail.revision, newest || !change ? responseRevision : catalogRevision);
    assert.equal(detail.state_revision, newest || !change ? responseState : catalogState);
    assert.equal(detail.prompt, "Detail-only text");
    assert.equal(detail.focus.revision, 3);
    assert.equal(detail.attachments[0].id, "log");
    if (change) assert.equal(state.agents[0].running, newest, "a newer detail projects lifecycle fields into the list");
    if (newest) {
      assert.equal(state.agents[0].prompt, undefined, "detail-only fields stay out of the list");
      c.applyAgentActivity(catalog(stopped), 1);
      assert.equal(c.findAgent(key).running, true, "delayed fallback activity does not reset newer detail");
      assert.equal(state.agents[0].running, true, "delayed activity does not reset the list");
      c.applyResourceCatalog(catalog(stopped));
      assert.equal(c.findAgent(key).running, true, "a retained older catalog does not reset newer detail");
      assert.equal(state.agents[0].running, true, "a retained older catalog does not reset the list");
      c.upsertAgent({ ...stopped, prompt: "Fresh command detail" });
      assert.equal(c.findAgent(key).running, true, "a late mutation projection preserves the newer lifecycle");
      assert.equal(c.findAgent(key).prompt, "Fresh command detail");
      const later = { ...stopped, state_revision: "1000000000000000004" };
      c.applyAgentActivity(catalog(later), 2);
      assert.equal(c.findAgent(key).running, false, "genuinely later activity applies");
      assert.equal(state.agents[0].state_revision, later.state_revision);
      assert.equal(c.findAgent(key).prompt, "Fresh command detail");
    }
    if (serverKey !== "local") {
      c.applyAgentActivity(catalog({ ...stopped, running: true, status: "running" }), 1);
      assert.equal(c.findAgent(key).running, true, "an unversioned peer can still start");
      c.applyAgentActivity(catalog(stopped), 2);
      assert.equal(c.findAgent(key).running, false, "an unversioned peer can still stop");
      assert.equal(c.findAgent(key).prompt, "Detail-only text");
    }
  }

  (async () => {
    const old = "1000000000000000001";
    const stopped = "1000000000000000002";
    const restarted = "1000000000000000003";
    await check({ responseRevision: "9", catalogRevision: "2", responseState: old, catalogState: stopped });
    await check({ responseRevision: "1", catalogRevision: "2", responseState: restarted, catalogState: stopped, newest: true });
    await check({ responseRevision: "9", catalogRevision: "2", responseState: stopped, catalogState: stopped });
    await check({ responseRevision: "9", catalogRevision: "2", responseState: null, catalogState: null, serverKey: "peer" });
    await check({ responseRevision: "legacy", catalogRevision: "legacy", change: false });
  })().catch(error => { console.error(error); process.exitCode = 1; });
JS
out, err, status = Open3.capture3("node", "-e", script)
raise "Agent detail ordering regression failed: #{out}#{err}" unless status.success?

puts "remote_ui_agent_detail_order_test: ok"
