# Test fixtures and prerequisites

Normal checks must not need operator files, saved Tycho agents, provider
credentials, or another checkout. Run all commands from the repository root.

## Normal checks

Install Ruby 4.0.9 or later and the gems with `bundle install`. Install Git
and Node.js as well. `bin/test` uses Git to list tracked Markdown and Node.js
for JavaScript contract checks. Some process tests also use POSIX process
and shell tools. These are runtime prerequisites, not private fixtures.

Run `bin/test`. Each command gets a temporary HOME, Tycho home, skills home,
and logs root. The runner clears managed-agent launch variables, config
path overrides, and the credentials listed in
`test/support/test_environment.rb`. Ruby tests preload the Web Push guard.
This is process isolation, not a filesystem or network sandbox. Installed
runtime tools and gems remain available through PATH and Ruby's gem paths.

The parser, cost, metrics, inquiry, and structured-output fixtures are small
tracked files in `test/fixtures`. Paths inside parsed events are synthetic
text. They do not require matching files on disk. Archive, attachment,
workspace, Git, and queue tests create their own data in temporary roots.
The damaged archive queue coverage in `test/remote_server_test.rb` generates
its input; no copied agent archive is required. PR receipt recovery uses
the shared fake GitHub client, so PR removal and replay checks do not need
an authenticated `gh` session.

## Optional browser checks

`bin/remote-ui-smoke` needs Node.js, npm, Chrome/Chromium, and access to the
npm registry to install Playwright in its temporary directory. Browser previews
also use pinned Markdown, sanitization, diagram, and syntax libraries from
jsDelivr. These browser checks are not an offline dependency test. Set
`CHROME_PATH` if the browser is outside the default macOS locations. It
starts a loopback server with generated config, agents, attachments, fake
harness output, and a fake GitHub API. It needs no running Tycho service or
operator credentials. Its fixture server gets an isolated HOME and clears
managed-agent launch variables and the shared credential list.

For the small delegation fixture, run
`TYCHO_REMOTE_UI_DELEGATION_FIXTURE_ONLY=1 bin/remote-ui-smoke`. See
[the base/head comparison](research/card-868-delegation-verification.md) for
the two setup defects and preserved assertions.

Run the full smoke with `bin/remote-ui-smoke`, or select a focused mode from
[the repository commands](../AGENTS.md). Focused modes do not prove every
other mode. The same browser prerequisites apply to
`bin/remote-ui-profile` and the two `bin/capture-site-*` commands. The
capture commands write website images in the checkout; use a disposable
copy when checking them. The profiler's `--archive DIR` mode is an explicit
optional integration with a supplied archive. Its default route fixtures
are synthetic.

The queue-read and inquiry-dismiss fixture commands start foreground local
servers. Stop them when done and remove their printed temporary root after
inspection. They are manual acceptance tools, not prerequisites for
`bin/test`.

`node test/browser/interaction_report_smoke.js` starts its own local page.
Set `TYCHO_REMOTE_UI_CAPTURE_DIR` to retain the sample reports and preview outside the repository. Install Playwright separately and set `TYCHO_PLAYWRIGHT_PATH` as shown in
[the profiler reference](REMOTE_UI_INTERACTION_PROBE.md). The schedule
report example uses a loopback placeholder and the key `smoke`; it needs a
prepared temporary server with that schedule paused. It does not connect to
an operator host by default. Reports against live URLs are separate
integration work and change the selected control.

## Optional installed harness checks

The ordinary suite uses fake harness processes and tracked event streams.
To test an installed Pi with offline handled input, run:

```sh
TYCHO_TEST_INSTALLED_PI=1 bundle exec ruby -r ./test/support/push_safety.rb test/pi_rpc_transport_test.rb
```

This requires Pi on PATH. It uses temporary home/session state and a local
extension that handles input without a provider call. The same assertions
remain available, but a machine's installed Pi no longer changes the normal
suite. Real provider checks require separately installed, authenticated
harnesses and explicit integration setup; see [agy verification](AGY.md)
and [harness inventory](HARNESS_INVENTORY.md).

## Optional repository tools

Use these manual commands only when their related work needs them:

- `bin/remote-ui-profile`: profile all Remote UI routes; see
  [Remote UI profiling](REMOTE_UI_PROFILING.md).
- `bin/capture-site-quickstart` and `bin/capture-site-tui-conversation`:
  regenerate website screenshots. They write images in the checkout; use a
  disposable copy when checking them.
- `bin/remote-ui-queue-read-fixture` and
  `bin/remote-ui-inquiry-dismiss-fixture`: start foreground fixture servers.
  Stop them when done and remove their printed temporary roots.
- `bin/remote-ui-theme-smoke`: check theme asset behavior; see
  [Remote UI appearance](REMOTE_UI_APPEARANCE.md).
- `bin/remote-ui-project-deletion-smoke`: check project deletion; see
  [project deletion](PROJECT_DELETION.md).
- `bin/generate-light-logos`: regenerate Light theme logos; see
  [Remote UI appearance](REMOTE_UI_APPEARANCE.md).
- `node test/browser/interaction_report_smoke.js`: check the optional
  interaction report runner; see [the profiler reference](REMOTE_UI_INTERACTION_PROBE.md).

For focused browser modes, use the [Remote UI smoke catalog](REMOTE_UI_SMOKE.md).
The regular suite runs these standalone Ruby files through `bin/test`:
`test/registry_test.rb`, `test/remote_project_creation_test.rb`,
`test/remote_workspace_image_security_test.rb`, `test/tailscale_test.rb`, and
`test/terminal_qr_test.rb`.
