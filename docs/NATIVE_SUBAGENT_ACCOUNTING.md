# Native subagent accounting

This inventory covers all built-in adapters in `HQ::BUILTIN_HARNESSES`.
Custom harness profiles use their declared adapter's contract. A wrapper must
retain that contract to use its accounting. All costs are estimates, not bills.

| Harness | Available native telemetry | Does the parent cost include native children? | Limit |
| --- | --- | --- | --- |
| Codex | JSON turn token counters; collaboration items identify child threads but contain no child usage | Not established by the JSON contract | No child token, model, tier, or cost allocation. Mixed observed models cannot use the final model's rate. |
| Claude | Result `total_cost_usd` and `modelUsage`, including nested children | Yes | Model buckets combine parent and children. A child-only share and a tier split cannot be recovered from model buckets. Result `usage` covers the main loop only. |
| OpenCode | JSON `step_finish` parts contain cost and token categories for the parent session | The individual parent steps exclude separate child sessions | The run stream filters other sessions. It does not export the child messages or their models. Session-header totals from other interfaces must not be added to these steps. |
| Pi | Assistant `message_end` usage and cost; the sample `subagent` extension returns child messages in structured tool details | Parent assistant usage excludes child processes | Extensions have no universal child billing protocol. Tycho supports the sample's `details.results[].messages` shape and marks other shapes unavailable. |
| Agy | Result input, output, and cache-read counts | Unknown | The supported event envelope has no child identity, model, tier, cost, or inclusion contract. Native attribution is unavailable. |
| Dsh | `status` / `step_end` token categories | Unknown | The supported headless envelope has no child billing identity, observed model, tier, or cost scope. Native attribution is unavailable. |

Sources checked for the supported stream boundaries:

- [Codex JSON event types](https://github.com/openai/codex/blob/main/codex-rs/exec/src/exec_events.rs)
- [Claude cost and usage reference](https://code.claude.com/docs/en/agent-sdk/cost-tracking)
- [Claude per-subagent attribution limitation](https://github.com/anthropics/claude-agent-sdk-typescript/issues/293)
- [OpenCode noninteractive session filtering and step output](https://github.com/anomalyco/opencode/blob/dev/packages/cli/src/run/noninteractive.ts)
- [Pi sample subagent extension](https://github.com/badlogic/pi-mono/blob/main/packages/coding-agent/examples/extensions/subagent/index.ts)
- Agy and Dsh contracts: the repository parsers and synthetic parser fixtures,
  [Agy parser](../lib/hq/parser/agy.rb) and [Dsh parser](../lib/hq/parser/dsh.rb).

## Metrics contract

`tycho metrics query` returns each run's `native_subagents` report and
`cost_with_native_subagents`. The latter contains `known_amount_usd`, a complete
`amount_usd` only when scope and costs permit it, and `coverage`. Session rows
have the same combined cost fields. The query summary exposes
`known_cost_with_native_subagents_usd` and `native_subagent_partial_run_count`.
An unavailable value is `null`. It does not mean zero.

The existing `estimated_cost` is the parent adapter's metric. For Codex, that
legacy estimate does not establish child inclusion. The combined report leaves
its known total unavailable when inclusion is unknown. Saved cost snapshots,
run summaries, their price provenance, and Tycho-managed child runs stay intact.
Managed child agents remain separate run rows; no delegation-tree traversal is
used for native accounting. Do not add managed child rows again to a report
that already selected those rows.

Claude's inclusive result is used once. Modern resumed results retain the
existing consecutive-snapshot delta rule. Session-scoped model buckets stay
labelled as session values; never sum them as run deltas. Model costs are
reported independently of the unknown child-only share and tier split.

Pi child assistant records use their own model, provider, token categories,
and reported cost. If cost is absent, supported OpenAI providers use the
current pricing module with the child's tier and cache context. Pi uncached
input, cache reads, and cache writes are converted to OpenAI's inclusive input
count before pricing. An unknown model or tier stays unpriced. If no tier is
reported, attribution says `unavailable`; list-price fallback retains the
pricing module's explicit standard-tier assumption. Extension aggregate model
labels are not used because they can hide a model change. An aggregate cost
without messages is a known partial amount with unavailable model attribution.

Only terminal tool results are read. Nested child messages are counted directly;
ancestor usage summaries are not added to them. Stable tool-call/result-index/
message identities remove duplicate views and resumed telemetry. Parent Pi
messages and OpenCode steps are also deduplicated by stable IDs in metrics.
Equal usage with distinct IDs is retained. Missing or conflicting child IDs
make coverage partial or unavailable. No raw transcript search or extension
execution is used. Child text, prompts, tool inputs, and stderr are excluded
from metrics and provenance.

Coverage describes the observed native calls. Unreported extensions, missing
messages, and unknown stream contracts cannot prove a complete native total.
Historical metrics without these fields are not silently backfilled or priced.

## Verification

[Native usage tests](../test/native_subagent_usage_test.rb) use synthetic
messages and existing synthetic Claude fixtures. Cases cover single and mixed
models, inclusive and separate totals, nested children, cache categories, child
tiers, unknown prices, missing and malformed telemetry, duplicate result views,
resume replay, managed-agent separation, custom profiles, and explicit limits
for all six adapters. Existing snapshot and Claude resume tests verify retained
costs. No live sensitive telemetry or paid subagent execution is needed.
