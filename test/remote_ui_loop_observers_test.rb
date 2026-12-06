# frozen_string_literal: true

require "open3"

script = <<~'JS'
  const assert = require("node:assert/strict"), fs = require("node:fs"), vm = require("node:vm");
  const app = fs.readFileSync(process.argv[2], "utf8");
  function fixture(scheduled) {
    let route = { type: "agentLoop", key: "one" };
    const agent = { key: "one", name: "Loop fixture", server_key: "local", running: !scheduled,
      status: scheduled ? "idle" : "running", schedule_key: scheduled ? "own" : null };
    const state = { initialRouteLoaded: true, agents: [agent, { key: "other", running: false }],
      schedules: [{ key: "other", name: "Other" }, ...(scheduled ? [{ key: "own", name: "Own" }] : [])],
      projectDetails: {}, pendingPullRequestContexts: {} };
    const deliveries = [];
    const c = { window: {}, state, reviewQueues: new Map(), parseRoute: () => route,
      routeStateKey: r => JSON.stringify(r), findAgent: key => state.agents.find(a => a.key === key),
      preserveWorkspaceDuringPoll: () => route.type === "agentSummary", focusedWorkspaceAgent: () => null,
      syncFocusedWorkspaceCatalog() {}, syncComposerSubmissionSections() {}, syncObservedPullRequest() {},
      render: () => deliveries.push({ running: c.agentIsRunning(agent), schedule: c.scheduleForAgent(agent)?.key }),
    };
    vm.createContext(c);
    vm.runInContext(fs.readFileSync(process.argv[1], "utf8"), c);
    c.REMOTE_HELPERS = c.window.TychoRemoteHelpers;
    for (const [start, end] of [["function scheduleForAgent(", "\nfunction scheduledAgentIconStatusClass"],
      ["function agentIsRunning(", "\nfunction shouldOpenSummaryForSucceededAgent"]]) {
      const a = app.indexOf(start); vm.runInContext(app.slice(a, app.indexOf(end, a)), c);
    }
    vm.runInContext(app.slice(app.indexOf("// Data readers keep their cadence"), app.indexOf("function applyResourceCatalog")), c);
    return { c, state, agent, deliveries, route: value => { route = value; vm.runInContext("surfaceObservers.checkpoint()", c); } };
  }
  const stopped = fixture(false);
  stopped.agent.running = false; stopped.agent.status = "idle";
  stopped.c.observeSurfaceChanges({ activity: true });
  assert.equal(stopped.deliveries.length, 1, "Loop must receive agent stop from activity without waiting for a catalog read");
  assert.equal(stopped.deliveries[0].running, false);
  stopped.c.observeSurfaceChanges();
  assert.equal(stopped.deliveries.length, 1, "the following catalog read must not repeat the same delivery");
  stopped.state.agents[1].running = true;
  stopped.state.schedules[0].name = "Unrelated change";
  stopped.c.observeSurfaceChanges(); stopped.c.observeSurfaceChanges({ activity: true });
  assert.equal(stopped.deliveries.length, 1, "unrelated agents and schedules must not invalidate Loop");

  const removed = fixture(true);
  removed.state.schedules = removed.state.schedules.filter(s => s.key !== "own");
  removed.c.observeSurfaceChanges();
  assert.equal(removed.deliveries.length, 1, "Loop must receive removal of its matching schedule");
  assert.equal(removed.deliveries[0].schedule, undefined);
  assert.equal(removed.agent.schedule_key, "own", "stale agent schedule metadata must not hide actual schedule removal");
  removed.state.schedules.push({ key: "new-unrelated", name: "New unrelated schedule" });
  removed.c.observeSurfaceChanges();
  assert.equal(removed.deliveries.length, 1);
  removed.agent.name = "Updated Loop fixture";
  removed.c.observeSurfaceChanges({ activity: true });
  assert.equal(removed.deliveries.length, 2, "relevant agent metadata still reaches the mounted form");
  removed.route({ type: "agentSummary", key: "one" });
  removed.agent.running = true; removed.agent.status = "running";
  removed.c.observeSurfaceChanges({ activity: true }); removed.c.observeSurfaceChanges();
  assert.equal(removed.deliveries.length, 2, "Loop changes must not remount another reader");
JS
out, err, status = Open3.capture3("node", "-e", script,
  File.expand_path("../lib/hq/remote_ui/assets/app_helpers.js", __dir__),
  ENV.fetch("TYCHO_REMOTE_UI_LOOP_ASSET", File.expand_path("../lib/hq/remote_ui/assets/app.js", __dir__)))
raise "Loop observer regression failed: #{out}#{err}" unless status.success?
puts "remote_ui_loop_observers_test: ok"
