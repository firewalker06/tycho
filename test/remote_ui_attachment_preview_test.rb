# frozen_string_literal: true

require "open3"
require "tempfile"

module RemoteUIAttachmentPreviewTest
  module_function

  ROOT = File.expand_path("..", __dir__)

  def run!
    Tempfile.create(["tycho-attachment-preview", ".js"]) do |script|
      script.write(<<~'JS')
        const fs = require("fs");
        const vm = require("vm");
        const source = fs.readFileSync("lib/hq/remote_ui/assets/app.js", "utf8");
        const start = source.indexOf("const CONTENT_PANELS");
        const end = source.indexOf("\nfunction renderSummaryAttachmentList", start);
        const agent = { key: "a", run_count: 1, current_run_id: "run-1", attachments: [{ id: "one" }, { id: "two" }] };
        let route = { type: "agentSummary", key: "a", summaryId: "summary-1" };
        let wide = true;
        let pending = [];
        let renders = 0;
        let navigation;
        let summary = { id: "summary-1", runNumber: 1, createdAt: "today" };
        const context = {
          state: { agentFocusSnapshots: new Map(), summaryAttachmentPreview: null, attachmentDetails: {}, agentSidePanels: new Map([[agent.key, { open: ["focus", "summary"] }]]), prDiffFullViewMode: {} },
          window: { matchMedia: () => ({ matches: wide }) },
          document: { querySelector: () => null, querySelectorAll: () => [] },
          parseRoute: () => route,
          sideConversationState: (value) => context.state.agentSidePanels.get(value.key),
          findAgent: (key) => key === agent.key ? agent : null,
          agentAttachments: (value) => value.attachments,
          attachmentId: (value) => value.id,
          agentSummaryDetail: () => summary,
          navigate: (value) => { navigation = value; },
          closeSummaryAttachmentMenus: () => {},
          render: () => { renders += 1; },
          ensureAttachment: (id) => new Promise((resolve, reject) => pending.push({ id, resolve, reject })),
          attachmentFormat: () => "markdown",
        };
        vm.runInNewContext(source.slice(start, end), context);
        function assert(value, message) { if (!value) throw new Error(message); }
        function complete(request, value) { context.state.attachmentDetails[request.id] = value; request.resolve(); }
        async function main() {
          const keys = (width, hidden = [], order = ["conversation", "summary", "preview"]) =>
            Array.from(context.contentPanelsForWidth(width, new Set(hidden), order), panel => panel.key).join(" ");
          assert(keys(1284) === "conversation summary preview", "Three panel fit boundary is wrong");
          assert(keys(1283) === "summary preview", "Constrained width squeezed three panels");
          assert(keys(952) === "summary preview", "Two detail panels and the vertical strip should fit at their boundary");
          assert(keys(951) === "preview", "Two detail panels and the vertical strip were squeezed below their minimum");
          assert(keys(892, [], ["summary", "preview", "conversation"]) === "conversation preview", "Newly requested Conversation was lost");
          assert(keys(891, [], ["summary", "preview", "conversation"]) === "conversation", "Newly requested panel must survive a one-panel limit");
          assert(keys(2200, ["summary"]) === "conversation preview", "Wide layout ignored a hidden panel");
          const focusPanels = vm.runInContext("FOCUS_CONTENT_PANELS", context);
          const focusKeys = (width, hidden = [], order = ["focus", "conversation"]) =>
            Array.from(context.contentPanelsForWidth(width, new Set(hidden), order, focusPanels), panel => panel.key).join(" ");
          assert(focusKeys(832) === "conversation focus", "Focus must use the shared two-panel fit boundary");
          assert(focusKeys(831) === "conversation", "Default Focus must not displace a narrow Conversation");
          assert(focusKeys(831, [], ["conversation", "focus"]) === "focus", "An explicit Focus request must survive width limits");
          assert(focusKeys(2200, ["focus"]) === "conversation", "A manually closed Focus must stay closed on wide views");
          context.state.agentFocusPanels = new Map();
          context.reconcileAgentFocusPanel({ key: "focus-agent", focus: { sections: [] } }, true);
          context.reconcileAgentFocusPanel({ key: "focus-agent", focus: { sections: [{ items: [] }] } }, true);
          assert(context.state.agentFocusPanels.get("focus-agent").hiddenPanels.has("focus"), "Late Focus must not auto-open after an empty detail read");
          context.reconcileAgentFocusPanel({ key: "other-agent", focus: { sections: [{ items: [] }] } }, true);
          assert(!context.state.agentFocusPanels.get("other-agent").hiddenPanels.has("focus"), "Existing Focus must be eligible for its wide entry default");

          const first = context.openSummaryAttachmentPreview("one", "a");
          const second = context.openSummaryAttachmentPreview("two", "a");
          assert(context.state.agentSidePanels.get("a").open.join(" ") === "summary attachment", "Attachment must replace the third peer and retain its source");
          const beforeStale = renders;
          complete(pending[0], { id: "one", agent_key: "a" });
          await first;
          assert(renders === beforeStale && context.state.summaryAttachmentPreview.id === "two", "A slow previous attachment replaced current selection");
          complete(pending[1], { id: "two", agent_key: "a" });
          await second;
          assert(!context.state.summaryAttachmentPreview.loading, "Current selection never completed");
          agent.run_count += 1;
          context.reconcileSummaryAttachmentPreview();
          assert(context.state.summaryAttachmentPreview.id === "two", "A run-count update cleared the selected attachment");
          agent.current_run_id = "run-2";
          context.reconcileSummaryAttachmentPreview();
          assert(context.state.summaryAttachmentPreview === null, "New run retained stale attachment");

          const wrongOwner = context.openSummaryAttachmentPreview("one", "a");
          complete(pending[2], { id: "one", agent_key: "b" });
          await wrongOwner;
          assert(context.state.summaryAttachmentPreview.error.includes("not part"), "Cross-agent metadata was displayed");
          route = { type: "agentSummary", key: "a", summaryId: "summary-2" };
          context.reconcileSummaryAttachmentPreview();
          assert(context.state.summaryAttachmentPreview === null, "Run navigation retained stale attachment");

          const missing = context.openSummaryAttachmentPreview("one", "a");
          complete(pending[3], null);
          await missing;
          assert(context.state.summaryAttachmentPreview.error.includes("not found"), "404 metadata has no visible error");
          agent.attachments = [{ id: "two" }];
          context.reconcileSummaryAttachmentPreview();
          assert(context.state.summaryAttachmentPreview === null, "Deleted attachment retained stale preview");

          const failed = context.openSummaryAttachmentPreview("two", "a");
          pending[4].reject(new Error("Authentication required"));
          await failed;
          assert(context.state.summaryAttachmentPreview.error === "Authentication required", "Authorization error was hidden");
          wide = false;
          context.reconcileSummaryAttachmentPreview();
          assert(context.state.summaryAttachmentPreview.id === "two", "Resize cleared the selected preview");
          context.state.summaryAttachmentPreview = null;
          const narrow = context.openSummaryAttachmentPreview("two", "a", "focus");
          complete(pending[5], { id: "two", agent_key: "a" });
          await narrow;
          assert(!navigation && context.state.summaryAttachmentPreview.id === "two", "Narrow screen must keep the source and attachment in the workspace");
          assert(context.state.agentSidePanels.get("a").open.join(" ") === "focus attachment", "Focus must occupy panel two on narrow screens");
          wide = true;
          route = { type: "agentSummary", key: "a", summaryId: "summary-2" };
          const navigating = context.openSummaryAttachmentPreview("two", "a");
          route = { type: "agentSummary", key: "b" };
          context.reconcileSummaryAttachmentPreview();
          const beforeNavigation = renders;
          assert(context.state.agentSidePanels.get("a").open.join(" ") === "summary", "Agent navigation must remove the retired preview peer");
          complete(pending[6], { id: "two", agent_key: "a" });
          await navigating;
          assert(context.state.summaryAttachmentPreview === null && renders === beforeNavigation, "A completed request reopened a preview after agent navigation");
        }
        main().catch((error) => { console.error(error); process.exit(1); });
      JS
      script.flush
      out, err, status = Open3.capture3("node", script.path, chdir: ROOT)
      raise "Attachment preview state regression failed:\n#{out}#{err}" unless status.success?
    end
    puts "remote_ui_attachment_preview_test: ok"
  end
end

RemoteUIAttachmentPreviewTest.run! if $PROGRAM_NAME == __FILE__
