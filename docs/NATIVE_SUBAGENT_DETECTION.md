# Native subagent detection

Tycho retains its existing run cost calculation, saved amounts, rates, and
historical snapshots. It does not calculate separate native child costs or a
combined parent/child total.

A positive harness signal marks a numeric cost with `~`. The existing hover
cost text is retained. The cost is also a keyboard- and touch-accessible
explanation control. Enter, Space, or a tap opens the explanation. Escape,
an outside click, or a second activation closes it. The explanation says:

> This run used built-in subagents. The harness may include their usage in the total or omit it, so this cost is approximate.

Without a positive signal, the normal display stays unchanged. `Untracked`
and `Unavailable` stay unchanged when no numeric cost exists. A reported zero
is numeric and can display as `~$0.0000`. Existing partial-cost `+` suffixes stay.

## Supported signals and limits

| Harness adapter | Positive signal | Limit |
| --- | --- | --- |
| Codex | Completed `collab_tool_call` item for `spawn_agent`, with completed status and at least one receiver thread ID | Failed attempts and streams that omit collaboration items do not prove native use. |
| Claude | Assistant `Agent` or older `Task` tool-use block, or an assistant message with a nonempty `parent_tool_use_id` | Tool invocation proves native activity, not its cost or success. Model usage buckets alone are not a detection signal. |
| OpenCode | `tool_use` task part with an explicit child `sessionId` or `sessionID` in state metadata | A task name without a child session is insufficient. Other stream shapes remain undetected. |
| Pi | Explicit `subagent` tool execution start/end or a `subagent` tool-result message | Pi core has no built-in subagent facility. These signals support the standard subagent extension as harness-level native use. Other extensions and names are not inferred. |
| Agy | None in the supported event contract | No reliable explicit native-use signal is established. |
| Dsh | None in the supported headless contract | No reliable explicit native-use signal is established. |

Custom harness profiles use their declared adapter's signal contract. Text,
prompts, model changes, token counts, costs, shell commands, and tool names
from unrelated harness protocols are not evidence. In particular, a command
that creates a Tycho-managed child does not trigger detection. Managed
parent/child relationships and delegated reports remain separate.

Prompt headers are excluded by the process-output boundary. Older raw logs
with a prompt header but no proven output boundary do not establish detection.
Standalone structured harness events remain usable.

Detection is scoped to one run. A later ordinary run does not inherit an
earlier run's marker. Stream projection can mark usage after a positive
signal; the completed run summary also records the result. Rebuilding from
raw logs can record the same signal. Existing saved summaries are not
rewritten. Without retained positive evidence, the normal display remains;
that does not prove that the harness used no native subagents.

Relevant stream contracts:

- [Codex JSON collaboration items](https://github.com/openai/codex/blob/main/codex-rs/exec/src/exec_events.rs)
- [Claude subagents](https://code.claude.com/docs/en/agent-sdk/subagents)
- [OpenCode task tool](https://github.com/anomalyco/opencode/tree/dev)
- [Pi sample subagent extension](https://github.com/badlogic/pi-mono/blob/main/packages/coding-agent/examples/extensions/subagent/index.ts)

Synthetic detection and persistence tests are in
[the detection test](../test/native_subagent_detection_test.rb). Browser
checks use [the cost fixture](../test/browser/native_subagent_cost_fixture.rb)
and [the cost smoke check](../test/browser/native_subagent_cost_smoke.js).
