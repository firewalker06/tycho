# Design system adoption

[Issue 623](https://github.com/firewalker06/tycho/issues/623) covers the 22 sections below. The application and guide use bulk-626 revision `c60abe4cc740eedcadddf0d71315f0d794b2addc`. The issue used `e5d69c8d` and the parity register uses `6375f0e62a3f5a901121e0cd232781de0b2c9854`.

Chrome 159 on macOS. Each result covers the state shown in [PR 633](https://github.com/firewalker06/tycho/pull/633). The evidence column names the screenshot pair. The captions give the viewport and theme. The fixtures used temporary agents and projects.

| Guide | Route | Evidence | Result |
| --- | --- | --- | --- |
| [Foundations](guide.html#preview-foundations) | `/ui#agents` | Create | Pass. The canvas, raised surface and brand action remain distinct in both themes. |
| [Actions](guide.html#preview-actions) | `/ui#agent/<key>` | Draft | Dark passes. Nord uses a dark fill for Send prompt instead of the guide’s teal brand fill [#635](https://github.com/firewalker06/tycho/issues/635). The pending upload disables submission. |
| [Product status](guide.html#preview-status) | `/ui#agent/<key>` | Settings | Pass. Running uses the status icon and label in both themes. |
| [Metadata badges](guide.html#preview-metadata-badges) | `/ui#settings` | Nord metadata | Pass for neutral styling. At 1440 × 900 and 390 × 844, the Prompt templates count in `/ui#settings` uses a neutral pill separate from the Ready status. The fill is slightly darker than the guide (#d4d8df versus #d8dee9). Conversation settings show labels, not badges. |
| [Menu overlay](guide.html#preview-overlays) | `/ui#agents` | Menu | Pass. The menu stays inside the screen. Escape restores focus. |
| [Confirmation flow](guide.html#preview-confirmation) | `/ui#project/<key>/edit` | Delete | Pass for project deletion. Cancel receives focus. Queue deletion still uses a browser prompt [#622](https://github.com/firewalker06/tycho/issues/622). |
| [Detail header](guide.html#preview-detail-header) | `/ui#agents` | Create, Panels | Pass on the Agents header and long agent names. The phone shortens the title and keeps the actions visible. |
| [Dropdown Toggle](guide.html#layout-choices) | `/ui#agents` | Sort | Pass. At 1440 × 1000 and 390 × 844, Enter opened Sort, Tab focused Projects ascending and Down Arrow selected Projects descending. Focus returned to Sort. A pointer click selected Projects ascending again. |
| [Responsive Panels](guide.html#guide-panels) | `/ui#agent/<key>` | Panels | Pass. Summary opens beside Conversation on desktop and replaces it on the phone. |
| [Attachments](guide.html#guide-attachment-count) | `/ui#agent/<key>` | Files | Pass. The count opens the collection. Saved rows show file details. The preview survives refresh [#621](https://github.com/firewalker06/tycho/issues/621). |
| [Delegated Agents](guide.html#guide-conversation-delegation) | `/ui#agent/<key>` | Report | Pass. The parent displays the child report. |
| [Agent Block](guide.html#guide-tree) | `/ui#agents` | Tree | Pass. The badge counts running descendants. The arrow expands and collapses the nested rows. |
| [Create menu](guide.html#guide-create) | `/ui#agents` | Create | Pass. Arrow Down highlights New agent. Escape restores focus [#618](https://github.com/firewalker06/tycho/issues/618). |
| [Review diff](guide.html#guide-review-diff) | `/ui#agent/<key>` | Diff | Pass. In Full diff, line 200 of large.txt includes a 240-character unbroken value. It stays on one line. At 1440 × 900 and 390 × 844 the diff scrolls horizontally without widening the page. See Long diff value in the PR for the start and end of the line. |
| [Section navigation](guide.html#preview-section-navigation) | `/ui#agent/<key>` | Panels | Pass. The selected tab remains visible when the panel changes. The header fixture also checked keyboard navigation. |
| [Searchable collection](guide.html#preview-searchable-collection) | `/ui#agents` | Grid | Pass. The grouped layout keeps the empty project and separate create actions. The project plus uses the guide size [#619](https://github.com/firewalker06/tycho/issues/619). |
| [Conversation settings](guide.html#guide-settings) | `/ui#agent/<key>` | Settings | Pass. Long keys wrap. The copy control stays with its value. The grid switches to one column at 380 px. |
| [Fields](guide.html#preview-fields) | `/ui#project/<key>/edit` | Fields | Pass. The empty field has a label. The error appears beside the field and submission disables the action. |
| [Information States](guide.html#preview-feedback) | `/ui#project/<key>/edit` | Fields | Pass. The form shows validation and submission messages. The empty Conversation shows a quiet end state. |
| [Conversation form](guide.html#preview-conversation-form) | `/ui#agent/<key>` | Draft | See [#635](https://github.com/firewalker06/tycho/issues/635) for the Nord fill. Empty, rejected and pending drafts keep the editor available. Refresh retained the draft. |
| [Queue](guide.html#preview-prompt-queue) | `/ui#agent/<key>` | Queue | Pass. Paused and selected rows show their state. The protected report stays open after reload and has no edit or delete action. |
| [Inquiry](guide.html#preview-inquiry) | `/ui#agent/<key>` | Inquiry | Pass. Regions share one outline. Missing answers disable Send answer. Refresh retained the draft [#620](https://github.com/firewalker06/tycho/issues/620). |

The app adds attachment previews and protects delegated reports. The Inquiry editor intentionally separates fields into panels and marks each Required or Optional. This keeps the answer requirement visible with its control and error. The guide uses plain labels. #620 covers only checkbox grouping. The Create menu aligns to the right edge of the trigger near the screen edge.

The first pass used `7abed87c`. This pass includes the standalone saved file changes in `c60abe4c`. The queue confirmation remains open under #622. Agent archive now uses a named action in a dialog.

## Light (Nord) comparison

The guide and application use the same revision above. The PR shows the guide samples beside the application evidence at desktop and phone widths.

- At 1100 and 320 px, the canvas, raised surfaces, teal Create button and focus outline match. The menu opens toward the available space.
- At 1280 and 375 px, the running icon and label remain distinct from neutral metadata. The settings grid keeps copy controls beside values and stacks the fields on the phone.
- At 1440 and 390 px, the field labels, validation text and busy feedback remain visible. The composer retains the draft and tools. The enabled Send prompt fill is #2e3440 at both widths. The guide brand token is #88c0d0. See [#635](https://github.com/firewalker06/tycho/issues/635).
