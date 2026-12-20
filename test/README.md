# Tests

Run tests from the repository root with CRuby 4.0.10 and Node.js 26. Local checks and CI use the same files. See the [verification instructions](https://github.com/firewalker06/tycho/tree/next#verification) for browser setup, full suites and optional native builds.

## Find a test

| Folder | Contents |
| --- | --- |
| `runners/` | Host catalog, suite scripts and Spinel build script |
| `unit/` | Tests for individual components and helpers |
| `http/` | Host API, lifecycle and provider protocol tests |
| `browser/` | Playwright tests, including operator workflows |
| `providers/` | Provider events, cost, delegation and worker recovery |
| `reference/` | Checks that run only against the pinned Tycho revision |
| `platform/` | Platform tests, browser setup and container definitions |
| `checks/` | Parity register validation |
| `fixtures/` | Test servers, simulated providers and worker scripts |
| `support/` | Shared host, browser and assertion helpers |

## Run a check

List the groups and fixtures. Use the full fixture path from the catalog. The host runner uses the working tree by default.

```sh
ruby test/runners/verify_host.rb --list-groups
ruby test/runners/verify_host.rb --list-checks
ruby test/runners/verify_host.rb --target ruby --offline --group runtime --fixture test/http/host_runtime_test.rb
```

Run `ruby test/runners/verify_host.rb --target ruby --offline --group runtime --fixture test/http/server_cli_test.rb`
to check connected server credentials against two disposable protected peers.

Run these standalone checks for lifecycle and worker changes on macOS or Linux. Each test uses a temporary state directory.

```sh
ruby test/http/lifecycle.rb --strict
ruby test/providers/worker_launch_recovery.rb --ruby "$(command -v ruby)"
ruby test/providers/provider_run_events.rb --lifetime -- "$(command -v ruby)" "$PWD/app/server.rb"
```

The browser suite needs Playwright. The entry and local Responses API fixtures also use the WEBrick gem. The Firefox tab helper uses `zip` and `unzip` on a disposable copy of Playwright Firefox.

### Firefox draft attachment recovery

Run the draft attachment return check with Firefox installed. Set `TASK_FIREFOX` if Firefox uses a different path.

```sh
ruby test/runners/verify_host.rb --target ruby --group firefox
```

### Edit and Clone with an older peer

The lifecycle fixture uses a disposable peer by default. To test a compatible
older host that serves forms without a model chooser, set `LIFECYCLE_LEGACY_PEER`
to the absolute path of its `app/server.rb` before you run this check.

```sh
ruby test/runners/verify_host.rb \
  --target ruby --group agents --fixture test/browser/lifecycle_template_browser.cjs
```

## Add a test

Put the test in the folder for the behavior you check. Reuse code in `support/` and test processes in `fixtures/`. Register host checks in `runners/verify_host.rb`. Update `checks/parity_register.json` if the change affects a parity check. Run `ruby test/checks/parity_register_test.rb` to verify the paths and groups.

The offline suite calls `test/runners/host_checks.rb`. This step exports `app/` and `test/` from `HEAD`. Commit the files before you use the result to verify a revision. Keep test output under `build/`.
