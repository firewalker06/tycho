# Card 941: bulk archive choices

[Card 941](https://fizzy.startkit.tech/1/cards/941) requests question and
descendant choices for the Agents page bulk archive action.

## Baseline

The starting commit was `80db7b99bcef407d290a1f30aba424ed5732ea13`.
The isolated Chrome fixture used the starting `app.js` with the current server.
It created a stored unanswered question and a parent with two descendant levels.
On both desktop and mobile, the old dialog had zero choice controls. The parent
and the agent with a question archived successfully. The child stayed active.
The reported server failures did **not** reproduce on this starting commit.
The missing question choice and missing descendant archive did reproduce.

## Change

The existing confirmation dialog now shows **Ignore unanswered questions** and
**Archive all descendants**, both checked. Clear the first choice to keep agents
with questions active. Clear the second choice to keep unselected descendants
active. Explicitly selected descendants stay selected.

The client expands the complete active tree on each server, removes duplicate
keys, and reads current work-state tokens before confirmation. It sends those
tokens to the existing guarded archive endpoint. The server still owns stopping,
archive history, schedule reconciliation, rollback, and work-state validation.
A work-state conflict leaves the affected server group active and requires a new
confirmation. Other server groups can complete independently.

Only keys confirmed as archived stay removed. The result names agents kept
active by the choices or by a failed request. No configuration, schema, dependency,
terminal input, or server archive policy changed.

## Browser checks

Run `TYCHO_REMOTE_UI_BULK_ARCHIVE_ONLY=1 bin/remote-ui-smoke` from the repository
root. Use `TYCHO_REMOTE_UI_CAPTURE_DIR=path/to/evidence` outside the repository to
keep screenshots and results. Set `TYCHO_REMOTE_UI_BULK_ARCHIVE_BASELINE=path/to/app.js`
to repeat the baseline check. The test asserts that the baseline has no new choice
controls, so an accidental candidate response fails the comparison.

The entry path is the Agents page. Each trial uses new browser context state and
an isolated server with temporary config and log roots. No provider runs. The
fixture writes synthetic questions to its temporary agent store. Chrome version,
viewport, device scale, theme, and candidate asset hashes are in the saved result.
The widths are 1440 and 390 CSS pixels; height is 900; device scale is 1; theme is
Dark. These are desktop Chrome and a modeled mobile viewport, not a device test.
Each required case runs once per viewport.

| Case | Action and measurement | Pass criterion |
| --- | --- | --- |
| Defaults | Open bulk archive with a question and a collapsed three-level tree | Both choice controls visible and checked before acceptance |
| Layout | Measure dialog edges, horizontal overflow, and choice row heights | Dialog inside viewport, overflow at most 1 CSS pixel, rows at least 44 CSS pixels |
| Keyboard and refresh | Toggle a choice with Space and force a refresh | Space changes choice; defaults survive refresh |
| Cancel | Cancel the confirmation | Parent and question stay active |
| Alternatives | Clear both choices, then change each choice independently | Only requested agents archive; retained questions and descendants remain active |
| Empty operation | Keep the only selected question active | Zero archive POST requests |
| Mixed and overlapping | Select child, grandchild, question, and ordinary agent, with an unselected leaf below grandchild | Five unique request keys and five real server archives |
| Work changed | Add a real question after opening confirmation | Server returns work-changed conflict; agent remains active and returns to UI |
| Partial result | Inject one success and one refusal | Only confirmed key remains removed; refused key returns and appears in result |
| Server groups | Regression test: one server succeeds, the other is unreachable | Healthy-server agent stays removed; failed-server agent returns and appears in result |

The partial response is synthetic. Successful default and alternative archives,
and the work-state conflict, use the real isolated API. The server-group check
uses the existing JavaScript regression harness.

## Evidence

- [Desktop baseline](../assets/card-941/bulk-baseline-1440.png)
- [Mobile baseline](../assets/card-941/bulk-baseline-390.png)
- [Desktop defaults](../assets/card-941/bulk-defaults-1440.png)
- [Mobile defaults](../assets/card-941/bulk-defaults-390.png)
- [Desktop retained agents](../assets/card-941/bulk-retained-1440.png)
- [Mobile retained agents](../assets/card-941/bulk-retained-390.png)
- [Desktop partial result](../assets/card-941/bulk-partial-1440.png)
- [Mobile partial result](../assets/card-941/bulk-partial-390.png)
- [Browser assertions](../assets/card-941/bulk-results.json)
- [Baseline observations](../assets/card-941/bulk-baseline.json)
- [Verification plan](../assets/card-941/verification-plan.json)
- [Verification observations](../assets/card-941/verification-observations.json)
- [Verification verdict](../assets/card-941/verification-verdict.txt)
