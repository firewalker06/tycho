# frozen_string_literal: true

require "open3"

script = <<~'JS'
  const assert = require("node:assert/strict");
  const fs = require("node:fs");
  const vm = require("node:vm");
  const context = { window: {} };
  vm.createContext(context);
  vm.runInContext(fs.readFileSync(process.argv[1], "utf8"), context);
  const create = context.window.TychoRemoteHelpers.createChangeObservers;
  const observers = create();
  let first = { value: 1, label: "a" }, second = 0;
  const calls = [];
  const unsubscribe = observers.subscribe("first", () => first, () => calls.push("first"));
  observers.subscribe("second", () => second, () => calls.push("second"));
  observers.publish();
  assert.deepEqual(calls, [], "idle resources do not notify");
  first = { label: "a", value: 1 };
  observers.publish();
  assert.deepEqual(calls, [], "object key order is not a data change");
  first.value = 2;
  observers.publish(["second"]);
  assert.deepEqual(calls, [], "source scopes do not deliver other observers");
  observers.publish(); observers.publish();
  assert.deepEqual(calls, ["first"], "one delivery per changed value, including in-place updates");
  second = 1;
  observers.checkpoint(); observers.publish();
  assert.deepEqual(calls, ["first"], "a deliberate render consumes the same data");
  unsubscribe(); first.value = 3; observers.publish();
  assert.deepEqual(calls, ["first"], "unmounted observers stop receiving updates");

  let failed = false, attempts = 0;
  observers.subscribe("retry", () => failed, () => { if (++attempts === 1) throw Error("Transient view failure"); });
  failed = true;
  assert.throws(() => observers.publish(), /Transient/);
  observers.publish();
  assert.equal(attempts, 2, "failed delivery stays eligible for recovery");

  const app = fs.readFileSync(process.argv[2], "utf8");
  let route = { type: "tab", tab: "agents" }, renders = 0, chrome = 0;
  let activeAgent = null, mountedReview = false, selectedDiffVersion = 1;
  Object.assign(context, {
    REMOTE_HELPERS: context.window.TychoRemoteHelpers, reviewQueues: new Map(),
    state: { initialRouteLoaded: true, agents: [{ key: "one", name: "One" }], projects: [], servers: [{ key: "local", status: "online" }], lastUpdatedAt: new Date(), connection: "Connected", schedules: [], setup: {}, projectDetails: {}, pendingPullRequestContexts: {} },
    parseRoute: () => route, routeStateKey: r => JSON.stringify(r),
    focusedWorkspaceAgent: () => activeAgent, activityFields: a => a,
    els: { view: { querySelector: () => mountedReview } },
    selectedPullRequestId: () => "pr", agentPullRequestContentVersion: () => selectedDiffVersion,
    pendingConversationUpdate: () => null,
    preserveWorkspaceDuringPoll: () => route.type === "agentSummary",
    syncFocusedWorkspaceCatalog: () => chrome++,
    render: () => { renders++; }, syncComposerSubmissionSections: () => {},
    syncObservedPullRequest: () => { renders++; },
  });
  vm.runInContext(app.slice(app.indexOf("// Data readers keep their cadence"), app.indexOf("function applyResourceCatalog")), context);
  context.state.servers[0].retry_after_ms = 100;
  context.state.schedules.push({ key: "unrelated" });
  context.state.setup.counts = { agents: 10 };
  context.observeSurfaceChanges();
  assert.equal(renders, 0, "transport, schedules and setup do not invalidate Agents");
  context.state.agents[0].name = "Changed";
  context.observeSurfaceChanges({ activity: true });
  assert.equal(renders, 1, "activity reaches the list without waiting for a catalog refresh");
  context.observeSurfaceChanges();
  assert.equal(renders, 1);
  route = { type: "tab", tab: "schedules" };
  vm.runInContext("surfaceObservers.checkpoint()", context);
  context.state.agents[0].name = "Unrelated";
  context.observeSurfaceChanges({ activity: true });
  assert.equal(renders, 1, "agent activity does not invalidate Schedules");
  context.state.schedules[0].name = "Updated schedule";
  context.observeSurfaceChanges();
  assert.equal(renders, 2, "schedule changes reach Schedules");
  route = { type: "agentSummary", key: "one" };
  vm.runInContext("surfaceObservers.checkpoint()", context);
  context.state.setup.counts.agents++;
  context.observeSurfaceChanges();
  assert.equal(renders, 2, "deferred shell data cannot remount a retained reader");
  context.state.initialRouteLoaded = false;
  context.state.agents.push({ key: "cold" });
  context.observeSurfaceChanges();
  assert.equal(renders, 2, "cold route loading still owns its first render");
  context.state.initialRouteLoaded = true;
  activeAgent = { key: "one" }; mountedReview = true;
  vm.runInContext("surfaceObservers.checkpoint()", context);
  selectedDiffVersion++;
  context.observePullRequestChanges();
  assert.equal(renders, 3, "selected diff completion reaches its mounted surface");
  mountedReview = false;
  vm.runInContext("surfaceObservers.checkpoint()", context);
  selectedDiffVersion++;
  context.observePullRequestChanges();
  assert.equal(renders, 3, "diff completion cannot render a route without Review");
JS
out, err, status = Open3.capture3("node", "-e", script,
  File.expand_path("../lib/hq/remote_ui/assets/app_helpers.js", __dir__),
  File.expand_path("../lib/hq/remote_ui/assets/app.js", __dir__))
raise "Surface observers failed: #{out}#{err}" unless status.success?
puts "remote_ui_surface_observers_test: ok"
