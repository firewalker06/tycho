# Managed prompt inventory

Tycho stores editable managed prompt text in `managed_prompts` in `hq.yml`.
The Remote UI exposes the same values in **Settings / Configuration / Tycho added prompts**. Stable keys preserve existing configuration. An empty or old configuration uses the built-in defaults.

## Inventory

Settings groups the same stored keys by the event that adds them. A key can be shared by more than one event; the editor is shared and does not create per-harness overrides.

| Event | Keys added | Conditions and harness difference |
| --- | --- | --- |
| Every managed run | `agent_context`, `focus_guidance`, `final_output` | Added when Tycho assembles managed run input. Validation corrections are separate requests. |
| Installed skill and response style | `tycho_skill`, `response_style` | Skill requires installation. Style requires a nonblank configured style absent from assembled input. |
| Project context and first managed run | `project_context`, `first_run_title` | Context is generated on creation or backfill and included in composed native-start input. First title applies only at managed run count zero, not first native invocation. |
| Later managed runs and native fallback | `later_run_title`, `resume` | Later title applies to every run after run 1, including fresh launches and resumes with new input. Resume fallback applies only with no newer prompt or claim. |
| Schedule-owned agent setup | `schedule` | Generated when a schedule-owned session is created or an agent is adopted. A saved non-empty schedule message overrides it. Recurring executions use the recurring user message and retained context. |
| Queued work delivery | `queue_work` | Added when Tycho delivers a durable queue batch. |
| Child report arrival | `delegated_reports` | Added when a delegated child report reaches its parent. |
| Context handoff | `context_handoff`, `handoff_active_state`, `handoff_active_instruction`, `handoff_archived_state`, `handoff_archived_instruction` | Added for source replacement. `handoff_active_state` and `handoff_active_instruction` apply when the handoff keeps the source active (`archive_source` false). `handoff_archived_state` and `handoff_archived_instruction` apply when the handoff archives the source after replacement starts (`archive_source` true). |
| Handoff archive rejection | `context_handoff_rejected` | Added only when work arrives before the source archive completes. |
| Circuit-breaker and attachment composition | `sleep_recovery`, `attachment_guidance` | Recovery follows stopped blocking waits. Attachment guidance applies while composing messages with attachments. |
| Fresh structured-output invocation | `structured_output` | Added only for a fresh OpenCode, Pi, or DSH invocation with a usable result schema. |
| Output correction retry | `validation_retry` | Added after invalid output when a result schema exists and retries are enabled. It applies to Codex, Claude, OpenCode, Pi, Antigravity, and DSH when correction support exists. |

| Key | Runtime injection sites | Editable text | Machine-owned data |
| --- | --- | --- | --- |
| `agent_context` | `AgentSystemContext.render` | Managed-agent instructions | agent and parent keys |
| `focus_guidance` / `tycho_skill` | `AgentSystemContext.render` | Focus workflow and installed-skill instructions | agent key and installed state |
| `first_run_title` / `later_run_title` | `ManagedAgent#prompt_for_execution` | Title guidance | run count and title update rules |
| `resume` | `ManagedAgent#prompt_for_execution` | Resume instruction | native session state |
| `attachment_guidance` | `ManagedAgent#prompt_message_content` | Attachment-use instruction | attachment targets and metadata |
| `project_context` | `AgentStore#project_context_prompt` | Project wrapper | project key, name, and path |
| `schedule` | `AgentStore.schedule_system_prompt` | Schedule behavior | schedule key and name |
| `queue_work` | `QueueWork.contract` | Batch processing guidance | protocol, IDs, dispositions, command |
| `delegated_reports` | `DelegationCoordinator#reports_message` | Report heading | JSON report payload |
| `context_handoff` / `context_handoff_rejected` | `ContextHandoff` | Handoff and recovery instructions | source key, summaries, state |
| `handoff_active_state` / `handoff_archived_state` / `handoff_active_instruction` / `handoff_archived_instruction` | `ContextHandoff` | Active and archived handoff-state prose | queue counts, inquiry state, schedule data |
| `sleep_recovery` | `AgentStore` | Continuation after the sleep circuit breaker | recovery command |
| `validation_retry` | `AgentCorrectionRunner` | Structured result correction instruction | result schema and validation errors |
| `structured_output` | `ManagedAgent#prompt_only_structured_output_guidance` | JSON response instruction | JSON schema |
| `response_style` / `final_output` | `ManagedAgent#with_execution_guidance` | Response-style and final-result wrapper | operator-authored style content and result schema |

Project templates and response styles are operator-authored already. Attachments, IDs, queue payloads, result schemas, and protocol markers are not editable prompt text.

The `schedule` template is generated when Tycho creates a schedule-owned session or adopts an agent into a schedule. A saved non-empty schedule system message is an explicit operator override and remains unchanged. Recurring scheduled executions use their recurring user message and retained session context.

## Launch and resume flow

```mermaid
flowchart TD
  A[Operator prompt or queued work] --> B[ManagedAgent prompt_for_execution]
  B --> C[Managed prompt catalog text]
  C --> D[Generated context, IDs, schema and queue contract]
  D --> E[Harness launch or native resume]
  E --> F[Native and system logs retain full prompt]
  F --> G[Conversation projection filters Tycho provenance]
```

## Scheduled, delegated, and recovery flow

```mermaid
flowchart LR
  S[Schedule] --> SP[schedule prompt]
  C[Child result] --> DR[delegated report heading plus JSON]
  H[Context replacement] --> HP[handoff prompt]
  Q[Queued work] --> QC[queue guidance plus protocol contract]
  SP --> R[Agent request]
  DR --> R
  HP --> R
  QC --> R
  R --> L[Full native/system evidence]
  R --> V[Conversation UI: operator input and activity]
```

## Editing and visibility

Settings validates required placeholders, unknown keys, and text values before it saves. New launches and resumes use saved values. Existing plain operator messages and template prompts are preserved. Conversation hides generated project, schedule, managed-agent context, handoff, and recovery prompt text. Queue events, delegated summaries, and operator input remain visible. Delegated reports use stored structured metadata, not the editable transport heading. Native and System evidence remain available.
