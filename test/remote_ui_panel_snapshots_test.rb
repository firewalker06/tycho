# frozen_string_literal: true

require "open3"

module RemoteUIPanelSnapshotsTest
  module_function

  def run!
    script = <<~'JS'
      const assert = require("node:assert/strict");
      const fs = require("node:fs");
      const vm = require("node:vm");
      const source = fs.readFileSync("lib/hq/remote_ui/assets/app.js", "utf8");
      const state = { agentSummarySnapshots: new Map(), panelContentVersions: new Map(), conversations: { a: { loaded: true } } };
      let summary = { id: "run-1", content: "Saved Summary" };
      const c = { state, escapeAttr: String, agentSummaryDetail: () => summary, runSummaryNavigation: () => ({ previousId: "older" }) };
      vm.createContext(c);
      for (const [start, end] of [
        ["function displayedAgentSummary(", "\nfunction renderAgentSummaryView"],
        ["function panelContentAttributes(", "\nfunction preservedPollContentByKey"],
      ]) vm.runInContext(source.slice(source.indexOf(start), source.indexOf(end, source.indexOf(start))), c);
      const agent = { key: "a", run_count: 1, status: "success", attachments: [{ title: "Original" }] };
      const opened = c.displayedAgentSummary(agent);
      agent.run_count = 2; agent.status = "running"; agent.attachments[0].title = "Changed";
      summary = { id: "run-2", content: "New Summary" };
      assert.equal(c.displayedAgentSummary(agent), opened, "catalog and metadata changes must retain the selected snapshot");
      assert.equal(opened.agent.run_count, 1);
      assert.equal(opened.agent.attachments[0].title, "Original", "nested mutable catalog data must not leak into the snapshot");
      assert.equal(opened.summary.content, "Saved Summary");
      const selected = c.displayedAgentSummary(agent, "run-2");
      assert.equal(selected.summary.content, "New Summary", "deliberate run selection must read new data");
      state.agentSummarySnapshots.delete("a");
      assert.equal(c.displayedAgentSummary(agent, "run-2").agent.run_count, 2, "deliberate invalidation must accept latest totals");
      const first = c.panelContentAttributes("messages:a", "snapshot-1");
      assert.equal(c.panelContentAttributes("messages:a", "snapshot-1"), first);
      assert.notEqual(c.panelContentAttributes("messages:a", "snapshot-2"), first, "incremental delivery must change the content version");
      assert.equal(state.panelContentVersions.size, 1, "retain only the current content version per panel");
      const frames = []; let deliveries = 0;
      Object.assign(state, { agentSidePanels: new Map([["a", { open: ["summary", "pull-requests"], pullRequestId: "pr" }]]),
        pullRequestDiffs: { "a:pr": { snapshot_id: "saved" } }, prDiffExpandAll: {}, pullRequestDiffRenderReadyKey: "" });
      Object.assign(c, { window: { requestAnimationFrame: callback => (frames.push(callback), frames.length), cancelAnimationFrame: () => {} },
        parseRoute: () => ({ type: "agentSummary", key: "a" }), selectedPullRequestId: (_key, id) => id,
        pullRequestDiffKey: (key, id) => `${key}:${id}`, observePullRequestChanges: () => deliveries++ });
      const start = source.indexOf("function deferPullRequestDiffRender(");
      vm.runInContext(source.slice(start, source.indexOf("\nfunction resetPullRequestDiffRender", start)), c);
      assert(c.deferPullRequestDiffRender("a", "pr", "saved:expanded"));
      while (frames.length) frames.shift()();
      assert.equal(deliveries, 1, "a PR selected beside Summary must deliver deferred readiness to its observer");
      assert.equal(c.deferPullRequestDiffRender("a", "pr", "saved:expanded"), false);

    JS
    stdout, stderr, status = Open3.capture3("node", "-e", script, chdir: File.expand_path("..", __dir__))
    raise "panel snapshot regression failed: #{stdout}#{stderr}" unless status.success?

    puts "remote_ui_panel_snapshots_test: ok"
  end
end

RemoteUIPanelSnapshotsTest.run! if $PROGRAM_NAME == __FILE__
