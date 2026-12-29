# Tycho Next

Tycho Next runs the Tycho Remote web UI with a plain Ruby host. JavaScript
handles browser interactions. Spinel compiles the host into a native executable.

Use the Remote UI to manage projects and agents, read conversations and
summaries, answer questions, queue prompts, and delegate work. You can also
browse workspace files, inspect Git changes, review pull requests, and manage
schedules, notifications, appearance, and connected servers.

## Design system

Open `docs/design-system/guide.html` in a browser to use the [design guide](https://github.com/firewalker06/tycho/blob/next/docs/design-system/guide.html) offline. The guide is a copy of the [Tycho design system](https://github.com/firewalker06/tycho/tree/62e47f4139aacde1ccaeb23c80d60207443ebbc9/docs/design-system). Attach screenshots directly to the GitHub issue or pull request. Keep them out of Git.

## Install on macOS or Linux

See the [Unix installation guide](docs/UNIX_INSTALL.md) for supported systems,
checksum verification and the standalone installer. It also covers Homebrew,
upgrades and removal. Use the source instructions below to run this checkout.

## Start from source

Use CRuby 4.0.10 with its standard libraries, including OpenSSL, and a web
browser. Run `ruby --version` to check your interpreter. Use Git for project
change views. To run agents, install an agent CLI and set up its provider access.

From the repository root, start the host with a private state directory.
For an existing service, follow the [environment migration](docs/CLI.md#environment-migration)
before you restart it.

```sh
mkdir -p "$HOME/.local/share/tycho-next"
chmod 700 "$HOME/.local/share/tycho-next"
TYCHO_STATE_DIR="$HOME/.local/share/tycho-next" bin/tycho
```

To save these settings, put `TYCHO_STATE_DIR=/absolute/path/to/state` in
`.env` at the root of this checkout. Use the full path to your private directory.
Then run `bin/tycho` or `bin/tycho serve --daemon`. See [Local environment settings](docs/CLI.md#local-environment-settings).

Open the URL that the host prints. The default address is `127.0.0.1` and the
default port is `7583`. Set `TYCHO_PORT` to change the port. For a temporary
test, set `TYCHO_PORT=0` to use a free port.

The default loopback start allows access without a token. To enable token
access, add `remote-token` to the state directory or set `TYCHO_TOKEN_FILE` to
a private token file. In the browser, enter the token in **Remote token** and
select **Save**. For access from another device, use a private token and an
HTTPS proxy.

Press Ctrl+C to stop the foreground host. To start the host in the background, run

```sh
TYCHO_STATE_DIR="$HOME/.local/share/tycho-next" bin/tycho serve --daemon
```

In **Settings > Servers**, open **Host actions** and select **Restart server**.
Confirm the restart. The browser reconnects on the same port.
See [Background startup](docs/CLI.md#background-startup) for logs and how to stop the daemon.

Use the same state directory on the next start
to keep projects, agent history, schedules, and settings. The [local state guide](docs/LOCAL_STATE.md)
covers SQLite requirements, backups, and restore.

See the [runtime CLI contract](docs/CLI.md) for help, version, startup,
diagnostics, restart, updates, schedule management, and differences from the Tycho CLI.

## Run your first task

1. Select **New project** to add a workspace in the host user's home folder.
   On the first screen, you can also select **Create Welcome Sandbox**.
2. Follow the setup guide for your agent CLI. Check its status in
   **Automation** in **Settings**.
3. Open the project. Select **New agent**, choose the harness, enter a prompt,
   and select **Create and run**.
4. Read the result in **Conversation** or open the run's **Summary**. Open
   **Agents** to find saved agents and runs again.

### Codex in a service

The service can have a different `PATH` and `HOME` from your shell. Set
`TYCHO_CODEX` to the full path of the installed CLI. Set `CODEX_HOME` to an
existing directory that the service user has permission to use for the intended
account. Use absolute paths in the service configuration. Tycho Next uses these
settings for discovery, authentication checks and agent runs.

For an isolated account, run these commands as the service user with the
service's `HOME`. Replace the executable path with your installation path.

```sh
export TYCHO_CODEX="/absolute/path/to/codex"
export CODEX_HOME="$HOME/.codex-tycho"
mkdir -m 700 "$CODEX_HOME"
"$TYCHO_CODEX" login
"$TYCHO_CODEX" login status
```

To use an existing authorized home, set `CODEX_HOME` to that directory and
run only the status check. Keep credentials in their original home. Save both
variables in the service configuration and restart Tycho Next. In **Settings**
under **Automation**, open the Codex actions and select **Check authentication**.

## Verification

Use CRuby 4.0.10 and Node.js 26. Use the [test guide](https://github.com/firewalker06/tycho/tree/next/test) to select checks. Run them from the repository root. The first command tests the working tree. The offline suite runs the CLI fixtures once against an export of the latest commit. Omit the fixture filter to test the full runtime group in the working tree.

```sh
ruby test/runners/verify_host.rb --target ruby --offline --group runtime --fixture test/http/host_runtime_test.rb
mkdir -p build
ci_dir=$(mktemp -d "$PWD/build/local-ci.XXXXXX")
test/runners/offline_checks.sh "$ci_dir/offline"
```

For a clean, pushed commit, use `TEST_WORKERS=8 bin/ci --no-signoff` to run checks in parallel. The default is one worker. See [Parallel runs](docs/LOCAL_CI.md#parallel-runs).

### Browser checks

For routine checks, use Google Chrome. The runner uses
`/Applications/Google Chrome.app` by default. Set `CHROME_PATH` to the Chrome
executable if you use a different installation. Results can differ between
Chrome versions. For the signoff, use the pinned `chrome-headless-shell` in
[Local CI signoff](docs/LOCAL_CI.md#browser-decision). Use the same `ci_dir` as
above.

```sh
npm install --prefix "$ci_dir/browser-deps" --ignore-scripts --no-audit --no-fund playwright@1.56.1
ENTRY_PLAYWRIGHT="$ci_dir/browser-deps/node_modules/playwright" \
  test/runners/browser_checks.sh "$ci_dir/browser-evidence"
```

The runner saves a log for each check, runs the full sequence after a failed
check, and returns a nonzero exit status if a check fails.

### Local CI signoff

Before you open a pull request, push your branch to `origin` and run the full
CI suite from a clean checkout. You can open the pull request without CI signoff.

```sh
bin/ci --no-signoff
```

Before merge, a trusted maintainer must review the code, run `bin/ci` on the
exact final pushed pull request head and publish a successful
`signoff/tycho-next-ci` status. A new head needs a new review and signoff.

```sh
bin/ci
```

Both commands run the suites above with pinned Playwright and
`chrome-headless-shell`. Follow the [contribution guide](CONTRIBUTING.md),
[Local CI signoff](docs/LOCAL_CI.md) and the
[pull request template](.github/PULL_REQUEST_TEMPLATE.md).

### Optional native build

If the task requires a native build, use either macOS or Windows on your own platform. Run the affected checks against the executable. You only need one platform.

On macOS, install the command-line tools and OpenSSL 3 development libraries. Use the same `ci_dir` as above. Build the pinned Spinel compiler and run the offline checks with a fresh output directory.

```sh
mkdir "$ci_dir/spinel"
test/runners/build_spinel.sh "$ci_dir/spinel"
test/runners/offline_checks.sh "$ci_dir/native" --spinel "$ci_dir/spinel/bin/spinel"
```

On Windows, use the pinned Spinel revision and the Windows patches in `docs/`. To check a compiled executable from PowerShell, set `$env:TYCHO_BINARY` to its full path.

```powershell
ruby test/runners/verify_host.rb --target native --offline --group runtime --binary "$env:TYCHO_BINARY"
```
