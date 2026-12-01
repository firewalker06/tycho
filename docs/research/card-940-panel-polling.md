# Card 940: open panel snapshots during global polling

[Card 940](https://fizzy.startkit.tech/1/cards/940) reports that Summary refreshes when opened through the agent button group.

## Reproduction and cause

The Chrome fixture opens Conversation and clicks Summary in the real button group. It then changes synthetic source counts, native run identity, unread state, Focus data, and queued messages. The production global polling timer performs the refresh. The test does not call the global refresh function or use a synthetic clock.

Summary rendered from live agent fields. A poll could change its totals and replace its reading node. PR reconciliation protected the saved diff but did not protect the complete PR shell. Conversation rendered relative time labels again, which changed its HTML even when the message snapshot did not change.

The audit also found a separate PR defect: a saved diff opened beside Summary could stay on its loading screen. The deferred renderer accepted only the dedicated PR route. It now accepts the PR side panel selection.

## Change

- Save Summary display data separately from live agent data. Refresh or navigation can replace that snapshot. Keep the selected historical run.
- Preserve unchanged Summary, PR shell, and message nodes during background renders. Use message data to identify a Conversation snapshot, so relative timestamps do not replace it.
- Preserve nested content once. Reconciliation must not move a saved diff out of an already retained PR shell.
- Keep the open attachment snapshot when background agent or native-run fields change. Deliberate context changes still reconcile it.
- Keep Conversation metadata, load-new-message controls, Summary freshness notices, queue controls, and global unread indicators live.

The live freshness notice is measured separately from saved Summary content. It can announce available messages without replacing the reading snapshot.

## Verification protocol

Chrome 158.0.8127.37, dark theme, device scale 1, fresh browser contexts. Split and Detail only use 1440 × 900 CSS pixels. Mobile uses a modeled touch viewport at 390 × 900. Detail only uses the full attachment viewer for its file case. Other arrangements also inspect mounted peers hidden by the layout.

The test configures 300 ms global intervals and shortens the activity interval to the same duration. It retains the production scheduler and the 3-second form quiet period. Each case waits for at least two timer callbacks and a changed source count. It also forces shell age expiry before the next timer callback, so shell completion is part of the audit.

The synthetic backend serves real Ruby API responses. The browser fixture changes count, native-run, and unread fields at the response boundary. Focus changes and queued messages use the isolated API. PR refresh uses a local fake GitHub endpoint with a long saved diff. No real agent, provider, account configuration, or project logs are used.

For each case, record requests, before/after display text, live notice text, node identity and connection, visible/hidden peers, scroll, focused control, draft, text selection, selected Summary run, preview identity, iframe input state, and current agent data. Pass requires zero snapshot-data changes, the same connected content node, exact scroll/draft/selection preservation, no full panel reads, and a live unread indicator. There is one trial per panel/layout, with at least two timer polls per trial. The request log and raw JSON retain the measurements.

Run from the repository root:

```sh
TYCHO_REMOTE_UI_PANEL_POLL_ONLY=1 TYCHO_REMOTE_UI_CAPTURE_DIR=path/to/external/evidence bin/remote-ui-smoke
```

The fixture also checks deliberate Focus and header refresh, historical Summary selection through two more timer polls, explicit attachment cache refresh, Settings navigation and return, and delivery of queued Conversation messages through the real incremental loader.

## Regression context

[PR 407](https://github.com/firewalker06/tycho/pull/407) protected preview nodes and native composer undo/redo, while deliberately keeping Summary counts live. Card 940 changes that Summary-count policy: an open Summary is now a snapshot. The attachment polling regression keeps the preview and undo/redo checks and now expects frozen Summary totals.

[PR 413](https://github.com/firewalker06/tycho/pull/413) prevented nested mobile scroll gestures from causing a forced refresh and added Refresh conversation. Its browser regression remains part of this verification.

The browser evidence uses synthetic data. Physical mobile browser chrome and native touch behavior are outside this panel-polling claim.

## Results

The pinned baseline and candidate both completed the 15-case audit. The candidate passed all 135 verifier assertions and all deliberate-action checks in three layouts.

| Panel | Baseline observations | Candidate in all three layouts |
| --- | --- | --- |
| Focus | Saved data and node stayed stable. | Stable data and node; disclosure, scroll, draft, and focus retained. |
| Summary | Data changed and node was replaced in all layouts. | Same snapshot and node; selected historical run retained. |
| PRs | Shell replaced in split and Detail only; stable in this mobile sample. A diff beside Summary stayed on Loading PR diff. | Complete shell and saved diff retained; side-panel diff rendering completes. |
| Conversation | Relative time text changed and message nodes were replaced in all layouts. | Same message snapshot and node; new messages remain available through the incremental loader. |
| Attachment | Native-run changes cleared split and mobile previews. Standalone Detail only stayed stable. | Preview identity, iframe input, content node, and scroll retained. |

Each candidate interval made zero dedicated full-panel reads. Catalog, activity, agent detail, project, setup, schedules, and resource-refresh requests remained permitted. Underlying agent counts changed while displayed Summary totals stayed fixed. Unread badges changed between 0 and 1 as required. Summary freshness notices updated separately.

The candidate app asset SHA-256 is `943e26200ac3a4e50285eafd4d4d60d7932022174b128b30bd9aefd547309529`. The attached external evidence contains full before/after JSON, request logs, screenshots, verifier inputs/output, and a standalone HTML report.

The PR 407 attachment polling regression passed, including zero preview reads, retained iframe state, and native composer undo/redo. The PR 413 mobile gesture regression passed with zero forced refreshes for three gestures and one successful deliberate refresh. The Remote server suite and preliminary full `bin/test` passed. The final published PR head must also pass the required exact-head local CI signoff.
