# frozen_string_literal: true

require "open3"

module RemoteUIDelegationListsTest
  module_function

  def run!
    script = <<~'JS'
      const assert = require("node:assert/strict");
      const fs = require("node:fs");
      const vm = require("node:vm");
      const appPath = process.argv[1];
      const helperPath = process.argv[2];
      const source = fs.readFileSync(appPath, "utf8");
      const window = {};
      vm.runInNewContext(fs.readFileSync(helperPath, "utf8"), { window });
      function assertGrouping(helpers) {
        const agent = (key, updatedAt, parentKey) => ({
          key,
          name: key,
          updated_at: updatedAt,
          delegation: parentKey ? { parent: { key: parentKey } } : {},
        });
        const keys = (list) => list.map((item) => item.key).join(",");
        const flatten = (trees) => trees.flatMap((tree) => tree.entries.map((entry) => entry.agent));

        const nested = [
          agent("child-old", "2026-10-01T10:00:00Z", "parent-old"),
          agent("parent-old", "2026-10-01T09:00:00Z"),
          agent("parent-new", "2026-10-03T09:00:00Z"),
          agent("child-new", "2026-10-02T10:00:00Z", "parent-old"),
          agent("grandchild", "2026-10-04T10:00:00Z", "child-old"),
          agent("orphan", "2026-10-01T08:00:00Z", "missing-parent"),
        ];
        const trees = helpers.groupAgentsByDelegation(nested);
        const expected = "parent-new,parent-old,child-new,child-old,grandchild,orphan";
        if (keys(flatten(trees)) !== expected) {
          throw new Error(`delegation grouping order was ${keys(flatten(trees))}, expected ${expected}`);
        }
        const depths = trees.flatMap((tree) => tree.entries.map((entry) => `${entry.agent.key}:${entry.depth}`)).join(",");
        const expectedDepths = "parent-new:0,parent-old:0,child-new:1,child-old:1,grandchild:2,orphan:0";
        if (depths !== expectedDepths) {
          throw new Error(`delegation depths were ${depths}, expected ${expectedDepths}`);
        }
        if (trees[1].root.key !== "parent-old" || trees.length !== 3) {
          throw new Error(`delegation trees were not rooted per parent: ${trees.map((tree) => tree.root.key).join(",")}`);
        }

        const cycle = [
          agent("cycle-a", "2026-10-01T10:00:00Z", "cycle-b"),
          agent("cycle-b", "2026-10-01T11:00:00Z", "cycle-a"),
          agent("self", "2026-10-01T12:00:00Z", "self"),
        ];
        const cycleGrouped = flatten(helpers.groupAgentsByDelegation(cycle));
        if (cycleGrouped.length !== cycle.length || new Set(keys(cycleGrouped).split(",")).size !== cycle.length) {
          throw new Error(`delegation cycle dropped or duplicated agents: ${keys(cycleGrouped)}`);
        }

        const custom = helpers.groupAgentsByDelegation(
          [agent("a", "2026-10-01T10:00:00Z"), agent("b", "2026-10-02T10:00:00Z")],
          (left, right) => left.key.localeCompare(right.key)
        );
        if (keys(flatten(custom)) !== "a,b") {
          throw new Error(`delegation grouping ignored the supplied comparator: ${keys(custom)}`);
        }

        const visible = options => helpers.switcherDelegationEntries(nested, options);
        const visibleKeys = options => keys(visible(options).map(entry => entry.agent));
        assert.equal(visibleKeys({}), "parent-new,parent-old,orphan");
        const overrides = new Map([["parent-old", true]]);
        assert.equal(visibleKeys({ overrides }), "parent-new,parent-old,child-new,child-old,orphan");
        overrides.set("child-old", true);
        assert.equal(visibleKeys({ overrides }), expected);
        assert.equal(visible({ overrides })[1].childCount, 3);
        assert.equal(visibleKeys({ expanded: true }), expected);
        for (const match of ["parent-old", "child-new", "grandchild"]) {
          assert.equal(visibleKeys({ matches: new Set([match]) }), "parent-old,child-new,child-old,grandchild");
        }
        assert.equal(visibleKeys({ matches: new Set() }), "");
        assert.equal(visibleKeys({}), "parent-new,parent-old,orphan", "search does not change normal state");
        assert.equal(visibleKeys({ overrides }), expected, "search preserves explicit expansion");
        const collision = [agent("one", "", "unknown"), agent("two", "", "absent")];
        collision.forEach(item => item.name = "Same title");
        collision[1].server_key = "peer";
        assert.equal(helpers.switcherDelegationEntries([...collision, collision[0]]).length, 2);
        assert.equal(helpers.switcherDelegationEntries(cycle, { expanded: true }).length, 3);
        assert.equal(helpers.switcherDelegationEntries(nested.concat(agent("fresh", "", "parent-old")), { expanded: true }).length, 7);
      }
      assertGrouping(window.TychoRemoteHelpers);

      const parent = { key: "parent", name: "Zulu parent", status: "idle", running: false, server_key: "local", project_key: "web",
        updated_at: "2026-10-02T10:00:00Z" };
      const child = { key: "child", name: "Alpha child", status: "running", running: true, server_key: "local", project_key: "other",
        delegation: { parent: { key: "parent" } } };
      const other = { key: "other", name: "Beta root", status: "idle", running: false, server_key: "local", project_key: "web",
        updated_at: "2026-10-01T10:00:00Z" };
      const state = { agents: [child, other, parent], filters: { server: "", agents: "" }, agentSort: "agent_name_asc",
        projects: [{ key: "web", name: "Web" }, { key: "other", name: "Other" }],
        expandedAgentTreeKeys: new Set(), bulkArchiveMode: false, bulkArchiveSelection: new Set() };
      const context = {
        REMOTE_HELPERS: window.TychoRemoteHelpers,
        state,
        findAgent: key => state.agents.find(agent => agent.key === key),
        findProject: key => state.projects.find(project => project.key === key) || null,
        compareAgentProjectKeysForCurrentSort: (left, right) => left.localeCompare(right),
        agentProjectGroup: (projectKey, agents) => agents.length ? { projectKey, agents, matchPriority: 0 } : null,
        agentSortConfig: () => ({}),
        renderAgentGroupProjectTitle: (_key, name) => name,
        serverIdentityBadge: () => "",
        escapeAttr: value => String(value).replace(/&/g, "&amp;").replace(/\"/g, "&quot;"),
        escapeHtml: value => String(value),
        iconSvg: () => "<svg></svg>",
        agentListStatusIcon: agent => agent.running ? '<span class="agent-status-icon running"></span>' : "",
        agentIdentityIcon: () => '<span class="agent-identity-icon"></span>',
        resourceStaleClass: () => "",
        agentNameHtml: agent => agent.name,
        agentListSubtextHtml: () => "",
        agentStatusBadge: agent => `<span>${agent.status}</span>`,
        statusBadge: label => `<span>${label}</span>`,
        resourceIsStale: () => false,
        agentArchiveable: agent => !agent.running,
        titleFromKey: value => value,
        statusClass: () => "info",
      };
      vm.createContext(context);
      function extract(name) {
        const start = source.indexOf(`function ${name}(`);
        const end = source.indexOf("\nfunction ", start + 1);
        assert(start >= 0 && end > start, `missing ${name}`);
        vm.runInContext(source.slice(start, end), context);
      }
      ["currentAgents", "serverFilteredAgents", "compareAgentsBySort", "compareAgentsForCurrentSort",
        "rankMatchingAgents", "sortedAgentList", "sortedAgentTrees", "collapseDelegatedAgents",
        "renderAgentRow", "renderSelectableAgentRow", "renderAgentTree", "renderFlatAgentList",
        "renderGroupedAgentLedger", "renderAgentGroup", "serverFilteredProjects", "groupBy", "statusLabel",
        "agentProjectGroups"].forEach(extract);

      const collapsed = context.collapseDelegatedAgents([parent, child]);
      assert.deepEqual(Array.from(collapsed, agent => agent.key), ["parent"],
        "the shared collapse helper must emit exactly one parent for the delegation tree");
      assert.equal(collapsed[0].running, true,
        "the shared collapse helper must mark the parent running for Now");

      const trees = context.sortedAgentTrees("");
      assert.deepEqual(Array.from(trees, tree => tree.root.key), ["other", "parent"],
        "explicit sort must sort delegation roots, not lift a child above its parent");
      assert.equal(context.sortedAgentTrees("Alpha child")[0].root.key, "child",
        "search must keep a matching child directly reachable");

      state.agentSort = "project_asc";
      const projectGroups = context.agentProjectGroups("");
      const webGroup = projectGroups.find(group => group.projectKey === "web");
      const otherGroup = projectGroups.find(group => group.projectKey === "other");
      assert.equal(webGroup.agents.find(agent => agent.key === "parent")?.delegated_agents?.[0]?.key, "child",
        "project sorts must assign the complete cross-project delegation tree to the root project");
      assert.equal(webGroup.agents.find(agent => agent.key === "parent")?.delegated_running_count, 1,
        "cross-project running child must keep the parent count and Running state");
      assert.equal(otherGroup, undefined, "a delegated child must not create a separate project root");

      const html = context.renderFlatAgentList(trees, "");
      const parentRow = html.match(/<div class="agent-delegation-parent-row">([\s\S]*?)<\/div>\s*<div id="delegation-tree-parent"/)?.[1];
      assert.ok(parentRow, "the delegation tree must include the styled parent row");
      assert.match(parentRow.trim(), /^<button[^>]*data-open-agent="parent"[^>]*>[\s\S]*?<\/button>\s*<button[^>]*data-toggle-agent-tree="parent"[^>]*>[\s\S]*?<\/button>$/,
        "agent action and disclosure must be direct siblings inside the styled parent row");
      assert.match(html, /data-open-agent="parent"[^>]*aria-label="Open Zulu parent, Running"/,
        "a running child must give the parent a running row");
      assert.match(html, /delegated-running-count" aria-label="1 delegated agents running">1<\/span>/,
        "the badge must show and announce one running child");
      assert.match(html, /aria-controls="delegation-tree-parent" aria-expanded="false" aria-label="Show Zulu parent with 1 delegated agent"/);
      assert.match(html, /id="delegation-tree-parent" class="agent-delegation-children" hidden>[\s\S]*?data-open-agent="child"/);
      assert.match(html, /data-preserve-focus[^>]*data-state-key="delegation-tree-toggle:parent"/);

      state.expandedAgentTreeKeys.add("parent");
      const expanded = context.renderFlatAgentList(trees, "");
      assert.match(expanded, /data-toggle-agent-tree="parent"[^>]*aria-expanded="true" aria-label="Hide Zulu parent with 1 delegated agent"/,
        "rerender must restore the expanded disclosure state");
      assert.match(expanded, /class="agent-delegation-children">/,
        "rerender must leave expanded children visible");

      state.bulkArchiveMode = true;
      const bulk = context.renderGroupedAgentLedger(projectGroups, "");
      const selections = Array.from(bulk.matchAll(/data-select-agent="(parent|child)"/g), ([, key]) => key);
      assert.deepEqual(selections, ["parent", "child"],
        "bulk mode must retain selection controls for both parent and delegated child in grouped lists");
      assert.match(bulk, /data-toggle-agent-tree="parent"/,
        "bulk mode must keep a disclosure control to reach child selections");
      const nowRow = context.renderAgentRow(parent, { useStandardRow: true });
      assert.match(nowRow, /data-open-agent="parent"/, "Now standard rows must keep agent navigation in selection mode");
      assert.doesNotMatch(nowRow, /data-select-agent=/, "Now standard rows must not become archive checkboxes");
      const runningParentRow = context.renderAgentRow(parent, { useStandardRow: true, delegatedRunningCount: 2 });
      assert.match(runningParentRow, /delegated-running-count[^>]*>2<\/span>/,
        "standard rows must retain the delegated running count badge");
      const archiveChildRow = context.renderAgentRow(child, { archiveSelectable: true, selected: true, delegatedRunningCount: 1 });
      assert.match(archiveChildRow, /data-archive-delegate\b/,
        "archive rows must keep the separate delegate checkbox");
      assert.match(archiveChildRow, /delegated-running-count[^>]*>1<\/span>/,
        "archive rows must also retain the delegated running count badge");
      console.log("remote_ui_delegation_lists_test: grouping, sorts, search, running counts, disclosure and selection passed");
    JS

    app = File.expand_path("../lib/hq/remote_ui/assets/app.js", __dir__)
    helpers = File.expand_path("../lib/hq/remote_ui/assets/app_helpers.js", __dir__)
    output, status = Open3.capture2e("node", "-e", script, app, helpers)
    raise output unless status.success?

    puts output
  end
end

RemoteUIDelegationListsTest.run! if $PROGRAM_NAME == __FILE__
