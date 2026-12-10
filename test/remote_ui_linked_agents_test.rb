# frozen_string_literal: true

require "open3"

module RemoteUILinkedAgentsTest
  module_function

  def run!
    script = <<~'JS'
      const assert = require("node:assert/strict");
      const fs = require("node:fs");
      const vm = require("node:vm");
      const source = fs.readFileSync(process.argv[1], "utf8");
      const context = { state: { agents: [], agentDetails: {} }, escapeHtml: String, escapeAttr: String,
        iconSvg: () => "", renderAgentRelationshipRow: (owner, ref, child) => `<a data-child="${child}">${ref.key}</a>` };
      vm.createContext(context);
      for (const name of ["findAgent", "linkedRelationshipChildKey", "linkedRelationshipRowData", "linkedAgentReferences", "resolvedAgentReference", "linkedAgentFlyoutGroups", "renderLinkedAgentSections", "renderLinkedAgentsFlyout", "renderLinkedAgentsToggle"]) {
        const start = source.indexOf(`function ${name}(`);
        const end = source.indexOf("\nfunction ", start + 1);
        assert(start >= 0 && end > start);
        vm.runInContext(source.slice(start, end), context);
      }
      const ref = (key, extra = {}) => ({ key, state: "active", connected: true, ...extra });
      const owner = { key: "owner", delegation: { parent: ref("parent"), children: [
        ref("idle", { status: "idle" }), ref("input", { status: "awaiting-input", owner: "user" }),
        ref("running", { status: "running" }), ref("archived", { state: "archived" }),
        ref("disconnected", { connected: false }), ref("both", { archived: true, connected: false }),
        ref("unknown", { state: "missing" }), ref("peer/shared"), ref("shared"), ref("idle"),
      ] } };
      context.state.agents = [{ key: "shared", archived: true }, { key: "idle", status: "idle" }];
      const groups = context.linkedAgentFlyoutGroups(owner);
      assert.equal(groups.current.map(e => e.reference.key).join(","), "parent,idle,input,running,unknown,peer/shared");
      assert.equal(groups.inactive.map(e => e.reference.key).join(","), "archived,disconnected,both,shared");
      const html = context.renderLinkedAgentsFlyout(owner);
      assert(html.includes("Archived or disconnected (4)"));
      const toggle = context.renderLinkedAgentsToggle(owner);
      assert(toggle.includes('<span class="linked-agents-count">6</span>'), "badge counts current linked agents only");
      assert(html.includes("10 agents"), "popover retains the total linked-agent count");
      assert(html.includes('data-child="owner"'), "parent control targets the owner child");
      assert(html.indexOf("peer/shared") < html.indexOf("<details"), "peer key must not resolve to local archived key");
      assert(!/<details[^>]*\sopen(?:\s|>)/.test(html), "history starts collapsed");
      assert.equal((html.match(/>idle<\/a>/g) || []).length, 1, "duplicate references render once");
      assert(html.includes('linked-agent-history:owner'), "view state uses owner identity");
      context.state.agents = [];
      context.state.agentDetails = { unrelated: { key: "unrelated", delegation: { children: [ref("idle", { state: "archived", archived: true })] } } };
      assert(context.linkedAgentFlyoutGroups(owner).current.some(e => e.reference.key === "idle"), "catalog failure must not hide idle linked children");
      assert.equal(context.renderLinkedAgentsFlyout({ key: "empty" }), "");
      const allOld = context.renderLinkedAgentsFlyout({ key: "old", delegation: { children: [ref("old-child", { connected: false })] } });
      assert(allOld.includes("Archived or disconnected (1)"));
      assert(context.renderLinkedAgentsToggle({ key: "old", delegation: { children: [ref("old-child", { connected: false })] } }).includes('<span class="linked-agents-count">0</span>'), "inactive-only links keep the badge control available with zero active agents");
      assert(!allOld.slice(0, allOld.indexOf("<details")).includes("Delegated agents"));
      context.state.agents = [
        { key: "owner", project_key: "child-project", delegation: { parent: ref("parent") } },
        { key: "parent", project_key: "parent-project", name: "Parent", status: "idle" },
      ];
      context.state.agentDetails = {};
      const projects = { "child-project": { name: "Child project" }, "parent-project": { name: "Parent project" } };
      context.findProject = key => projects[key];
      context.resourceServer = () => ({ key: "local", name: "Local", status: "online", local: true });
      context.agentRoleIcons = () => [];
      context.serverDisplayName = server => server.name;
      context.serverHealthLabel = server => server.status;
      context.serverDisconnected = () => false;
      context.startedProjectName = reference => projects[reference.project_key]?.name || reference.project_key || "";
      const start = source.indexOf("function linkedAgentsState(");
      const end = source.indexOf("\nfunction ", start + 1);
      vm.runInContext(source.slice(start, end), context);
      const middle = context.state.agents[0];
      const initial = context.linkedAgentsState(middle);
      projects["child-project"].name = "Renamed child project";
      const renamed = context.linkedAgentsState(middle);
      assert.notEqual(renamed, initial, "Started by row must track the focused child's project label");
      context.state.agents[1].updated_at = "unrelated activity";
      assert.equal(context.linkedAgentsState(middle), renamed, "unrelated activity must not change linked row state");
      console.log("linked-agent renderer: lifecycle, ownership, connection, identity, deduplication, missing catalog and empty groups passed");
    JS
    output, status = Open3.capture2e("node", "-e", script, File.expand_path("../lib/hq/remote_ui/assets/app.js", __dir__))
    raise output unless status.success?
    puts output
  end
end

RemoteUILinkedAgentsTest.run! if $PROGRAM_NAME == __FILE__
