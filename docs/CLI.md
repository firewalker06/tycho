# Runtime CLI

Run `bin/tycho` or `ruby app/server.rb` from a source checkout. A compiled
host takes the same arguments. This guide uses `tycho` for all three entry
points. See the [command guides](commands/) for separately documented commands.

## Tycho command compatibility

| Tycho entry | Tycho Next contract |
| --- | --- |
| `tycho` | Starts the web host in the foreground. Open the URL printed by the host. The terminal UI is retired in Tycho Next. |
| `tycho --help`, `tycho -h` | Shows the supported runtime commands on stdout. Each command also accepts `--help` and `-h`. |
| `tycho --version`, `tycho -v` | Prints the short Git commit ID of the Tycho checkout by default. Set `TYCHO_VERSION` to override it. |
| `tycho serve` | Starts the web host in the foreground. `--host HOST` and `--port PORT` override the startup environment for this process and its replacements. |
| `tycho serve --daemon` | Starts the web host in the background. Accepts the same host and port options. Use the flag in place of `tycho serve daemon`. |
| `tycho serve restart` | Requests a restart through the running host. The daemon enables restart by default. For a foreground host, set `TYCHO_ALLOW_RESTART=1` at startup. |
| `tycho restart` | Deprecated alias for `serve restart`. It accepts the same options and writes the deprecation message to stderr. |
| `tycho update` | Requests an update through the running host. Requires restart to be enabled and an absolute path to an executable in `TYCHO_UPDATER` on that host. The host runs it and requests restart after success. Use your installation method for updates when the host is stopped. |
| `tycho doctor` | Reads the running host's setup diagnostics. Use `--json` to see the setup data. This replaces the terminal rendering check. |
| `tycho debug claude`, `tycho doctor --claude` | Retired. Use **Settings > Automation > Claude Code > Check authentication**. See [Claude diagnostics](#claude-diagnostics) for the `--run-agent` retirement and script migration. |
| `tycho harness list` | Lists local catalogs for built-in and configured custom harnesses. Supports `--harness KEY`, `--model MODEL`, `--discover`, and `--json`. |
| `tycho server` | Manages credentials for registered peers. See [Connected server credentials](#connected-server-credentials). |
| `tycho schedule` | Use `tycho schedule --help` for schedule records and the scheduler daemon. See [Schedule commands](#schedule-commands). |
| `tycho appearance images list` | Lists shared backdrop images on the running host. |
| `tycho appearance images upload ID FILE [--name NAME]` | Uploads or replaces a shared PNG backdrop. |
| `tycho appearance images remove ID` | Removes the shared backdrop with that ID. Repeating the command succeeds if the image is already absent. |
| `tycho queue`, `tycho queue-work` | Use the authenticated queue commands. See [Queue commands](#queue-commands) for each action and the legacy cleanup command. |
| `tycho project` | Manages project records through the running host. See the project command table below. |
| `tycho memory handoffs` | Supported. Exports successful Second Brain handoffs through the running host. See [Memory commands](#memory-commands). |
| `tycho metrics query` | Reads run usage recorded during managed runs. See [Usage metrics](#usage-metrics). |
| `tycho metrics backfill` | Retired. See [Usage metrics](#usage-metrics). |

## Local environment settings

`bin/tycho` reads `.env` from the root of its checkout. A compiled CLI reads
`.env` beside the executable. The CLI ignores files in unrelated working
directories. Direct calls to `ruby app/server.rb` use the process environment.

For example, create a private directory for state and use its full path in `.env`.

```dotenv
TYCHO_STATE_DIR="/absolute/path/to/private state"
TYCHO_HOST=127.0.0.1
TYCHO_PORT=7583
```

Use one assignment per line. Single quotes, double quotes, an optional `export`
prefix and comments are supported. Values are literal. Use full paths because
the CLI does not expand `~`, `$HOME` or shell commands. The last assignment
for a name wins. Shell variables take precedence, even when empty. The
`--host` and `--port` flags take precedence over both.

Keep `.env` private and out of Git. Run `bin/tycho serve --daemon` and then
`bin/tycho doctor` to check the connection. A web restart inherits the
running host's settings. Stop the host and start it again to apply file changes.

`TYCHO_VERSION` is optional. If it is unset or empty, the CLI reads the current
Git HEAD of the Tycho checkout and prints at least eight characters of the
commit ID. The host reads it at startup. Restart the host to show a new commit
in **Settings > Servers**. For a compiled CLI, the checkout root is the executable
directory or its parent if the directory is named `bin`. A source export without
`.git` can provide the full commit ID in `.source-commit`. If no revision is
available, the version is `0.18.0`.

## Server profiling

Use CRuby 4.0.10 from a source checkout. The compiled host skips this option.
Stop the existing host before you use its state directory. Set `TYCHO_STATE_DIR`
as described above. Start a foreground server with a one-time capture.

```sh
TYCHO_PROFILE_SECONDS=30 ruby app/server.rb serve
```

Use 1 to 300 seconds. The host prints the path to a new private
`server-profile-*.jsonl` file in the state directory. The capture stops at
the time limit or after 50,000 events. The server continues to run. Use
Ctrl+C to stop the host and end a capture early. Start the host again with
`ruby app/server.rb serve` to use the default mode. Set
`TYCHO_PROFILE_SECONDS=0` to disable profiling explicitly. Use the variable
only on the command line for the session you want to measure.

The file contains one JSON object per line. It uses fixed route labels and
Ruby source locations. It omits agent keys, queries, tokens, prompts,
transcripts and request bodies. Keep the checkout at the captured revision
when you look up a source line.

- `start` gives the Unix time in milliseconds. All other times are monotonic
  milliseconds relative to this start. Add them to `unix_ms` to compare with
  a client log.
- For a `phase`, subtract `start_ms` from `end_ms`. Match the `loop` number
  to see the queue check, push poll, peer update and wait before an HTTP
  request. Some passes skip the queue or push check. The wait includes idle
  time and any nested `refresh` that reads live revisions.
- The `http` phase covers request reading, routing and the handler's response
  work. The `request` number identifies one handler. Measure latency at the
  client from send to receipt. It can include time before the server accepts
  the connection, network time and transfer time.
- Match `sample` events by loop, phase and start time. The first entry in
  `sites` is the innermost sampled line in the application. Samples show where
  the server thread was at intervals of about 10 ms, including waits. A sample
  count alone does not measure CPU time. Short calls can fall between samples.
- `stop` gives the reason and any phases still in progress. A forced process
  exit can leave a partial last line. Profiling adds overhead.

To check the effect of profiling, run the synthetic load on macOS from the
repository root. It uses isolated state and a fake provider. The optional
second argument sets the capture duration for each measured host.

```sh
ruby test/runners/profile_load.rb 50
ruby test/runners/profile_load.rb 50 0
ruby test/runners/profile_load.rb 50 30
```

Each row gives the number of additional saved runs per active agent, the
activity, requests per path and host CPU as a percentage of one core.
The three groups of latency measurements give median, p95 and maximum in
milliseconds for `/`, `/agents` and one agent's status. Each case has 300
archived agents, six active agents and a live connection. Four workers stream
output until the fixture releases them together.

## Background startup

Set `TYCHO_STATE_DIR` to an existing private directory. Run `bin/tycho serve --daemon`
from the checkout. The command waits up to 30 seconds for startup. It prints the
listening address, browser URL, process ID and log path. If startup fails, check
`$TYCHO_STATE_DIR/server.log`. Use `--port 0` to select a free port.

In **Settings > Servers**, open **Host actions** and select **Restart server**.
After confirmation, the browser reconnects to the new process on the same port.
To disable restart, set `TYCHO_ALLOW_RESTART=0` before you start the daemon.
This flag controls the web host only. The scheduler has separate [commands](#schedule-commands).

On macOS or Linux, use `kill -TERM PID` to stop the server. Each restart changes
the process ID. Check the latest `Server PID` for the listening address in the log
and verify the process before you stop it.

## Recover archived Tycho conversations

Use `bin/migrate` from the source checkout with Ruby 4.0.10. Keep a private
copy of the source archives. Log text can contain sensitive data.

1. Preview the import. Use the exact project key and workspace path from
   the original manifests. For Tycho Alpha, run this command from Tycho Beta.

   ```sh
   bin/migrate --project tycho --workspace "$PWD/../tycho" --name "Tycho Alpha"
   ```

2. Check `recoverable` and `skipped`. The default source is
   `~/.tycho/logs/agents/archive`. To use a snapshot, add `--source DIR`
   to both commands. The counts for other projects and missing manifests
   cover the entire source directory. Use `--json` for compact output.

3. To write the recovered history, specify a new directory or an empty
   directory that you own with mode 0700. The parent directory must exist.
   Keep the destination host stopped during the import. The script ignores
   `TYCHO_STATE_DIR` and does not merge into an existing live installation.

   ```sh
   bin/migrate --project tycho --workspace "$PWD/../tycho" --name "Tycho Alpha" \
     --apply --state-dir "$HOME/tycho-alpha-recovery"
   ```

4. Repeat the same command on the same snapshot. Expect zero imports and
   one unchanged record per recovered conversation. Check `skipped` again.
   The importer checks for conflicts only for eligible archives. If the
   source or saved record for an eligible import has changed, the importer
   rolls back all writes from this run.

   If a previous archive is now damaged or ambiguous, the importer reports
   it in `skipped` and keeps the saved copy. Missing folders are not counted.
   New eligible archives can still be imported. Use a fresh directory for a
   different snapshot. To undo a trial, stop the trial host and set its
   state directory aside. Keep the original archives.

5. Start a separate loopback host with the recovered state. Open the printed
   URL. Check the archived agent count, messages, summaries and Focus.

   ```sh
   TYCHO_STATE_DIR="$HOME/tycho-alpha-recovery" ruby app/server.rb serve --host 127.0.0.1 --port 0
   ```

### Recovery limits

- A folder needs a matching manifest and one valid memory JSONL file with
  an assistant reply and a user message or a saved prompt. The importer
  skips unsafe files, invalid events and ambiguous histories. It counts
  identical copies of an agent once. The size limits are 8 MiB per manifest
  and 64 MiB per memory file.
- The importer uses saved summaries to separate runs. It preserves messages,
  tool summaries, times, summary links and valid Focus boards. It adds the
  manifest prompt when it is absent from the messages. It keeps other event
  text as system messages. A missing summary stays absent. Run counts can
  differ from legacy counters.
- Imported agents are archived and read-only. The importer does not copy
  raw provider logs or local attachment files. It does not resume sessions,
  dispatch queues, follow links or execute callbacks. Keep the original
  files for details that are unavailable in the recovered history.

## Environment migration

Before restarting an existing Next service, change each `TNEXT_` setting to
`TYCHO_` with the same suffix. For example, `TNEXT_STATE_DIR` becomes
`TYCHO_STATE_DIR`, `TNEXT_TOKEN_FILE` becomes `TYCHO_TOKEN_FILE` and
`TNEXT_CODEX` becomes `TYCHO_CODEX`. This rule also applies to build and
test scripts. Next reads only the new names for its own settings. In a mixed
environment the new value applies, including an empty value. An absent new
setting uses its normal default or fails if required. The `serve` flags
`--host` and `--port` take precedence over the corresponding variables.

1. Stop the Next scheduler, let workers finish and stop the service. Use the
   [local state guide](LOCAL_STATE.md#back-up) to back up the Next state.
2. Update the service definition, environment files, launch scripts, updater
   and CLI wrappers together. Keep the existing Next state and token paths.
   Check the effective configuration for old keys and remove them. For a
   connected server with a custom `token_env`, keep the exact name saved in
   its record. This is a user-selected key.
3. Give each service its own environment. Use separate state directories,
   token files and listening ports. Check that the Next token file exists
   before startup. Without an explicit file, Next looks for `remote-token`
   in its state directory and permits anonymous loopback access if absent.
4. Reload the service definition and start Next through its service manager.
   An in-process restart inherits the old environment. Run `tycho doctor`
   with the same Next settings and check the address, version and authentication.
   Confirm the expected projects and harnesses before starting the scheduler.

| Setting | Tycho Next | Stable Tycho |
| --- | --- | --- |
| State | `TYCHO_STATE_DIR` | `TYCHO_HOME` and separate config and log paths |
| Local authentication | `TYCHO_TOKEN_FILE` or the state's `remote-token` | `TYCHO_REMOTE_TOKEN` contains the token value |
| Listener | `TYCHO_HOST`, `TYCHO_PORT` (default 7583), `TYCHO_PUBLIC_URL` | Use the stable service's own bind address and port |
| Executables | `TYCHO_CODEX`, `TYCHO_CLAUDE`, `TYCHO_OPENCODE`, `TYCHO_PI`, `TYCHO_AGY`, `TYCHO_DSH` | `TYCHO_CODEX_BIN`, `TYCHO_CLAUDE_BIN`, `TYCHO_OPENCODE_BIN`, `TYCHO_PI_BIN`, `TYCHO_AGY_BIN`, `TYCHO_DSH_BIN` |
| Tailscale | `TYCHO_TAILSCALE` | `TYCHO_TAILSCALE_BIN` |
| Skills and result retries | `TYCHO_SKILLS_HOME`, `TYCHO_STRUCTURED_OUTPUT_CORRECTION_LIMIT` | Same names. Set these per service. |
| Review | `TYCHO_GH_BIN`, `TYCHO_GITHUB_API_URL` | Same names in stable review fixtures. Keep test overrides out of service environments. |
| Worker identity | `TYCHO_AGENT_KEY`, `TYCHO_CONTINUATION_PATH`, `TYCHO_CONTINUATION_PROOF` | Both set `TYCHO_AGENT_KEY` for managed runs. Leave worker variables to the host. |

Next also uses `TYCHO_VERSION`, `TYCHO_ALLOW_RESTART`, `TYCHO_UPDATER`,
`TYCHO_PUSH_RELAY_ORIGIN`, `TYCHO_SKILL_SOURCE_MANIFEST`,
`TYCHO_RESULT_SCHEMA_FILE` and, for CRuby, `TYCHO_SQLITE_LIBRARY`.
Reserve `TYCHO_SCHEDULE_CLOCK_FILE` for test clocks. Keep `TYCHO_GITHUB_TOKEN`
and `TYCHO_REMOTE_TOKEN` out of provider processes. Next uses the host's
authenticated `gh` account for reviews.

## Harness catalogs

```sh
tycho harness list
tycho harness list --harness claude --model claude-opus-5-5 --json
tycho harness list --harness codex --discover
```

Set `TYCHO_STATE_DIR` to an existing private directory. The command reads
`state.sqlite3` in that directory and can run while the web host is stopped.
With an empty state directory, it lists the six built-ins without creating a
database. The order is `codex`, `claude`, `opencode`, `pi`, `agy`, and `dsh`. Custom keys follow in
key order. Edit custom model and effort suggestions in **Settings > Automation**.

- Use `--harness` to select one built-in or custom key. Use `--model` to
  keep rows with the exact value. Both filters are case-sensitive. Supply the
  value from the text rows or JSON `value` field, including any provider
  prefix, such as `provider/model`. Both options accept `--option=value`.
  When a model value starts with a dash, use `--model=VALUE`, for example
  `--model=-fixture-model`.
  The command reads filter arguments as UTF-8 in all locales and returns
  exit 64 for invalid UTF-8. If an option occurs more than once, the last value
  applies.
- The default offline mode uses built-in defaults and configured suggestions.
  It runs no harness commands. With `--discover`, Tycho Next runs the local
  catalog probes used by Settings. A harness filter limits probes to that
  profile. Model matching happens after the selected catalogs are built.
  These commands can contact providers and can use the harness's own account.
  The listing can also use available fallback or configured suggestions when
  an executable is missing or a probe returns no model rows. Antigravity
  uses its built-in suggestions when probe output contains only headings or
  diagnostic messages. Read the catalog source for each profile to identify
  the data it returned.
- Text lists the model values, per-model reasoning efforts and default where
  the catalog reports them, and harness-level effort suggestions. JSON returns
  one object with `discovery` (`"offline"` or `"local harness commands"`),
  `limitations`, and `harnesses`. Each harness has `name`, `adapter`,
  `custom`, `catalog_source`, `models`, `reasoning_efforts`, `default_model`,
  and `default_reasoning_effort`. Each model has `value`, `label`,
  `reasoning_scope`, and `default_reasoning_effort`. Pi discovery can also
  supply `provider`. When `reasoning_scope` is `"model"`, the model has its
  own `reasoning_efforts` array. Otherwise the harness suggestions have
  unverified model support. Harness defaults and unknown model reasoning
  defaults are `null` in JSON and appear as unknown in text. The listing
  omits project and template overrides, command lines, and credentials.

### Copy a catalog from Tycho

Copy supported suggestions from Tycho's `hq.yml` through **Settings >
Automation**. A configured model ID in Tycho Next has 1 to 128 ASCII
characters. The first character must be a letter or digit. The other
characters can be letters, digits, or any of `.`, `_`, `:`, `/`, and `-`.
A selected catalog with an invalid configured model ID, such as
`gpt-4o@2024-08-06`, exits 1 with `Invalid model ID`. Keep a value outside
these limits in the provider catalog and use `--discover` to list and filter
it when the probe returns it. Exact discovery filters accept valid UTF-8
values outside the configured model ID limits.

### Tycho comparison

The comparison used isolated state and fixture provider commands with CRuby
4.0.10. The harness listing source is the same at the CLI inventory revision,
the parity register reference, and the Tycho revision used for this comparison.
[CLI inventory revision](https://github.com/firewalker06/tycho/commit/62e47f4139aacde1ccaeb23c80d60207443ebbc9) · [Parity register reference](https://github.com/firewalker06/tycho/commit/6375f0e62a3f5a901121e0cd232781de0b2c9854) · [Tycho comparison revision](https://github.com/firewalker06/tycho/commit/5536794b56efafed01400e60906d2ba728493f52)

| Case | Tycho | Tycho Next |
| --- | --- | --- |
| Offline listing and exact filters | Exit 0. Built-in and custom entries with suggestions from `hq.yml`. | Exit 0. Same order, filters, and JSON structure. Reads `state.sqlite3`. Text and catalog source names can differ. |
| Discovery with Codex and Claude fixtures | Exit 0. Codex reports model-specific efforts and defaults. It can retry with `--bundled`. Claude reports harness-level suggestions. | Exit 0. Same reasoning scope and Codex retry with the fixtures. Discovered entries take precedence over duplicate configured models. |
| Discovery with Pi and OpenCode fixtures | Exit 0. Lists and matches `model-lab/Exact:Beta` from Pi and `provider/Exact:Beta` from OpenCode. | Exit 0. Same exact values and matches. |
| Exact UTF-8 model filter with `LC_ALL=C` | The fixture value `Fixture/Café` appears in the catalog. The filter exits 1. | The value appears in the catalog and the filter exits 0. |
| Configured `gpt-4o@2024-08-06` | Exit 0. Lists the configured value. | Exit 1. Reports `Invalid model ID`. Discovery can list the value when the provider reports it. |
| Missing executable or unavailable provider | Exit 0 for an unfiltered model list. Uses available fallback or configured data. An empty list can indicate an unavailable probe. | Exit 0 when no model filter is present. The failed OpenCode probe retained its configured model. Pi reported an unavailable or unauthenticated catalog. The CLI uses the host's two-second probe limit and skips Pi's version command. |
| Unknown harness or absent model | Exit 1. Error on stderr in text mode or a JSON error on stdout. | Exit 64. Same output channels. A missing model only establishes that the catalog did not contain the exact value. |
| Extra positional argument, missing value, or unknown flag | Exit 1. Some parser errors go to stderr even with `--json`. | Exit 64. With a standalone `--json` flag, all these errors use JSON on stdout. |
| Boolean flags | Accepts `--no-discover` and `--no-json`. | Uses standalone `--discover` and `--json`. Omit either flag to turn it off. |
| `harness list --help` or `harness list -h` | Exit 0. Subcommand help on stdout. | Exit 0. Subcommand help on stdout. |

Both commands list local data. Use the command on the target computer to
inspect its catalogs. For Tycho Next, missing state or unreadable or invalid
catalog configuration exits 1. An invalid UTF-8 sequence in the saved catalog
returns the same configuration error as invalid JSON.

## Startup and target selection

- Startup requires `TYCHO_STATE_DIR` to identify an existing private state
  directory. The normal defaults are `127.0.0.1` and port `7583`. The host
  still reads `TYCHO_HOST`, `TYCHO_PORT`, and the existing browser access
  settings. Give `--host` a hostname, IPv4 address, or IPv6 address. IPv4
  octets, including an IPv4 suffix in an IPv6 address, use decimal notation
  without leading zeroes. Give the port separately with `--port`. Port `0`
  selects a free port. With a wildcard bind, set `TYCHO_PUBLIC_URL` to the
  browser origin.
- The `agent`, `serve restart`, `update`, `doctor`, `schedule`,
  `appearance images`, `project`, `queue`, and `queue-work` commands use
  `curl` and accept `--server KEY` and `--json`. With no server key or with
  `--server local`,
  they use `TYCHO_HOST` and `TYCHO_PORT`. For a wildcard host, the CLI connects
  through the corresponding loopback address. If the host was started with
  flags, with port `0`, or on a Tailscale address, set the address and actual
  port from the host's listening message in the client environment.
- The local client reads `TYCHO_TOKEN_FILE` or the optional `remote-token`
  file in `TYCHO_STATE_DIR`. For a named server, it reads the URL and
  credential from the private connected server records in that state
  directory. Use a connected server key from **Settings > Servers**. Credentials
  saved for the server and credentials supplied by its configured token
  environment variable both work. Tycho's `hq.yml` and its credential store
  use a different format.
- An accepted restart or update can replace the host process with a new PID
  on the same port. Manage replacement processes as part of the same service
  when supervising the host, or leave host restart disabled and manage
  restarts and updates through the service manager.

## Connected server credentials

Start the local Tycho Next host. In the CLI environment, set the same
`TYCHO_STATE_DIR` and the local host address, port, and token file as needed.
Use **Settings > Servers** to add a peer. Use `server status` to find its key,
then pass that key as a positional argument to select the peer. To use its
credential in a different command, pass `--server KEY` to that command.

```sh
tycho server status --json
tycho server login office-mac < ./peer-token
tycho server verify office-mac --json
tycho doctor --server office-mac --json
tycho server logout office-mac --json
```

Use a private file or pipe for the token input. Put one token in the input.
The host verifies it before it saves the credential. If the token is rejected
or the peer is unavailable, the previous credential stays in place.

| Tycho entry | Disposition in Tycho Next |
| --- | --- |
| `server login KEY [--no-verify]` | Supported with verified login. Tycho prompts with echo off and also reads piped input. Tycho Next takes redirected input and rejects `--no-verify` with exit 64. |
| `server logout KEY` | Supported. Both report whether they removed a saved credential and keep environment credentials active. Tycho Next also removes any legacy inline token and cached resources for that credential. It keeps the peer registered. |
| `server status [KEY] [--json]` | Supported. Tycho returns a metadata object for one key or an array for all keys. Tycho Next returns `server` or `servers`, respectively. Each record has `key`, `url`, `source`, `state`, and `token_env` when configured. Both omit the token. |
| `server verify KEY` | Supported. Tycho verifies through `/agents`. Tycho Next checks the resource catalog, with the older `/agents` and `/projects` API as a fallback. Tycho Next can verify a legacy Tycho Next inline token in place. |
| `server migrate [KEY \| --all]` | Replaced by Add Server and verified login for each peer. Tycho Next returns exit 64 with migration guidance for this command. |

Tycho Next credential sources are `stored`, `external`, `inline`, and
`none`. Status reports whether a source is `configured` or `missing`.
Use `verify` to test access at the time of the request. Tycho stores separate
verification and rejection metadata. Tycho Next reports the result of the
current verification and stores credentials against the full peer base URL.
For `token_env`, the host uses its own environment. Direct CLI commands with
`--server KEY` use the CLI process environment.

Tycho Next accepts `--json` on all four commands. Login returns `stored`
and `key`. Verify returns `verified` and `server`. Logout returns
`removed` and `server`. Both CLIs return exit 0 on success and exit 1 for
an unknown key or a rejected credential. Tycho Next returns exit 64 for
invalid syntax. With `--json`, Tycho Next errors return `ok: false` and
an `error` message on stdout. Tycho reports the unknown-key error on
stderr even for `server status --json`.

The comparison used the same disposable protected peer for both CLIs.
The parity register pins Tycho `6375f0e6`. The CLI inventory uses Tycho
`62e47f41`. The comparison used current Tycho
`39092a6e` and confirmed the five Tycho commands in that inventory.

### Move an older configuration

1. Find each peer URL and its credential source in Tycho's `hq.yml`.
   Use the original credential or issue a new one on the peer if necessary.
2. Add the peer in Tycho Next under **Settings > Servers**. For a protected
   peer, enter its token when the form asks for it. The host verifies it and
   saves it in its private state database, in the `connected-servers` record
   of `state.sqlite3`. See [Local state](LOCAL_STATE.md). If the peer is
   already registered, use `server login KEY` to save or replace the token.
   Use the private configuration below for an address outside loopback or
   Tailscale MagicDNS, or for a `token_env` source.
3. Use `server status` to find the Tycho Next key. Update scripts to use that
   key and verify access before you remove any old Tycho credentials.

For a Tycho Next record that already reports `inline`, run
`server login KEY` with the current token. A successful login removes the
inline field from that record and saves the token against the peer URL.
Tycho Next reads its own private state file. It has no bulk import from Tycho's
`hq.yml` or `remote_credentials.json`.

For a preconfigured peer, stop the local Tycho Next host first. There is no
UI or CLI path to add a `token_env` source without it. Read the
`connected-servers` record directly from `state.sqlite3` in `TYCHO_STATE_DIR`:

```sh
sqlite3 "$TYCHO_STATE_DIR/state.sqlite3" \
  "SELECT body FROM documents WHERE kind = 'settings' AND key = 'connected-servers';"
```

Add a record to the `peers` array in the returned JSON, keep the existing
entries, then write the full document back in one statement:

```sh
sqlite3 "$TYCHO_STATE_DIR/state.sqlite3" \
  "INSERT INTO documents (kind, key, body) VALUES ('settings', 'connected-servers', '<updated JSON>')
   ON CONFLICT (kind, key) DO UPDATE SET body = excluded.body;"
```

`state.sqlite3` is already private. See [Local state](LOCAL_STATE.md) for its
permissions and backup. Start the host after the write.

```json
{
  "peers": [
    {
      "key": "office-mac",
      "name": "Office Mac",
      "icon": "computer",
      "url": "https://office.example.net",
      "token_env": "OFFICE_MAC_TOKEN"
    }
  ]
}
```

For an environment source, set that variable in the host environment before
you restart the host. To save the token through login, omit `token_env` from
the record, start the host, and use `server login office-mac` with the token.
Run `server verify office-mac` to check access.

## Exit status and output

| Exit status | Meaning |
| --- | --- |
| `0` | The command succeeded. For host restart and update, the host accepted the request; use `doctor --json` to check the new instance and version. An agent start, stop, restart, update, or send can return before the work finishes. |
| `1` | Startup, connection, authentication, or the host operation failed. |
| `64` | The command, options, or option values are invalid or unsupported. |

Without `--json`, success text goes to stdout and errors go to stderr. With
`--json`, the CLI writes one JSON value to stdout.
The `restart` alias can also write its deprecation message to stderr.
Focus uses JSON for both reads and writes, even when you omit `--json`.

Doctor checks the authenticated setup summary before it requests detailed
diagnostics. If the detailed request times out after the summary responds, the
command exits 1 and identifies the detailed diagnostics timeout.

| Result | JSON fields |
| --- | --- |
| Restart or update accepted | `restarting: true` |
| Doctor succeeded | `ok: true`, `doctor: "host connectivity"`, `server` with the requested key, and `setup` with the host's setup data. |
| Backdrops listed | `images`, an array of image records. |
| Backdrop uploaded or replaced | `image`, the saved image record. |
| Backdrop removed | `removed`, the image ID. |
| Error | `ok: false` and an `error` message. |

For example, in a second terminal with the same state directory and port as
the running host, use `tycho doctor --json`.

## Claude diagnostics

In Tycho, `debug claude` is a deprecated alias for `doctor --claude`. In
local mode, both commands run `claude auth status` in the Tycho harness
environment by default. Both accept `--run-agent` to create and run a
diagnostic managed agent.

In Tycho Next, open **Settings > Automation**, expand **Claude Code**, and
select **Check authentication**. The host runs the check with its configured
Claude executable and saves the state, a short detail message, and the check
time. For scripts that need the saved result, run:

```sh
tycho doctor --json
```

Find the entry with `name: "claude"` in `setup.harnesses` and read its
`auth_snapshot`. The snapshot has `state` (`authenticated`,
`unauthenticated`, or `unknown`), `detail`, and `checked_at`. A null
snapshot means no check has been saved. Exit 0 means the setup request
succeeded. It can also occur with an unauthenticated or unknown snapshot.
Each invocation reads the saved result and does not run a new authentication
check. Raw Claude stdout, stderr, and exit status are unavailable in this
snapshot.

The one-command managed-agent diagnostic (`--run-agent`) is retired in
Tycho Next. To test a full Claude run, create a Claude Code agent in a test
project and inspect its run result. The authentication check only tests
authentication.

### Observed Claude diagnostic differences

The comparison used CRuby 4.0.10, isolated state, and the same fixture Claude
executable. The alias and Claude doctor dispatch match the CLI inventory
and parity reference revisions. The comparison used current Tycho at
`39092a6e` and Tycho Next.
[Parity reference](https://github.com/firewalker06/tycho/commit/6375f0e62a3f5a901121e0cd232781de0b2c9854) · [Current Tycho diagnostic source](https://github.com/firewalker06/tycho/blob/39092a6e8d4e1c3f2be452fde3bb4d664b316292/lib/hq/cli_command.rb#L1388)

| Case | Tycho | Tycho Next |
| --- | --- | --- |
| `debug claude`, fixture signed in or signed out | Exit 0 or 1, respectively. Prints the diagnostic on stdout and a deprecation message on stderr. | Exit 64. Prints an unknown-command error on stderr, including with `--json` or `--run-agent`. |
| `doctor --claude` or `doctor --claude --json` | Text runs the same diagnostic without a deprecation message. JSON includes `ok` and the `claude` object with the executable, source, stdout, stderr, and exit status. With the signed-out fixture, the JSON command exits 1. A missing executable exits 1 with `ok: false` and `error` in JSON mode. | Exit 64. Directs the operator to Automation. Text uses stderr. JSON uses stdout with `ok: false` and `error`. |
| Invalid options | The alias rejects `--json` and unknown flags with exit 1 and a stderr error. Claude doctor with an unknown flag before `--json` exits 64 with a stderr error. | `doctor --server --json` exits 64 with a JSON usage error. A valid but unknown server key exits 1 with a JSON error. |
| Managed-agent mode | The alias supports `--run-agent`, and doctor supports `--claude --run-agent`. With no project, both exit 1. Doctor in JSON mode reports `ok: false` and the error. | Exit 64 for the retired forms. |
| Authentication status in Tycho Next | The Claude doctor JSON command runs a fresh check. | After the authentication check, `doctor --json` reads the saved snapshot. It exited 0 with the fixture signed in and with the fixture signed out. |

The comparison used synthetic authentication and did not start a live Claude
run. It checked the no-project error for legacy managed-agent mode.

## Agents

Use agent keys from `tycho agent list`. Put `--server` and `--json`
before the `--` that ends option parsing. For example, use
`tycho agent send "$agent" -- "-Check the export"`.

| Tycho entry | Tycho Next contract |
| --- | --- |
| `agent create PROJECT_KEY PROMPT` | Create a saved agent. Use `--model MODEL`, `--harness HARNESS`, `--name NAME`, or `--template KEY` to override the host defaults. Use `--run` to start it. Use `--parent-agent KEY` to delegate on the selected server. With `--root` or no parent option, the agent has no parent. |
| `agent list [PROJECT_KEY]` | List active agents on the selected server. Use `--archived` for archived agents, or `--include-archived` for both. The project filter matches the complete key. |
| `agent status AGENT_KEY` | Read host status and metadata for an active or archived agent. |
| `agent focus AGENT_KEY [--file PATH --revision N]` | Read or replace the Focus sections. `--file -` reads stdin. Archived Focus supports reads. |
| `agent run AGENT_KEY [--parent-agent KEY]` | Start the unused saved prompt, or resume a saved inquiry answer when the host allows it. For a later turn, use `agent send AGENT_KEY MESSAGE` with the instruction for that turn. |
| `agent stop AGENT_KEY` | Request a stop for the current run. Use `agent status` to confirm the run has stopped. |
| `agent logs AGENT_KEY [--type conversation\|system]` | Read saved Conversation blocks for an active or archived agent. The default `conversation` selects user and assistant messages. `system` selects the other blocks, such as project context, tool events, and delegation records. Raw provider logs and `--follow` are unavailable. Open Conversation for live activity. |
| `agent send AGENT_KEY MESSAGE [--parent-agent KEY] [--delay SECONDS]` | Send a message to an idle agent or queue it behind current work. A non-negative delay in whole seconds sets `not_before`. The receipt identifies the saved queue entry. |
| `agent archive AGENT_KEY` | Archive the agent and retain its history. Resolve running work, ordinary queued prompts and open inquiries first. The receipt counts archived delegation callbacks. |
| `agent finalize AGENT_KEY` | Retired command. The host records completion and delivers eligible delegation callbacks automatically. |
| `agent clone AGENT_KEY [--run] [--handoff]` | Create a new agent from saved settings. Use `--handoff` to start with the host's source context summary, and `--run` to start the new agent now. The new agent has empty Focus and fresh run history. The source stays active. |
| `agent store backups` | Retired command. Next has no validated rolling agent backup catalog. |
| `agent store restore PATH` | Retired command. Tycho snapshots contain a different store format. Next keeps agent records, run files, Focus, and related state in its own state directory. There is no supported in-place import or restore of a Tycho snapshot. |
| `agent pr-diff add AGENT_KEY URL` | Add an exact HTTPS GitHub pull request link in Review. The selected host needs an authenticated `gh` account. Use Review to refresh the diff and comments. |
| `agent pr-diff remove AGENT_KEY URL_OR_ID` | Remove a Review link by exact pull request URL or by the Next Review ID from the add result. |

`agent create`, `status`, `run`, `stop`, and `clone` return a JSON
`agent` object with `--json`. List returns `agents`. Send returns the host
receipt with `queued`, `started`, and `queue_entry`. Check
`queue_entry.id`, `accepted_at`, and `not_before` for queued delivery.
Archive returns `archived`, `agent_key`, and
`archived_delegation_callback_count`. Logs return `type` and `blocks`.
Run the logs command again if Conversation changes while the CLI reads pages.

During an active managed run, use the local CLI to send to
`"$TYCHO_AGENT_KEY"` with `--delay` and without `--parent-agent`. The host
worker verifies the request and queues an `internal_continuation`. This
works with the default Codex workspace-write sandbox. It preserves the
delegation owner and callback eligibility. Other sends use the public
message API.

PR commands return `pull_request_id`, `pull_requests`, and `catalog_revision`.
If Review changes before a write, run the command again to read a new revision.

Read Focus, keep the sections you need, and pass the revision from that read.
The input file contains the sections array. A stale replacement with different
sections exits 1 with HTTP 409 and preserves the current document.

```sh
agent=$(tycho agent create fixture "Review the export." --json | jq -r .agent.key)
tycho agent run "$agent"
tycho agent send "$agent" "Check the release notes too." --delay 60 --json
tycho agent focus "$agent" > current-focus.json
jq '.sections' current-focus.json > focus-sections.json
tycho agent focus "$agent" --file focus-sections.json --revision "$(jq -r .revision current-focus.json)"
tycho agent logs "$agent" --type conversation
tycho agent pr-diff add "$agent" https://github.com/example/fixture/pull/12 --json
```

### Agent command comparison

The CLI inventory uses Tycho `62e47f41`. The current command comparison
uses Tycho `405f2bde` and the browser parity register uses `6375f0e6`.
The agent command definitions listed in the inventory have the same options
in current Tycho. [Current Tycho commands](https://github.com/firewalker06/tycho/blob/405f2bdef7778aa891bd14ce70e9424b4b2d4741/lib/hq/cli_command.rb#L239-L486) · [Parity register](https://github.com/firewalker06/tycho/blob/next/test/checks/parity_register.json)

| Operation | Tycho | Tycho Next |
| --- | --- | --- |
| Successful lifecycle, send, Focus, and PR operations | Exit 0. Commands with `--json` use Tycho payloads. Clone and logs print text. | Exit 0. Supported commands accept `--json` and use the payloads above. |
| Invalid syntax or incompatible options | Exit 1. Some errors include usage. | Exit 64 for CLI validation. With `--json`, stdout contains an error object. |
| Agent missing, archive blocked, or Focus revision stale | Exit 1. | Exit 1. HTTP errors include the status code. |
| Local logs | The default reads the raw log file. Other log files and follow are available. | The default reads Conversation messages. System blocks and named-server reads are available. |
| Backup and restore | Lists validated snapshots. The isolated recovery test restored a valid snapshot, kept a pre-restore artifact, and rejected a corrupt snapshot while preserving current state. | No matching maintenance API. The CLI rejects both Tycho store commands before contacting the host. |

## Shared backdrop images

Run these commands with the environment for a running host:

```sh
tycho appearance images upload team-view ./landscape.png --name "Team view"
tycho appearance images list --json
tycho appearance images upload team-view ./replacement.png
tycho appearance images remove team-view
```

The ID starts with a lowercase letter and contains up to 40 lowercase letters,
digits or hyphens. Upload accepts a PNG file up to 5 MiB. The file basename is
the default display name. Display names use UTF-8 in both C and UTF-8 locales.
An invalid ID or a name with malformed UTF-8 exits 64. The host validates and
normalizes the PNG and returns its `id`, `name`, `mime`, `bytes`, `width`,
`height`, and `version`.

Use `--name=-Blue` for a display name that starts with a dash. For a file name
that starts with a dash, use `./-landscape.png` or end the options with `--`.
Put `--json` and other options before `--`.

```sh
tycho appearance images upload team-view --name=-Blue --json -- -landscape.png
```

Select a shared image in **Settings > Appearance** for the current browser and
color mode. An upload adds the image to the library. If an ID already has a
selected image, replacement updates the image after a refresh. After removal
and refresh, the browser uses its backdrop fallback and shows the saved choice
as missing. List only reads the library.

### Observed backdrop command differences

The comparison used the current Tycho source with disposable, authenticated
loopback fixtures. The parity register uses Tycho `6375f0e6` for the browser
checks, the CLI inventory uses `62e47f41`, and the comparison
used `5536794b`. The CLI inventory matches the current command syntax.
[Parity register](https://github.com/firewalker06/tycho/blob/next/test/checks/parity_register.json) · [Current Tycho source](https://github.com/firewalker06/tycho/commit/5536794b56efafed01400e60906d2ba728493f52)

| Invocation | Tycho 0.17.0 | Tycho Next |
| --- | --- | --- |
| Valid list, upload, same-ID replacement or remove with `--json` | Exit 0. JSON on stdout with `images`, `image`, or `removed`. | Exit 0. The same fields. PNG normalization can give different byte counts and versions. |
| Valid command without `--json` | Exit 0. JSON on stdout. | Exit 0. List prints the ID and display name separated by a tab, or `No backdrop images.` Upload and remove print a confirmation. |
| Missing, empty, or oversized file, invalid PNG, or unknown named server | Exit 1. Error. | Exit 1. Error. With `--json`, stdout contains `ok: false` and `error`. |
| Invalid ID, unexpected arguments, or missing required arguments | Exit 1. Error or usage. | Exit 64. With `--json`, stdout contains `ok: false` and `error`. |
| An ID or display name with malformed UTF-8 bytes | Exit 1. The parser can write a backtrace to stderr. | Exit 64. With `--json`, stdout contains one error object and stderr is empty. |
| `--name=-Blue` or `-- -landscape.png` with options before `--` | Exit 0. The upload accepts the argument. | Exit 0. The same forms work. |
| Target with no `--server` | Reads or writes the local Tycho store. | Contacts the running local host using the runtime CLI environment. |

## Project commands

These commands accept `--server KEY` and `--json`. The target must be a running
Tycho Next host with the corresponding project route.

| Tycho entry | Tycho Next contract |
| --- | --- |
| `project create PROJECT_KEY` | Supported. Registers a project with an existing workspace or creates an eligible directory on the target. Accepts `--path`, `--name`, `--group`, `--harness` (alias `--agent`), `--model`, and `--reasoning-effort`. |
| `project list` | Supported. Lists the target's visible active projects. JSON is an array with `key`, `name`, `group`, `path`, and `status` for each project. The host reports `configured` for these records. |
| `project show PROJECT_KEY` | Supported. Returns the visible project and Git metadata from the target. If Git metadata is unavailable, `git.metadata_known` is false and the Git values are null. |
| `project update PROJECT_KEY` | Supported. Changes `--name`, `--group`, `--harness` (alias `--agent`), `--model`, or `--reasoning-effort` in one request. Pass an empty string to clear the group, model, or reasoning effort. The key and workspace path are fixed. |
| `project archive PROJECT_KEY` | Supported. Waits for the host to remove the active record and retain project logs and read-only agent history. The workspace stays in place. A project with schedules must have those schedules removed first. |

For local create, the default path is the current directory. A relative
`--path` also starts from the current directory. For a named server, use an
absolute path on that server or a path that starts with `~/`. If you omit
`--path` on a named server, the host uses `~/tycho-projects/PROJECT_KEY`.
All workspaces must be inside the target user's home and meet the host's
folder checks. The target host uses the validated workspace folder name when
you omit `--name`, including when `--path` ends in `.`. For an older host that
requires a name, pass `--name` explicitly. New keys use lowercase letters,
digits, hyphens, and underscores, starting with a letter or digit.

Project arguments use UTF-8 in all locales. Malformed UTF-8 exits 64. With
`--json`, the CLI writes one error object to stdout and leaves stderr empty.

The project CLI uses the visible-project routes. Use **Settings > Hidden
projects** for visibility changes and to make a hidden project available to
the CLI. To replace a Tycho `--response-style` path, use the Tycho Next global
response style or the agent's response-style settings. A project response-style
path has no direct CLI replacement. For Review, add the PR URL on the agent's
Review page. The project-level `--pr-url` flag has no direct replacement.

Archive waits up to 30 seconds for the job to finish, plus the time for the
last status request. If the host reports that the archive is still in progress,
run the same command again. It can follow a pending retention job or retry a
failed retention job after you fix the cause. Only a completed receipt returns
exit 0. If the archive finished after a lost reply, `project show` and another
`project archive` can return HTTP 404 because the active record is gone.

```sh
tycho project create example --path ~/tycho-projects/example --name "Example"
tycho project list --json
tycho project show example --json
tycho project update example --group Tools --harness codex --reasoning-effort high
tycho project update example --group ""
tycho project archive example --json
```

### Project CLI comparison

The comparison used disposable state and workspaces on macOS with CRuby
4.0.10 and Tycho 0.17.0. The project CLI and project archiver sources match
the CLI and parity register references. [Current Tycho source](https://github.com/firewalker06/tycho/commit/5536794b56efafed01400e60906d2ba728493f52) · [CLI reference](https://github.com/firewalker06/tycho/commit/62e47f4139aacde1ccaeb23c80d60207443ebbc9) · [Parity register reference](https://github.com/firewalker06/tycho/commit/6375f0e62a3f5a901121e0cd232781de0b2c9854)

| Check | Tycho 0.17.0 | Tycho Next |
| --- | --- | --- |
| Create, list, show, and valid update | Exit 0. Text uses tables. JSON uses a bare array for list and a bare object for details. | Exit 0. Text uses plain rows. JSON keeps the list and detail shapes and the `harness` field. Detail JSON omits `hidden_override` and `visibility_source`. Only `show` reads live Git metadata. |
| Invalid field, duplicate key, or unknown project | Exit 1. Text errors go to stderr. With `--json`, errors use `ok: false` and `error` on stdout. | Same status and output streams. Host errors include the HTTP status. Invalid syntax, unsupported flags, and update with no fields use exit 64. |
| Archive | Exit 0. JSON includes `project`, `archived_agent_keys`, `project_log_archive`, and `agent_log_archives`. The project and agent history and workspace are retained. | Exit 0 after completion. JSON includes `project` and the host's `deletion` receipt, with `status: "completed"` and `remove_data: false`. Read retained agent history from the archive view. The CLI does not expose private log paths or agent keys in the receipt. |
| Named target | List, show, and update use the authenticated API. Create and archive return exit 1. | All five commands use the authenticated API of the named Tycho Next host. Credentials come from the Tycho Next connected server records. |

## Observed differences for scripts

The comparison used CRuby 4.0.10, isolated state, and authenticated loopback
hosts. Tycho was version 0.17.0. Its runtime command source matches the CLI
reference. [Current Tycho source](https://github.com/firewalker06/tycho/commit/5536794b56efafed01400e60906d2ba728493f52) · [CLI reference](https://github.com/firewalker06/tycho/commit/62e47f4139aacde1ccaeb23c80d60207443ebbc9)

| Invocation | Tycho 0.17.0 | Tycho Next |
| --- | --- | --- |
| `--help` or `-h` | Exit 0. Usage on stderr. | Exit 0. Usage on stdout. |
| `--version` or `-v` | Exit 0. `Tycho 0.17.0` on stdout. | Exit 0. The short Git commit ID or the [configured version](#local-environment-settings) on stdout. |
| `serve --port bad` | Exit 1. Argument error on stderr. | Exit 64. Port validation message on stderr. |
| `serve restart --json extra` | Exit 1. JSON error on stdout. | Exit 64. JSON error on stdout. |
| `serve restart --json` with an enabled local host | Exit 0. JSON with `restarted: true` and `detail`. | Exit 0. JSON with `restarting: true`. The host accepted the request. |
| `serve restart --server KEY --json` | Exit 0. JSON with `restarting: true` and `command`. | Exit 0. JSON with `restarting: true`. |
| `doctor --server KEY --json` | Exit 0. `doctor: "remote connectivity"` and host data at `setup.setup`. | Exit 0. `doctor: "host connectivity"` and host data at `setup`. |
| `update --json` | Exit 1 in the source checkout. JSON reports the Homebrew installation requirement. | Exit 0 with a working fixture updater. JSON with `restarting: true`. A host with updates disabled returns exit 1. |

Tycho Next intentionally uses stdout for help, exit 64 for usage errors, and
one acceptance field for local and named lifecycle requests. Scripts that
parse doctor output must use the field path for their application.

## Schedule commands

Start the Tycho Next host and configure a project before you create a
schedule. Use the same server selection and credentials as for `doctor`.
Every supported schedule command accepts `--server KEY`, `--json`, and
`--help`. In text mode, the CLI writes successful results to stdout and
errors to stderr. In JSON mode, it writes one object to stdout, including
for usage errors. A successful request exits 0. Host, authentication and
connection failures exit 1. Syntax and retired commands exit 64. Errors
in JSON have `ok: false` and an `error` string.

```sh
tycho schedule create morning --project-key atlas --cron '1 9 * * *' --timezone local --message 'Check the project.'
tycho schedule update morning --timezone UTC
tycho schedule pause morning
tycho schedule validate --json
tycho schedule resume morning
tycho schedule run morning --json
tycho schedule list --include-archived
```

Create requires `--project-key`, `--cron`, and `--message`. Use a
five-field cron expression. Use `--timezone UTC` for UTC or
`--timezone local` for the running host's local time zone. The default is
`local`. Create and update also accept `--name`, `--agent-name`,
`--agent-key`, `--agent`, `--model`, `--reasoning-effort`,
`--system-message`, and `--ends-at`. Use an ISO 8601 timestamp with
seconds and a zone for `--ends-at`. For example, use
`--ends-at=2026-06-02T10:00:00Z`. Use `--ends-at=` to clear it.
Updates keep fields you omit. Supplying `--message` on a file-backed
schedule changes the source to inline text. Use the Schedules editor to
select or edit a Markdown file as a schedule message.

Use the equals form for prompts that start with a dash. For example, use
`--message='- First item'` or `--system-message='- Keep the result short'`.
Schedule field values use UTF-8 in any locale. A malformed field value
is a usage error and leaves the saved definition intact.
Put `--` immediately before a schedule key that starts with a dash.
Options can follow the key. For example, use
`tycho schedule pause -- -morning --json`. Create trims spaces at the
ends of a key. For an existing record, `--` uses the exact key from
`schedule list --json`. Keys use UTF-8. For example, you can use
`tycho schedule pause -- café --json` for a schedule named `café`.
A key that contains a NUL byte requires the
authenticated schedule HTTP API with a percent-encoded key.

On save and validation, the host checks the effective model and reasoning
effort for a new target session. It uses the same rules as a run. A
schedule can override the project template settings. It inherits an omitted
model or effort when it uses the template harness. An existing session
continues with its saved run settings. After its session is archived, the
schedule uses the settings for a new target session.

Use `--agent-key` to change the target. The session must belong to the
schedule's project. To move the schedule to another project, supply both
`--project-key` and `--agent-key` in the same update. Wait for the current
scheduled run to finish before changing the target. Past runs stay in their
original sessions. Use `--agent-key=` to start a fresh session on the next run.

### Tycho schedule compatibility

The Tycho column records local results from Tycho 0.17.0 at `5536794`.
The inventory uses `62e47f41`. The schedule command, daemon and scheduler
source files used for the comparison match at those revisions. The
comparison used CRuby 4.0.10 and an isolated project with a fixture provider.
[Current Tycho source](https://github.com/firewalker06/tycho/commit/5536794b56efafed01400e60906d2ba728493f52) · [CLI reference](https://github.com/firewalker06/tycho/commit/62e47f4139aacde1ccaeb23c80d60207443ebbc9)

| Command after `schedule` | Tycho success (exit 0) | Tycho Next contract |
| --- | --- | --- |
| `create SCHEDULE_KEY` | `Created schedule KEY.` or JSON with `schedule`. | Supported. Same text and top-level JSON field. |
| `update SCHEDULE_KEY` | `Updated schedule KEY.` or JSON with `schedule`. | Supported. Same text and top-level JSON field. |
| `validate` | `Schedules valid.` or `{"ok":true}`. | Supported. Checks each active definition with the host's save rules and reports the first error. The command can run while the scheduler daemon is stopped. |
| `list [--include-archived]` | Daemon status and a boxed table, or JSON with `schedules` and `daemon`. | Supported. Text lists the daemon status and tab-separated key, status and next due time. JSON has `schedules` and `daemon` with the Next host fields. |
| `run SCHEDULE_KEY` | `Started schedule KEY.` with agent and next due details, or JSON with `schedule` and `agent`. | Supported. `Started schedule KEY.` or `Queued schedule KEY.` confirms acceptance. JSON adds the host receipt, including `accepted`, `started`, `queued` and `occurrence_id`. A started run has `run_id`. A queued run has `queue_entry`. |
| `archive SCHEDULE_KEY` | `Archived KEY.` or JSON with `schedule`. | Supported. Same text and top-level JSON field. The archived definition stays visible with `list --include-archived`. |
| `pause SCHEDULE_KEY` | `Paused KEY.` or JSON with `schedule`. | Supported. Same text and top-level JSON field. Pausing prevents automatic dispatch. |
| `resume SCHEDULE_KEY` | `Resumed KEY.` with the next due time, or JSON with `schedule` and `agent`. | Supported. `Resumed KEY.` or JSON with `schedule`. Resume recalculates the next scheduled time. Use `run` to request an immediate run. |
| `daemon` | Runs in the foreground. `--once`, `--dry-run`, and `--interval` are available. Each tick reports counts in text. | Replaced by `daemon start [--interval SECONDS] [--dry-run]` and `daemon stop`. They print daemon status messages or return JSON with `daemon` and `started` or `stopped`. Foreground mode and `--once` are retired. |
| `restart` | `Restart requested.` or a nested JSON result with `restarted`, `started`, `stopped`, and `daemon`. | Supported. `Scheduler daemon restart accepted.` or JSON with `started: true`, `restarted: true`, `pid` and `daemon`. Check `list --json` for the daemon heartbeat after acceptance. |
| `reload` | Restarts the daemon. Text adds deprecation guidance to stderr and JSON adds deprecation fields. | Retired. Exits 64 with guidance to use `schedule restart`. It makes no host request. |

For example, use `tycho schedule daemon start --interval 5 --dry-run`
to start a scheduler that updates its heartbeat without dispatching work.
Restart preserves the saved interval and mode. Stop the dry-run daemon and
start without `--dry-run` to enable automatic dispatch. Use
`tycho schedule daemon stop` to stop it. A second stop exits 0 with
`stopped: false` in JSON.

Tycho returned exit 1 for both invalid syntax and configuration errors in
the comparison. Its syntax errors went to stderr even with `--json`.
Tycho Next returns exit 64 for invalid syntax. Invalid stored records,
duplicate keys, unknown schedule keys, and invalid field values reported by
the host return exit 1 with the HTTP status in the error. Both applications
accept `local` and `UTC` as schedule values. In the comparison with the
host time zone set to Asia/Jakarta, 09:01 local was seven hours before
09:01 UTC. A named zone such as `Asia/Jakarta` as a schedule value was rejected.

The Ruby and compiled macOS host use the same schedule fixture in
`test/http/runtime_cli_test.rb`. The fixture covers an authenticated named
Tycho Next server. The original Tycho comparison used local operations and
an unreachable peer.

## Queue commands

Use the exact agent key from Tycho Next. The default target is the running
local host. Use `--server KEY` to operate on a named connected host. Both
targets use the authenticated host API. Tycho stores and agent keys belong
to their original application.

| Tycho entry | Tycho Next contract |
| --- | --- |
| `queue AGENT_KEY` | Claims the eligible pending entries in FIFO order, or reads the active batch again. A repeat read returns the same batch and read IDs while that batch is active. Future entries wait until due. Entries accepted after the claim stay separate. An empty queue or a claim still awaiting native delivery returns an error. |
| `queue-work process AGENT_KEY --entry-ids IDS --expected-entry-ids IDS` | Sends the selected entries in queue order. A selection can include delayed entries for immediate manual processing. See the recovery options below for an inquiry or blocked batch. The success receipt confirms that the host accepted the selection. Check the agent for the eventual run result. |
| `queue-work remove AGENT_KEY --entry-ids IDS --expected-entry-ids IDS [--reason REASON]` | Removes selected queued entries and records `declined_with_reason` for each. The default reason is `Removed from the queue by an operator`. Claimed entries and protected delegation callbacks cannot be removed by this command. |
| `queue-work complete AGENT_KEY BATCH_ID --dispositions-json JSON` | Records one or more dispositions on a read batch. An identical completion is idempotent, including after a host restart. Valid entries can settle while other entries stay unresolved. Conflicting outcomes leave the stored disposition intact. |
| `queue-work discard AGENT_KEY [--reason REASON] [--expected-batch-id BATCH_ID]` | Discards the current failed batch if it has no unresolved protected callback and no inquiry blocks recovery. The command checks the batch ID and the queue revision from its snapshot. Pass the batch ID you reviewed to keep a repeat command from discarding a newer failed batch. The default reason is `Discarded by operator after failed dispatch`. Newer entries stay separate and are eligible for normal queue dispatch. |
| `queue-work cleanup-migrations [--apply]` | Retired in Tycho Next. This was local maintenance for obsolete empty Tycho migration receipts. Tycho Next stores queue records with its agent state and has no receipts of that type. Run maintenance for a legacy Tycho store with Tycho. The Next command exits 64 without contacting a host. |

Before you select entries, get a read-only queue snapshot from the authenticated
`GET /agents/AGENT_KEY/prompt-queue` route. Use all IDs in
`prompt_queue.entries` in their current order for `--expected-entry-ids`.
Use the IDs you want to act on for `--entry-ids`. Give both lists as
comma-separated IDs. A stale snapshot returns HTTP 409. Get a new snapshot
and review the selection again. Repeating an accepted process or remove
command with the same selection, snapshot and options returns its saved
receipt with `replayed: true`. To deliberately retry a failed delivery,
use the queue recovery controls in the web interface.

For an idle agent with a blocked batch, select new queued entries and pass
`--continue-batch ID` with the reviewed `prompt_queue.queue_work.batch_id`.
The host adds the selection to that batch. It sends all unresolved entries
in queue order and keeps prior dispositions and delegated report receipts.
Other queued entries stay separate.

For an unanswered inquiry, pass `--continue-inquiry ID` with the
`latest_inquiry.id` or `suspended_inquiry.id` from `GET /agents/AGENT_KEY`.
Use both options if a batch is open. This starts a new turn with the question
as context and keeps the unanswered inquiry in history. To answer instead,
submit the answer in the conversation. If the agent already has a saved
answer, use ordinary process with the full unresolved batch, or select queued
entries if there is no batch. This sends the saved answer.

```sh
tycho queue-work process "$agent" --entry-ids "$selected" --expected-entry-ids "$snapshot" --continue-batch "$batch" --continue-inquiry "$inquiry"
```

Other holds and recovery paths

- Wait for active runs and shared workspace workers to finish. Check the
  agent status after a restart. Restore missing projects, workspaces and
  provider executables before retrying. Finish cloning, archive operations
  or context replacement first. Use a writable session for archived agents.
- For delayed entries, wait until due or select them explicitly. For an
  idle or paused queue, use process or resume in the queue panel.
- Complete a read claim with explicit dispositions. For an interrupted run,
  select the entire unresolved batch. For a failed run, use Retry in the
  queue panel or discard an eligible failed batch. Retry protected reports.
- Let automatic wait recovery finish or review the incident before starting
  a new turn. A new turn can cancel pending automatic recovery. Check the
  parent connection and ownership if a delegated report is missing.

Use `completed`, `needs_input`, or `declined_with_reason` for instructions.
Use `incorporated` or `superseded_with_reason` for delegated reports.
Include a non-empty `reason` for outcomes that end in `_with_reason`.
Take entry IDs and the batch ID from the claim. For example, set
`agent`, `batch`, `entry`, `selected`, and `snapshot` to the values for
your queue before you run the applicable commands.

```sh
tycho queue "$agent" --json
tycho queue-work complete "$agent" "$batch" --dispositions-json "[{\"entry_id\":\"$entry\",\"outcome\":\"completed\"}]" --json
tycho queue-work process "$agent" --entry-ids "$selected" --expected-entry-ids "$snapshot" --json
tycho queue-work remove "$agent" --entry-ids "$selected" --expected-entry-ids "$snapshot" --reason 'Work superseded' --json
tycho queue-work discard "$agent" --expected-batch-id "$batch" --reason 'Failed work superseded' --json
```

Success text goes to stdout. Error text goes to stderr. Use `--json` for one
JSON object on stdout in either case. An error has `ok: false` and an
`error` string. A rejected completion also includes its `batch`,
`errors` and `unresolved_entry_ids`. Exit 64 indicates an invalid command
or option value. Exit 1 indicates a rejected or unsuccessful host request.
If the completion argument cannot be decoded and encoded as a UTF-8 JSON
request, the command exits 64 before it contacts the host.
The same rule applies to duplicate object keys and escapes that decode to a
zero byte.
The JSON claim includes the `read_id`, `batch`, FIFO `entries`, and
`content`. On a partial reread, the text and JSON `content` show only
unresolved entries. The JSON batch retains all entry IDs and recorded
dispositions. Process returns `processed_entry_ids`. Remove returns
`removed_entry_ids` and `dispositions`. Complete and discard return a
batch with the recorded dispositions.

### Observed queue command differences

The comparison used current Tycho 0.17.0 at `39092a6e` and disposable queue
state. The parity register uses `6375f0e6` for its Tycho browser reference.
The CLI inventory uses `62e47f41`. The queue commands and
disposition logic match at these Tycho revisions. The current agent store
adds inquiry checks for context replacement and answer-mode recovery. It also
reads queue contract text from the managed prompt catalog and includes message
metadata in user entries. [Current Tycho source](https://github.com/firewalker06/tycho/commit/39092a6e8d4e1c3f2be452fde3bb4d664b316292) · [Parity register](https://github.com/firewalker06/tycho/blob/next/test/checks/parity_register.json)

| Case | Tycho 0.17.0 | Tycho Next |
| --- | --- | --- |
| Read two queued instructions, then repeat | Exit 0. The JSON claim has FIFO entries, read and batch IDs, and a top-level `attachments` list. | Exit 0. Stable read and batch IDs. Attachments are available on their queue entries. The batch and entry fields come from the Next host. |
| Stale process or remove snapshot | Exit 1. JSON reports `status: "stale"` and includes current IDs. | Exit 1. JSON includes `ok: false` and an HTTP 409 message. Read the queue snapshot again for current IDs. |
| Select entries for processing | Exit 0. JSON includes `status`, `processed_entry_ids` and `current_entry_ids`. | Exit 0. The receipt lists selected IDs in FIFO order. A repeat of the same accepted request returns `replayed: true`. |
| Remove a selected instruction with a reason | Exit 0. The audit appears in the returned `results` array. | Exit 0. The audit appears in `dispositions`, keyed by entry ID. |
| Complete a read batch and repeat | Exit 0. JSON includes `accepted`, `batch`, `errors` and `unresolved_entry_ids`. | Exit 0. JSON also reports `idempotent: true` on the repeat. |
| Read a partially completed batch | Exit 0. The text lists all instructions and includes `unresolved_entry_ids` in its contract. | Exit 0. The contract text lists only unresolved entries. The JSON batch still includes the full entry list. |
| Discard an ordinary failed batch | Exit 0. JSON includes `discarded: true` and the recorded batch dispositions. | Exit 0. The response contains the same fields. |
| Malformed disposition JSON or an empty queue with `--json` | Exit 1. Error on stderr. | Exit 64 for malformed JSON and exit 1 for the empty queue. JSON error on stdout for both. |
| Complete with an entry ID that contains an escaped zero byte | Exit 1. The disposition reports an unknown entry and the real entry stays pending. | Exit 64. The CLI rejects the request and the queue snapshot stays the same. |
| Cleanup dry run or `--apply` on an empty legacy store | Exit 0. JSON cleanup report. | Exit 64. Guidance about the retired command. |

## Memory commands

```sh
tycho memory handoffs
tycho memory handoffs --server KEY --json
```

`memory handoffs` reads successful Second Brain handoffs recorded on agent
runs across the running host's visible projects, active or archived. A run
counts only when it finished with `success` and its saved
`result_details.memory_handoff` has the required `outcome`, `decisions`,
`continuing_context`, and `references` fields. `lessons` and
`promotion_candidates` are optional. Every other field, finished run, or
project is left out, including failed, blocked, or still-running turns and
runs with no handoff or a malformed one.

JSON returns one object with `server` (the requested `--server` key),
`projects` (an object from each visible project's key to its group, or
`null`), and `runs` (a list sorted by `finished_at`, then `run_id`). Each run
has `run_id`, `finished_at`, `status` (always `"success"`), `project_key`,
and `metadata.memory_handoff` with the saved fields. Text output prints
`Server: KEY`, then `No memory handoffs found.` or a `Run`, `Finished`,
`Project`, `Outcome` table. Exit 0 means the request succeeded, including
with zero handoffs. Exit 64 is an unknown command or option. Exit 1 is a
connection, authentication, or host error, matching the other authenticated
commands in this guide.

A project hidden through **Settings > Hidden projects**, or through its
group, drops out of both `projects` and `runs` on the next request, even for
runs recorded before the project was hidden. Hiding a project does not erase
its history; it only removes it from this export while hidden.

The default agent result schema predates memory handoffs and has no
`memory_handoff` property. A provider cannot add an unexpected field to a
strict structured-output schema, so no run carries one until an operator
edits `TYCHO_STATE_DIR/config/schemas/agent_result.json` to add a
`memory_handoff` property, following the fields above. Until then, this
command always reports zero handoffs. This is a current limitation, not a
bug in the export; `test/http/memory_handoff_cli_test.rb` configures a
schema with `memory_handoff` to exercise the export end to end.

### Memory command comparison

The comparison used the Tycho source cited in the CLI inventory and a
disposable Tycho Next host with CRuby 4.0.10. [CLI inventory: Tycho `memory handoffs`](https://github.com/firewalker06/tycho/blob/62e47f4139aacde1ccaeb23c80d60207443ebbc9/lib/hq/cli_command.rb#L614)

| Case | Tycho | Tycho Next |
| --- | --- | --- |
| Scope of included projects | Restricted to the fixed `Personal` and `Cookpad` groups. | Tycho Next has no fixed group taxonomy. It uses the same visible-project scope as `project`, `queue`, and `schedule`: every project not hidden by itself or its group, active or archived. Hiding a project removes its runs from a later export. |
| Successful handoffs, local | Exit 0. Text or JSON with `server` (a stored host identity ID), `projects`, and `runs`. | Exit 0. Same `projects` and `runs` shape. `server` is the requested `--server` key (`local` by default) instead of a stored host identity; Tycho Next has no equivalent identity file. |
| Empty result | Exit 0. `No memory handoffs found.` after an always-present `Server: ID` line, or JSON with an empty `runs` array. | Exit 0. Same text and JSON shape. |
| Excluded runs: failed, blocked, still running, or missing or malformed `memory_handoff` | Left out of `runs`. | Left out of `runs`, using the same required-field normalization as Tycho's `MemoryHandoff.normalize`, ported as `TnextMemoryHandoff`. |
| Named server | Supported, using Tycho's local credential store for that server. | Supported, using the same connected-server records and `--server`/`--json` handling as `project` and `queue`. |
| Unknown command, bad `--server`, or an unexpected argument | Exit 1. Error on stderr, or JSON with `ok: false` on stdout with `--json`. | Exit 64. Same output streams as other Tycho Next commands: stderr in text mode, one JSON object on stdout with `--json`. |

## Usage metrics

```sh
tycho metrics query --json
tycho metrics query --from 2026-06-01 --to 2026-07-01 --timezone local --project atlas --json
tycho metrics query --harness codex,claude --status success
tycho metrics query --group "Team B" --model claude-sonnet-4-6
```

`metrics query` reads usage recorded for managed runs on the target host. It
accepts `--from`, `--to`, `--timezone`, `--group`, `--project`, `--agent`,
`--harness`, `--model`, `--status`, `--server KEY`, and `--json`. `--from` is
inclusive and `--to` is exclusive. Filters accept comma-separated values and
match case-insensitively. `--model` matches both the agent's configured model
and any model Tycho Next observed in that run's recorded usage, for example
Claude's per-model cost breakdown.

`--timezone` accepts `UTC` (the default) or `local`, the running host's own
clock. Tycho accepts any IANA zone name; Tycho Next keeps the same two values
already used by `schedule create --timezone`, so this command has no zoneinfo
database dependency to keep buildable with Spinel. An offset-free `--from` or
`--to` value (a bare date, or a date and time without `Z` or a numeric offset)
is interpreted in the selected zone. A value that already has `Z` or a
numeric offset ignores `--timezone`.

JSON has `query` (the normalized range, timezone, and filters), `summary`, and
`runs`. `summary` has `run_starts`, `managed_agents`, `distinct_native_sessions`,
`runs_without_native_session`, `average_runs_per_session`,
`known_estimated_cost_usd`, `priced_run_count`, `unpriced_run_count`, and
`priced_run_coverage`. Each entry in `runs` has `run_id`, `agent_key`,
`project_key`, `group`, `harness`, `model`, `observed_models`, `status`,
`started_at`, `finished_at`, `native_session_id`, `cost_usd`, and `tokens`.
Costs are estimates recorded by the harness at run time, not invoices.

Without `--json`, the command prints the same summary as plain `Label: value`
lines, ending with a cost-estimate notice. Use `--json` to read the full
`runs` list.

`metrics backfill` is retired. Tycho Next computes and saves usage during
each managed run, so there is no separate legacy telemetry to re-scan. The
command exits 64 with guidance to use `metrics query`.

### Usage metrics entry disposition

| Entry | Tycho | Tycho Next |
| --- | --- | --- |
| `metrics query` | Supported. Reads a normalized run and native-session store built from live runs and from a durable backfill. | Supported. Reads run usage already recorded on each agent's saved record; there is no separate normalized store to maintain. |
| `metrics backfill` | Deprecated; still registered, but runs no telemetry re-scan. | Retired. The command exits 64 and names `metrics query` as the replacement. |

### Usage metrics architecture notes

Tycho Next has no standalone usage-metrics store. Each agent record keeps its
own run history, including the token count and cost Tycho Next already
recorded for that run. `metrics query` reads every visible agent's history,
so it reports exactly the usage the Conversation view already shows for each
run, filtered and summarized.

- **Native sessions.** Tycho Next keeps one native provider session per agent
  record for the life of that record; every run in that agent's history
  shares its current `session_id`. Tycho's session grouping can span
  multiple agent records (its session rows report an `agent_count`); Tycho
  Next does not carry a native session across agent records, so
  `distinct_native_sessions` and `average_runs_per_session` are always
  scoped to one agent record.
- **Cost and tokens.** Tycho normalizes cost and tokens per harness,
  including Codex's cumulative-token model and per-provider pricing tables.
  Tycho Next reports the run cost and token counts already saved for that
  run (`run_usage` in the agent record) without re-deriving per-model
  pricing. A Codex run's cost is always unpriced in this report, matching
  what the Conversation view already shows.
- **Group.** `--group` matches the project's `group` field, the same value
  shown in Settings and `project show`.
- **Timezone.** See the `--timezone` note above. Tycho Next does not accept
  an arbitrary IANA zone.

### Observed usage metrics differences

The comparison used CRuby 4.0.10 and disposable Tycho Next host fixtures with
the generic fixture provider (`test/fixtures/provider.rb`), covering Codex
(unpriced) and Claude (priced) runs across two projects, one with a `group`,
and boundary instants computed from the test process's own clock to check
`--timezone local` without depending on the sandbox's actual offset. The
Tycho side of this comparison used the pinned `cli_command.rb` and
`domain/usage_metrics/query.rb` sources rather than a live Tycho run; Tycho's
`Gemfile` pulls custom TUI gems this checkout does not have available.
[CLI inventory revision](https://github.com/firewalker06/tycho/commit/62e47f4139aacde1ccaeb23c80d60207443ebbc9) · [Current Tycho source](https://github.com/firewalker06/tycho/commit/39092a6e8d4e1c3f2be452fde3bb4d664b316292)

| Case | Tycho | Tycho Next |
| --- | --- | --- |
| Unfiltered query, text and `--json` | Exit 0. Text is a table of summary metrics and a range line. JSON has `query`, `summary`, `runs`, `sessions`, and `recovery`. | Exit 0. Text is `Label: value` lines ending with a cost-estimate notice. JSON has `query`, `summary`, and `runs`. There is no separate `sessions` or `recovery` object. |
| Filter by project, agent, harness, model, group, or status | Exit 0. `--model` matches the configured model or any observed model. | Exit 0. Same comma-separated, case-insensitive matching. `--model` matches the configured model or an observed per-model cost key. |
| `--from`/`--to` with `--timezone local` vs `--timezone UTC` | Exit 0. Any IANA zone is accepted for an offset-free boundary. | Exit 0. Only `UTC` and `local` are accepted. An offset-free boundary converts using the selected zone; a run one second after a local-midnight boundary is kept by `--from` and a run one second before it is excluded, confirmed against `Time.local` on the same machine. A boundary with `Z` or a numeric offset is unaffected by `--timezone`. |
| Unknown `--timezone` | Exit 1. Error identifies the timezone. | Exit 1. `Unknown timezone "...". Use UTC or local.` |
| `--to` not after `--from` | Exit 1. Error on stderr or in a JSON `error` field. | Exit 1. `--to must be after --from.` |
| Invalid `--from`/`--to` text | Exit 1. | Exit 1. `Invalid from boundary "..."` or `Invalid to boundary "..."`. |
| Unknown flag, missing value, or malformed UTF-8 in a filter value | Exit 1. Some parser errors go to stderr even with `--json`. | Exit 64. JSON error on stdout; stderr stays empty. |
| `--server KEY` | Supported for a named remote host. | Supported for a named connected server. An unknown key or a rejected credential exits 1. |
| `metrics backfill` | Exit 0 (no-op; prints a deprecation notice). | Exit 64. `tycho metrics backfill is retired. ... Use tycho metrics query.` |

### Usage metrics limitations

- This comparison did not run live Tycho; the Tycho column reflects a careful
  reading of the pinned source, not an executed CLI. Treat any exact Tycho
  exit code or message above as a best-effort reading of that source, not a
  confirmed live result.
- Tycho Next's `runs` entries do not include Tycho's per-model token and cost
  attribution breakdown, cumulative Codex token snapshots, or the separate
  `sessions` and `recovery` sections. These depend on Tycho's normalized
  usage-metrics store, which Tycho Next does not have.
- `average_runs_per_session` and `distinct_native_sessions` are scoped to one
  agent record, as noted above. A Tycho deployment that continues a native
  session across more than one agent record reports a different session
  count than Tycho Next would for the same usage.
