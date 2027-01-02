# Tycho

## What is Tycho?

Tycho runs coding agents on your computer. In your browser, you can start a
task in a project, answer questions and review the changes. You can also
queue tasks, schedule runs and read past conversations.

The [legacy branch](https://github.com/firewalker06/tycho/tree/legacy)
preserves the code from before v0.18.0. Development on that branch has ended.

## Installation

If you use an earlier version, stop the old service, [back up your state](docs/LOCAL_STATE.md#back-up)
and follow the [migration guide](docs/CLI.md#environment-migration).

Download [install.ps1](packaging/install.ps1) and open a terminal in its folder.
On Linux, run `chmod +x install.ps1` once. On Windows, use Windows PowerShell.
Run this command on either system.

```text
./install.ps1
```

The script selects Linux x64, Linux ARM64 or Windows x64 and checks the
download before installation. See the [installation guide](docs/UNIX_INSTALL.md)
for requirements, manual installation and first startup.

### Run from source on macOS and Linux

[Run Tycho from source](#start-from-source) with Ruby. You can also use
this method on Windows with Ruby and SQLite.

## Getting Started

Open the address Tycho prints in your browser. The default is
[http://127.0.0.1:7583](http://127.0.0.1:7583). Press Ctrl+C in the
terminal to stop Tycho.

Keep the [state directory](docs/LOCAL_STATE.md) private. It holds your
settings, history and attachments. Use the same directory each time you
start Tycho. Keep it outside the installation folder and your projects.

### Run your first task

1. Install an agent CLI such as Codex and sign in. In **Settings**,
   open **Automation** to check that Tycho can use it.
2. Select **New project** and choose a folder under your home directory.
   For a sample project, select **Create Welcome Sandbox** on the first screen.
3. Open the project and select **New agent**. Choose your agent CLI and enter
   a prompt such as `List the files in this folder and explain what each one does. Do not change any files.`
4. Select **Create and run**. Read the result in **Conversation** or **Summary**.

The [CLI guide](docs/CLI.md) covers [background startup](docs/CLI.md#background-startup),
[local settings](docs/CLI.md#local-environment-settings) and remote access.

## Building from Source

### Start from source

Install Git and CRuby 4.0.10 with OpenSSL. Tycho uses the system SQLite
library. On Linux, install the package that provides `libsqlite3.so.0`.
On Windows, make `sqlite3.dll` available to Ruby.

On macOS or Linux, run these commands in a terminal.

```sh
git clone https://github.com/firewalker06/tycho.git
cd tycho
mkdir -p "$HOME/.local/share/tycho/state"
chmod 700 "$HOME/.local/share/tycho/state"
TYCHO_STATE_DIR="$HOME/.local/share/tycho/state" bin/tycho serve
```

On Windows, run the first two commands in PowerShell. Then run these
commands from the repository root.

```powershell
$env:TYCHO_STATE_DIR = "$env:LOCALAPPDATA\Tycho\state"
New-Item -ItemType Directory -Force -Path $env:TYCHO_STATE_DIR | Out-Null
ruby app/server.rb serve
```

### Optional native build

Spinel compiles the Ruby host into a native executable. On macOS, install
the command-line tools and OpenSSL 3 development libraries. From the
repository root, build the pinned compiler and run the offline checks
against the compiled host.

```sh
mkdir -p build
ci_dir=$(mktemp -d "$PWD/build/local-ci.XXXXXX")
mkdir "$ci_dir/spinel"
test/runners/build_spinel.sh "$ci_dir/spinel"
test/runners/offline_checks.sh "$ci_dir/native" --spinel "$ci_dir/spinel/bin/spinel"
```

For Windows, see the [installer build](.github/workflows/windows-installer.yml).

## Contributing

Find or open an [issue](https://github.com/firewalker06/tycho/issues).
Create a branch from `main` and target `main` in your pull request.
Follow the [repository instructions](AGENTS.md) and use the
[pull request template](.github/PULL_REQUEST_TEMPLATE.md).

### Verification

Use CRuby 4.0.10 and Node.js 26. Choose checks from the [test guide](test/).
For example, run the runtime checks from the repository root.

```sh
ruby test/runners/verify_host.rb --target ruby --offline --group runtime
git diff --check
git diff --cached --check
```

For UI changes, use the [design guide](docs/design-system/guide.html).
See the [browser checks](#browser-checks) and attach screenshots to the issue
or pull request.

Before opening a pull request, push your branch and run `bin/ci --no-signoff`
from a clean checkout. See the [local CI guide](docs/LOCAL_CI.md) for setup.

### Local CI signoff

A trusted maintainer reviews the final commit and runs `bin/ci` for signoff.

### Browser checks

For a local browser check, install Google Chrome and run these commands.
Set `CHROME_PATH` if Chrome is in a different location.

```sh
mkdir -p build
ci_dir=$(mktemp -d "$PWD/build/local-ci.XXXXXX")
npm install --prefix "$ci_dir/browser-deps" --ignore-scripts --no-audit --no-fund playwright@1.56.1
ENTRY_PLAYWRIGHT="$ci_dir/browser-deps/node_modules/playwright" \
  test/runners/browser_checks.sh "$ci_dir/browser-evidence"
```
