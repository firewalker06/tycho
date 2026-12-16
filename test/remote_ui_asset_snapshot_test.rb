# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

module RemoteUIAssetSnapshotTest
  module_function

  ROOT = File.expand_path("..", __dir__)

  def run!
    assert_initial_loading_shell_contract
    assert_loaded_daemon_keeps_one_asset_build
    assert_delegation_ui_uses_typed_safe_references
    assert_delegated_list_wiring_and_styles
    assert_delegation_callbacks_render_as_complete_delegated_agent_messages
    assert_delegated_summary_attention_icon_is_in_header
    assert_started_agent_notice_uses_started_label_and_project
    assert_delegated_agent_references_show_project_names
    assert_focused_detail_close_control
    assert_archived_agents_are_reference_only_and_read_only
    assert_agent_status_icons_use_lucide_without_badges
    assert_summary_outcome_has_visible_status_and_no_session_header
    assert_empty_summary_fallback_contract
    assert_agent_filter_and_sort_use_requested_lucide_icons
    assert_peer_update_ui_is_homebrew_gated
    assert_fast_route_bootstrap_uses_cached_peer_activity
    assert_pull_request_comment_sections_are_unlimited
    assert_detail_composer_submissions_are_optimistic
    assert_mobile_dock_and_pending_attachment_layout
    assert_managed_prompt_event_editor_contract
    assert_non_assistant_conversation_blocks_are_quiet
    puts "remote_ui_asset_snapshot_test: ok"
  end

  def assert_managed_prompt_event_editor_contract
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    renderer = javascript[/function renderManagedPromptSettings\(prompts = \{\}\).*?^}/m].to_s
    keys = %w[
      agent_context focus_guidance tycho_skill first_run_title later_run_title resume
      attachment_guidance project_context schedule queue_work delegated_reports context_handoff
      context_handoff_rejected handoff_active_state handoff_archived_state handoff_active_instruction
      handoff_archived_instruction sleep_recovery validation_retry structured_output response_style final_output
    ]
    raise "missing managed prompt event editor" if renderer.empty?

    events = renderer[/const events = \[(.*?)\n  \];/m].to_s
    missing = keys.reject { |key| events.include?(%Q{"#{key}"}) }
    raise "managed prompt event editor misses keys: #{missing.join(", ")}" unless missing.empty?
    repeated = keys.select { |key| events.scan(%Q{"#{key}"}).length != 1 }
    raise "managed prompt event editor must group each key once: #{repeated.join(", ")}" unless repeated.empty?

    required = [
      "Every managed run",
      "Validation corrections are separate requests.",
      "Queued work delivery",
      "Child report arrival",
      "Schedule-owned agent setup",
      "Condition: handoff keeps the source active (archive_source false).",
      "Condition: handoff is set to archive the source after replacement starts.",
      "a result schema exists and retries are enabled",
      "Codex, Claude, OpenCode, Pi, Antigravity, and DSH"
    ]
    missing = required.reject { |text| renderer.include?(text) }
    raise "managed prompt event conditions are incomplete: #{missing.join(", ")}" unless missing.empty?

    conditions = renderer[/const promptConditions = \{(.*?)\n  \};/m].to_s
    active = %w[handoff_active_state handoff_active_instruction]
    archived = %w[handoff_archived_state handoff_archived_instruction]
    active.each { |key| raise "#{key} must use the active-source policy" unless conditions.include?(%Q{#{key}: "Condition: handoff keeps the source active (archive_source false)."}) }
    archived.each { |key| raise "#{key} must use the archive-source policy" unless conditions.include?(%Q{#{key}: "Condition: handoff is set to archive the source after replacement starts."}) }
  end

  def assert_delegated_list_wiring_and_styles
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    required = [
      'const sourceAgents = currentAgents().filter(resourceAvailableInNow)',
      'delegation: { ...(root.delegation || {}), children: delegatedAgents }',
      'state.expandedAgentTreeKeys.add(key)',
      'agents.flatMap(agent => agent.delegated_agents || []).map(agent => agent.key)',
      'const tree = REMOTE_HELPERS.groupAgentsByDelegation(quickSwitchPanelAgents()).find(candidate => candidate.root.key === agent.key)',
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing delegated running parent list contract: #{missing.join(", ")}" unless missing.empty?
    raise "Now agent rows must request the standard row renderer" unless javascript.include?('}, "", { serverIcon: true, useStandardRow: true })).join("")')
    raise "project detail rows must keep navigation during Agents selection mode" unless javascript.include?('agents.map(agent => renderAgentRow(agent, { useStandardRow: true }))')
    raise "delegated running counts need a visible badge" unless css.include?(".delegated-running-count {")
    raise "delegated status icons must use the shared 42px container" unless css.include?(".agent-row-status {\n  position: relative;\n  display: inline-grid;\n  width: 42px;\n  height: 42px;")
    raise "delegated status icons must be 20px and centered" unless css.include?(".agent-row-status > .agent-status-icon,\n.agent-row-status > .status-mark {\n  box-sizing: border-box;\n  width: 20px;")
    raise "delegated count badge must clear the centered icon" unless css.include?("left: calc(50% + 11px);")
    raise "delegated tree paint must clip to its rounded outer bounds" unless css.include?(".resource-block-grid > .agent-delegation-tree {\n  min-width: 0;\n  border: 1px solid var(--border);\n  border-radius: 8px;\n  overflow: hidden;")
    raise "delegated parent focus must stay visible inside the clipped tree" unless css.include?(".agent-delegation-parent-row > .agent-row:focus-visible {\n  outline: 0;\n  box-shadow: inset 0 0 0 2px var(--ds-focus-ring);")
    raise "delegated disclosure controls need an integrated parent row" unless css.include?(".agent-delegation-parent-row {")
  end

  def assert_mobile_dock_and_pending_attachment_layout
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    renderer = javascript[/function renderPendingAttachments\(agent\).*?^}/m].to_s
    raise "pending attachments need a retained file count" unless renderer.include?('`${pending.length}/${PROMPT_ATTACHMENT_LIMITS.maxFiles}`')
    raise "pending attachments need an accessible disclosure" unless renderer.include?('<details class="pending-attachments"') && renderer.include?('<summary class="pending-attachment-header"')
    raise "short viewport must retain a compact pending-file control" unless css.include?(".agent-dock.composer-short-viewport .pending-attachments:not([open]) .pending-attachment-list { display: none; }")
    raise "side conversation panels must not span through the dock row" unless css.include?(".agent-workspace.side-conversation-workspace .side-conversation-pane { grid-row: 1; }")
    raise "composer budget must detect the short viewport" unless javascript.include?('dock.classList.toggle("composer-short-viewport", available < 360)')
  end

  def assert_detail_composer_submissions_are_optimistic
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))

    required = [
      "composerSubmissionErrors: new Map()",
      "composerRecoveryDrafts: new Map()",
      "function composerDetailSubmissionRoute",
      "if (!agentSplitRoute(route) || workspaceRoute?.key !== agentKey) return null;",
      "function restoreComposerSubmissionFailure",
      'entry?.retrying === true && ["waiting", "sending"].includes(entry.status)',
      'if (!message || (!uncertain && !retrying && !submissionError)) return "";',
      'data-state="${retrying ? "retrying" : "failed"}"',
      'if (form.dataset.submitting === "true") return;',
      'form.dataset.submitting = "true";',
      'if (navigatedOptimistically) navigate({ type: "agent", key });',
      "function acceptComposerPrompt(entry, receipt)",
      "state.composerRecoveryDrafts.set(entry.key, entry.payload.prompt)",
      'role="${retrying ? "status" : "alert"}"',
      'data-composer-submission-error',
      'data-cancel-prompt="${escapeAttr(entry.id)}"',
      'escapeHtml(block.send_status || "sending...")',
      'block.pending && !block.accepted ? \' aria-busy="true"\' : ""',
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing optimistic detail-composer contract: #{missing.join(", ")}" unless missing.empty?
    raise "normal prompt sends must not show a composer sending panel" if javascript.include?('(entry ? "Sending message…" : "")')
    inquiry_recovery = javascript[/const showPendingAnswerRecovery = pendingAnswer && \(.*?\n  \);/m].to_s
    raise "normal inquiry sends must not show a composer recovery panel" unless inquiry_recovery.include?('["uncertain", "rejected"].includes(pendingAnswer.status) || pendingAnswer.retrying === true')
    submissions = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "prompt_submissions.js"))
    raise "exact prompt retries must mark the active retry state" unless submissions.include?("entry.retrying = true;")
    raise "missing detail-composer failure styling" unless css.include?(".composer-submission-error")
  end

  def assert_non_assistant_conversation_blocks_are_quiet
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))

    group_rule = css[/\.message-group \{.*?^\}/m].to_s
    summary_rule = css[/\.message-group > summary \{.*?^\}/m].to_s
    label_rule = css[/\.message-group-label \{.*?^\}/m].to_s
    assistant_rule = css[/\.message\.run_summary \{.*?^\}/m].to_s

    required_group = ["border: 0;", "border-radius: 0;", "background: transparent;", "box-shadow: none;"]
    missing_group = required_group.reject { |fragment| group_rule.include?(fragment) }
    raise "non-assistant conversation groups retained card styling: #{missing_group.join(', ')}" unless missing_group.empty?

    required_summary = ["display: grid;", "grid-template-columns: minmax(0, 1fr) auto minmax(0, 1fr);", "font-size: 10px;"]
    missing_summary = required_summary.reject { |fragment| summary_rule.include?(fragment) }
    raise "non-assistant conversation headers lost their centered subtle layout: #{missing_summary.join(', ')}" unless missing_summary.empty?
    raise "conversation group labels are not centered" unless label_rule.include?("grid-column: 2;") && label_rule.include?("justify-self: center;")
    raise "mobile conversation group headers must stack instead of colliding" unless css.include?(".message-group > summary > span:last-child {\n    grid-row: 2;")

    %w[.system-event-block.validation-retry-block .queue-read-block .circuit-breaker-recovery-block].each do |selector|
      rule = css[/#{Regexp.escape(selector)} \{.*?^\}/m].to_s
      raise "#{selector} still restores a card-like surface" unless rule.include?("border: 0;") && rule.include?("background: transparent;")
    end
    raise "assistant Summary styling must remain visually distinct" unless assistant_rule.include?("border-color:") && assistant_rule.include?("background:")
  end

  def assert_pull_request_comment_sections_are_unlimited
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    attach = javascript[/function attachSelectedPullRequestLines\(agentKey, pullRequestId\).*?^}/m].to_s
    pending = javascript[/function renderPendingPullRequestContexts\(agent\).*?^}/m].to_s

    raise "missing PR section attachment behavior" if attach.empty? || pending.empty?
    raise "PR section attachment still has a maximum count" if attach.include?("maxContexts")
    raise "PR section attachment must retain duplicate-range protection" unless attach.include?("That pull request range is already attached")
    unless pending.include?("${pending.length} section${pending.length === 1 ? \"\" : \"s\"}")
      raise "pending PR sections must show an unbounded section count"
    end
  end

  def assert_peer_update_ui_is_homebrew_gated
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    required = [
      'server.status === "online" && server.update?.available === true',
      'data-update-server=',
      'async function updateRemoteServer(serverKey)',
      'await brokerPostWithHeaders(`/servers/${encodeURIComponent(key)}/update`',
      'await waitForPeerRestart(key)',
      'state.serverUpdateKey = ""',
      'Update failed for ${serverDisplayName(server)}'
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing Homebrew-gated peer update UI contract: #{missing.join(", ")}" unless missing.empty?
  end

  def assert_fast_route_bootstrap_uses_cached_peer_activity
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    activity_loader = javascript[/async function loadAgentActivity\(options = \{\}\).*?^}/m].to_s
    raise "missing aggregate activity loader" unless activity_loader.include?('brokerGet("/servers/activity")')
    if activity_loader.include?("/servers/${encodeURIComponent(server.key)}/activity")
      raise "ordinary activity polling still performs blocking peer proxy requests"
    end

    required = [
      'apiGet(loadDetailedSetup ? "/setup" : "/setup/summary")',
      "function detailedSetupRoute(route = parseRoute())",
      '["hiddenSettings", "agentForm", "projectForm"].includes(route.type)',
      'if (route.type === "agentForm" && ["edit", "clone"].includes(route.mode))',
      "void ensureDetailedSetup().then(() => {",
      "syncAgentFormCatalog(route);",
      "await ensureDetailedSetup();",
      "applySetupResponse(setupData.setup || null, { sequence: setupSequence, detailed: loadDetailedSetup });"
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing lightweight setup bootstrap contract: #{missing.join(', ')}" unless missing.empty?
  end

  def assert_started_agent_notice_uses_started_label_and_project
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    notice_renderer = javascript[/function renderDelegationEventBlock.*?^}/m].to_s
    started_branch = notice_renderer[/if \(block\?\.metadata\?\.event === "agent_started"\) \{.*?\n  \}\n/m].to_s
    sent_branch = notice_renderer[/if \(block\?\.metadata\?\.event === "agent_message_sent"\) \{.*?\n  \}\n/m].to_s

    required = [
      'delegation-notice-event delegation-started-event',
      '<span class="delegation-event-brand">${block.metadata.event === "agent_created" ? "CREATED" : "STARTED"}</span>',
      'renderAgentReference(reference, { projectName })',
      'return findProject(key)?.name || key;',
      '${escapeHtml(projectName || serverDisplayName(server))}${escapeHtml(reportStatus)}'
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) || notice_renderer.include?(fragment) }
    raise "missing started agent notice contract: #{missing.join(", ")}" unless missing.empty?
    raise "started agent notice still renders the Started agent text" if started_branch.include?("Started agent")
    raise "message sent notice still renders the TYCHO or Message sent text" if sent_branch.include?("TYCHO") || sent_branch.include?("Message sent")
    raise "message sent notice must use the shared notice class and project name" unless
      sent_branch.include?('delegation-notice-event delegation-send-event') &&
      sent_branch.include?('renderAgentReference(reference, { projectName })') &&
      sent_branch.include?('${queued ? "QUEUED" : "SENT"}')
    raise "notice icon still has a border" unless css.include?(".delegation-notice-event .agent-reference .status-mark {") &&
      css[/\.delegation-notice-event \.agent-reference \.status-mark \{.*?\}/m].to_s.include?("border: 0;")
  end

  def assert_delegated_agent_references_show_project_names
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    renderer = javascript[/function renderAgentReference\(reference, options = \{\}\).*?^}/m].to_s
    relationship = javascript[/function renderAgentRelationshipRow\(ownerAgent, reference, childKey,.*?^}/m].to_s
    row_data = javascript[/function linkedRelationshipRowData\(ownerAgent, reference, childKey\).*?^}/m].to_s
    required = [
      "const projectName = options.projectName || startedProjectName(reference);",
      "${escapeHtml(projectName || serverDisplayName(server))}${escapeHtml(reportStatus)}",
      "const row = linkedRelationshipRowData(ownerAgent, reference, childKey);",
      "const projectName = row.projectName;",
      'renderAgentReference(reference, { embedded: true, relationshipRole, projectName })'
    ]
    missing = required.reject { |fragment| renderer.include?(fragment) || relationship.include?(fragment) }
    raise "delegated agent references must show project names: #{missing.join(", ")}" unless missing.empty?
    unless row_data.include?("const project = child?.project_key ? findProject(child.project_key) : null;") &&
           row_data.include?('projectName: project?.name || (child?.project_key ? child.project_key.split("/").pop() : "")')
      raise "relationship row data must resolve the selected child's project name"
    end
    raise "delegated agent references still show online status" if renderer.include?('${escapeHtml(serverHealth)}')
  end

  def assert_delegated_summary_attention_icon_is_in_header
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    message_renderer = javascript[/function renderMessage\(block, options = \{\}\).*?^}/m].to_s
    summary_renderer = javascript[/function renderRunSummaryMessageContent.*?^}/m].to_s

    required = [
      'const summaryAttentionHtml = block.kind === "run_summary" ? summarySuppressionIndicator(block.metadata) : "";',
      "${timeHtml}${summaryAttentionHtml}</div>",
      'metadata?.notification_suppressed !== true || metadata?.unread_suppressed !== true',
      'role="img" aria-label="Operator notifications and unread count suppressed"',
      'iconSvg("bellOff")'
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing delegated Summary header attention contract: #{missing.join(", ")}" unless missing.empty?
    raise "Summary content still contains the suppression icon" if summary_renderer.include?("summarySuppressionIndicator")
    raise "Summary header must place the suppression icon directly after relative time" unless message_renderer.include?("${timeHtml}${summaryAttentionHtml}")
    raise "missing aligned Summary header icon styling" unless css.include?("flex: 0 0 auto;") && css.include?("align-items: center;")
  end

  def assert_focused_detail_close_control
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    template = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "templates", "index.html.erb"))

    required_javascript = [
      "panelRightClose:",
      '"agentSummary", "agentAttachment", "agentPullRequests"',
      "dataset.closeAgentDetail",
      'els.headerDetailClose.addEventListener("click", () => {',
      "state.agentSidePanels.delete(agentKey);",
      "state.summaryAttachmentPreview = null;",
      'navigate({ type: "agent", key: agentKey });',
    ]
    missing = required_javascript.reject { |fragment| javascript.include?(fragment) }
    raise "missing focused detail close behavior: #{missing.join(", ")}" unless missing.empty?
    raise "Conversation button remains in the composer" if javascript.include?("renderAgentViewToggle")
    raise "missing focused detail close button" unless template.include?('id="header-detail-close"')

    required_css = [
      ".header-detail-close {\n  border: 0;",
      ".header-row:has(#header-detail-close:not(.hidden)) > #back-button",
      "@media (max-width: 899px) {\n  .header-detail-close",
    ]
    missing_css = required_css.reject { |fragment| css.include?(fragment) }
    raise "focused detail close control must stay borderless and desktop-only: #{missing_css.join(", ")}" unless missing_css.empty?
  end

  def assert_initial_loading_shell_contract
    template = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "templates", "index.html.erb"))
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))

    required_template = [
      'id="tycho-boot-shell"',
      'data-state="loading"',
      'role="status"',
      'aria-live="polite"',
      'class="tycho-boot-mark"',
      'class="tycho-boot-orbit"',
      'animation: tycho-boot-orbit 1.2s cubic-bezier(.4, 0, .2, 1) infinite',
      '@keyframes tycho-boot-legacy-orbit',
      'animation: tycho-boot-legacy-orbit 2s ease-in-out infinite',
      'id="tycho-boot-particles"',
      'font-weight: 700',
      'font-size: clamp(21px, calc(3.5vw - 5px), 35px)',
      'id="tycho-boot-message"',
      'id="tycho-boot-retry"',
      'HQ::RemoteUI.startup_js',
      '@media (prefers-reduced-motion: reduce)',
      'id="app" class="app-shell" aria-busy="true"',
      'href="/manifest.webmanifest?v=<%= HQ::RemoteUI.asset_version %>"'
    ]
    # Light-theme logos load from light.css on demand; a head preload goes unused in dark theme.
    raise "index template must not preload theme-specific images" if template.include?('rel="preload"')
    missing_template = required_template.reject { |fragment| template.include?(fragment) }
    raise "missing initial loading shell contract:#{missing_template.join(", ")}" unless missing_template.empty?
    required_javascript = [
      "const BOOT_TIMEOUT_MS = 15_000;",
      "window.TychoStartup.handoff(retryBoot);",
      "function bootNetworkFailure(error)",
      "error?.bootFailureKind === \"offline\"",
      "error instanceof TypeError",
      "function scheduleBootTimeout()",
      "bootError(\"The server is taking longer than expected.\", \"timeout\")",
      "function dismissBootShell()",
      "function failBootShell(error)",
      "if (error.status === 401) dismissBootShell();",
      "else failBootShell(error);",
      "scheduleBootTimeout();",
      "window.addEventListener(\"offline\"",
      "window.addEventListener(\"online\""
    ]
    missing_javascript = required_javascript.reject { |fragment| javascript.include?(fragment) }
    raise "missing loading shell lifecycle contract: #{missing_javascript.join(", ")}" unless missing_javascript.empty?
  end

  def assert_agent_status_icons_use_lucide_without_badges
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    helpers = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app_helpers.js"))
    required = [
      "pause:",
      "check:",
      "ban:",
      "messageSquareDot:",
      "sportShoe:",
      '<rect width="4" height="16" x="14" y="4" rx="1"></rect>',
      '<path d="M20 6 9 17l-5-5"></path>',
      '<path d="m4.9 4.9 14.2 14.2"></path>',
      '<path d="M12.7 3H4a2 2 0 0 0-2 2v16.286a.71.71 0 0 0 1.212.502l2.202-2.202A2 2 0 0 1 6.828 19H20a2 2 0 0 0 2-2v-4.7"></path>',
      '<circle cx="19" cy="6" r="3"></circle>',
      '<path d="m15 10.42 4.8-5.07"></path>',
      'return "pause"',
      'return "check"',
      'return "ban"',
      'case "unread":',
      'return "messageSquareDot"',
      'case "running":',
      'return "sportShoe"',
      'case "awaiting-input":',
      'case "input-required":',
      'case "input_required":',
      'return "badgeQuestionMark"',
      'case "no_action_needed":',
      'case "partial":',
      'case "idle":',
      "function agentListStatusIcon(agent)",
      "const statusIcon = agentListStatusIcon(agent);",
      "function renderNow()",
      "const unreadSection = unread.length > 0",
      "const runningSection = running.length > 0",
      'label: "Scheduled agent", role: "scheduled"',
      ".agent-status-icon.done",
      ".agent-status-icon.running",
      ".agent-status-icon.fail",
      ".resource-stale :is(.agent-status-icon, .status-mark, .ui-status, .server-identity-badge)",
      "color: var(--muted);",
      "color: var(--accent);",
      'normalizedStatus === "unread" || inquiryStatus ? "need"',
      'normalizedStatus === "running" ? "running"',
      'role="img" aria-label="${escapeAttr(label)}" title="${escapeAttr(label)}"',
      "function agentStatusIcon(status, label",
      ".agent-status-icon {"
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) || css.include?(fragment) }
    raise "missing exact Lucide status icon contract: #{missing.join(", ")}" unless missing.empty?

    forbidden = ["✅", "⏸️", "🚫"]
    present = forbidden.select { |emoji| javascript.include?(emoji) || helpers.include?(emoji) }
    raise "status icons must not use emoji: #{present.join(", ")}" unless present.empty?

    icon_renderer = javascript[/function agentStatusIcon\(status, label.*?^}/m]
    raise "missing agent status indicator renderer" unless icon_renderer
    raise "status icon renderer must not emit badge styling" if icon_renderer.include?("ui-badge")
    raise "status icon renderer must not emit visible status text" if icon_renderer.include?("escapeHtml(label)")

    icon_styles = css[/\.agent-status-icon \{.*?^}/m]
    raise "missing standalone status icon styles" unless icon_styles
    forbidden_styles = %w[background border padding border-radius]
    styled = forbidden_styles.select { |property| icon_styles.include?(property) }
    raise "status icon styles must not create a badge: #{styled.join(", ")}" unless styled.empty?
  end

  def assert_summary_outcome_has_visible_status_and_no_session_header
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    summary_renderer = javascript[/function renderAgentSummaryView\(agent, options = \{\}\).*?^}/m].to_s

    raise "missing Summary renderer" if summary_renderer.empty?
    raise "Summary still renders a Current session header" if summary_renderer.include?("Current session")
    unless summary_renderer.include?("summaryOutcomeValueInline(summary.status || agentDisplayedStatusKey(agent), summary.status || statusLabel(agent))")
      raise "Summary Outcome must render the result status identifier beside its icon"
    end
    unless javascript.include?("function summaryOutcomeValueInline(status, label") && javascript.include?("${escapeHtml(label)}")
      raise "Summary Outcome must expose visible status text without relying on its icon"
    end
    unless javascript.include?('["succeeded", "success", "completed", "partial"].includes(status)')
      raise "partial status must use the success intent"
    end
    unless css.include?(".summary-outcome-value") && css.include?("align-items: center;")
      raise "Summary Outcome status identifier must preserve icon and text alignment"
    end
  end

  def assert_empty_summary_fallback_contract
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    required_javascript = [
      "function fallbackRunSummaryContent",
      "function runSummaryFallbackConversationCard",
      "function lastSafeAssistantMessage",
      "function safeAssistantContextText",
      "function fallbackRecordSignature",
      "memory_handoff|summary_sections",
      '\\s*[:=]',
      "function boundedSummaryFallbackContext",
      "function redactSummaryFallbackContext",
      '"run_count", "current_run_id", "created_at"',
      'String(block?.metadata?.run_id || "") !== runId',
      'if (!summaryBlock && !runId) return "";',
      '.replace(/\\bsk-[A-Za-z0-9_-]{20,}\\b/gi, "[REDACTED]")',
      'role="status" aria-label="Summary unavailable" data-summary-fallback',
      "This run returned without a usable structured summary.",
      "The run was interrupted before it produced a usable assistant message.",
    ]
    missing = required_javascript.reject { |fragment| javascript.include?(fragment) }
    raise "missing empty Summary fallback contract: #{missing.join(", ")}" unless missing.empty?

    conversation_renderer = javascript[/function renderRunSummaryMessageContent.*?^}/m].to_s
    unless conversation_renderer.include?('data-summary-fallback-preview') &&
           conversation_renderer.include?('This run returned without a usable structured summary.') &&
           conversation_renderer.include?('data-open-agent-summary') &&
           conversation_renderer.include?('renderSummaryAttachmentMenu')
      raise "empty Summary conversation card must stay concise and retain Open and attachment actions"
    end
    if conversation_renderer.include?("fallbackRunSummaryContent") || conversation_renderer.include?("Last assistant message")
      raise "empty Summary conversation card must not include detailed fallback context"
    end

    required_css = [
      ".summary-fallback-block {",
      "grid-template-columns: auto minmax(0, 1fr);",
      "overflow-wrap: anywhere;",
      "border: 1px solid color-mix(in srgb, var(--accent-alt, var(--accent)) 60%, var(--border));",
      "background: color-mix(in srgb, var(--accent-alt, var(--accent)) 12%, var(--panel));",
    ]
    missing = required_css.reject { |fragment| css.include?(fragment) }
    raise "missing empty Summary fallback styling: #{missing.join(", ")}" unless missing.empty?
  end

  def assert_agent_filter_and_sort_use_requested_lucide_icons
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))

    required = [
      '{ value: "relevancy", label: "Relevancy", icon: "handHelping", scope: "agents" }',
      "globe:",
      "handHelping:",
      '<circle cx="12" cy="12" r="10"></circle>',
      '<path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"></path>',
      '<path d="M11 12h2a2 2 0 1 0 0-4h-3c-.6 0-1.1.2-1.4.6L3 14"></path>',
      '<path d="m7 18 1.6-1.4c.3-.4.8-.6 1.4-.6h4c1.1 0 2.1-.4 2.8-1.2l4.6-4.4a2 2 0 0 0-2.75-2.91l-4.2 3.9"></path>',
      'label: "All servers",',
      'icon: "globe",',
      'aria-label="Sort agents: ${escapeAttr(current.label)}"'
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing Agents filter/sort Lucide icon contract: #{missing.join(", ")}" unless missing.empty?

    raise "Relevancy must not use the sparkles icon" if javascript.include?('{ value: "relevancy", label: "Relevancy", icon: "sparkles"')
  end

  def assert_delegation_callbacks_render_as_complete_delegated_agent_messages
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    css = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.css"))
    required = [
      "block?.metadata?.delegation_callback === true",
      "renderDelegationCallbackBlock(block, index, options)",
      "block?.metadata?.delegation_reports",
      'class="message user delegation-callback-event"',
      "function delegatedAgentReportName(report, reference = null)",
      'reference?.name || report?.child?.name || reference?.agent_key || report?.child?.agent_key || "Delegated agent"',
      "DELEGATED AGENT",
      "renderDelegationReferenceLink(reference)",
      'iconSvg("squareArrowOutUpRight")',
      'viewerClassName: "markdown-viewer message-markdown-viewer"',
      "menuScope: `${stateKey}:result`"
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing delegated callback presentation: #{missing.join(", ")}" unless missing.empty?
    raise "missing callback event styling" unless css.include?(".delegation-callback-event")
    raise "delegated callback must share user-message direction" unless css.include?(".message.user")
    raise "delegated callback must preserve the agent name's case" unless css.include?(".message-role.delegation-callback-header")
    callback_source = javascript[/function renderDelegationCallbackBlock.*?^}/m]
    raise "missing callback renderer" unless callback_source
    raise "callback must not repeat the full agent card" if callback_source.include?("renderAgentReference(reference)")
    forbidden = ["Run #${runNumber}", "Report details", "delegation-callback-excerpt", "delegation-report-code", "delegation-report-copy"]
    present = forbidden.select { |fragment| callback_source.include?(fragment) || css.include?(fragment) }
    raise "delegated callback still hides result content: #{present.join(", ")}" unless present.empty?
    raise "delegated callback result must not clamp lines" if css[/\.delegation-callback-result\s*\{.*?^}/m].to_s.include?("line-clamp")
  end

  def assert_archived_agents_are_reference_only_and_read_only
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    required = [
      'if (!agent?.unread || agent.archived) return',
      'agent?.archived) return { dock: "", overlay: "" }'
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing archived-agent read-only contracts: #{missing.join(", ")}" unless missing.empty?

    forbidden = ["data-filter-agent-state", "loadArchivedAgents", "/agents/archived?"]
    present = forbidden.select { |fragment| javascript.include?(fragment) }
    raise "archived agents must not be browsable from Agents: #{present.join(", ")}" unless present.empty?
  end

  def assert_delegation_ui_uses_typed_safe_references
    javascript = File.read(File.join(ROOT, "lib", "hq", "remote_ui", "assets", "app.js"))
    required = [
      'block?.metadata?.agent_reference',
      'escapeHtml(label)',
      'escapeAttr(reference.key)',
      'delegationOrderedAgents(agents)',
      'data-set-delegation-connection',
      'iconSvg(connected ? "unlink" : "link")',
      'renderAgentReference(reference, { embedded: true, relationshipRole, projectName })',
      'function updateDelegationConnection',
      '/delegation`, { connected: nextConnected }',
      'agent?.archived) return { dock: "", overlay: "" }'
    ]
    missing = required.reject { |fragment| javascript.include?(fragment) }
    raise "missing typed delegation UI safety contracts: #{missing.join(", ")}" unless missing.empty?

    raise "agent lookalike text must not be linkified" if javascript.include?("linkifyAgent")
  end

  def assert_loaded_daemon_keeps_one_asset_build
    Dir.mktmpdir("tycho-remote-ui-snapshot") do |dir|
      lib_dir = File.join(dir, "lib", "hq")
      FileUtils.mkdir_p(lib_dir)
      FileUtils.cp(File.join(ROOT, "lib", "hq", "remote_ui.rb"), lib_dir)
      FileUtils.cp_r(File.join(ROOT, "lib", "hq", "remote_ui"), lib_dir)

      script = <<~'RUBY'
        require "hq/remote_ui"

        loaded_js = HQ::RemoteUI.js
        loaded_version = HQ::RemoteUI.asset_version
        File.write(HQ::RemoteUI::JS_PATH, "#{loaded_js}\n// simulated update\n")

        abort "running daemon served JavaScript from a different build" unless HQ::RemoteUI.js == loaded_js
        abort "running daemon changed its asset version after startup" unless HQ::RemoteUI.asset_version == loaded_version
      RUBY
      stdout, stderr, status = Open3.capture3(
        RbConfig.ruby,
        "-I#{File.join(dir, "lib")}",
        "-e",
        script
      )
      return if status.success?

      raise "asset snapshot regression failed: #{[stdout, stderr].join.strip}"
    end
  end
end

RemoteUIAssetSnapshotTest.run! if $PROGRAM_NAME == __FILE__
