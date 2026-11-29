# Changelog

All notable changes to Tycho will be documented in this file.

## Unreleased

## 0.17.0 - 2026-11-29

### Agent Focus and delegation

- Expand Focus with editable groups and items, file attachments, safe title and
  subtitle limits, legacy batch handling, and improved refresh behavior.
- Improve delegated-agent discovery, project labels, archive actions, and
  running-parent visibility. Allow concurrent agents in one workspace.
- Keep delegated-agent expand/collapse caret icons paired with their state.
- Reject local file links in agent summaries and strengthen structured output
  validation.

### Remote UI workflows and layout

- Add side conversations, in-panel editors, responsive resource grids, and
  fixed panel slots. Keep panels, attachments, and conversation content stable
  during refresh.
- Improve mobile composer and inquiry layouts, iOS keyboard positioning,
  textarea sizing, and agent header metadata.
- Refresh pending Conversation queues and guard against stale queue and agent
  detail responses. Keep archived agents retired across late reads.
- Add a Focus empty state and simplify the Agents switcher.

### Scheduling, workspaces, and usage

- Keep due queues running when schedules are stopped and support concurrent
  agents in the same workspace.
- Add workspace file-layout support and update OpenAI model pricing and tier
  estimates.

See [v0.17.0 release notes](docs/releases/v0.17.0.md).

## 0.16.0 - 2026-11-15

### Agent state and queue storage

- Add durable agent Focus sections, revision checks, CLI/remote access, and a
  dedicated Remote UI panel. Preserve Focus in archives; clones start empty.
- Centralize queues, claims, batches, dispositions, and staged delivery with
  transaction recovery and automatic legacy migration. Handle legacy empty
  placeholders without hiding missing queue data.
- Add bounded, explicit cleanup of obsolete empty migration audit receipts.
  Keep queue records and completion proof. Fix creation-receipt lookup beside
  unrelated damaged archived queues.

### Projects, schedules, and harnesses

- Add manual Remote UI project creation under server home with exact retries,
  directory safety checks, and preserved rejected form input and focus.
- Add confirmed background project deletion with archive by default, optional
  permanent removal of identified logs, saved progress, and explicit retry.
  Keep workspace files; reject all remaining schedule references.
- Move Schedules to its own page with combined header actions, mobile creation,
  and an empty state. Add schedule archive/list support, preserve stopped intent
  at scheduler startup, and allow one-time queue processing while inactive.
- Add native DeepSeek Harness stdin/events/resume and structured results,
  offline catalog, custom adapter support, and official DeepSeek/agy marks.
  dsh is a developer preview with documented capability and sandbox limits.

### Appearance and Remote UI

- Add custom Dark/Light palettes, a Themes gallery, bundled photo and vector
  backdrops, reduced-motion behavior, and packaged image provenance.
- Add a shared server image library and `appearance images` CLI. Keep browser
  selection private and require explicit upload for old browser-only images.
- Load PR diffs incrementally, preserve Mermaid previews across refreshes,
  show Summary links as attachment rows, and fix authenticated local images.
- Improve split-panel widths, compact sidebar, mobile composer/navigation,
  search focus, and startup loading. Remove redundant page backgrounds and
  rotate expressive mascot images in the Now empty state.

### Upgrade and verification

- Keep Ruby 4.0.9; add explicit `chunky_png` and `fiddle` dependencies.
- Back up the complete logs directory and stop all writers together before
  automatic queue migration. Older writers must not use migrated state.
- Strengthen synthetic fixture isolation from operator configuration and tools.
- Keep Apple Silicon macOS/Linux bottles and the Intel source-install path.

See [v0.16.0 release notes](docs/releases/v0.16.0.md) and the
[upgrade guide](docs/UPGRADING.md#0160) for limits and deployment checks.

## 0.15.0 - 2026-11-06

### Prompt transport and harnesses

- Send managed Codex, Claude, OpenCode, Pi, and agy prompts through stdin for
  new runs, native resume, and correction. Preserve Unicode and large prompts.
  Keep prompt text out of process arguments and environment variables.
- Add version 1 `argv`, `stdin`, and private `file` transports for custom
  profiles. Keep raw logs and canonical memory, with redacted command descriptions.
- Add experimental native agy support with conversation resume, structured
  results, models, and skills. Authentication status and sandbox isolation
  remain unverified. Do not use this adapter in production.
- Honor project-level `agent_templates`. Reject invalid entries and warn on
  missing template keys before fallback.
- Show the agent key in short managed runner process titles.

### Message, inquiry, and queue recovery

- Confirm messages with small acceptance receipts. Keep exact retries safe
  after acceptance, and clear retries when server reads prove delivery.
- Add Cancel retry across tabs that share browser storage. Keep accepted work.
- Show inquiry answers in Conversation before the response arrives. Preserve
  answer fields, feedback, and files for recovery after failure or reload.
- Hide recovery panels during normal sends. Keep Retry and Remove after
  failures. Clear stale rejected answers without losing newer inquiry drafts.
- Confirm manual queue results only for proved message IDs. Keep recovery for
  partial or uncertain results. Show processor status and relative wait times.
- Use one refresh after schedule saves and preserve newer state on late replies.

### Agent creation and navigation

- Open Quick Agent before local and peer options load. Open a pending
  Conversation on create, with same-ID retry and no duplicate start.
- Separate older archive health from creation receipts, so historical gaps do
  not block new agents. Keep strict checks for receipt-bearing archives.
- Simplify project forms, move remote hosts into Options, and keep actions visible.
- Add Dark, Light (Nord), and System appearance with readable light logos.
- Add attachment type filters, intact code lines, and lossless JSON formatting.
- Collapse delegated groups and archived or disconnected linked agents. Count
  active links in the badge and preserve focus during refresh.
- Show saved delegated actions in Summary with target, host, and project details.
- Copy the Tycho Session ID from Conversation. Reduce repeated text and utility
  borders, and keep inquiry focus rings clear in regular and split layouts.

### Remote reads and diagnostics

- Read agent lists, detail, conversation, and attachments from committed
  snapshots without unrelated lifecycle maintenance. Load Conversation before
  nonessential setup reads. Keep concurrent attachment downloads available.
- Pause new polling in inactive windows. Let in-flight polls finish on blur.
- Refresh project Git metadata on demand with a shared 10-second cache and
  at most two workers. Cancel demand when its view ends.
- Add configurable header deadlines and per-address connection limits to
  protect server worker slots from slow clients.
- Add authenticated serve timing diagnostics and an optional Interaction Profiler.

### Costs and compatibility

- Fix new Claude resumed-run estimates without rewriting saved history. Show
  saved cumulative Summary cost through the selected run.
- Keep the Ruby 4.0.9 floor and existing gem dependencies.
- Update Pi to the `@earendil-works/pi-coding-agent` 0.84.4 RPC contract.
  Restricted Pi modes remain tool allowlists, without filesystem isolation.
- Custom wrappers must support native stdin or select an explicit version 1
  transport. Rename any custom profile named `agy` to avoid the built-in key.
- No manual data migration is required. Apple Silicon macOS and Linux remain
  the bottle targets; v0.11.0 is the final Intel macOS bottle.

See [v0.15.0 release notes](docs/releases/v0.15.0.md) and the
[upgrade guide](docs/UPGRADING.md#0150) for contracts and verification.

## 0.14.1 - 2026-10-26

### Agent list and harness marks

- Group the relevancy Agents list by delegation. Delegated agents appear under
  their parent in a labelled group. Recent parents appear first, and children
  are ordered by recent activity within each parent. Orphans appear as roots.
  Search results and explicit sorts stay flat.
- Show the official Claude, OpenCode, and Pi marks, and the OpenAI blossom for
  Codex, beside harness names in agent rows, agent cards, agent detail, and
  Settings. Provenance is recorded in `docs/HARNESS_LOGOS.md`.
- Show the started and sent notices with clear labels: STARTED, SENT, or QUEUED.
  The project name appears beside Host.

### Remote UI actions

- Remove archived agents from active views as soon as archive is confirmed.
  If the request fails, the agent returns with an error message. Bulk archive
  settles each server group separately.
- Drop an answered inquiry from cached agent detail when you revisit the agent.
  Detail responses that were in flight before the answer are discarded.

### Faster Remote reads

- Serve project git metadata from a shared cache that refreshes every 30 seconds.
  Each git call stops after 5 seconds. A failed read keeps the last good value.
- Show unknown git state instead of clean in the Remote UI, the CLI, and the
  terminal project and agent rows until every git field is valid.
- Serve schedules, setup summary, project reads, and the agent list from the
  agent cache. Conversation blocks are cached across requests. Delegation
  references, redaction, and queue state are still computed on each read.
- Load the newest 50 conversation blocks on first open, then older pages as you
  scroll near the top. The tail payload is bounded by bytes.
- Serve Remote requests concurrently, with read deadlines and clean shutdown for
  client workers.
- Poll only the visible Remote UI screen. Make `PUT /agents/KEY/reading` cheap. <!-- local-path-ok -->
- Return `Server-Timing` headers on Remote responses. Requests at or above
  500 ms log a warning with the stage split.

### Naming and Quick Agent

- Auto-name agents from their first structured result. The managed result schema
  adds an optional `agent_title_suggestion` field. A suggestion replaces only a
  default name. A custom name stays unchanged.
- Move the Quick Agent name into a collapsible Options area. Quick Agent keeps
  the current project visible, and the modal no longer blurs the page behind it.
- Set an optional default Quick Agent project in Remote UI Settings >
  Configuration. In `hq.yml`, this is `quick_agent.default_project_key`.
- Fix title suggestions for default agent names. Keep the optional title field
  compatible with Codex strict output.

### Fixes

- Fix source archival in Clone and archive actions.
- Keep idle-stop reasons visible in Summary details.
- Preserve terminal delegation reports before a callback resumes the parent.
- Render Mermaid previews with Mermaid 12 Neo styling and dark Redux colours.
- Fix macOS startup for relocatable Ruby installs.
- Update the JWT and DOMPurify dependencies to address published security
  advisories.
- Clear inherited managed-agent variables in `bin/test`, so a test run does not
  inherit an active agent's environment.

### Compatibility

- Ruby 4.0.9 or later is now required. v0.14.0 documented Ruby 3.2 or later.
  Upgrade Ruby before you run `bundle install` or `bin/setup`.
- `jwt` (`>= 3.2.0`, `< 4`) is a new direct gem dependency. v0.14.0 documented
  that no new gem dependency was added.
- The managed agent result schema adds the optional `agent_title_suggestion`
  field. Existing results remain valid.
- The example `hq.yml` adds an optional `quick_agent` block. Existing
  configuration remains valid.
- No manual data migration is required. Existing projects, agents, schedules,
  queues, memory, and attachments remain valid.
- Bottles still target Apple Silicon macOS and Linux. v0.11.0 remains the final
  Intel macOS bottle.

## 0.14.0 - 2026-10-16

### Local harness catalog CLI

- Add `tycho harness list` with text and JSON output for built-in and configured
  custom harnesses. The default is offline and uses shared fallback catalogs plus
  `harness_catalogs` configuration without running tools or contacting providers.
- Support exact, case-sensitive `--harness` and `--model` filters. An absent value
  is a catalog error, not proof of provider support or availability.
- Add optional `--discover` to run local catalog commands used by Settings. These
  can depend on tools, credentials, and provider/network access. Report the source
  used, including fallbacks, without printing credentials or execution commands.
- Keep unknown defaults as JSON `null` or text `unknown; harness decides`.
  Harness reasoning suggestions do not prove model-specific support. The command
  is local only and does not support `--server`.

### Agent continuity and recovery

- Preserve recurring schedules when Start New or Start with Handoff replaces
  a context-limited session. Archive the source at the safe replacement point
  and retain callback history, native-session evidence, and queued work.
- Close archive/prompt and scheduler races. Context replacement blocks running
  agents, unresolved inquiries, and ordinary or mixed queued work. Manual archive
  stops active work, cancels inquiries, and records queue outcomes and evidence;
  protected delegation callbacks remain in history without execution.
- Make context-pressure warnings dismissible for the current evidence and keep
  Start with Handoff context concise without losing the continuity record.
- Record agent sends in Conversation and preserve expandable Read queue evidence
  after memory projection and later runs.
- Autosave inquiry values and retain drafts across refresh and reload.
- Isolate internal agent runners from incompatible user Ruby gems while keeping
  the managed harness environment available to its executable.
- Accept valid configured custom project harness profiles.

### Conversation and document review

- Add a wide third-column Summary attachment preview with secure renderers,
  independent scrolling, keyboard focus, and correct wide/mobile shell sizing.
- Render safe Markdown frontmatter as metadata and preserve list semantics.
  Rejected frontmatter remains visible and untrusted HTML stays sanitized.
- Show known error details in Summary without changing the recorded outcome.
- Snap Conversation to its latest message on entry and improve activity spacing.
  Use a total 64 px gap before qualifying top-level user blocks, with no extra
  first-block gap.
- Add animated working and successful-completion markers. Keep animation state
  through polling, play completion once per UI session, and honor reduced motion.
- Self-host Plus Jakarta Sans normal and italic variable fonts, with a system
  fallback and the bundled SIL Open Font License.

### Settings and notification diagnostics

- Preserve notification targets during loading and route retained encoded IDs
  correctly. Add redacted click tracing and an export in Settings.
- Add an explicit current-browser notification debugger that uses the normal
  retained-record and send path, resolves Tycho/native session IDs, and reports
  missing or ambiguous targets without changing agent state.
- Give mobile Settings its own scroll area above navigation. Use consistent
  section headings, group healthy Automation checks and supporting connection
  facts, keep warnings visible, and correct singular tool counts.
- Keep Copy URL, notification controls, prompt-template actions, and Skills
  actions aligned within their related rows, with responsive wrapping.
- Remove the unused browser-token writer while retaining legacy token reads,
  removal after successful host persistence, and peer request forwarding.
- Isolate test storage and block real Web Push transport in Ruby tests.

### Metrics and compatibility

- Update the embedded GPT-6 rate card and account for cache-write tokens without
  double charging ordinary input. Missing prices remain explicitly unpriced.
- No manual data migration or new Ruby gem dependency is required. Existing
  projects, schedules, queues, credentials, attachments, and memory remain valid.
- Start New now archives its source after the clone is saved; Start with Handoff
  archives after its replacement starts. Schedule ownership follows replacement.
- v0.11.0 remains the final Intel macOS bottle. Current bottles target Apple
  Silicon macOS and Linux; Intel users can continue from source.

## 0.13.0 - 2026-10-05

### Agent workflow improvements

- Add measured context-pressure warnings to the Remote UI and TUI, with safe
  actions to continue, clone, create a concise handoff, or archive. Unknown,
  stale, and compaction-only evidence does not show a calculated percentage.
- Add local, remote, and Remote UI controls to process or remove stable-ID
  queue entries when agent state blocks automatic dispatch. Mutations require
  an exact queue snapshot and preserve FIFO order and delegation safeguards.
- Keep failed queue claims inspectable and recoverable. Operators can retry
  valid work or discard an allowed failed batch with audited dispositions.
- Treat `partial` as a consuming QueueWork result while retaining the truthful
  Partial label. Later ordinary, delayed, delegated, and mixed work is released
  in source-aware FIFO order.
- Keep recurring schedules active after a Partial result. Record Partial as the
  last outcome, clear failure state, and allow the next scheduled run.
- Recover agent launches when a versioned Ruby executable path disappears after
  an update. Tycho resolves the current `ruby` on `PATH`; if none exists, it
  reports how to restore Ruby, restart Tycho, and retry queued work.
- Add local and remote `agent pr-diff add|remove` commands and matching Remote
  UI controls. Removal preserves source attachments and shared snapshots.

### Remote UI and reliability

- Render trusted pull-request context as structured, validated Conversation
  cards and keep malformed input escaped as plain text.
- Submit prompts from Summary, attachment, pull-request, and project-diff detail
  views optimistically, with duplicate protection and exact form restoration
  after failure.
- Reduce navigation latency by removing peer head-of-line blocking, deferring
  cold discovery, caching archive-local reads, and adding an opt-in deterministic
  route profiler.
- Simplify Conversation activity and Summary cards, remove duplicate Summary
  text, show explicit outcome labels, and use a bounded mobile Summary layout.
- Render a safe Summary fallback when structured output is missing or invalid;
  detailed fallback context stays bounded and redacted.
- Preserve each attachment's original safe filename for downloads, with secure
  normalization and legacy fallback behavior.
- Make the push-notification ledger process-safe and retain durable queue-failure
  targets, read and recovery state, archive routing, and missing-target fallback.

### Metrics and maintainer workflow

- Price `openai.`-qualified custom Codex models through the canonical OpenAI
  table while retaining the configured model and explicit price provenance.
  Unknown models remain unpriced and keep their token telemetry.
- Document the required exact-head local CI signoff and keep the
  `signoff/tycho-bin-test` merge gate tied to the final pushed commit.

### Compatibility

- No manual migration is required for projects, schedules, agents, delegation,
  QueueWork, notifications, pull-request catalogs, attachments, or memory.
- Update Tycho-owned installed skills after upgrading. The packaged skill adds
  failed-batch discard guidance, partial-result settlement, and context-pressure
  handoff controls.
- v0.11.0 remains the final Intel macOS bottle. v0.13.0 ships Apple Silicon
  macOS and Linux bottles; Intel users can continue running from source.

## 0.12.1 - 2026-09-30

### Rollout improvements

- Refresh an open stale Summary in place when newer Conversation activity or
  a later run summary arrives, preserving the focused workspace on desktop and
  mobile while showing a clear update notice.
- Hide the QueueWork batch currently being processed from the pending queue so
  active work appears once. Unresolved entries return after processing stops
  or fails, while the durable batch and **Read queue** record remain intact.
- Raise the per-attachment upload and workspace image-preview limit from 10 MB
  to 20 MB. The existing five-file and 25 MB aggregate message limits remain.

### Fixes

- Replace Claude image tool-result base64 payloads with compact media labels in
  projected conversation and memory content. Raw stream logs retain the full
  payload for evidence and recovery.
- Preserve the runner-published harness exit status during finalization instead
  of replacing it with a later wrapper-process status after termination
  escalation.

### Compatibility

- No manual migration is required. This patch does not change project, agent,
  schedule, QueueWork, credential, or memory schemas.
- v0.11.0 remains the final Intel macOS bottle. Current releases ship Apple
  Silicon macOS and Linux bottles; Intel users can continue running from source.

## 0.12.0 - 2026-09-27

### Highlights

- Make queued work a durable receiver-owned contract. Tycho batches pending
  user prompts and delegated reports, preserves FIFO entries and attachments,
  renders one compact expandable **Read queue** block, and records per-entry
  outcomes without exposing duplicate raw contracts.
- Process queued work in fewer turns. Due entries join an inquiry answer or
  ordinary prompt in the same run, successful batches clear automatically,
  work arriving after a claim stays in the next batch, and stopped agents
  resume eligible queued work without a manual retry.
- Add delayed continuations and a sleep circuit breaker so managed agents can
  schedule bounded follow-up work without holding a run open or repeatedly
  issuing blocking waits.
- Protect managed-agent state with rolling recovery snapshots, transactional
  restore, and session-ID reconciliation that rejects accidental large store
  reductions.
- Remove the retired experimental assistant surface, schema, actions, assets,
  and smoke fixtures while keeping legacy records hidden.

### Remote UI and workflow improvements

- Window long Conversation histories and page older blocks on demand, reducing
  the initial payload and DOM size for iOS PWAs and large agent transcripts.
- Add optimistic inquiry submission with guarded rollback, prioritize quick
  agents that need a response, restore Settings primary navigation, and add
  schedule-session archive controls.
- Preserve JSON attachment bytes, lift the pull-request diff comment-section
  limit, fix File Browser row alignment and image preview limits, and keep
  recent-conversation navigation anchored correctly.
- Add harness authentication snapshots and refresh Claude suggestions for
  Opus 5.5 and Fable 5.1.

### Maintainer and distribution changes

- Replace hosted CI with the enforced, commit-specific
  `signoff/tycho-bin-test` attestation produced after a trusted maintainer runs
  the complete local suite.
- Correct the Homebrew platform contract: v0.11.0 remains the last Intel macOS
  bottle; current releases ship Apple Silicon macOS and Linux bottles only.

### Compatibility

- Existing project, schedule, agent, delegation, queue, and memory stores need
  no manual migration.
- Removed experimental configuration is ignored and its legacy agent records
  remain hidden. Remove obsolete configuration when convenient.
- Update Tycho-owned installed skills after upgrading so managed agents receive
  the current QueueWork commands and lifecycle contract.

## 0.11.1 - 2026-09-16

### Highlights

- Add server-aware CLI controls. `--server SERVER_KEY` now targets configured,
  authenticated peers for supported restart, update, doctor, metrics, project,
  agent, and schedule operations, with consistent JSON output and failures.
- Preserve Tycho-managed agent identity in the agent system context and Remote
  UI so managed sessions and installed Tycho skills retain their trusted
  server, agent, and delegation context.
- Archive protected delegation callback history safely when a parent is
  archived, retaining provenance instead of leaving callback-only queues
  blocking lifecycle cleanup.

### Fixes and improvements

- Fix Project Browser scrolling so focused workspace content remains reachable.
- Remove the redundant delegated-agent list from the Remote UI.
- Remove obsolete planning, protocol-research, and stale capture documentation
  that no longer describes supported Tycho behavior.

- Let Settings update a configured Remote server only after that peer reports a
  Homebrew Tycho installation. The explicit action calls the existing
  server-aware update API, waits for the peer restart, refreshes its catalog,
  and reports actionable failures without leaving the menu in progress. The
  dedicated broker route accepts configured remotes only.

- End Intel macOS Homebrew bottles. v0.11.0 is the last Intel bottle; v0.11.1
  ships Apple Silicon macOS and Linux bottles only. Source checkouts and
  non-macOS environments are unchanged.

## 0.11.0 - 2026-09-13

### Highlights

- Add compatible custom harness profiles for Codex, Claude Code, OpenCode, and
  Pi. Profiles retain their native command, session, parsing, skill, metrics,
  and readiness behavior.
- Extend the project workspace browser with safe Markdown and image previews,
  guarded plain-text editing, and file search. Existing containment, secret,
  binary, size, VCS, and symlink protections remain in force.
- Add `tycho restart` and Homebrew-only `tycho update`, with equivalent
  confirmed local Remote UI controls. The update path restarts local services
  through their stable launcher.
- Add `tycho --version` and `tycho -v` for direct installed-version checks.
- Improve delegated work: child terminal outcomes batch into deterministic
  parent callbacks, reports preserve structured reply content, and completion
  alerts do not notify the operator for delegated callback runs.

### Other changes

- Keep conversations usable while agents run: queue follow-up prompts, load
  new messages on demand, preserve focused conversation state through polling,
  and place catch-up controls in the conversation dock.
- Add schedule create/update commands and per-schedule harness, model, and
  reasoning-effort overrides, with project defaults preserved when omitted.
- Render rich summary prose as Markdown without duplicate or width-limited
  output, and fix scrolling for Summary attachments.
- Start new Remote UI agents with a free-text Custom prompt while retaining
  template selection for edit and clone compatibility.
- Refine the Remote UI with relevant agent ordering, Lucide filter/sort icons,
  schedule-aware agent icons, on-demand Mermaid previews, clearer Settings,
  simplified push-notification titles, and improved mobile layouts.
- Improve schedule session refresh and status reporting, including automatic
  resume after a user reply and documented daemon-state semantics.
- Add GPT-6 Astra pricing and refresh the operator quickstart, harness,
  workspace, scheduling, and delegation documentation.

### Compatibility and upgrade notes

- `tycho project <key>` no longer creates a project. Use
  `tycho project create <key> [options]`; malformed or bare project commands
  now fail without changing the registry.
- Existing Claude-compatible custom harness configurations remain valid.
  New custom profiles must declare one supported native adapter: `codex`,
  `claude`, `opencode`, or `pi`.
- After upgrading, update each installed Tycho-owned skill in
  **Settings → Skills** and restart a harness if it does not discover the new
  version. See [Upgrading to 0.11](docs/UPGRADING.md#0110).
- Remove the unfinished Tycho GitHub App login and review-posting workflow,
  including `tycho github login|status|logout`. Agent-scoped pull-request diffs
  remain read-only and use an authenticated local `gh` CLI.

## 0.10.2 - 2026-08-30

### Highlights

- Persist validated Second Brain memory handoffs on successful runs and expose
  them through the local or remote `tycho memory handoffs` command and Remote
  Sessions API.
- Add Pi as a first-class harness across managed execution, native session
  resume, structured result correction, setup, usage metrics, skills, TUI, and
  Remote UI.
- Add ordered rich summary sections for prose, links, and attachments while
  preserving the existing concise run summary.
- Let operators dismiss and restore inquiries without rewriting conversation
  history, with guarded actions in both Remote UI and TUI workflows.
- Show a branded, retryable loading shell while the Remote UI or installed PWA
  starts, including clear offline and timeout states.

### Fixes

- Finalize managed runs correctly when their exit-status file arrives before
  the wrapper process exits, preserving successful status and memory handoffs.
- Distinguish a running agent without a completed summary from an agent that has
  never run.
- Suppress push notifications for prompt-queue continuation runs while keeping
  their in-app unread state.

### Other changes

- Test CI on Ruby 4.0 while retaining Ruby 3.2+ as the documented runtime
  requirement.
- Refine the Remote UI startup animation and reduced-motion behavior.

## 0.10.1 - 2026-08-27

### Highlights

- Keep agent conversations live while a harness runs: Tycho now projects
  sequenced events into its durable conversation journal as they arrive, with
  loading feedback while history is opening.
- Let users queue follow-up prompts for a running agent. Queue entries persist
  and preserve submission order across refreshes and retryable start failures;
  the Remote UI keeps the composer usable and displays optimistic entries until
  the server confirms them.
- Make delegated-agent work clearer and safer. Direct user messages explicitly
  take over a child session, parent prompts can reclaim it, and both the Remote
  UI and agent switcher provide direct parent/child navigation.
- Improve Remote UI agent health and lifecycle visibility with reliability
  cards, clearer status icons, stale-state treatment, and refresh safeguards.
- Rank agent search results and highlight the matched text, so the most useful
  result is easier to find quickly. (#85)

### Fixes

- Keep attachment popovers above surrounding Remote UI content and preserve a
  consistent mobile inquiry header.

## 0.10.0 - 2026-08-15

### Highlights

- Add durable parent-child agent delegation with CLI/API provenance, automatic
  terminal reports to parent sessions, safe parent resume, and archive-stable
  bidirectional navigation in Remote UI.
- Add auditable run and native-session usage metrics with provider-correct token
  and cost normalization, archive manifests, idempotent historical backfill,
  CLI tables and JSON, and Remote API queries.
- Add direct `--server` CLI targeting for remote project inspection and the
  complete managed-agent lifecycle. Store one bearer credential per stable
  server key with login, logout, status, verify, and migration commands;
  `token_env` remains supported and inline tokens remain a warned fallback
  through v0.10.x.
- Validate managed-agent structured output before success, request bounded
  same-session corrections for Codex and Claude-compatible harnesses, preserve
  exhausted invalid responses privately, and align the canonical result schema
  across Codex, Claude-compatible harnesses, and cold OpenCode prompts.
- Add a read-only Remote UI project workspace browser with multiserver routing,
  bounded listings, safe text previews, durable navigation, and server-enforced
  traversal, symlink, binary, size, VCS, and secret controls.

### Other changes

- Add Tycho skill status, install, and update flows for Codex, Claude Code, and
  OpenCode, plus agent CLI installation guidance during onboarding.
- Add selected pull-request diff lines to agent context, speed up PR detail
  loading, and persist agent-owned PR catalogs and snapshots for fast switching.
- Add a global speech-mode shortcut and refine speech following, inline comment
  controls, Markdown code-block copy menus, and focused PR diff behavior.
- Keep unread counts and agent switching live through compact activity endpoints
  and independent Remote UI polling, including while focused views pause page
  refreshes.
- Keep the Settings section menu sticky in one horizontally scrollable row, add
  previous/next run-summary navigation, and add quick file downloads beside
  Summary attachment detail links.

### Fixes

- Retire expired Web Push subscriptions, renew stale browser subscriptions, keep
  daemon API and browser asset builds coherent, and preserve Windows PWA display
  and click routing.
- Preserve structured inquiries, focused views, attachment menus, forms, and
  polling state across desktop and mobile layouts.
- Preserve CLI-launched agent exit status, clear leaked Bundler setup from agent
  runners, and attach correction-runner stdin to the null device.
- Fix mobile Quick Agent, attachment flyout, diff return, schedule menu, and
  flexible popup layouts.

## 0.9.0 - 2026-07-31

### Highlights

- Make multiserver Agents and Projects persistent in Remote UI, with
  server-qualified resources, bounded peer refresh, stale last-good snapshots,
  and explicit peer cache removal.
- Introduce the Remote UI design system across Settings, forms, menus, status
  badges, confirmations, detail headers, empty states, and agent ledgers.
- Show each connected server's Tycho version in Settings, and flag peers whose
  version differs from the host while keeping older peers backward-compatible as
  version unknown.

### Other changes

- Prepare for a future GitHub App workflow, including device login,
  installation guidance, guarded review posting, immutable diff snapshots, and a
  paused Review Inbox while eager aggregation is redesigned. The GitHub App is
  not applicable for general use yet.
- Compact grouped Agents and Projects lists while preserving ownership,
  filtering, bulk archive behavior, and mobile action geometry.
- Add Claude Opus 5 to Claude model suggestions.
- Track lifetime agent run counts and preserve managed-agent run log offsets
  beyond the raw-log tail window.
- Add shared confirmation flows, contextual menu behavior, and composite
  Settings section patterns.

### Fixes

- Make remote server tests independent of auth state.
- Preserve Now context menus across polling refreshes.
- Prevent schedule action menus from clipping.
- Stop agents with stale unstructured output and preserve stopped-agent signal
  exit status.
- Normalize GitHub CLI output as UTF-8.

## 0.8.0 - 2026-07-21

### Highlights

- Add `tycho project` commands to create, inspect, update, and archive projects.
  Use `--json` in scripts.
- Add session loops in Remote UI to rerun an agent until a set time.
- Keep scheduled runs in the same agent session so they retain conversation
  context.
- Add response-style to set your agent tone. For example: "Use the simplest
  accurate words, active verbs, and concrete details." (#49)
- Add a full-screen conversation editor that keeps drafts during refresh and
  works on mobile.

### Other changes

- Improve Remote UI navigation, forms, conversations, summaries, diffs, and
  attachments on desktop and mobile.
- Add controls to run, pause, resume, and edit an agent schedule.
- Let inquiry replies include optional written feedback.
- Add attachment menus, refreshed previews, focused summary and file views, and
  a smaller mobile reply box.
- Add side-by-side and unified views for uncommitted Git changes.
- Improve run activity, token usage, attachment previews, schedule status, and
  agent renaming.
- Use `no_action_needed` only when a check finds nothing to do.

### Fixes

- Pass agent prompts safely so prompt text is not read as command-line options.
- Fix copying usage details when a value is missing.
- Remove extra header spacing on standalone iPads.
- Stop model and authentication checks from hanging when an agent CLI does not
  respond.
- Read models and authentication details from OpenCode 1.18.4 reliably.
- Keep follow-up messages sent in the same second an agent run finishes.

## 0.7.4 - 2026-07-06

### Bug Fixes

- Launch custom Claude-compatible harnesses directly instead of through a Ruby
  runner, and move leading `env KEY=value` assignments into the child process
  environment so native wrappers such as `mairu` are not interpreted as Ruby
  source files.

## 0.7.3 - 2026-07-06

### Bug Fixes

- Read raw agent logs as UTF-8 bytes and write managed-agent memory JSONL as
  UTF-8, so non-ASCII Codex output still captures assistant messages and run
  summaries when Ruby's default external encoding is ASCII.

## 0.7.2 - 2026-07-05

### Notable Releases

- Add authenticated peer debugging endpoints for managed agents, including
  bounded raw/memory/app log tails, memory event counts, dry-run memory capture
  parsing, and explicit memory rebuild from raw logs.

## 0.7.1 - 2026-07-05

### Notable Releases

- Add configurable harness model and effort catalogs in `hq.yml`, with Remote UI
  editing and persisted custom suggestions merged into discovered harness
  catalogs.
- Add Remote UI harness catalog refresh controls and detailed harness readiness
  rows for model, effort, command, source, path, and auth-provider inspection.
- Update Claude model suggestions to use Anthropic documentation aliases and
  remove Tycho-only convenience aliases.

### Others

- Add `tycho debug claude` diagnostics, including a managed-agent path with
  `--run-agent`, for comparing Claude auth status with real Tycho agent runs.
- Clear Ruby/Bundler loader environment variables before spawning external
  harness commands so source-checkout Bundler state does not leak into Claude or
  wrapper processes.

## 0.7.0 - 2026-07-04

### Notable Releases

- Add OpenCode harness support, including stream parsing, fixtures, registry
  wiring, harness inventory documentation, and skill discovery behavior.
- Add daemon mode for the Remote Sessions server so local Remote UI processes
  can be supervised more directly.
- Remove the app orchestration surface and consolidate project handling around
  the current project model.

### Others

- Add Remote UI agent switcher shortcuts and improve remote chat submission
  feedback.
- Add attachment content copy actions, tidy attachment detail controls, and fix
  Remote UI attachment downloads.
- Fix pull request diff counts and PR diff snapshot handling.
- Fix Codex skill discovery roots and refresh Remote UI loading states with the
  Tycho loader.

## 0.6.1 - 2026-06-21

### Bug Fixes

- Add a Remote UI token re-authentication path for existing remote servers, so
  another browser or device can save the peer token locally after switching to a
  token-protected server. (#42)
- Show a token recovery prompt when the active remote server rejects broker
  credentials and tidy compact server-row actions on small screens. (#43)

## 0.6.0 - 2026-06-20

### Notable Releases

- Add persisted Remote UI server switching for configured `remote_servers`,
  including backend proxy routes and selected-server persistence. (#39)
- Add Remote UI skill autocomplete and a quick agent switcher for faster chat
  composition and agent navigation. (#38)
- Show run summaries in Remote UI conversations and allow any Remote UI
  attachment file type.
- Improve source-checkout execution by loading the local Bundler context from
  `bin/tycho`. (#34)

### Others

- Preserve Remote UI scroll positions, menus, embedded attachment scroll, and
  local diff scroll controls across polling refreshes.
- Fix summary attachment menu behavior.
- Split managed-agent command building, structured result normalization, and
  shared Remote UI helpers into focused modules.
- Add a throwaway Remote UI smoke script for browser checks against temp config
  and log roots.
- Add semantic `name` attributes to Remote UI form controls while preserving
  existing labels and ARIA behavior. (#37)
- Read and write FileStore JSON/YAML content as UTF-8 so persisted state remains
  readable when Ruby's default external encoding is ASCII.

## 0.5.0 - 2026-06-13

### Notable Releases

- Add Remote UI project Git diff inspection and agent-attached GitHub PR diff
  snapshots, so operators can review worktree/staged/all changes and referenced
  PR changes in-app. (#24, #32)
- Add Remote UI schedule management for schedule create/edit/delete, manual
  run/pause/resume, daemon controls, and file-backed schedule message editing.
  (#25)
- Add Quick Agent creation in the Remote UI, with project/template defaults and
  advanced harness, model, effort, and sandbox options. (#29)
- Expand managed-agent control from the CLI and Remote UI, including new
  `tycho agent` subcommands plus clone/archive/run/stop/send and bulk archive
  flows. (#28, #30)

### Others

- Add shared Remote UI More menus and expose build metadata in setup. (#23)
- Add Tycho Claude skill documentation for the current CLI surface. (#26)
- Add the direct `erb` runtime dependency and make Git diff parsing stable when
  user Git config enables mnemonic prefixes. (#27)
- Improve PR diff loading, attachment download UX, expand/collapse behavior,
  diff detail headers, long-line scrolling, and mobile diff readability.
- Preserve Remote UI scroll positions, form values, composer state, and selected
  detail state across polling refreshes. (#31)
- Add conversation message copy menus and relative timestamps.
- Fix wide attachment viewer navigation and stale schedule state when archived
  scheduled-agent targets disappear.

## 0.4.0 - 2026-06-06

### Notable Releases

- Add grouped Web Push badge support so Remote UI notifications can update
  scoped browser badges and document push behavior. (#10)
- Add managed-agent model and reasoning effort settings with config inheritance,
  harness catalog suggestions, and TUI/Remote UI editing. (#15)
- Add drag-and-drop file attachments to the Remote UI composer. (#20)

### Others

- Improve the Remote UI Summary surface and keep run summary blocks out of the
  main conversation stream. (#11)

- Fix Claude structured output schema handling so Claude-compatible runs can
  produce and parse structured results reliably. (#13)
- Resume stopped schedules safely after interactive scheduled agents are
  archived, while preserving protection for user-touched sessions. (#14)
- Keep schedule rows visible in the Remote UI as schedule and daemon state
  changes.
- Add copyable Remote UI details for operator-facing metadata. (#16)
- Add a Remote UI agent sort dropdown for faster agent list triage. (#17)
- Clarify scheduled-agent titles so recurring run history is easier to scan. (#18)
- Add Remote UI project editing with JSON API support. (#19)
- Simplify schedule status handling to `scheduled`, `paused`, and `stopped`,
  with last outcome and error diagnostics tracked separately. (#21)

## 0.3.0 - 2026-05-31

- Add first-run onboarding for pristine installs, including TUI and Remote UI
  welcome sandbox creation under `HOME/.tycho/workspaces/welcome`.
- Simplify the Remote UI around `Now`, `Agents`, and `Settings`, with project
  and agent filtering consolidated into the Agents workspace.
- Add Remote UI bulk archive for idle agents and keep zero-agent projects
  reachable for first-agent creation.
- Improve Remote UI agent messages and summaries with markdown rendering,
  better iPad/PWA header spacing, and safe-area handling.
- Add clipboard paste uploads for Remote UI prompt attachments.
- Dedupe attachments by normalized URL or file path and show newly added
  attachments first.

## 0.2.1 - 2026-05-29

- Add a Remote UI attachment navigation drawer.
- Add a Remote UI unread agents panel on the header logo and keep detail
  headers visible while scrolling or focusing footer controls.
- Add an Intel macOS Lipgloss compatibility backend, `tycho doctor`, and
  install/release smoke checks for the Charm Ruby native extension path.

## 0.2.0 - 2026-05-28

- Add hidden project and group visibility settings for TUI and Remote UI
  project/agent filtering.
- Add Remote UI schedule controls for manual runs, pause/resume, and scheduler
  daemon start/stop/restart.
- Add Remote UI attachment management, including uploads, previews, copy,
  refresh, and delete flows.
- Make Remote UI attachment summaries toggleable and preserve relevant state
  across polling renders.
- Preserve mobile newlines in the Remote UI composer while keeping explicit
  keyboard Enter submission.
- Scroll the active Remote UI tab to the top when its selected nav item is
  clicked again.
- Replace the old HQ loading logotype with the Tycho wide banner and update
  visible TUI product copy.
- Add README screenshots for TUI and Remote UI workflows.

## 0.1.1 - 2026-05-24

- Add release maintainer runbook.
- Add README hero image.
- Make Remote UI prompt submission use Enter while preserving Shift+Enter
  newlines and IME composition.

## 0.1.0 - 2026-05-23

- Add MIT license and public contribution/security/code-of-conduct documentation.
- Add open-source readiness plan.
- Add Homebrew-first public README with source-install fallback.
- Add CI and `bin/test` test runner.
- Add version and gemspec metadata.
- Replace real parser fixtures and tool-shape notes with synthetic examples.
- Replace provider-specific Claude wrapper support with generic custom Claude harness configuration.
- Add Remote UI warning for unauthenticated non-loopback binds.
- Use `TYCHO_*` environment variables as the public runtime override contract.
- Add `tycho serve` and `tycho schedule daemon` so packaged installs can use one `tycho` command.
- Move default config, schedule prompts, runtime state, and logs under `HOME/.tycho`.
- Keep Homebrew installs from writing runtime process-shim files under the Cellar.

Upgrade notes:

- Homebrew users run `tycho`, `tycho serve`, and `tycho schedule daemon`.
- Existing source-checkout users should move local config, schedules, and logs
  into `HOME/.tycho` before relying on the new defaults.
