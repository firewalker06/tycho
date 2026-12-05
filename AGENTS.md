# Repository Guidelines

## Project Structure & Module Organization

`bin/tycho` is the executable and boots through `HQ::CLI` in `lib/hq/cli.rb`. Keep the main Bubbletea model and screen-level update flow in `lib/hq/app.rb`, config loading in `lib/hq/registry.rb`, terminal input shims in `lib/hq/bubbletea_input.rb`, domain and process-management logic under `lib/hq/domain/`, form/composer components under `lib/hq/ui/components/`, and rendering split between the aggregator in `lib/hq/ui/rendering.rb` and focused modules under `lib/hq/ui/rendering/`.

Project definitions live in `HOME/.tycho/config/hq.yml`, system prompts in `HOME/.tycho/config/system_prompts.yml`, and response style in `HOME/.tycho/config/response_style.md`. Managed agents use `HOME/.tycho/config/schemas/agent_result.json`. Durable priorities, milestones, and decisions live in `docs/PROJECT_STATUS.md`; update it when they change. Keep transient implementation notes out of that file. Research and workflow notes live under `docs/`. Runtime artifacts live in `HOME/.tycho/logs/`, including app state, project logs, and per-agent logs, status, and results. Keep automated checks under `test/`; rendering regressions live in `test/rendering_test.rb`.

## Build, Test, and Development Commands

- `bundle install`: install the Ruby gems.
- `bin/tycho`: start the TUI locally.
- `bin/tycho agent-runner <agent-key> -- <harness command...>`: internal managed-agent entry point. It runs before Bundler; do not use it as a user command.
- `bundle exec bin/tycho`: use Bundler when debugging gem resolution.
- `bin/tycho harness list [options]`: list built-in and configured model/reasoning catalogs. See [harness inventory](docs/HARNESS_INVENTORY.md).
- `bin/tycho --version`: print the checkout or installed version.
- `bundle exec bin/tycho serve [--host 127.0.0.1] [--port 7373]`: start the local Remote Sessions API and web UI.
- `bundle exec bin/tycho project create|list|show|update|archive`: manage project configuration.
- `bin/tycho schedule archive SCHEDULE_KEY [--server KEY] [--json]`: archive a stopped schedule and retain its history.
- `bundle exec bin/tycho schedule [list|daemon --once|daemon --dry-run]`: inspect schedules or run one scheduler tick.
- `bundle exec bin/tycho metrics query [filters] [--json]`: query run and native-session usage metrics.
- `bundle exec bin/tycho queue-work complete <agent-key> <batch-id> --dispositions-json JSON`: record source-appropriate outcomes.
- `bin/tycho queue-work cleanup-migrations [--apply]`: report or remove eligible empty migration receipts. See [retention policy](docs/QUEUE_MIGRATION_RETENTION.md).
- `bin/tycho agent focus AGENT_KEY [--file path/to/focus.json --revision N] [--server KEY] [--json]`: read or replace durable agent Focus. Read the revision before replacing all sections; see [Agent Focus](docs/AGENT_FOCUS.md).
- `bin/test`: run the syntax and regression suite. See [test fixtures and prerequisites](docs/TEST_FIXTURES.md).
- Example standalone test: `bundle exec ruby -r ./test/support/push_safety.rb test/NAME_test.rb`.
- Optional installed Pi check: `TYCHO_TEST_INSTALLED_PI=1 bundle exec ruby -r ./test/support/push_safety.rb test/pi_rpc_transport_test.rb`.
- Optional native agy check: `bundle exec ruby -r ./test/support/push_safety.rb test/agy_harness_test.rb`; see [agy verification](docs/AGY.md).
- For each new tool, document its command in the appropriate process doc and keep it runnable from the repository root. Add new smoke flags only to the [Remote UI smoke catalog](docs/REMOTE_UI_SMOKE.md), using `TYCHO_REMOTE_UI_<AREA>_ONLY=1 bin/remote-ui-smoke`. Set `TYCHO_REMOTE_UI_CAPTURE_DIR` outside the checkout for evidence; use `*_WEBKIT=1` where supported. See [hooks](docs/HOOKS.md) for hook commands and configuration.
- For `/ui` changes, run `bundle exec ruby test/remote_server_test.rb` and verify behavior in a browser engine. Use a throwaway server with temporary config and log roots. Check polling, form preservation, toggles, sticky panels, and mobile layout. The isolated queue-read and inquiry-dismiss fixtures, site captures, theme smoke, project-deletion smoke, profiler, logo generator, and browser runner are optional; follow [test fixtures and prerequisites](docs/TEST_FIXTURES.md), [Interaction Profiler](docs/REMOTE_UI_INTERACTION_PROFILER.md), and [Remote UI appearance](docs/REMOTE_UI_APPEARANCE.md).
- For visible UI changes, validate affected paths, including grouped project rows, aligned tables, details, sidebar logs, agent create/edit, chat streaming and skill picker, inquiry review and submission, refresh, and the `g` terminal shortcut. Keep log, detail, chat, and agent forms in-app.
- When a TUI interaction changes, run `bin/tycho` and check the affected screen.

## Coding Style & Naming Conventions

Follow the existing Ruby style: two-space indentation, snake_case methods and variables, SCREAMING_SNAKE_CASE constants, and short guard clauses where they simplify flow. Keep classes focused and use small helpers instead of deeply nested conditions.

Preserve file conventions: `# frozen_string_literal: true`, double-quoted strings, and concise comments. The `.rubocop.yml` pins double quotes and Ruby 3.4. RuboCop is not in the bundle; use an available executable and limit changes to requested files.

## Runtime Behavior & External Integrations

The app refreshes every 30 seconds. Agent status polls every 10 seconds. Managed agents load project settings from `HOME/.tycho/config/hq.yml` and prompts from `HOME/.tycho/config/system_prompts.yml`. Response style comes from `HOME/.tycho/config/response_style.md`; project or template settings may override it or disable it. Harness catalog and adapter details live in [harness inventory](docs/HARNESS_INVENTORY.md).

Preserve exact prompt bytes, raw logs, and the canonical transcript for every prompt transport. Never put prompt-bearing runner configuration in the environment. Custom Claude-compatible wrappers belong in `custom_harnesses` with `adapter: claude` and an `execution_command`; keep provider-specific details in the wrapper or command configuration. Native session IDs persist and resume after the first run. If no native session is known, replay the complete promptable history from `memory.jsonl`. Preserve structured inquiry submission and focus-aware chat behavior when changing agent flows.

Delegation requires an explicit trusted parent declaration. CLI callers pass `--parent-agent KEY`; Remote API callers pass `parent_agent_key`. A message without a parent key enters Takeover. A message with the recorded parent key preserves or restores Delegation. `TYCHO_AGENT_KEY` is informational and never infers a parent. Preserve server-local topology validation, ownership generations, run stamps, callback deduplication, and ancestor-prompt rejection.

Managed harnesses inherit the Tycho process environment except Ruby/Bundler loader state and server-only credentials. Remove `TYCHO_GITHUB_TOKEN` and `TYCHO_REMOTE_TOKEN` at the harness spawn boundary. Remote CLI operations use the configured Remote credential store. Never expose the server bearer token in prompts, logs, results, or attachments.

Remote Sessions use `bin/tycho serve` and a local JSON API and web UI. Reuse `AgentStore` and `ManagedAgent`; do not duplicate agent state transitions. Persist active-agent state in `HOME/.tycho/logs/managed_agents.json`. When Tailscale is available, the server binds to its Tailscale IPv4 address and prints the MagicDNS URL and a terminal QR code.

HQ enables Bubbletea bracketed paste. `lib/hq/bubbletea_input.rb` queues multi-byte reads, and `lib/hq/ui/components/text_paste.rb` normalizes multi-rune paste. Preserve this path in startup, chat composer, inquiry forms, and agent editors. Pasted paths must arrive intact. Keep regression coverage in `test/rendering_test.rb` when changing terminal input or text components.

For `/ui` work, verify behavior in a real browser engine. Prefer the Browser plugin when available. Otherwise use local Playwright and Chrome with a throwaway `bin/tycho serve` instance and temporary `TYCHO_CONFIG_PATH`, `TYCHO_SYSTEM_PROMPTS_PATH`, and `TYCHO_LOGS_ROOT`.


## Logging

Use `HQ.logger.info("Component") { "message" }`. Set the component name as `progname`.

## Working with Charm Ruby

Follow [the Charm Ruby notes](docs/research/charm-ruby.md). Use Bubbletea for TUI structure, Lipgloss for styling, and Bubbles for components such as Spinner. Follow the Elm Architecture: `init` sets initial state and commands, `update(message)` handles events and returns state plus commands, and `view` renders state. Reuse shared styles in `lib/hq/ui/rendering/styles.rb`; keep Agents and Projects table columns aligned, paths compact, and chat and inquiry flows focus-aware. Multi-character paste must enter as text, not trigger global shortcuts.

## Testing Guidelines

`bin/test` is the public CI-equivalent suite. It must pass before a change is complete. See [local CI](docs/LOCAL_CI.md) for the required signoff. Manual verification must include affected external dependencies, especially harness execution and config or schema changes. Direct test pointers: [DeepSeek harness](test/dsh_harness_test.rb), [parser](test/parser_test.rb), and [PR diff performance fixture](test/support/pr_diff_performance.rb).

### Required local CI signoff

Read and follow [the local CI runbook](docs/LOCAL_CI.md). For every final pushed PR head, run `bin/test`, publish `signoff/tycho-bin-test` with pinned `gh-signoff` v0.4.1 for that exact pushed SHA, and verify the status. If tests fail, publish the documented failure status. After any new commit, push it and repeat the full sequence. Work is incomplete while the required status is missing or stale.

## Commit & Pull Request Guidelines

Use short, imperative commit subjects, such as `Fix table column alignment across screens` and `Add custom Claude harness support`. Keep each commit to one logical change.

PRs need a brief summary, manual verification steps, and screenshots or terminal captures for visible TUI changes. Link related cards or issues. State changes to Tycho config, schemas, project paths, logs, or external dependencies. State changes to Bubbletea input, bracketed paste, or Bubbles text components.

Keep the TUI shortcut `g`, which opens the selected project in a terminal. When adding tests, use simple Ruby files named `*_test.rb` under `test/`. When changing terminal input or text components, cover raw and bracketed paste in `test/rendering_test.rb`.
