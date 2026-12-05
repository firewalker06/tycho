# Tycho Development Guide

## Project map

- `bin/tycho` is the CLI and server entry point.
- Core domain and process logic lives in `lib/hq/domain/`.
- The Remote UI lives in `lib/hq/remote_ui/`.
- Configuration and logs live under `HOME/.tycho/config/` and `HOME/.tycho/logs/`.

## Core commands

- `bundle install`
- `bin/tycho serve`
- `bin/test` (2 workers on supported macOS, serial elsewhere), or `bin/test --workers N`
- Standalone test: `bundle exec ruby -r ./test/support/push_safety.rb test/NAME_test.rb`
- Set `TYCHO_REMOTE_UI_REVIEW_QUEUE_ONLY=1` with `bin/remote-ui-smoke` to check Review file progress, anchored GitHub drafts, explicit fixture-only posts, errors, syntax safety, sticky gutters, references, keyboard focus, and desktop/mobile themes. Set `TYCHO_REMOTE_UI_CAPTURE_DIR` outside the repository to retain evidence. All GitHub comment writes in this check use browser fixtures.
- Set `TYCHO_REMOTE_UI_REVIEW_QUEUE_LAYOUT_ONLY=1` with `bin/remote-ui-smoke` to check long review paths/authors, collapsed PR management, numbered headings, compact gutters and rows, destination styles, and mobile/narrow split/desktop/wide layouts. Set `TYCHO_REMOTE_UI_CAPTURE_DIR` outside the repository to retain evidence.

## Code and UI

Use two spaces, `snake_case` methods and variables, `SCREAMING_SNAKE_CASE` constants, `# frozen_string_literal: true`, and double-quoted strings. Log with `HQ.logger.info("Component") { "message" }`, using the component as `progname`.

All Remote UI work must follow the design system in [`lib/hq/remote_ui/assets/design_system.css`](lib/hq/remote_ui/assets/design_system.css) and [`docs/design-system/guide.html`](docs/design-system/guide.html). Follow the system or improve it in the same change. Verify UI changes in a real browser on desktop and mobile with a throwaway server and temporary config and log roots.

The TUI is in maintenance only. No TUI tests or manual TUI checks are required.

## Documentation

Documentation is not required. Do not add or update documentation unless the operator asks for it. Prefer removing historical documentation over adding it.

## Work on Tycho

Agents that improve or operate Tycho must use the Tycho CLI or Tycho skills, such as the `tycho` skill. Do not edit `HOME/.tycho` state files or internals directly. If neither the CLI nor a skill fits, finish the task and suggest an improvement to them in the final report.

## Safety

- Keep `TYCHO_GITHUB_TOKEN` and `TYCHO_REMOTE_TOKEN` out of harness environments, prompts, logs, and attachments.
- Use temporary config and log roots for tests and smoke checks.
- Delegation requires an explicit `--parent-agent`.

## CI and pull requests

Run `bin/test --workers 1` and publish `signoff/tycho-bin-test` for the exact pushed head. Follow [`docs/LOCAL_CI.md`](docs/LOCAL_CI.md).

Use short imperative commit subjects and one logical change per commit. PRs use **What**, **Why**, **How**, and **Screenshots** sections.
