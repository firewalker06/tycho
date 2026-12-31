# Design system adoption

[Issue 623](https://github.com/firewalker06/tycho/issues/623) tracks the full review. The application and guide below use revision `7abed87ca75910de41473d7d81e65b307befde96`. The parity register uses `6375f0e62a3f5a901121e0cd232781de0b2c9854`. The issue used `e5d69c8d` before the Create and Inquiry changes.

## Observations

Chrome 159 on macOS, dark theme. See the screenshots in the pull request. Each result applies only to the state shown.

- **Create menu** on `/ui#agents` at 1440 × 1000 and 390 × 844. The keyboard check passed. Arrow Down opened the menu and highlighted New agent as in the guide. Escape returned focus to Create. The application aligns the menu to the right edge of the trigger to keep it on screen. [#618](https://github.com/firewalker06/tycho/issues/618) tracks the original difference.
- **Searchable collection** on `/ui#agents` at 1440 × 1000 and 390 × 844. The grouped view passes the project header check. Both projects have separate create actions. The empty project stays visible. The phone stacks the projects.
- **Inquiry** on `/ui#agent/<key>` at 1440 × 900 and 390 × 844. The expanded form shows a required field error and disables Send answer at both widths. The application uses individual panels and Required badges. The guide uses plain labels. [#620](https://github.com/firewalker06/tycho/issues/620) tracks the difference. The live refresh check retained the draft.

## Open checks

For each state, record the revision, route and result at desktop and phone widths. Attach both screenshots to the issue or pull request. Link a separate issue for each reproducible difference. Keep attachment previews and protected queue entries.

| Guide | State to check |
| --- | --- | --- |
| [Foundations](guide.html#preview-foundations) | Both themes and text contrast |
| [Actions](guide.html#preview-actions) | Primary and disabled actions in both themes |
| [Product status](guide.html#preview-status) | Running and waiting in both themes |
| [Metadata badges](guide.html#preview-metadata-badges) | Long labels in both themes |
| [Menu overlay](guide.html#preview-overlays) | Pointer dismissal and keyboard focus |
| [Confirmation flow](guide.html#preview-confirmation) | Dismiss and confirm [#622](https://github.com/firewalker06/tycho/issues/622) |
| [Detail header](guide.html#preview-detail-header) | Long title and keyboard actions |
| [Dropdown Toggle](guide.html#layout-choices) | Pointer and keyboard selection |
| [Responsive Panels](guide.html#guide-panels) | Resize narrow panels |
| [Attachments](guide.html#guide-attachment-count) | Count and preview [#621](https://github.com/firewalker06/tycho/issues/621) |
| [Delegated Agents](guide.html#guide-conversation-delegation) | Nested agents in narrow panels |
| [Agent Block](guide.html#guide-tree) | Nested agent actions |
| [Create menu](guide.html#guide-create) | Pointer selection |
| [Review diff](guide.html#guide-review-diff) | Long paths and lines |
| [Section navigation](guide.html#preview-section-navigation) | Pointer and keyboard navigation |
| [Searchable collection](guide.html#preview-searchable-collection) | Compare default layout and sort controls [#619](https://github.com/firewalker06/tycho/issues/619) |
| [Conversation settings](guide.html#guide-settings) | Long values |
| [Fields](guide.html#preview-fields) | Empty, invalid and busy fields |
| [Information States](guide.html#preview-feedback) | Empty, invalid and busy messages |
| [Conversation form](guide.html#preview-conversation-form) | Empty, invalid and busy composer |
| [Queue](guide.html#preview-prompt-queue) | Paused, selected and protected entries |
| [Inquiry](guide.html#preview-inquiry) | Compare multi-select and attachment previews |
