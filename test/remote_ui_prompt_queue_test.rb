# frozen_string_literal: true

require "open3"

module RemoteUIPromptQueueTest
  module_function

  ROOT = File.expand_path("..", __dir__)
  APP_PATH = File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js")
  CSS_PATH = File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css")

  def run!
    script = <<~'JAVASCRIPT'
      const fs = require("fs");
      const vm = require("vm");
      const source = fs.readFileSync(process.argv[1], "utf8");
      const styles = fs.readFileSync(process.argv[2], "utf8");

      function extractFunction(name) {
        const start = source.indexOf(`function ${name}`);
        if (start < 0) throw new Error(`missing ${name}`);
        const opening = source.indexOf("{", source.indexOf(")", start));
        let depth = 0;
        let quote = "";
        let escaped = false;
        for (let index = opening; index < source.length; index += 1) {
          const char = source[index];
          if (quote) {
            if (escaped) escaped = false;
            else if (char === "\\") escaped = true;
            else if (char === quote) quote = "";
            continue;
          }
          if (["'", '"', "`"].includes(char)) {
            quote = char;
            continue;
          }
          if (char === "{") depth += 1;
          if (char === "}" && --depth === 0) return source.slice(start, index + 1);
        }
        throw new Error(`unterminated ${name}`);
      }

      const context = {
        escapeAttr: (value) => String(value),
        escapeHtml: (value) => String(value).replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;"),
        renderMarkdown: (value) => `<markdown>${value}</markdown>`,
        statusBadge: (label) => `<badge>${label}</badge>`,
        titleFromKey: (value) => String(value),
        truncate: (value, max) => String(value).length <= max ? String(value) : `${String(value).slice(0, max - 1)}…`,
        iconSvg: (name) => `<svg data-icon="${name}"></svg>`,
        attachmentTarget: (attachment) => attachment?.url || attachment?.path || attachment?.blob_path || "",
        attachmentHref: (attachment) => /^https?:/.test(String(attachment?.url || "")) ? attachment.url : attachment?.blob_path || "",
        URL,
      };
      vm.createContext(context);
      vm.runInContext(`${extractFunction("queueEligibilityText")}\n${extractFunction("renderQueueEligibilityTime")}\n${extractFunction("updateQueueEligibilityLabels")}`, context);
      vm.runInContext(extractFunction("renderQueueWorkAttachments"), context);
      Object.assign(context, {
        primaryConversationBlock: () => true,
        circuitBreakerRecoveryConversationBlock: () => false,
        renderCircuitBreakerRecoveryConversationBlock: () => "circuit-breaker",
        systemEventBlock: (block) => block?.metadata?.delegation_callback === true,
        renderSystemEventBlock: () => "delegation-callback",
        queueReadConversationBlock: (block) => block?.metadata?.queue_read === true,
        renderQueueReadConversationBlock: () => "read-queue",
        renderMessage: () => "message",
        renderMessageGroup: () => "group",
        blockStateToken: () => "state",
      });
      vm.runInContext(`${extractFunction("renderConversationBlocks")}\nthis.renderConversationBlocks = renderConversationBlocks;`, context);
      vm.runInContext(`${extractFunction("renderPromptQueueEntry")}\n${extractFunction("parseDelegatedAgentReply")}\n${extractFunction("delegatedAgentReportPayload")}\n${extractFunction("renderDelegatedAgentReply")}\n${extractFunction("renderDelegatedAgentReport")}\n${extractFunction("renderDelegatedAgentRecovery")}\n${extractFunction("renderDelegatedAgentReportInquiry")}\n${extractFunction("renderDelegatedAgentReportInquiryField")}\n${extractFunction("delegatedAgentReportStatusLabel")}\n${extractFunction("delegatedAgentReportAttachments")}\n${extractFunction("renderDelegatedAgentReportAttachment")}\n${extractFunction("blockStateToken")}\n${extractFunction("queueReadConversationBlock")}\n${extractFunction("renderQueueReadConversationBlock")}\n${extractFunction("circuitBreakerRecoveryConversationBlock")}\n${extractFunction("renderCircuitBreakerRecoveryConversationBlock")}\nthis.renderPromptQueueEntry = renderPromptQueueEntry;\nthis.parseDelegatedAgentReply = parseDelegatedAgentReply;\nthis.renderDelegatedAgentRecovery = renderDelegatedAgentRecovery;\nthis.renderQueueReadConversationBlock = renderQueueReadConversationBlock;\nthis.renderCircuitBreakerRecoveryConversationBlock = renderCircuitBreakerRecoveryConversationBlock;`, context);

      const combinedCallback = context.renderConversationBlocks([{
        kind: "message", role: "user", content: "Delegated result",
        metadata: { delegation_callback: true, queue_read: true },
      }]);
      if (combinedCallback !== "delegation-callback") {
        throw new Error("a delivered queue callback must use the delegation callback presentation");
      }

      const now = Date.parse("2026-10-28T03:00:00Z");
      const relativeCases = [
        [1, "in 1 second"], [30000, "in 30 seconds"],
        [59000, "in 59 seconds"], [60000, "in 1 minute"],
        [60001, "in 1 minute"], [90000, "in 2 minutes"],
        [300000, "in 5 minutes"], [300001, "in 5 minutes"],
        [3600000, "in 1 hour"], [86400000, "in 1 day"],
        [0, "now"], [-30000, "now"],
      ];
      relativeCases.forEach(([delta, expected]) => {
        const actual = context.queueEligibilityText(new Date(now + delta).toISOString(), now);
        if (actual !== expected) throw new Error(`relative queue time for ${delta}: ${actual}`);
      });
      [undefined, null, "", "bad-date", "2026-99-99T00:00:00Z"].forEach((value) => {
        if (context.queueEligibilityText(value, now) !== "Queue time unavailable") throw new Error(`invalid queue date ${value}`);
      });
      if (context.queueEligibilityText("2026-10-28T03:00:00Z", NaN) !== "Queue time unavailable") throw new Error("invalid queue clock");
      const element = { dataset: { queueEligibleAt: new Date(now + 30000).toISOString() }, textContent: "stale" };
      context.document = { querySelectorAll: () => [element] };
      context.updateQueueEligibilityLabels(now);
      if (element.textContent !== "in 30 seconds") throw new Error("queue clock did not refresh without a new activity revision");
      context.updateQueueEligibilityLabels(now + 30000);
      if (element.textContent !== "now") throw new Error("queue clock did not cross the due boundary");
      context.updateQueueEligibilityLabels(now + 60000);
      if (element.textContent !== "now") throw new Error("past queue time became negative");

      context.Date = class extends Date { static now() { return now; } };
      const agent = { key: "queue-agent" };
      const legacy = context.renderPromptQueueEntry(agent, { id: "legacy", prompt: "Queued before state" }, 0);
      if (!legacy.includes("Message · Queued</span>") || legacy.includes('data-edit-queued-prompt="legacy" data-agent-key="queue-agent" disabled') ||
          legacy.includes('data-delete-queued-prompt="legacy" data-agent-key="queue-agent" disabled')) {
        throw new Error("state-less queued entries must keep enabled edit and delete controls");
      }

      const delayed = context.renderPromptQueueEntry(agent, {
        id: "delayed", prompt: "Continue later", source: "internal_continuation", state: "queued",
        not_before: "2026-09-20T01:02:03.000000Z"
      }, 0);
      if (!delayed.includes('data-queue-eligible-at="2026-09-20T01:02:03.000000Z"') || !delayed.includes("now") ||
          delayed.includes('data-edit-queued-prompt="delayed" data-agent-key="queue-agent" disabled') ||
          delayed.includes('data-delete-queued-prompt="delayed" data-agent-key="queue-agent" disabled')) {
        throw new Error("delayed entries must show relative eligibility and retain edit/delete controls");
      }

      const claimed = context.renderPromptQueueEntry(agent, { id: "claimed", prompt: "Already claimed", state: "dispatching" }, 0);
      if (!claimed.includes("Message · Dispatching</span>") || !claimed.includes('data-edit-queued-prompt="claimed" data-agent-key="queue-agent" disabled') ||
          !claimed.includes('data-delete-queued-prompt="claimed" data-agent-key="queue-agent" disabled')) {
        throw new Error("claimed queue entries must keep edit and delete controls disabled");
      }
      const inProgress = context.renderPromptQueueEntry(agent, { id: "open-work", prompt: "Open work", state: "in_progress" }, 0);
      if (!inProgress.includes("Message · In progress</span>")) {
        throw new Error("open queue work must remain visibly in progress after delivery");
      }

      const callback = context.renderPromptQueueEntry(agent, {
        id: "callback", prompt: "Delegated report", state: "queued", source: "delegation_callback",
        authority: { owner: "parent", generation: 3 }
      }, 0);
      if (!callback.includes("Delegated reply · Queued · parent authority v3") ||
          callback.includes("Edit") || callback.includes("Delete")) {
        throw new Error("delegated replies must expose captured authority without edit or delete controls");
      }

      const delegatedPayload = `Delegated agent reports:\n${JSON.stringify({ type: "delegated_agent_reports", reports: [
        { agent: { name: "Success child" }, status: "success", summary: "## Finished\n\n[Build](https://example.test/build)", attachments: [{ type: "file", title: "Build", url: "https://example.test/build", description: "Verified output", mime_type: "text/html" }] },
        { agent: { name: "Sleep recovery child" }, status: "stopped", summary: "Stopped due to overusing sleep-like commands", recovery: { type: "sleep_circuit_breaker", incident_id: "incident-1", expected_safety_behavior: true, state: "scheduled", not_before: "2026-09-20T08:34:43.000000Z", delay_seconds: 60, parent_action: "none", cancels_on: ["manual_prompt", "ownership_change"] } },
        { agent: { agent_key: "needs-input" }, status: "input_required", summary: "Waiting.", inquiry: { message: "Choose a release target.", fields: [{ key: "target", label: "Target <script>", description: "Where to deploy", input_type: "select", options: ["Staging", "<Production>"] }] }, attachments: [{ title: "Unsafe", url: "javascript:alert(1)" }, { title: "Credentials", url: "https://user:secret@example.test/private" }] },
        { agent: { name: "Partial child" }, status: "partial", summary: "Partial result." },
        { agent: { name: "Failed child" }, status: "failed", summary: "Failed result." },
        { agent: { name: "Blocked child" }, status: "blocked", summary: "Blocked result." },
        { agent: { name: "Stopped child" }, status: "stopped", summary: "Stopped result." },
        { agent: { name: "Quiet child" }, status: "no_action_needed", summary: "No action." },
      ] })}`;
      const renderedDelegated = context.renderPromptQueueEntry(agent, {
        id: "delegated", prompt: delegatedPayload, state: "queued", source: "delegation_callback"
      }, 0);
      if (!renderedDelegated.includes("Success child") || !renderedDelegated.includes("Input required") ||
          !renderedDelegated.includes("Choose a release target.") || !renderedDelegated.includes("Partial") ||
          !renderedDelegated.includes("Failed") || !renderedDelegated.includes("Blocked") ||
          !renderedDelegated.includes("Stopped") || !renderedDelegated.includes("No action needed") ||
          !renderedDelegated.includes("Expected safety recovery") ||
          !renderedDelegated.includes("This is expected safety behavior") ||
          !renderedDelegated.includes("Automatic recovery is scheduled") ||
          !renderedDelegated.includes("Parent action</dt><dd>None while scheduled") ||
          !renderedDelegated.includes("Relative delay</dt><dd>60 seconds") ||
          !renderedDelegated.includes("manual prompt or ownership change cancels automatic recovery") ||
          !renderedDelegated.includes("incident-1") ||
          !renderedDelegated.includes("Target &lt;script&gt;") || !renderedDelegated.includes("&lt;Production&gt;") ||
          !renderedDelegated.includes("File · text/html") || !renderedDelegated.includes("Verified output") ||
          renderedDelegated.includes("javascript:alert") || renderedDelegated.includes("user:secret") ||
          renderedDelegated.includes("Edit") || renderedDelegated.includes("Delete")) {
        throw new Error("delegated report payload was not safely rendered as readable content");
      }

      const configuredHeading = context.renderPromptQueueEntry(agent, {
        id: "configured-heading", prompt: "Customized transport heading\nnot JSON", state: "queued", source: "delegation_callback",
        message_metadata: { delegation_reports: [{ agent: { name: "Configured child" }, status: "success", summary: "Structured metadata survives." }] }
      }, 0);
      if (!configuredHeading.includes("Configured child") || configuredHeading.includes("Customized transport heading")) {
        throw new Error("delegated report metadata must render independently of its editable transport heading");
      }

      const suppressedRecovery = context.renderDelegatedAgentRecovery({
        type: "sleep_circuit_breaker", incident_id: "incident-loop", expected_safety_behavior: true,
        state: "suppressed", parent_action: "required", reason: "recovery_loop",
        cancels_on: ["manual_prompt", "ownership_change"],
      });
      if (!suppressedRecovery.includes('data-recovery-state="suppressed"') ||
          !suppressedRecovery.includes("Automatic recovery is suppressed") ||
          !suppressedRecovery.includes("Parent action</dt><dd>Required") ||
          !suppressedRecovery.includes("recovery_loop") || !suppressedRecovery.includes("incident-loop")) {
        throw new Error("non-scheduled recovery states must require parent action and expose the reason");
      }

      const legacyPayload = `Delegated agent report:\n${JSON.stringify({ type: "delegated_agent_report", agent: { name: "Legacy child" }, status: "succeeded", summary: "Legacy result." })}`;
      if (!context.renderPromptQueueEntry(agent, { id: "legacy-report", prompt: legacyPayload, source: "delegation_callback" }, 0).includes("Legacy child")) {
        throw new Error("legacy delegated report shape was not parsed");
      }
      const malformed = context.renderPromptQueueEntry(agent, { id: "malformed", prompt: "{not json", source: "delegation_callback" }, 0);
      if (!malformed.includes("{not json") || malformed.includes("<markdown>")) {
        throw new Error("malformed delegated payload did not retain the safe raw fallback");
      }
      const unrecognizedPrompt = JSON.stringify({ type: "other_callback", reports: [{ status: "success", summary: "Do not parse" }] });
      const unrecognized = context.renderPromptQueueEntry(agent, { id: "unknown", prompt: unrecognizedPrompt, source: "delegation_callback" }, 0);
      if (!unrecognized.includes("other_callback") || unrecognized.includes("<markdown>")) {
        throw new Error("unrecognized delegated payload did not retain the safe raw fallback");
      }
      const malformedReportPrompt = JSON.stringify({ type: "delegated_agent_reports", reports: [{ summary: "Missing status" }] });
      if (context.parseDelegatedAgentReply({ prompt: malformedReportPrompt, source: "delegation_callback" }) !== null) {
        throw new Error("malformed recognized reports must use the raw fallback");
      }
      const ordinary = context.renderPromptQueueEntry(agent, { id: "ordinary", prompt: delegatedPayload, source: "user" }, 0);
      if (!ordinary.includes("Delegated agent reports:") || ordinary.includes("Success child</strong><badge>")) {
        throw new Error("ordinary messages must not be interpreted as delegated reports");
      }
      const recovery = context.renderPromptQueueEntry(agent, { id: "recovery", prompt: "Do not expose this instruction", source: "sleep_circuit_breaker_recovery" }, 0);
      if (recovery.includes("Do not expose this instruction") || recovery.includes("data-edit-queued-prompt") ||
          recovery.includes("prompt-queue-edit") || !recovery.includes("data-delete-queued-prompt")) {
        throw new Error("sleep recovery must hide injected text and Edit while retaining Delete");
      }
      const operator = context.renderPromptQueueEntry(agent, { id: "operator", prompt: "Operator message", source: "user" }, 0);
      if (!operator.includes("data-edit-queued-prompt") || !operator.includes("prompt-queue-edit")) {
        throw new Error("ordinary operator entries must remain editable");
      }

      const readQueueHtml = context.renderQueueReadConversationBlock({
        id: "queue-read-1", kind: "message", role: "user", content: `Review the failing test\n\n---\n\n${delegatedPayload}`,
        metadata: {
          queue_read: true, read_label: "Read queue", prompt_queue_entry_count: 2,
          queue_work_state: "in_progress",
          queue_work_projection: {
            state: "in_progress",
            required_actions: [{ id: "user-entry", prompt: "Review the failing test" }],
          },
          queue_work_dispositions: {
            "user-entry": { entry_id: "user-entry", outcome: "completed" },
            "delegated-entry": { entry_id: "delegated-entry", outcome: "incorporated" },
          },
          prompt_queue_entries: [
            { id: "user-entry", prompt: "Review the failing test", source: "user", state: "in_progress", attachments: [
              { type: "file", title: "Failure log", path: "/tmp/failure.log" },
            ] },
            { id: "delegated-entry", prompt: delegatedPayload, source: "delegation_callback", state: "in_progress", attachments: [
              { type: "link", title: "Review target", url: "https://example.test/review-target" },
            ] },
          ],
        },
      }, 0, { agent });
      const summaryEnd = readQueueHtml.indexOf("</summary>");
      const collapsedSummary = readQueueHtml.slice(readQueueHtml.indexOf("<summary"), summaryEnd);
      const expandedDetail = readQueueHtml.slice(summaryEnd);
      if (!readQueueHtml.includes("data-queue-read-block") ||
          !readQueueHtml.includes('class="message-group queue-read-block"') ||
          !readQueueHtml.includes('<summary class="queue-read-summary"') ||
          !readQueueHtml.includes('aria-label="Read queue, in_progress, Review the failing test"') ||
          !readQueueHtml.includes('data-icon="eye"') || readQueueHtml.includes("queue-read-brand") ||
          !readQueueHtml.includes('class="queue-read-preview">Review the failing test</span>') ||
          !readQueueHtml.includes('class="queue-work-state">in_progress</span>') || summaryEnd < 0 ||
          collapsedSummary.includes("2 entries read") || collapsedSummary.includes("user-entry") ||
          collapsedSummary.includes("delegated-entry") || collapsedSummary.includes("Failure log") ||
          collapsedSummary.includes("Review target") || collapsedSummary.includes("Success child") ||
          !expandedDetail.includes("Entry <code>user-entry</code>") ||
          !expandedDetail.includes("Entry <code>delegated-entry</code>") ||
          !expandedDetail.includes("User message · Read · 1 attachment") ||
          !expandedDetail.includes("Delegated reply · Read · 1 attachment") ||
          !expandedDetail.includes('data-queue-work-outcome="completed"') ||
          !expandedDetail.includes('data-queue-work-outcome="incorporated"') ||
          !expandedDetail.includes("Failure log") || !expandedDetail.includes("/tmp/failure.log") ||
          !expandedDetail.includes("Review target") ||
          !expandedDetail.includes('href="https://example.test/review-target" target="_blank" rel="noreferrer"') ||
          (expandedDetail.match(/aria-label="Entry attachments"/g) || []).length !== 2 ||
          readQueueHtml.includes("Edit") || readQueueHtml.includes("Delete")) {
        throw new Error("Read queue must keep a compact summary and expose canonical metadata when expanded");
      }
      if (!styles.includes(".queue-read-block") || !styles.includes("justify-self: end") ||
          !styles.includes("margin-left: 28px") || !styles.includes("overflow-wrap: anywhere")) {
        throw new Error("Read queue disclosure must stay right-aligned and overflow-safe");
      }
      const sharedBodyRule = styles.indexOf(".message-group-body {");
      const closedBodyRule = styles.indexOf("details.queue-read-block:not([open]) > .queue-read-body {");
      const closedBodyRuleEnd = styles.indexOf("}", closedBodyRule);
      if (sharedBodyRule < 0 || closedBodyRule <= sharedBodyRule ||
          !styles.slice(closedBodyRule, closedBodyRuleEnd).includes("display: none")) {
        throw new Error("closed Read queue details must hide the body despite shared message-group display styling");
      }
      const legacyReadHtml = context.renderQueueReadConversationBlock({
        id: "legacy-read", kind: "message", role: "user", content: "legacy first\n\n---\n\nlegacy second",
        metadata: { queue_read: true, read_label: "Read queue", prompt_queue_entry_count: 2 },
      }, 1, { agent });
      const legacySummary = legacyReadHtml.slice(legacyReadHtml.indexOf("<summary"), legacyReadHtml.indexOf("</summary>"));
      if (!legacyReadHtml.includes('data-icon="eye"') || !legacySummary.includes("legacy first") ||
          legacySummary.includes("legacy second") || legacySummary.includes("---") ||
          !legacyReadHtml.includes("legacy second") || !legacyReadHtml.includes("---") ||
          legacyReadHtml.includes("Required user instructions") || legacyReadHtml.includes("data-queue-work-required")) {
        throw new Error("legacy Read queue events must retain a safe concise summary and expandable fallback");
      }

      const recoveryHtml = context.renderCircuitBreakerRecoveryConversationBlock({
        id: "recovery-1", kind: "message", role: "user", content: "raw queue-work contract",
        metadata: {
          circuit_breaker_recovery: {
            incident_id: "incident-1", entry_id: "sleep-recovery:incident-1",
            instruction: "Continue without blocking waits.",
            accepted_at: "2026-09-20T08:33:43.000000Z",
            not_before: "2026-09-20T08:34:43.000000Z",
            resumed_at: "2026-09-20T08:34:45.000000Z",
            stopped_at: "2026-09-20T08:33:42.000000Z",
            delay_seconds: 60, blocking_call_count: 3, threshold: 3,
          },
        },
      }, 2);
      if (!recoveryHtml.includes("data-circuit-breaker-recovery-block") ||
          !recoveryHtml.includes("RECOVERED FROM CIRCUITBREAKER") ||
          !recoveryHtml.includes('data-icon="heartPlus"') ||
          !recoveryHtml.includes("60 second recovery") ||
          !recoveryHtml.includes("3 blocking calls") ||
          !recoveryHtml.includes("Continue without blocking waits.") ||
          !recoveryHtml.includes("incident-1") || recoveryHtml.includes("raw queue-work contract")) {
        throw new Error("circuit-breaker recovery must render as a concise expandable structured block");
      }

      const clientRequestId = "client-queue-reconciliation";
      const requestBody = { prompt: "One queued prompt", start: true, client_request_id: clientRequestId };
      if (requestBody.client_request_id !== clientRequestId) {
        throw new Error("generic queued submissions must send their optimistic ID for server reconciliation");
      }

      const queueContext = {
        state: { pendingPromptQueueActions: new Map(), promptQueueSelections: new Map() },
        escapeAttr: (value) => String(value),
        escapeHtml: (value) => String(value),
        iconSvg: () => "",
        promptQueueSelection: () => new Set(),
        optimisticPromptQueueEntries: () => [{
          id: clientRequestId, prompt: "One queued prompt", state: "queued", attachments: []
        }],
      };
      vm.createContext(queueContext);
      vm.runInContext(`${extractFunction("renderPromptQueueEntry")}\n${extractFunction("parseDelegatedAgentReply")}\n${extractFunction("delegatedAgentReportPayload")}\n${extractFunction("promptQueueWaitMessage")}\n${extractFunction("promptQueueDiagnostic")}\n${extractFunction("renderPromptQueue")}\nthis.renderPromptQueue = renderPromptQueue;`, queueContext);
      const queueHtml = queueContext.renderPromptQueue({
        key: "queue-agent",
        prompt_queue: { entries: [{
          id: requestBody.client_request_id, prompt: requestBody.prompt, state: "queued", source: "user"
        }], unprocessed_reason: "queue not processed since state is failed" },
      });
      if ((queueHtml.match(/data-prompt-queue-entry=/g) || []).length !== 1 || !queueHtml.includes("1 queued") ||
          !queueHtml.includes("Queue paused.") || queueHtml.includes("queue not processed since state is failed")) {
        throw new Error("one accepted queued submission must reconcile with its result explanation");
      }
    JAVASCRIPT

    output, status = Open3.capture2e("node", "-e", script, APP_PATH, CSS_PATH)
    raise output unless status.success?

    puts "remote_ui_prompt_queue_test: ok"
  end
end

RemoteUIPromptQueueTest.run! if $PROGRAM_NAME == __FILE__
