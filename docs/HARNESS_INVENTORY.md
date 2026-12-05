# Tycho Harness Functionality Inventory

Date: 2026-07-22

Scope: inventory Tycho's current Codex and Claude managed-agent harness behavior, then compare what additional CLI adapters can reuse, adapt, or must leave unsupported until verified. Cursor notes capture the earlier adapter study; OpenCode notes capture the next planned integration target.

> **Implementation update (2026-09-07):** The comparison tables below are
> historical. Tycho now accepts custom executable profiles for the closed
> `codex`, `claude`, `opencode`, and `pi` adapter families. A profile keeps its
> declared adapter's command, parser, session, structured-result, metrics,
> readiness, and skills contract; see [Custom harness
> profiles](./CUSTOM_HARNESSES.md) for the current configuration.

## List models and reasoning efforts from the CLI

Run these commands from the repository root, or use the installed `tycho` command:

```sh
bin/tycho harness list
bin/tycho harness list --json
bin/tycho harness list --harness claude --model claude-opus-5-5
bin/tycho harness list --harness codex --discover --json
bin/tycho harness list --help
```

The default is offline. It reads the same built-in fallback catalogs and
`harness_catalogs` configuration that Settings uses. It includes built-in and
configured custom harnesses. It does not run an executable, check authentication,
or contact a provider. The exact, case-sensitive `--harness` and `--model` filters
return an error when the selected value is absent. An absent model is not proof
that the provider does not support it.

Use `--discover` to run the same local harness catalog commands as Settings.
These commands can depend on installed tools, credentials, and provider access;
wrapper commands can also contact a network. A failed or missing tool can return
an empty catalog or fallback suggestions. The source field states what Tycho
used. This command does not add a provider API query or authentication check.
It does not print execution commands, environment values, or credentials.

The JSON object has `discovery`, `limitations`, and `harnesses` fields. Each
harness has its exact `name`, adapter, custom flag, catalog source, models,
harness reasoning suggestions, and defaults. Model rows preserve exact `value`
and `label` strings. When the source provides model-specific reasoning levels,
`reasoning_efforts` lists them and `reasoning_scope` is `model`. Otherwise the
model row omits `reasoning_efforts` and states that model support is unverified.
An empty list from a source is kept as an empty list. Harness-wide suggestions
are not a model capability guarantee. Unknown defaults are JSON `null` and text
`unknown; harness decides`. Project and template overrides are not listed.

For example, the shared Claude fallback catalog includes `claude-opus-5-5` and
harness suggestions `low`, `medium`, `high`, `xhigh`, `max`. It does not declare
model-specific levels or a default. With `--discover`, the built-in Claude
harness reads effort suggestions from installed `claude --help` when possible;
custom Claude profiles retain Claude-compatible defaults, as Settings does.
All catalogs are suggestions for selection. They do not prove live provider
availability, account entitlement, or acceptance of a model/reasoning pair.

## Executive Summary

Tycho's managed-agent system is not just a command launcher. A harness participates in configuration, executable discovery, command construction, detached process management, native session resume, stream parsing, structured result extraction, memory capture, skill discovery, TUI and Remote UI forms, schedules, hooks, setup readiness, and interactive terminal open flows.

Cursor can fit the same high-level lifecycle, but it should be implemented as a third built-in adapter, not as a Claude-compatible custom harness. It has a Claude-like `stream-json` run mode, a Codex-like captured native session id, and its own command, sandbox, model, auth, skill, and parser contracts.

OpenCode should also be a built-in adapter. It has a direct non-interactive `opencode run` surface, `--format json` raw event output, explicit session continuation flags, provider/model/agent catalogs, first-class permissions, MCP support, and local skills/commands concepts. The main unknown is not command construction; it is the exact JSON event schema Tycho should parse and how reliably OpenCode emits a session id/result summary in headless runs.

## Session Cost Snapshots

Tycho persists an estimated session-cost snapshot only after a managed-agent
run finishes. Summary pages therefore show a stable value through the last
finalized run rather than a live counter. Claude and Claude-compatible custom
harnesses add the result's `total_cost_usd`; OpenCode adds every
`step_finish.cost` in the run. These are harness estimates, not authoritative
billing values. Each run records its harness and model for later rebuilds;
legacy Codex runs without that provenance stay unpriced. Codex exposes
cumulative token usage rather than a dollar
amount, so Tycho calculates each finalized run from the delta against the prior
snapshot:

`((input - cached input - cache write) * input rate + cached input * cached rate + cache write * cache-write rate + output * output rate) / 1,000,000`

Cache-write tokens replace ordinary input tokens in this calculation. When a
run has a positive cache-write count but the rate card has no cache-write rate
for that model, the estimate remains unavailable.

Reasoning tokens are already included in Codex's `output_tokens` and are not
charged twice. The result is a standard OpenAI API list-price equivalent, not
the operator's actual invoice or ChatGPT subscription charge. It excludes
regional processing uplifts, tool-call fees, and
long-context multipliers that cannot be inferred from Codex's aggregate turn
telemetry. See [current model pricing and tier assumptions](OPENAI_PRICING.md).

The embedded rate card comes from the [official OpenAI API pricing
page](https://developers.openai.com/api/docs/pricing) and model-specific
pricing pages. The GPT-6 Sol, GPT-6.1 Sol, and GPT-6 Luna prices were checked
on 2026-10-11. Older prices retain their original 2026-07-22 provenance. All
values are standard short-context USD prices per 1M tokens:

| Model | Input | Cached input | Cache write | Output |
| --- | ---: | ---: | ---: | ---: |
| `gpt-6.2-sol` | $2.00 | $0.10 | $2.50 | $10.00 |
| `gpt-6.2-astra` | $8.00 | $0.40 | $10.00 | $40.00 |
| `gpt-6.1-terra` | $1.00 | $0.05 | $1.25 | $5.00 |
| `gpt-6-astra` | $10.00 | $1.00 | $12.50 | $50.00 |
| `gpt-6-sol` | $2.00 | $0.20 | $2.50 | $10.00 |
| `gpt-6.1-sol` | $2.00 | $0.10 | $2.50 | $10.00 |
| `gpt-6-luna` | $0.10 | $0.01 | $0.125 | $0.50 |
| `gpt-5.6-sol` | $5.00 | $0.50 | Not recorded | $30.00 |
| `gpt-5.6-terra` | $2.50 | $0.25 | Not recorded | $15.00 |
| `gpt-5.6-luna` | $1.00 | $0.10 | Not recorded | $6.00 |
| `gpt-5.5` | $5.00 | $0.50 | Not recorded | $30.00 |
| `gpt-5.4` | $2.50 | $0.25 | Not recorded | $15.00 |
| `gpt-5.4-mini` | $0.75 | $0.075 | Not recorded | $4.50 |
| `gpt-5.3-codex` | $1.75 | $0.175 | Not recorded | $14.00 |
| `gpt-5.2`, `gpt-5.2-codex` | $1.75 | $0.175 | Not recorded | $14.00 |
| `gpt-5.1`, `gpt-5.1-codex`, `gpt-5.1-codex-max` | $1.25 | $0.125 | Not recorded | $10.00 |
| `gpt-5.1-codex-mini` | $0.25 | $0.025 | Not recorded | $2.00 |
| `gpt-5`, `gpt-5-codex` | $1.25 | $0.125 | Not recorded | $10.00 |
| `codex-mini-latest` | $1.50 | $0.375 | Not recorded | $6.00 |

`gpt-5.6` resolves to `gpt-5.6-sol`; dated model snapshots resolve to their
base model. Tycho does not treat the Codex catalog-only `gpt-reserve` name as an
official API model ID because OpenAI does not publish an API price for it.
Missing models, missing cache-write prices, or incomplete token telemetry stay
untracked rather than using a guessed fallback price.

The latest snapshot lives on the managed agent for O(1) startup and remote
payload reads. Each `run_summary` memory event also receives its own copy, so a
historical Summary route shows the amount as of that run. Explicit memory
rebuild is the only historical backfill path; normal startup never scans raw
logs.

## Current Harness Architecture

| Area | Codex | Claude | Cursor fit | OpenCode fit |
| --- | --- | --- | --- | --- |
| Built-in registration | `codex` in `HQ::BUILTIN_HARNESSES` | `claude` in `HQ::BUILTIN_HARNESSES` | Add `cursor`; update every UI and setup fallback that assumes only Codex/Claude | Add `opencode`; update resolver/setup/UI fallback exactly like a built-in, not as a custom Claude-compatible harness |
| Custom harness adapter | Not supported | Supported as `adapter: claude` with `execution_command` | Do not expose custom `adapter: cursor` in v1 unless parser and command contracts are stable | Do not expose custom `adapter: opencode` in v1; OpenCode has its own run/session/parser/permission contracts |
| Config validation | Project/template `agent` must be supported | Same | Add `cursor` to supported harnesses and reject custom key collision automatically via built-in list | Add `opencode` to supported harnesses and rely on built-in collision rejection |
| Default project/template harness | `codex` fallback when empty | Selected explicitly | Cursor can be selected wherever harness keys are listed | OpenCode can be selected wherever harness keys are listed; OpenCode-specific `--agent` should remain separate from Tycho's harness field |
| CLI create | `tycho agent create --harness codex` | `--harness claude` or custom Claude key | Works once `HQ.supported_harness?("cursor")` is true | Works once `HQ.supported_harness?("opencode")` is true |
| AgentStore create/clone/scheduled | Persists `agent`, `model`, `reasoning_effort` | Same | Reuses generic paths; scheduled runs will work after command builder support | Reuses generic paths; `reasoning_effort` can map to `opencode run --variant` |

## Command Execution

| Function | Codex implementation | Claude implementation | Cursor adaptation | OpenCode adaptation |
| --- | --- | --- | --- | --- |
| Executable lookup | `TYCHO_CODEX_BIN`, fallback paths, then `codex` | `TYCHO_CLAUDE_BIN`, fallback paths, then `claude` | Add `TYCHO_CURSOR_BIN`; default command should be verified as `agent`, with `cursor-agent` considered as a fallback or documented alias | Add `TYCHO_OPENCODE_BIN`, fallback paths, then `opencode`; version command is `opencode --version` |
| Detached process | Spawned through Tycho's Ruby runner; stdout/stderr appended to raw log | Same | Reuse unchanged | Reuse unchanged |
| Headless command | `codex exec` | `claude --print --output-format stream-json --verbose` | Likely `agent -p --output-format stream-json --stream-partial-output`; verify exact flag spelling from installed CLI | `opencode run --format json --dir <workspace> [message...]` |
| Prompt delivery | Prompt is argv after `--` | Prompt is argv | Prefer stdin or prompt file for Cursor to avoid argv limits on large composed HQ prompts | Prompt is argv `message`; no documented prompt-file flag, so keep prompts bounded or consider server API later |
| Workspace | `-C <workspace>` on cold run | Process `chdir`, no explicit workspace flag | Cursor should pass `--workspace <workspace>` and also keep process `chdir` | Pass `--dir <workspace>` and keep process `chdir` |
| Model | `--model <model>` | `--model <model>` | Cursor appears to support `--model`; pass when set | Pass `--model <provider/model>` when set |
| Reasoning effort | `-c model_reasoning_effort="..."` | `--effort <value>` | No Tycho-equivalent Cursor flag found; hide or ignore effort for Cursor until CLI advertises one | Pass `--variant <value>`; OpenCode describes this as provider-specific reasoning effort |
| Sandbox full access | `--dangerously-bypass-approvals-and-sandbox` | `--dangerously-skip-permissions` | Likely needs `--force`, `--trust`, `--approve-mcps`; decide whether `--sandbox disabled` is required for true full access | Use OpenCode 1.18.4's `--auto`; explicit OpenCode `deny` permissions still win |
| Sandbox restricted | `--sandbox <mode>` on cold run | No non-danger mapping | Cursor has `--sandbox enabled`, but real restrictions depend on `.cursor/sandbox.json`; treat as partially supported | No direct Tycho sandbox-mode mapping; rely on OpenCode config/agent permissions (`allow`, `ask`, `deny`) |
| Output files | `-o <last_message.json>` | Structured output is in stream | Cursor has no Tycho output file equivalent; structured result must come from stream text/result events | No output-file flag; structured result must come from `--format json` events or final assistant text |
| Missing binary failure | Start records failed run with clear log entry | Same | Reuse once executable resolver knows Cursor | Reuse once executable resolver knows OpenCode |
| Stop running agent | Process group TERM/KILL via existing `stop!` | Same | Reuse unchanged | Reuse unchanged |
| Hooks | Generic lifecycle hooks fire before/after runs and memory capture | Same | Reuse unchanged | Reuse unchanged |

## Native Session And Prompt Policy

| Function | Codex | Claude | Cursor adaptation | OpenCode adaptation |
| --- | --- | --- | --- | --- |
| First run session id | Captured from stream (`thread_id`, `session_id`, `id`) | Tycho pre-generates UUID and passes `--session-id`; later confirms stream session | Cursor should not pre-generate; capture emitted `session_id` or equivalent from stream | Do not pre-generate; capture emitted session id from raw JSON events, or use `session list --format json` / `export` only as fallback |
| Resume flag | `codex exec resume <id>` and prompt after `--` | `--resume <id>` | Cursor appears to support `--resume <id>`; verify if it is a flag or subcommand in current CLI | `opencode run --session <id> ...`; avoid `--continue` because it resumes last global session, not Tycho's selected agent |
| Native resume prompt | If native session exists and prior runs exist, send latest user message only | If bootstrapped session exists, send latest user message only | Cursor should follow Codex-style eligibility: resume only after an emitted or created native session is known | Same native resume policy once session id is captured |
| Bootstrap fallback | None needed beyond stream capture | Not applicable because Tycho supplied id | PRD proposes `agent create-chat`; verify command and output before relying on it | Use initial `opencode run` to create a session; no separate bootstrap command needed |
| Restart self-heal | Codex capture is simple | Claude has log-based reconciliation for unfinalized first run | Cursor needs log-based reconciliation if session id was captured but HQ restarted before finalization | Add log-based reconciliation for captured session id if HQ restarts before finalization |

## Parsing And Chat Rendering

| Function | Codex parser | Claude parser | Cursor adaptation | OpenCode adaptation |
| --- | --- | --- | --- | --- |
| Parser registration | `HQ::Parser::Codex` selected for adapter `codex` | `HQ::Parser::Claude` selected for adapter `claude` | Add `HQ::Parser::Cursor` and select by adapter `cursor` | Add `HQ::Parser::OpenCode` and select by adapter `opencode` |
| Assistant messages | `item.completed` with `item.type=agent_message` | `assistant` content text or `item.completed agent_message` | Cursor assistant events can be deltas plus final/cumulative messages; parser must dedupe partial output | Capture OpenCode `--format json` fixtures first; parser should emit final assistant text and dedupe any deltas/thinking blocks |
| Tool calls | `command_execution`, `file_change`, `todo_list` as system tool calls | `tool_use` as call, `tool_result` as result | Cursor needs native event mapping for `tool_call` started/completed and read/write/search/shell variants | Map OpenCode tool/permission events into Tycho system/tool entries after fixture capture |
| Usage/run result | `turn.completed` usage | `result` usage/cost/duration | Cursor `result` should become run summary and structured-result input when present | Prefer run/session events if present; otherwise use `opencode export <sessionID>` or `stats` only for diagnostics/backfill |
| Unknown events | Mostly ignored unless known error/failure | Mostly ignored unless known types | Cursor should log unknown, connection, retry, and thinking events as system metadata or summaries, not fail | Log unknown event names as metadata during early support; do not fail the run for new OpenCode event types |
| Live chat | `raw.log` tail is parsed into conversation/system blocks | Same | Reuse after parser emits common `ConversationEntry` and `SystemEntry` | Reuse after parser emits common `ConversationEntry` and `SystemEntry` |
| Memory capture | Assistant messages, token usage, tool summaries, structured inquiry, attachments, run summary | Same | Reuse after parser and structured result are implemented | Reuse after parser and structured result are implemented |

## Structured Results, Inquiry, And Attachments

| Function | Codex | Claude | Cursor adaptation | OpenCode adaptation |
| --- | --- | --- | --- | --- |
| Schema enforcement | `--output-schema <agent_result.json>` | `--json-schema <agent_result.json>` with the same canonical shape | Cursor has no known schema flag; use prompt-only best effort | No schema flag found in OpenCode CLI/config docs; inject the canonical schema into the cold execution prompt only |
| Structured result source | Last message output file and JSON agent messages | `StructuredOutput` tool or `result.structured_output` | Parse JSON object from result/assistant text, then fallback to prose summary | Parse a final JSON object from result/assistant events, then fallback to prose summary |
| Required normalized shape | `status`, `summary`, optional `inquiry`, optional `attachments` | Same | Reuse `AgentResultNormalizer` after `AgentStructuredResult` learns Cursor payload shapes | Reuse `AgentResultNormalizer` after `AgentStructuredResult` learns OpenCode payload shapes |
| Inquiry form | Generic from normalized structured result | Generic | Reuse unchanged | Reuse unchanged |
| Attachments | Generic normalized links/files persisted into memory and attachments file | Generic | Reuse unchanged | Reuse unchanged; later pass initial local files with `opencode run --file` |
| Final-output checklist | Appended to every execution prompt | Same | Reuse, but make Cursor prompt explicitly ask for a single JSON object because there is no schema enforcement | Reuse; cold OpenCode prompts also receive the exact canonical schema in a hidden execution-only block |

The canonical schema is `schemas/agent_result.json` for managed agents.

## Catalog, Readiness, And Model UX

| Function | Codex | Claude | Cursor adaptation | OpenCode adaptation |
| --- | --- | --- | --- | --- |
| Setup readiness | Resolver checks executable and returns catalog | Resolver checks executable and returns catalog | Add Cursor readiness payload with binary, version/auth if available | Add OpenCode readiness payload with binary, version, auth providers, and model-catalog availability |
| Model suggestions | `codex debug models` JSON | Static defaults from Anthropic Claude API aliases plus `claude --help` effort parsing | Cursor likely has `agent models`; verify output format and timeout behavior | Use `opencode models [provider]` with a timeout; avoid `--refresh` in normal readiness because it updates cache from models.dev |
| Auth status | Not explicitly probed | Not explicitly probed | Cursor should probe `agent status` or `agent about`; support `CURSOR_API_KEY` and login guidance | Probe `opencode auth list`; report provider names/count and guide operators to `opencode auth login` |
| Reasoning effort suggestions | From Codex model catalog | Claude defaults or help | Empty for Cursor unless real values exist | Offer provider-specific `--variant` values only when model metadata or explicit defaults are known; otherwise keep free-form/empty |
| Remote UI harness list | Built from setup payload; fallback hardcodes Codex/Claude | Same | Update fallback and adapter helper so Cursor is not treated as Codex | Update fallback and adapter helper so OpenCode is not treated as Codex |

## Skills

| Function | Codex | Claude | Cursor adaptation | OpenCode adaptation |
| --- | --- | --- | --- | --- |
| Discovery roots | `HOME/.codex/skills`, `HOME/.agents/skills`, workspace `.agents/skills` | `HOME/.claude/skills`, workspace `.claude/skills` | Cursor skill roots are unverified; likely `.cursor` conventions, but do not assume `SKILL.md` support without local proof | Official docs list `.opencode/skills`, `HOME/.config/opencode/skills`, `.claude/skills`, `HOME/.claude/skills`, `.agents/skills`, and `HOME/.agents/skills` |
| Trigger character | `$` | `/` | Cursor UI uses `/` commands, but Tycho skill trigger needs verification against Cursor-compatible skill mechanism | No manual trigger character; OpenCode exposes skills to agents through the native `skill` tool, so Tycho autocomplete should use a harness-specific insertion/prompt strategy |
| Remote skills endpoint | Generic `GET /projects/:key/skills/:harness` | Same | Reuse after `SkillDiscovery.roots_for` and trigger rules support Cursor | Reuse after `SkillDiscovery.roots_for` adds OpenCode roots and permissions/duplicates are handled | <!-- local-path-ok -->

## UI And Operator Surfaces

| Surface | Current behavior | Cursor adaptation | OpenCode adaptation |
| --- | --- | --- | --- |
| TUI project editor | Harness choices from `HQ.harness_keys` | Mostly automatic after registration | Mostly automatic after registration |
| TUI agent editor | Harness choices from `HQ.harness_keys`; free-form model/effort inputs | Register Cursor; decide whether to suppress effort for Cursor | Register OpenCode; label effort as OpenCode `variant` or leave it free-form/optional |
| TUI chat/detail | Uses generic parser entries, memory, summary, attachments, session id | Works after parser/session/structured result support | Works after parser/session/structured result support |
| Interactive terminal open | Codex and Claude command builders each have an interactive branch | Add Cursor interactive branch using native `agent` plus resume/workspace/model | Add OpenCode interactive branch using plain `opencode` or `opencode run -i`, plus `--dir`, `--session`, `--model`, and optional `--agent` |
| Remote UI project/agent forms | Harness options come from setup payload; frontend adapter fallback maps unknown to Codex | Add Cursor setup item and JS adapter fallback for `cursor` | Add OpenCode setup item and JS adapter fallback for `opencode` |
| Remote UI setup | Shows built-in Codex/Claude plus custom harnesses | Add Cursor readiness and auth messages | Add OpenCode readiness, version, auth-provider, model-catalog, and config-path messages |
| CLI `tycho agent create` | Generic supported-harness validation | Works after registration | Works after registration |
| Schedules | Use project default harness through `AgentStore.create_scheduled` | Works after command builder/parser support | Works after command builder/parser support |
| Clone/archive | Generic agent state/log handling | Works unchanged | Works unchanged |

## Cursor Capability Classification

| Tycho capability | Cursor status | Notes |
| --- | --- | --- |
| Built-in selection in config/TUI/Remote UI/CLI | Adaptable | Low risk after registration and frontend fallback changes |
| Detached run lifecycle, logs, stop, hooks | Adaptable | Existing process wrapper works |
| Headless live streaming | Adaptable with parser work | Cursor supports `stream-json` and partial streaming, but event forms are unstable enough to require fixtures |
| Native session resume | Adaptable with verification | `--resume` exists in examples; exact bootstrap and emitted id fields need real capture |
| Structured result parity | Partial | Prompt-only, best-effort; no schema guarantee like Codex/Claude |
| Inquiry and attachments | Adaptable after structured normalization | Generic Tycho flows can consume normalized hashes |
| Model selection | Adaptable | `--model` is visible in docs/examples |
| Reasoning effort | Unsupported for now | Do not present a control unless Cursor exposes a stable equivalent |
| Full access sandbox | Partial/needs decision | `--force`, `--trust`, `--approve-mcps`; possibly `--sandbox disabled` |
| Restricted sandbox | Partial/needs real tests | `--sandbox enabled` exists, but `.cursor/sandbox.json` behavior has had contradictory reports |
| Skill autocomplete | Unknown | Need proof of Cursor-compatible skill roots and invocation syntax |
| Catalog/readiness | Adaptable with probing | `agent status/about/models` appear available in references; output shape must be captured |
| Interactive terminal mode | Adaptable | Native `agent` interactive exists; resume behavior needs verification |

## OpenCode Capability Classification

| Tycho capability | OpenCode status | Notes |
| --- | --- | --- |
| Built-in selection in config/TUI/Remote UI/CLI | Adaptable | Low risk after registration and frontend fallback changes |
| Detached run lifecycle, logs, stop, hooks | Adaptable | Existing process wrapper works with `opencode run` |
| Headless live streaming | Adaptable with parser work | `opencode run --format json` provides raw JSON events, but Tycho needs captured fixtures for event names and final-message behavior |
| Native session resume | Adaptable and verified | Use `opencode run --session <id>` after capturing the emitted session id; avoid global `--continue` |
| Structured result parity | Partial | Prompt-only, best-effort; no schema flag found in OpenCode CLI/config docs |
| Inquiry and attachments | Adaptable after structured normalization | Generic Tycho flows can consume normalized hashes; local file inputs can later map to `--file` |
| Model selection | Adaptable | `--model <provider/model>` is supported by `opencode run` |
| Reasoning effort | Adaptable | `--variant` maps reasonably to Tycho's effort field, but values are provider-specific |
| Full access sandbox | Partial | OpenCode 1.18.4's `--auto` approves permissions that are not denied; OpenCode `deny` rules still take precedence |
| Restricted sandbox | Partial | Use OpenCode permission config (`allow`, `ask`, `deny`) rather than trying to emulate Codex sandbox modes |
| Skill autocomplete | Adaptable with UX decision | Skill roots are documented, but OpenCode uses a native skill tool rather than a slash/dollar trigger |
| Catalog/readiness | Adaptable with probing | `auth list`, `models`, `agent list`, and `debug paths` provide enough readiness data with timeouts/caching |
| Interactive terminal mode | Adaptable | Plain `opencode` and `opencode run -i` exist; resume behavior needs real interactive verification |

## OpenCode Capability Inventory

Local versions inspected: `opencode 1.15.13` during initial research, `opencode 1.17.10` during parser fixture capture, and `opencode 1.18.4` for the sleep-circuit-breaker pre-execution probe.

Primary docs inspected: OpenCode CLI, config, agents, permissions, MCP servers, commands, and skills docs at `https://opencode.ai/docs/`.

### OpenCode CLI Surface

| Capability | Local/official fact | Tycho implication |
| --- | --- | --- |
| Executable | `opencode --version` prints `1.15.13`; command is available as `opencode` | Add built-in harness `opencode`, resolver env `TYCHO_OPENCODE_BIN`, fallback paths, and version command `opencode --version` |
| Non-interactive run | `opencode run [message..]` sends a prompt from argv | Implement headless command around `opencode run`; consider prompt length limits because there is no documented prompt-file flag |
| Raw output | `opencode run --format json` is documented locally as raw JSON events | Add `HQ::Parser::OpenCode`; first implementation needs real NDJSON fixtures before treating parser mapping as stable |
| Tool start timing | A live 1.18.4 `bash` probe emitted one `tool_use` record only after completion, with `state.status: completed`; no pending/running record appeared | Keep the sleep circuit breaker disabled for OpenCode until a real pre-execution fixture proves an earlier stable signal |
| Workspace | `opencode run --dir <path>` runs in a directory; top-level default command accepts a project path | Use `--dir <workspace>` plus process `chdir` for parity with Tycho's detached runner |
| Model | `-m, --model` accepts `provider/model` | Map Tycho model directly to `--model` |
| Reasoning effort | `--variant` is described as provider-specific reasoning effort | Map Tycho `reasoning_effort` to OpenCode `--variant`, but label it as provider-specific and allow empty |
| Agent selection | `--agent` selects an OpenCode agent; `opencode agent list` lists primary/subagents | Tycho can expose model separately from harness; agent selection is probably an OpenCode-specific advanced option, not Tycho's `agent` field |
| Session resume | `-s, --session` continues a session id; `-c, --continue` continues the last session; `--fork` can fork before continuing | Persist emitted OpenCode session id and resume with `--session <id>`; verified through a two-turn `tycho agent create --harness opencode --run` / `tycho agent send` smoke test |
| Attachments | `-f, --file` attaches one or more files | Tycho already has attachment normalization; later integration can pass local file attachments through `--file` for initial prompts |
| Automatic mode | OpenCode 1.18.4's `--auto` auto-approves permissions not explicitly denied | Map `danger-full-access` to this flag only when operator intent is clear; explicit deny rules still matter |
| Interactive mode | `opencode run -i` runs direct interactive split-footer mode; plain `opencode [project]` starts TUI | Add an interactive command branch using either `opencode run -i` or plain `opencode`, then verify resume behavior |
| Headless server | `opencode serve` starts an HTTP API server | Tycho uses `opencode run` for managed-agent execution; server mode is not part of the current harness integration |
| Remote attach | `opencode run --attach http://localhost:4096` attaches to a running OpenCode server | Not needed for v1; useful if Tycho later manages an OpenCode server per project |
| Auth/readiness | `opencode auth list` lists configured provider credentials; local machine shows Anthropic, Google, and Z.AI credentials | Setup readiness can report credential count/provider names without validating every model |
| Model catalog | `opencode models [provider] [--verbose] [--refresh]` lists models | Harness catalog can call `opencode models` with timeout; avoid `--refresh` during normal readiness |
| Agent catalog | `opencode agent list` lists built-in/custom agents and permissions | Useful for diagnostics, but too verbose for every setup call unless summarized/cached |
| Sessions | `opencode session list --format json` exists; `opencode export <sessionID>` exports session JSON | Use for diagnostics/backfill if raw log parsing misses a session id |
| Debug paths | `opencode debug paths` prints data/config/cache/state/tmp roots | Readiness can include path hints when troubleshooting auth, logs, and config |

### OpenCode Agent, Permission, And Tool Model

| Area | Fact | Tycho implication |
| --- | --- | --- |
| Built-in agents | Official docs describe primary agents `build` and `plan`, and subagents `general`, `explore`, and `scout`; local `agent list` also showed additional configured primary agents like `summary`, `title`, and `compaction` | Tycho should not equate OpenCode agents with Tycho harnesses. Harness remains `opencode`; OpenCode `--agent` is a harness-specific option or template setting |
| Agent permissions | Official docs describe permission actions `allow`, `ask`, and `deny`; local `agent list` prints merged rules | Tycho sandbox mapping should rely on OpenCode permission config plus `--auto`; do not assume Tycho can fully emulate Codex sandbox modes |
| Plan-style operation | Official docs position `plan` as analysis/review without edits by default | Tycho can recommend `--agent plan` for review-only templates once adapter-specific template options exist |
| MCP | Official docs support local and remote MCP servers configured under `mcp`; local CLI has `opencode mcp add/list/auth/logout/debug` | Tycho should not manage OpenCode MCP directly in v1; readiness can mention MCP availability and rely on OpenCode config |
| Commands | Official docs support custom slash commands in global `HOME/.config/opencode/commands/` and project `.opencode/commands/` | This is parallel to Tycho skills, not a direct replacement. Skill autocomplete should not surface commands unless Tycho intentionally indexes them |
| Skills | Official docs list OpenCode-native, Claude, and Agents skill roots; local CLI has `opencode debug skill` | Add OpenCode roots to discovery, but make the UI/prompt behavior harness-specific because OpenCode uses a native skill tool instead of manual `$` or `/` insertion |

### OpenCode Parser And Structured Result Plan

| Tycho capability | OpenCode status | Notes |
| --- | --- | --- |
| Raw log parsing | Adaptable, partially fixture-backed | `--format json` provides raw events; Tycho now has sanitized basic and tool-use fixtures from OpenCode 1.17.10 |
| Assistant text | Adaptable | Real `type=text` / `part.type=text` events are parsed without duplicating step metadata |
| Tool calls | Adaptable, fixture-backed | Real completed `tool_use` events carry tool name, input, and output under `part.state`; a bash-denied fixture showed OpenCode hides/refuses Bash and may continue with other tools rather than emitting a separate denial event |
| Usage/cost | Adaptable | Real `step_finish` events include `part.tokens` and `part.cost`; `stats` and session export remain diagnostic/backfill options |
| Session id | Adaptable, fixture-backed | Use emitted session id if present; otherwise derive from session list/export only as a fallback |
| Structured output | Partial, fixture-backed | No schema flag found in local help or official CLI docs. Cold runs receive the canonical result schema in execution-only guidance that is omitted from raw prompt headers and `memory.jsonl`; Tycho then uses its existing fallback parser |
| Inquiry and attachments | Partial | Reuse Tycho normalizer after parser extracts a final JSON object; pass initial local files with `--file` later |
| Native resume prompt policy | Adaptable | Once a session id is known, send only the latest user message using `--session <id>` like Codex/Claude native resume paths |

### OpenCode Implementation Slices

1. Foundation: register `opencode`, add executable/version resolution, setup readiness, command-builder branch, and tests for `opencode run --format json --dir`.
2. Fixture capture: basic text, completed tool-use, structured JSON, bash-denied, and resumed-session fixtures are stored under `test/fixtures/parser/opencode/`.
3. Parser/session: implement `HQ::Parser::OpenCode`, capture session id, normalize assistant/tool/result events, and reuse native resume prompt policy.
4. Structured result: prompt for Tycho's final JSON shape, parse final assistant/result JSON best-effort, and document that schema enforcement is weaker than Codex/Claude.
5. Catalog/UI: expose version/auth/model readiness, map `reasoning_effort` to `--variant`, and consider adapter-specific OpenCode agent selection only after v1 works.
6. Smoke verification: a temp-state CLI run created an OpenCode agent, finalized the first detached run, sent a second message with the persisted `--session`, and captured both summaries plus token usage in memory.

## Cursor Recommended Implementation Slices

1. Foundation: add `cursor` built-in key, executable resolver, setup payload placeholder, command builder branch, and tests for argv/stdin command shape.
2. Parser: capture realistic Cursor NDJSON fixtures and implement `HQ::Parser::Cursor`, including partial-output dedupe and unknown event handling.
3. Session and summary: capture/persist session id, resume with latest user message only, normalize result/prose fallback, and append memory.
4. UI/catalog: add Cursor readiness, auth/model probes, Remote UI adapter fallback, and hide unsupported effort controls.
5. Skills/docs: add Cursor skill discovery only after verifying roots and trigger behavior; document auth, sandbox, and headless gotchas.

## Cursor Verification Checklist

- `bin/test` includes Cursor command-builder, parser, structured-result, session, registry, setup, and skill tests.
- A local real-run capture records Cursor CLI version, `agent --help`, `agent status/about/models` output shapes, and a small `stream-json` run with assistant text, tool calls, result, and session id.
- Browser verification covers Remote UI harness selection, setup readiness, chat streaming, details toggle, and skill picker behavior if Cursor skills are enabled.

## Sources

- Local Tycho files inspected: `lib/hq/harness_registry.rb`, `lib/hq/domain/agent_command_builder.rb`, `lib/hq/domain/managed_agent.rb`, `lib/hq/parser.rb`, `lib/hq/parser/codex.rb`, `lib/hq/parser/claude.rb`, `lib/hq/domain/agent_structured_result.rb`, `lib/hq/domain/harness_catalog.rb`, `lib/hq/domain/skill_discovery.rb`, `lib/hq/remote_server.rb`, `lib/hq/remote_ui/assets/app.js`, `lib/hq/cli_command.rb`, and related tests.
- Cursor CLI product/docs: <https://cursor.com/cli>, <https://cursor.com/docs/cli/reference/output-format>.
- Cursor CLI parser/sandbox references: <https://forum.cursor.com/t/stream-partial-output-assistant-events-have-multiple-undocumented-forms-how-should-consumers-parse-them/156289>, <https://forum.cursor.com/t/tool-call-completed-event-lost-after-connection-reconnect-in-stream-json-mode/157593>, <https://forum.cursor.com/t/headless-agent-p-ignores-sandbox-json-and-generates-helper-policy-with-disabletmpwrite-false/157095>.
- External integration reference: <https://github.com/mattpocock/sandcastle/issues/673>.
- Proposal reviewed: <https://github.com/firewalker06/tycho/issues/45>.
- Anthropic Claude model aliases: <https://platform.claude.com/docs/en/about-claude/models/overview>.
- Local OpenCode CLI inspected: `opencode --version`, `opencode --help`, `opencode run --help`, `opencode auth list`, `opencode models --help`, `opencode agent list`, `opencode session list --help`, `opencode serve --help`, `opencode mcp --help`, `opencode debug --help`, `opencode debug paths`, and `opencode debug skill --help`.
- OpenCode official docs: <https://opencode.ai/docs/cli/>, <https://opencode.ai/docs/config/>, <https://opencode.ai/docs/models/>, <https://opencode.ai/docs/agents/>, <https://opencode.ai/docs/permissions/>, <https://opencode.ai/docs/tools/>, <https://opencode.ai/docs/skills/>, <https://opencode.ai/docs/mcp-servers/>, <https://opencode.ai/docs/commands/>, and <https://opencode.ai/docs/server/>.

## Tycho's Current Prompt Transport Contracts

These minimum versions are the releases validated by Tycho. Compatible later
releases must keep the stated CLI and event contracts:

| Harness | Validated version | Prompt transport |
| --- | --- | --- |
| Claude Code | 2.1.312 | Print-mode stdin for new and resumed runs; `stream-json` output; resume and JSON Schema output. |
| agy | 1.5.1 | `--print --input-format text` with stdin for new and resumed runs; `stream-json` output and JSON Schema output. |
| Pi | `@mariozechner/pi-coding-agent` 0.73.1 | Native JSON event mode. |
| Codex | Current installed contract | Stdin with `exec -` or `exec resume ID -`; JSON output. |
| OpenCode | Current installed contract | Native JSON event mode; prompt remains in argv until explicitly migrated. |

Command builders declare whether the adapter owns argv or stdin transport.
Preserve exact prompt bytes, raw logs, and the canonical transcript for every
transport. Never put prompt-bearing runner configuration in the environment.
Custom Claude-compatible wrappers belong in `custom_harnesses` with
`adapter: claude` and an `execution_command`; keep provider-specific details in
the wrapper or command configuration, not HQ.


Built-in harness executables can be overridden with `TYCHO_CODEX_BIN`,
`TYCHO_CLAUDE_BIN`, `TYCHO_OPENCODE_BIN`, `TYCHO_PI_BIN`, and `TYCHO_AGY_BIN`.
Codex uses JSON output and the canonical `schemas/agent_result.json` schema.
Claude and Claude-compatible wrappers use `stream-json`; OpenCode and Pi use
their native JSON event modes. Tycho persists native `session_id` values for
Claude, Codex, OpenCode, Pi, and agy and reuses them after the first run. The
canonical transcript remains `memory.jsonl`; when no native session is known,
Tycho replays its complete promptable history.
