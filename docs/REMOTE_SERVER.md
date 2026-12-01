# Remote Sessions Server

The Remote Sessions server is HQ's local JSON API for inspecting and controlling managed agents without opening the Bubbletea TUI. It is intentionally small and local-first: the API reuses the same `AgentStore` and `ManagedAgent` domain objects as the TUI. Agent records live in `HOME/.tycho/logs/managed_agents.json`, queue state lives in `HOME/.tycho/logs/queues.json`, and per-agent artifacts live under `HOME/.tycho/logs/agents/`. See [Central queue storage](QUEUE_STORE.md) for migration and recovery. <!-- local-path-ok -->

## Connection limits

The server has 32 worker slots. `TYCHO_REMOTE_HEADER_TIMEOUT` sets the total
header-read deadline in seconds (default `1.0`). It accepts a finite positive
number. Header bytes must finish within this deadline; partial progress does
not reset it. An admitted connection that misses it gets HTTP 408 and closes.
After headers finish, the body has its own 10-second read deadline. Header
settings do not limit response writes, long-lived responses, or harness event
streams. Large uploads with complete headers retain the body read budget.

`TYCHO_REMOTE_CONNECTIONS_PER_ADDRESS` sets the maximum open worker connections
for one TCP peer address (default `24`, range `1`–`31`). This includes requests
that read bodies or write responses. Completed, failed, timed-out, and closed
requests release their count. The default leaves eight slots for other
addresses. IPv4 and IPv4-mapped IPv6 addresses use the same count. The server
uses the socket address, never forwarded-address headers.

The limit applies before the listener waits for a global worker slot. Extra
connections get HTTP 429, a JSON error, `Retry-After: 1`, and `Connection: close`.
The rejection uses one small nonblocking write. If the client cannot receive it,
the server closes the socket immediately. An address at its limit can also get
429 for a normal request. Reads can retry after capacity returns. Retry a
mutation only with its existing receipt/retry contract.

Browsers, NAT gateways, and a broker that proxies many tabs can share one
address. The default allows 24 simultaneous requests, not 24 tabs: polling,
assets, peer requests, and long responses all share this budget. The server
closes each response instead of retaining idle keep-alive sockets. For a busy
trusted broker, set `TYCHO_REMOTE_CONNECTIONS_PER_ADDRESS=31` on the receiving
server, or limit proxy concurrency. This leaves one slot for other addresses.
No setting can let one address occupy all 32 slots. Existing admitted responses
are never evicted to make room. Multiple addresses can still fill the global
limit; this change does not replace the worker pool or global admission policy.

[Serve diagnostics](SERVE_DIAGNOSTICS.md)
reports the effective settings and rejection count without recording addresses.

## Agent read snapshots

Agent detail and conversation GETs reuse the shared agent cache while its file
signature and age are valid. On a miss, reads open the primary agents file and
parse one committed generation. Store writers use atomic rename, so readers
need no lifecycle lock. The snapshot signature comes from that open descriptor;
a later commit invalidates the cache on the next lookup. A malformed primary
returns an error instead of serving an old backup that can contain retired
agents. Background polling and locked mutation paths retain recovery, launch
reconciliation, delegation, queue dispatch, and notification ownership.
New-agent creation persists its trusted system context before its first GET.

Setup summary, project counts, relationship references, and queue readiness use
the same read path. Queue readiness is a display estimate; dispatch still
validates current state under its existing mutation lock. On agent routes, setup
and schedule reads run alongside target loading. Conversation content can render
before shell completion. Shell completion uses the current route and preserves
editor state. Auth, setup-required, and retry handling still apply. A failed route
finishes shell readiness before scheduling its retry. Setup responses have
request ordering separate from catalog refreshes. Only a newer successful setup
response can replace the current setup, so a delayed initial summary cannot
erase detailed Settings data loaded through navigation. Schedules still apply
independently, and a failed setup request does not mark readiness complete.

`Server-Timing` splits `agent_cache`, `record_read`, `record_build`,
`store_lock_wait`, and `lifecycle`. Detail also reports `detail_relationships`,
`detail_inquiry`, and `detail_attachments`. Durations are exclusive; absent
maintenance stages mean that request did not enter maintenance. These metrics
contain no transcript or credential data. The conversation window and history
limits are unchanged.

## Tech Stack

- Runtime: Ruby stdlib only for the server loop.
- Transport: HTTP/1.1 over `TCPServer` from `socket`.
- Body format: JSON request and response bodies.
- Routing: manual method/path dispatch in `HQ::RemoteServer`.
- Domain layer: `HQ::RemoteService`, backed by `Registry`, `Project`, `AgentStore`, `ManagedAgent`, and `AgentChatLog`.
- QR rendering: `rqrcode` generates the QR matrix; HQ renders a compact terminal half-block QR for the remote UI URL.
- Logging: request/lifecycle lines are printed to stdout and also sent to `HQ.logger`, which writes to `HOME/.tycho/logs/hq.log`.

No Rack, Puma, WEBrick, or external webserver gem is used.

## Managed-agent store backups and recovery

Every successful write to `HOME/.tycho/logs/managed_agents.json` validates the
record set and creates at most one checksum-verified snapshot per UTC day in
`HOME/.tycho/logs/managed_agents.json.backups/`. Snapshot metadata records the
SHA-256 digest, byte size, record count, native-session count, and creation
time. `TYCHO_AGENT_STORE_BACKUP_RETENTION_DAYS` controls retention and defaults
to 30 days. Rotation runs only after a new snapshot validates and always keeps
the newest valid snapshot. Backup or metadata failure is logged but cannot
replace the active store or an earlier valid snapshot.

Validation is semantic as well as byte-level. Restorable metadata must use the
supported schema version and kind, bind to the current store and exact snapshot
filename, contain valid ISO 8601 timestamps, and report non-negative sizes and
counts. Agent records must contain the stable fields present since the first
managed-agent store format, with valid types and timestamps; newer fields stay
optional for backward compatibility. A matching checksum cannot make malformed
records or metadata restorable. Required identity, selector, workspace, and log
path strings must be non-blank; the initial prompt remains allowed to be empty
for compatible scheduled-agent records.

Tycho also keeps a private recovery ledger beside the store. It restores a
session ID lost by a stale save, rejects an unexpected reappearance of an
archived key, and warns about large record-count changes. Legacy records with
a session ID only in run history migrate that identity back to the top-level
record. A native agent with completed history but no recoverable identity logs
a warning and starts a fresh native session instead of pretending to resume.

To restore without editing JSON manually:

1. Stop the TUI, Remote Sessions server, and schedule daemon so no process can
   write stale in-memory state after the restore.
2. List only snapshots whose content and metadata still validate:

   ```bash
   tycho agent store backups
   ```

3. Restore the selected absolute snapshot path:

   ```bash
   tycho agent store restore HOME/.tycho/logs/managed_agents.json.backups/managed_agents-YYYYMMDDTHHMMSSffffffZ-CHECK.json
   ```

The restore rechecks the checksum and schemas under the normal store lock. A
healthy current store becomes a validated `pre-restore-*.json` snapshot. If
the current bytes are malformed, Tycho preserves them exactly as a non-restorable
`pre-restore-invalid-*.raw` forensic artifact with checksum, size, parse error,
and `content_valid: false` metadata. Tycho replaces the active store and its
recovery ledger in one rollback transaction, so a ledger write failure fails
the restore and returns both files to their pre-restore bytes. If the selected
snapshot or either safety artifact cannot be validated, the current store is
unchanged. Restart Tycho and check `tycho agent list` before starting any
recovered agent.

## Running

Start the server:

```bash
tycho serve
```

Start it as a background daemon after startup details and the QR code
are printed:

```bash
tycho serve daemon
```

Daemon mode binds the server first, prints the same Remote UI URL and QR
code, then returns control to the shell. After detaching, request and
lifecycle lines continue in `HOME/.tycho/logs/remote_server_daemon.log` and
`HOME/.tycho/logs/hq.log`.

When Tailscale is not available, the default bind is:

```text
http://127.0.0.1:7373
```

If the `tailscale` CLI is available and Tailscale is running, `tycho serve`
automatically binds to this machine's Tailscale IPv4 address and prints
the MagicDNS UI URL:

```text
[Remote] 21:20:37 Tailscale detected; using MagicDNS hq-device.tailnet-name.ts.net
[Remote] 21:20:37 Remote server listening on http://100.64.0.10:7373
[Remote] 21:20:37 Remote UI available at http://hq-device.tailnet-name.ts.net:7373/
[Remote] 21:20:37 Scan this QR code to open HQ Remote
```

The QR code is separated from the logs by one blank line. It encodes the
MagicDNS UI URL, uses QR error correction level `:l`, renders with
terminal half-block characters, and uses a 2-module quiet zone to keep
the startup output compact while remaining scanner-friendly.

When Tailscale HTTPS is enabled for the machine, HQ also checks
`tailscale serve status --json`. If that status shows an HTTPS Serve
proxy forwarding to the current `tycho serve` port, HQ binds locally for
the Serve proxy and uses the `https://{magicdns}/` URL for the Remote
UI line and QR code. If HTTPS is available but Serve is not configured
for the current port, HQ keeps the working HTTP MagicDNS URL and prints
a startup hint:

```text
[Remote] 21:20:37 Tailscale HTTPS is enabled for hq-device.tailnet-name.ts.net
[Remote] 21:20:37 Run `tailscale serve --bg 7373` and restart to use an HTTPS QR
```

Port `80` is not required for HTTPS. Keep HQ on its normal local port,
for example `7373`, and let Tailscale Serve terminate HTTPS on the
tailnet-facing port:

```bash
tailscale serve --bg 7373
tycho serve --port 7373
```

That setup exposes the Remote UI as:

```text
https://hq-device.tailnet-name.ts.net/
```

An address such as `https://hq-device.tailnet-name.ts.net:7373/` only
works when Tailscale Serve itself is configured to listen for HTTPS on
port `7373`:

```bash
tailscale serve --bg --https=7373 7373
tycho serve --port 7373
```

Running HQ directly on port `80` is discouraged. On macOS and Linux it
usually requires elevated privileges, and plain `http://...:80` still
does not satisfy browser secure-context requirements for service workers
and push notifications.

Custom bind:

```bash
tycho serve --host 127.0.0.1 --port 7374
```

Passing `--host` disables Tailscale auto-binding, so use it when you
explicitly want localhost or another interface.

The server handles `INT` and `TERM` by closing the listener and unwinding cleanly. Pressing `ctrl-c` should return to the shell without a crash report.

## Restart Lifecycle

The Remote UI can restart the Remote server process through `POST /server/restart`. This restarts the `tycho serve` process; it does not restart a separate TUI process. <!-- local-path-ok -->

Run `tycho serve restart` to request a restart of a controlled Remote server. `tycho restart` remains a deprecated compatibility alias.

The restart flow is intentionally ordered so the browser gets a clean acknowledgement before the process image is replaced:

1. `tycho serve` captures its original command-line arguments before option parsing.
2. `tycho serve` constructs `HQ::RemoteServer` with a restart command using the current executable and the original arguments.
3. An authenticated `POST /server/restart` request marks restart requested, asks the accept loop to shut down, and closes the listening socket. <!-- local-path-ok -->
4. The current HTTP response is written as `202 Accepted` with `{ "restarting": true }`.
5. After the response is flushed and the client socket is closed, the server loop exits.
6. The server closes the listener if needed and calls `exec(*restart_command)`.
7. The browser polls `/setup` until the replacement process is reachable again, then refreshes `/agents`, `/projects`, and `/setup`.

If a `RemoteServer` is constructed without a restart command, `POST /server/restart` returns `409 Conflict`. That keeps test and embedded server instances from accidentally attempting to replace their process. <!-- local-path-ok -->

Homebrew installs can update Tycho with `tycho update` or **Settings → More → Update Tycho**. After a successful upgrade, each path resolves the stable Homebrew executable, restarts the local scheduler through the existing supervisor, and asks the local Remote server to replace itself. The CLI reports safe no-ops when the local Remote server or scheduler daemon is absent. The web action applies only to the UI-serving host: it responds with `202 Accepted`, then the Remote server replaces itself after the response flushes.

For a configured peer, `tycho update --server SERVER_KEY` calls that peer's
`POST /update` API. Settings also shows **Update Tycho** in a peer's overflow
menu only after its current resource snapshot positively reports the
Homebrew-only update capability. The broker has one dedicated peer-update path;
it does not expose general server lifecycle proxying. Source-installed,
offline, or older peers do not show an enabled update action.

The CLI discovers that local server through a host-local control record written by `tycho serve`; the record contains only its loopback or Tailscale bind host and port, never a bearer token. It does not read `TYCHO_REMOTE_URL`, so an update cannot target a connected peer.

## Web UI

The remote server also serves a lightweight mobile web UI:

```text
http://127.0.0.1:7373/
```

The UI is plain server-served HTML/CSS/JavaScript, with no frontend build step or JavaScript package dependencies. It uses the existing JSON endpoints and stores only the UI-serving host's optional bearer token in browser local storage for `Authorization: Bearer ...` API requests. Peer credentials are external or host-managed as described below.

New managed agents use timestamp-based keys such as `web-agent-20260712-120501-123456`. Existing numeric keys remain valid and load unchanged.

Home-screen launches are treated as normal browser sessions, but mobile browsers can be more aggressive about reusing an old app shell. The root UI references `/ui.css` and `/ui.js` with a content digest query string, and `POST /server/restart` is the explicit cache-reset path: the restart response sends cache-reset headers, the browser clears Cache Storage when available, and the UI reloads itself with a restart query string after the replacement server responds to setup requests. <!-- local-path-ok -->

The top-level mobile tabs are `Now`, `Agents`, and `Settings`. Agents is the canonical project-and-agent workspace: it filters agents and project metadata, keeps zero-agent projects reachable for first-agent creation, and links to project detail routes. Project detail can open a read-only workspace browser at `#project/{key}/files`; directory and selected-file query state stays in browser history, and project ownership continues through the multiserver broker. Legacy `#search`, `#projects`, and `#setup` hashes are redirected to the closest surviving tab. Detail routes use hash navigation such as `#agent/{key}`, `#project/{key}`, and `#project/{key}/action/{action}`. The footer nav is fixed on Now and Agents, hides while scrolling down, shows again while scrolling up, and is hidden on detail subpages. Below the desktop sidebar breakpoint (1100 px), Settings instead has a bounded content scroll area between the header and a separate, always-visible footer navigation row. This row includes the bottom safe area and does not cover Settings content. Section jumps, active-section feedback, keyboard scrolling, and polling preservation use that content scroll area.

All six Settings sections use a named level-two heading and a short description. Connection shows the primary Remote UI access state and URL; Connection details retains authentication, API, transport, and naming facts. Token warnings remain outside the disclosure. Automation groups healthy readiness checks in one disclosure with individual harness actions and diagnostics inside. Missing executables, failed authentication checks, uncertain completed authentication checks, safety warnings, invalid schemas, and unavailable lifecycle checks remain outside that healthy group. Authentication that has not been checked is explicitly reported even when executable readiness is healthy.

Quick Agent opens with a read-only current project name, the prompt, and a closed **Options** toggle. Expanded Options contains a separate editable Project selector, optional Name, harness, model, and effort. The selector remains present for project-scoped starts and a one-project catalog. Selection changes update the visible summary and actual create target together while preserving prompt and name. Project choices sort by case-insensitive display name, then key. Settings → Configuration saves the host's global Quick Agent default as `quick_agent.default_project_key` in `hq.yml` through `GET` and `PATCH /settings/quick-agent`. Blank keeps the original first-available-project behavior. Explicit project scope and manual choices take priority. Missing, hidden, and unavailable saved projects fall back to a valid visible workspace; if none remains, creation is rejected. Online peer projects remain available for explicit selection. The Quick Agent backdrop dims the page with a translucent black fill and uses no blur; modal contents retain full opacity. <!-- local-path-ok -->

Settings → Configuration explains that response style is shared writing guidance for tone, clarity, and prose rather than task instructions. A missing policy stays collapsed behind **Add response style**. Once saved, the compact summary shows an excerpt, **Edit response style**, and a trash action that removes the global policy after confirmation. Opening the editor prefills existing content, while saving or canceling returns to the compact summary. Conversation Settings records whether the displayed agent run used the **Global**, **Custom**, or **Disabled** response-style source and combines model and reasoning effort into one row. It reads and writes `HOME/.tycho/config/response_style.md` by default, or `TYCHO_RESPONSE_STYLE_PATH` when configured. Saves use Tycho's atomic file store and retain the previous file as `response_style.md.bak`; focused edits survive polling refreshes.

Settings → Skills reports the bundled Tycho skill as missing, installed, outdated, blocked, or errored for each built-in harness and configured custom profile. A profile uses its declared Codex, Claude Code, OpenCode, or Pi skill root. Install and update are separate confirmed actions, target that adapter's official personal skill directory, and report the exact skills changed. See [TYCHO_SKILLS.md](./TYCHO_SKILLS.md) for source, ownership, checksum, path, and verification details.

The Conversation composer has a full-screen editor for longer prompts. It opens as an accessible modal with a constrained writing canvas, focus containment, visual-viewport sizing for mobile keyboards, and only an X close control—no editor header or explanatory copy. Inline and full-screen Conversation and inquiry forms are stable islands during polling: surrounding conversation state refreshes without detaching, blurring, or reconstructing the live form control. Draft text, focus, selection, attachments, and editor mode therefore survive same-route polling refreshes. Drafts save locally while typing and survive reloads; route navigation, sending, the X control, or one Escape press exits full screen without discarding the draft.

Structured inquiry forms use the same full-screen interaction and always end with an optional **Leave feedback** textarea. The submitted JSON answer preserves every declared inquiry field and appends `user_feedback` as a reserved final field, using `null` when left blank. Historical inquiry responses without that key receive the same null row at render time, so the conversation consistently reflects the form.

Scheduled agent conversations show a calendar-check control beside the header context menu. Its menu exposes **Run now**, **Pause** or **Resume** according to current schedule state, and **Edit schedule** without requiring a trip back to Now. Run actions use the Lucide sport-shoe icon consistently in the header and schedule list. Associated-agent icons normally follow the agent result color, while stopped schedules override them to red and paused schedules to warning yellow.

An idle, unscheduled conversation can become a temporary loop from **More → Loop session**. The prefilled form defaults to the configured interval and end-of-day cutoff, keeps its run prompt empty until the user chooses or writes one, and lets a configured prompt template fill the editable preview. Saving adopts the existing conversation as a normal schedule, adds the standard schedule system prompt, runs it immediately, and starts the scheduler daemon when needed. The loop then appears in Now with the other schedules and stops after its cutoff.

Attachment detail views group utility actions under an ellipsis menu. File attachments expose separate **Copy content** (when supported), **Copy absolute path**, **Download file**, and **Refresh cache** actions alongside delete; link attachments expose **Copy link**. Refresh cache always re-reads file content and image previews from the source path. The page header places a view menu beside the page context menu; it selects exactly one layout—**Balanced**, **Widen detail**, or **Full view**—and its trigger icon reflects the active layout.

New-agent forms start with a free-text Custom prompt. Existing-agent edit and clone forms retain their saved prompt-template selection for compatibility. **Response style** remains independent: **Global** uses the active Settings policy, **Prompt template** uses a configured template override, and **Disabled** omits response-style guidance.

## Multiserver Broker

One Remote UI combines agents and projects from the local `tycho serve` instance and configured peer Remote servers. The browser still talks only to the server that served the UI; that local server returns the cached combined catalog and brokers each resource request to its owner. This avoids browser CORS and lets the local broker apply either server-side configured peer credentials or browser-local peer credentials.

Configure peers in `HOME/.tycho/config/hq.yml`:

```yaml
remote_servers:
  - key: office-mac
    name: Office Mac
    icon: computer
    url: http://office-mac.tailnet-name.ts.net:7373
    token_env: TYCHO_OFFICE_MAC_REMOTE_TOKEN
  - key: laptop
    name: Laptop
    icon: server
    url: http://laptop.tailnet-name.ts.net:7373
    token_env: TYCHO_LAPTOP_REMOTE_TOKEN
```

Configure the Loop session defaults and reusable prompts in Settings → Automation, or directly in `HOME/.tycho/config/hq.yml`:

```yaml
session_loops:
  interval_minutes: 10
  end_time: "23:59"
  prompt_templates:
    - key: pull-request-review
      name: Wait for PR review
      prompt: Check the pull request for approvals, reviews, and comments. Address actionable feedback, run the relevant checks, and update the pull request. If nobody has acted, return no_action_needed.
```

`key` must be stable and URL-safe. It is also the local credential identity. `url` must be an `http` or `https` base URL without embedded credentials. `icon` accepts `server` or `computer` and defaults to `server`. Use `token_env` for an explicit external credential override or enroll a Tycho-managed credential with `tycho server login`. The synthetic `local` server is always present and cannot be redefined in config.

The Settings screen manages the configured server list; the default local server is always present. Each peer row can edit its display name, choose the Lucide **Server** or **Computer** icon, and explicitly **Forget cached data** without changing the remote server itself. The Agents screen combines agents and projects from all servers and offers an **All servers** filter. Local ownership uses a home icon without a visible label; peers show their configured icon and name. Resource health remains explicit as **Online**, **Offline**, **Stale**, or **Token required**. There is no global active-server switch.

For ad hoc peers, open Settings, use the **Add server** toggle in the **Servers** header, and enter a display name plus a loopback or Tailscale MagicDNS URL such as `tycho-peer` and `http://127.0.0.1:7374/` or `http://vps-cd946cb7.tail952bf7.ts.net:7373`. If the peer requires a bearer token, enter it in **Remote token**. The UI verifies the peer through the agent API, writes the peer metadata to `remote_servers` in `HOME/.tycho/config/hq.yml`, reloads the registry, and refreshes that peer's resource catalog. Removing a non-local server from the list also removes it from `hq.yml`. Ad hoc UI-added peers are intentionally limited to loopback and Tailscale MagicDNS hosts; edit `remote_servers` directly for broader LAN, public, or credentialed peers.

UI-entered remote tokens are not written to `hq.yml`. Saving one verifies it against the selected peer, atomically writes it to the UI-serving Tycho host's private credential file, and removes the browser-local copy only after persistence succeeds. Existing browser tokens under `hq.remote.serverTokens` remain usable for promotion and are sent only to their owning peer as `X-Tycho-Remote-Server-Token`; a failed promotion leaves that browser copy intact. The UI's own bearer token remains separate under `hq.remote.token` and authenticates the browser to the server that served the UI.

## Remote CLI Control

Project inspection and managed-agent lifecycle commands can target one
configured peer directly. The CLI connects to that peer's `url`; it does not
depend on a running local broker or any browser state.

```bash
tycho project list --server office-mac [--json]
tycho project show <project-key> --server office-mac [--json]
tycho agent list [<project-key>] [--archived|--include-archived] --server office-mac [--json]
tycho agent status <agent-key> --server office-mac [--json]
tycho agent create <project-key> <prompt> --server office-mac [--run] [--json]
tycho agent run <agent-key> --server office-mac [--json]
tycho agent send <agent-key> <message> [--delay SECONDS] --server office-mac [--json]
tycho agent pr-diff add <agent-key> <github-pr-url> --server office-mac [--json]
tycho agent pr-diff remove <agent-key> <github-pr-url-or-id> --server office-mac [--json]
tycho queue <agent-key> --server office-mac [--json]
tycho agent stop <agent-key> --server office-mac [--json]
tycho agent archive <agent-key> --server office-mac [--json]
```

The selected key must exist under `remote_servers`. Requests use the credential
selected for that exact entry:

1. If `token_env` is configured, its environment value wins. A missing value is
   an error; Tycho does not fall through to its store.
2. Otherwise, Tycho uses the server key's entry from
   `HOME/.tycho/config/remote_credentials.json`.
3. Otherwise, an inline `token` is accepted temporarily with a migration
   warning. Move it into the credential store with `tycho server migrate`.

The credential file is local to each Tycho installation, written atomically,
and mode `0600`. It stores one bearer token per server key plus verification
metadata. Status output includes the source, state, bound origin, and timestamps
but no token or fingerprint. A verified origin is the lowercased scheme and
host plus effective port; URL paths do not affect the binding.

```bash
tycho server login office-mac
tycho server login office-mac --no-verify
tycho server status [office-mac] [--json]
tycho server verify office-mac
tycho server logout office-mac
tycho server migrate office-mac
tycho server migrate --all
```

`login` reads the token from a hidden prompt and normally verifies it before
saving. `--no-verify` supports offline enrollment and records the credential as
unverified until its first successful authenticated request. `verify` can
recover an unverified or rejected credential. `logout` deletes only the
Tycho-stored token and reports an external source without changing it. Migration
moves inline values out of `hq.yml` and stores them as unverified. Without
`--server`, project and agent commands retain their local behavior.

Remote failures use explicit messages for unknown keys, connection failures,
timeouts, authentication rejection, unsupported endpoints, and non-success API
responses, missing external variables, origin mismatches, and credentials that
remain rejected until explicit verification. The CLI exits nonzero for each failure. Agent `run`, `send`, and
`stop` also enforce the same running/idle preconditions as their local forms.

The current grouping, silent-notification, and PWA badge behavior is summarized in [WEB_PUSH_BEHAVIOR.md](./WEB_PUSH_BEHAVIOR.md). Push can use a Tailscale MagicDNS domain when it is served over HTTPS, preferably with Tailscale Serve or Tailscale Funnel. Plain HTTP MagicDNS URLs show a soft warning, but the UI still lets the user try enabling notifications when the browser exposes the required push APIs.

The Remote server polls managed-agent state while it is running and sends one push notification when an agent requires response or finishes. Structured `no_action_needed` outcomes stay quiet and do not mark the agent unread. Agent notifications share the `hq:agents` browser notification tag so repeated agent updates replace the previous Tycho agent notification instead of piling up; input-required notifications renotify audibly, while routine finish notifications are marked silent. Agent payloads also carry the current unread-agent count so browsers with the Badging API can show the count on the installed PWA app icon. Notification clicks open a durable `/#notification/{id}` route that can resolve an active or archived agent and show retained fallback detail if the original target is absent.

Use `.env.sample` as the template for local runtime environment values such as `TYCHO_WEB_PUSH_VAPID_SUBJECT`. Real `.env` files are gitignored. `tycho serve` loads both the install/repo `.env` and `HOME/.tycho/.env` automatically on startup, with `HOME/.tycho/.env` taking precedence over the install/repo file. Values already set in the process environment take precedence over both files; public runtime overrides use the `TYCHO_*` prefix.

Auto-refresh reads the in-memory `/servers/resources` catalog first, so slow or offline peers do not block list rendering. The broker atomically persists each peer's last successful compact snapshot in `HOME/.tycho/logs/remote_resources.json` with private file permissions. On startup it restores configured peers as stale before attempting network refreshes, so an offline peer's agents and projects survive a broker restart. Persisted snapshots have no age-based expiry while the peer remains configured. <!-- local-path-ok -->

A bounded background worker pool refreshes local and peer snapshots with short timeouts. Failed, unauthorized, incompatible, and incomplete responses retain the last successful snapshot and use exponential retry backoff. A valid response must contain both complete `agents` and `projects` arrays; it replaces the prior snapshot atomically, so resources missing from that successful response are treated as deleted or archived. Removing a peer or choosing **Forget cached data** removes its persisted snapshot.

- Periodic catalog and agent activity requests run only while the browser window is visible and focused (`!document.hidden && document.hasFocus()`). Blur or hide clears both timers immediately. In-flight requests can finish, but cannot restart timers while inactive. Returning to an active window starts one timer per loop; repeated focus and visibility events do not add timers. The first successful active refresh loads and renders the selected route before workspace preservation starts. Failed or inactive initial loads retry through the same gate. Cached transient project-diff, PR-list, and attachment preview errors keep initialization pending and retry on normal active polls with error backoff. Cached permanent errors wait for an explicit refresh.
- `/setup` and `/schedules` refresh separately as local server state.
- The selected agent's `/conversation` is fetched only when that agent's `revision` changes.
- While the window is active, catalog polling uses server-advertised refresh intervals from `/setup`: active views every 5 seconds and idle views every 10 seconds. The 30-second interval remains available for error backoff; hidden or unfocused windows do not poll.
- Agent conversations, running agents, and pending server refreshes are active. The scheduler uses one interval at a time and backs off to 10 or 30 seconds after network errors.
- Start, stop, send, and manual refresh actions still trigger an immediate refresh, including while inactive. Draft saves, explicit notification actions, backend managed agents, and schedules continue to work.

## Screenshot Safety

MagicDNS names and Tailscale IPs are private to the tailnet unless the
device is shared, exposed with Funnel, or otherwise made reachable, so
showing the URL does not by itself publish the service to the internet.
Still, public screenshots should redact the MagicDNS URL, Tailscale IP,
and QR code because they reveal tailnet metadata such as the device name,
tailnet name, port, and UI path. The QR code is just the URL encoded
visually.

For public docs or blog posts, use examples like:

```text
http://hq.tailnet-name.ts.net:7373/
http://100.x.y.z:7373/
```

## Authentication

Authentication is optional for localhost. If `TYCHO_REMOTE_TOKEN` is unset or blank, requests are accepted without auth.

When `tycho serve` binds to a non-loopback host without a token, startup logs print a warning. The Settings screen also marks public Remote UI URLs as `token recommended`.

Set `TYCHO_REMOTE_TOKEN` before using a Tailscale MagicDNS URL or another non-local interface:

When `TYCHO_REMOTE_TOKEN` is set, clients must send a bearer token:

```bash
TYCHO_REMOTE_TOKEN="$(ruby -rsecurerandom -e 'puts SecureRandom.hex(24)')" tycho serve
```

```bash
curl http://127.0.0.1:7373/agents \
  -H "Authorization: Bearer $TYCHO_REMOTE_TOKEN"
```

Unauthorized requests return `401`:

```json
{
  "error": "Unauthorized"
}
```

## Console Logs

While running, the server prints request logs to stdout:

```text
[Remote] 00:14:22 Remote server listening on http://127.0.0.1:7373
[Remote] 00:14:26 GET /agents 200 4.2ms
[Remote] 00:14:31 POST /agents/web-charlie-agent-8/messages 200 18.7ms <!-- local-path-ok -->
```

The same lines are written to `HOME/.tycho/logs/hq.log` through `HQ.logger`.

### Server-Timing and slow requests

Every response carries a [`Server-Timing`](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Server-Timing) header. Stages are exclusive, so a stage that runs inside another stage is not counted twice:

```text
Server-Timing: agent_load;dur=3.1, block_build;dur=42.7, json_encode;dur=9.4, total;dur=58.2
```

- `agent_load`: reading the agent store (`load_all_agents`).
- `block_build`: building or fetching Conversation blocks (cache lookup, build and projection).
- `json_encode`: serializing the response body.
- `total`: time since the server read the request, up to the moment the header is written. A stage appears only when the route used it.

A request that takes 500 ms or more (`RemoteServer::SLOW_REQUEST_THRESHOLD_MS`) is logged at `WARN` level with the stage split, in the console output, the Remote daemon log, and `hq.log`:

```text
[Remote] 00:14:40 slow GET /agents/web-charlie-agent-8/conversation 200 812.4ms [agent_load=601.2ms block_build=190.7ms json_encode=14.0ms] <!-- local-path-ok -->
```

Time not listed in a stage (routing, socket writes) is the difference between the total and the sum of the stages. Timing state is kept per request thread, so parallel requests never share it.

## Response Shapes

Agent responses use this shape:

```json
{
  "key": "web-charlie-agent-8",
  "name": "Web Charlie",
  "project_key": "web",
  "template_key": "implementer",
  "workspace": "HOME/Code/web",
  "prompt": "Work on the next task.",
  "sandbox_mode": "danger-full-access",
  "agent": "codex",
  "status": "idle",
  "running": false,
  "unread": false,
  "run_count": 2,
  "started_at": "2026-05-08T00:14:31+07:00",
  "finished_at": "2026-05-08T00:17:03+07:00",
  "pid": null,
  "last_exit_code": 0,
  "last_result": "success",
  "summary": "Completed successfully",
  "session_id": "019db38a-99ca-7109-9f26-be991d1a4708",
  "log_path": "HOME/Code/hq/HOME/.tycho/logs/agents/web-charlie-agent-8.raw.log",
  "memory_path": "HOME/Code/hq/HOME/.tycho/logs/agents/web-charlie-agent-8.memory.jsonl",
  "revision": "1778247891.123456"
}
```

Conversation entries are projected from `AgentChatLog#chat_blocks` when available. If no blocks are available, the server falls back to `ManagedAgent#conversation_messages`.

```json
[
  {
    "kind": "message",
    "role": "user",
    "content": "Read the code first."
  },
  {
    "kind": "tool_call",
    "content": "Bash: bundle exec ruby test/rendering_test.rb",
    "tool_name": "Bash"
  }
]
```

## Endpoints

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/agents` | List active managed agents. |
| `GET` | `/activity` | Read the local server's compact in-memory agent activity snapshot. |
| `GET` | `/agents/archived` | List visible archived agents as read-only summaries. Supports `page`, `per_page` (maximum 100), `project_key`, and `q`. | <!-- local-path-ok -->
| `POST` | `/agents` | Create a managed agent. |
| `GET` | `/agents/{key}` | Read one managed agent. | <!-- local-path-ok -->
| `PATCH` / `PUT` | `/agents/{key}` | Edit one idle managed agent. | <!-- local-path-ok -->
| `DELETE` | `/agents/{key}` | Archive one idle managed agent. | <!-- local-path-ok -->
| `POST` | `/agents/archive/preview` | Read the active descendant scope and work states for selected `keys`, without archiving. | <!-- local-path-ok -->
| `POST` | `/agents/archive` | Archive selected `keys`, with optional work-state and descendant-scope confirmation guards. | <!-- local-path-ok -->
| `GET` | `/agents/{key}/conversation` | Read the rendered conversation blocks for one agent. | <!-- local-path-ok -->
| `GET` | `/agents/{key}/pull-requests` | List GitHub pull requests from that agent's persistent local catalog, including cached origin title and status, without waiting on GitHub. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/pull-requests` | Attach an exact GitHub PR URL to the agent; requires the current `catalog_revision`. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/pull-requests/metadata/refresh` | Explicitly refresh GitHub metadata for the agent's cataloged pull requests without fetching patches. | <!-- local-path-ok -->
| `GET` | `/agents/{key}/pull-requests/{id}/diff` | Read one saved pull request diff snapshot. | <!-- local-path-ok -->
| `DELETE` | `/agents/{key}/pull-requests/{id}` | Detach a PR from the agent without deleting its source attachment or shared snapshot; requires the current `catalog_revision`. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/pull-requests/{id}/refresh` | Fetch current PR metadata and patch content, then save a fresh diff snapshot. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/pull-requests/refresh` | Refresh every detected pull request diff for one agent. | <!-- local-path-ok -->
| `PUT` | `/agents/{key}/reading` | Mark one agent as read after the user opens its conversation. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/messages` | Append a user prompt to one agent. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/prompt` | Alias for appending a user prompt. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/start` | Start one agent run. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/stop` | Send `TERM` to one running agent. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/clone` | Clone one managed agent, optionally archiving the source. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/context-pressure/acknowledge` | Persist **Keep Going** for the current context-pressure signal. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/archive` | Archive one idle managed agent. | <!-- local-path-ok -->
| `POST` | `/agents/{key}/loop-schedule` | Adopt one idle agent as a temporary recurring schedule and run it immediately. | <!-- local-path-ok -->
| `GET` | `/metrics` | Query normalized run and native-session metrics with inclusive `from`, exclusive `to`, timezone, and attribution filters. |
| `POST` | `/metrics/backfill` | Idempotently backfill metrics from durable manifests and optional legacy raw telemetry. | <!-- local-path-ok -->
| `GET` | `/settings/session-loops` | Read Loop session interval, cutoff, and prompt-template defaults. | <!-- local-path-ok -->
| `PATCH` | `/settings/session-loops` | Save Loop session defaults in `hq.yml`. | <!-- local-path-ok -->
| `GET` | `/push/config` | Read browser push readiness and VAPID public key. | <!-- local-path-ok -->
| `POST` | `/push/status` | Check whether one browser endpoint is currently enabled. | <!-- local-path-ok -->
| `POST` | `/push/subscriptions` | Save or refresh one browser push subscription. | <!-- local-path-ok -->
| `DELETE` | `/push/subscriptions` | Disable one browser push subscription. | <!-- local-path-ok -->
| `POST` | `/push/test` | Send a generic test to the supplied enabled browser subscription; no broadcast fallback. | <!-- local-path-ok -->
| `POST` | `/push/agent-preview` | Resolve a retained local agent identity and preview a supported production notification outcome. | <!-- local-path-ok -->
| `POST` | `/push/agent-test` | Record and send that outcome through the production pipeline to the supplied enabled browser subscription. | <!-- local-path-ok -->
| `GET` | `/notifications` | List retained push notification records with current target state. |
| `GET` | `/notifications/{id}` | Read one retained notification and its active, archived, or missing target state. | <!-- local-path-ok -->
| `POST` | `/notifications/{id}/read` | Persist the read time for one retained notification. | <!-- local-path-ok -->
| `POST` | `/server/restart` | Restart the `tycho serve` Remote server process when restart is available. | <!-- local-path-ok -->
| `POST` | `/update` | Update the UI-serving Homebrew Tycho installation; unavailable for source installs and peers. |
| `GET` | `/servers` | List the local server and configured broker targets. |
| `GET` | `/servers/activity` | Read compact local and cached peer activity for unread counts and agent switching. | <!-- local-path-ok -->
| `GET` | `/servers/resources` | Read the cached combined agent/project catalog and per-server health. | <!-- local-path-ok -->
| `DELETE` | `/servers/:server_key/resources` | Forget one peer's persisted agents and projects without changing the peer configuration or remote data. | <!-- local-path-ok -->
| `POST` | `/servers/resources/refresh` | Queue bounded background refreshes for all configured servers. | <!-- local-path-ok -->
| `POST` | `/servers/{key}/resources/refresh` | Queue one background catalog refresh. | <!-- local-path-ok -->
| `POST` | `/servers/{key}/update` | Invoke the configured peer's Homebrew-only update API after its explicit UI confirmation. | <!-- local-path-ok -->
| `POST` | `/servers` | Add or update one loopback or Tailscale MagicDNS Remote server in `remote_servers` inside `hq.yml`. |
| `PATCH` | `/servers/{key}` | Update one peer server's display name and `server` or `computer` icon. | <!-- local-path-ok -->
| `DELETE` | `/servers/{key}` | Remove one non-local Remote server from `remote_servers` inside `hq.yml`. | <!-- local-path-ok -->
| `POST` | `/servers/{key}/credentials` | Verify a peer bearer token, save it in the UI-serving host's private credential store, and return metadata without the token. | <!-- local-path-ok -->
| `GET` / `POST` / `PUT` / `PATCH` / `DELETE` | `/servers/{key}/agents/{path}` | Forward an agent-owned request to one peer. | <!-- local-path-ok -->
| `GET` / `POST` / `PUT` / `PATCH` / `DELETE` | `/servers/{key}/projects/{path}` | Forward a project-owned request to one peer. | <!-- local-path-ok -->
| `GET` / `POST` / `PUT` / `PATCH` / `DELETE` | `/servers/{key}/attachments/{path}` | Forward an attachment-owned request to one peer. | <!-- local-path-ok -->
| `GET` | `/projects` | List active projects with metadata and agent counts. |
| `GET` | `/projects/{key}` | Read one project detail payload. | <!-- local-path-ok -->
| `GET` | `/projects/{key}/skills/{agent}` | Discover skills for a project workspace and agent harness. | <!-- local-path-ok -->
| `GET` | `/skills` | Read Tycho-owned skill installation status for supported harnesses. |
| `POST` | `/skills/{harness}/install` | Install missing Tycho skills after explicit confirmation. | <!-- local-path-ok -->
| `POST` | `/skills/{harness}/update` | Update outdated, provably Tycho-owned skills after explicit confirmation. | <!-- local-path-ok -->
| `GET` | `/attachments/{id}` | Read normalized attachment metadata and inline preview content when available. | <!-- local-path-ok -->
| `GET` | `/attachments/{id}/blob` | Stream the attachment file bytes for image and binary previews. | <!-- local-path-ok -->
| `GET` | `/setup` | Read full Remote UI readiness, including harness, tool, and skill diagnostics. |
| `GET` | `/setup/summary` | Read lightweight shell, auth, count, config, onboarding, log, push, and refresh metadata without cold harness discovery. | <!-- local-path-ok -->
| `POST` | `/setup/welcome` | Create the first-run welcome sandbox project under `HOME/tycho-projects/welcome`. | <!-- local-path-ok -->
| `GET` | `/search` | Return agent and project payloads for compatibility with older client-side search flows. |
| `GET` | `/`, `/ui`, `/ui.css`, `/ui.js` | Serve the Remote UI. `/ui` remains a compatibility alias. | <!-- local-path-ok -->
| `GET` | `/favicon.svg`, `/favicon.ico` | Serve the Remote UI favicon. | <!-- local-path-ok -->

For peer resource routes, the browser may send `X-Tycho-Remote-Server-Token` when that peer's token lives in browser local storage. The broker converts it to the peer request's `Authorization: Bearer ...` header and does not persist it. The compatibility `/servers/{key}/proxy/{path}` route accepts only the same agent, project, and attachment roots; server-level paths are rejected. <!-- local-path-ok -->

## Endpoint Details

### `GET /activity` and `GET /servers/activity` <!-- local-path-ok -->

`GET /activity` returns the local server's compact in-memory agent activity
snapshot. `GET /servers/activity` combines that live local snapshot with the <!-- local-path-ok -->
cached peer catalog. Remote UI polls these endpoints independently from full
page refreshes so unread counts, lifecycle state, and agent switching remain
current while focused forms or detail views pause conversation polling.

Both endpoints require the same bearer authentication as the rest of the JSON
API and omit prompts, conversations, attachments, and other full agent detail.
The local snapshot includes a monotonic revision; the combined response uses a
content-derived revision so clients can skip unchanged updates.

### `POST /server/restart` <!-- local-path-ok -->

Requests a Remote server self-restart. The endpoint is authenticated like other JSON API endpoints. When restart is available, the response is sent before the server exits:

```json
{
  "restarting": true,
  "command": "path/to/ruby"
}
```

When restart is unavailable, the endpoint returns `409`.

### `GET /agents`

Returns active agents:

```json
{
  "agents": [
    {
      "key": "web-charlie-agent-8",
      "name": "Web Charlie",
      "status": "idle",
      "running": false
    }
  ]
}
```

### `POST /agents`

Creates a new agent from a project template and persists it to `HOME/.tycho/logs/managed_agents.json`.

`POST /agents`, `POST /agents/{key}/messages`, and `POST /agents/{key}/start` accept an optional `parent_agent_key`. Tycho trusts that key as a declaration that the operation came from the parent; omitting it makes a message a direct user takeover. The parent must be active on this server. An optional `parent_server_id` must match this server's stable instance ID; cross-server delegation is rejected. Repeating the same association is idempotent, while self-parenting, cycles, unknown parents, and conflicting re-parenting return a conflict. <!-- local-path-ok -->

Agent list/detail payloads expose `delegation.parent` and `delegation.children`. Terminal child runs durably enqueue a concise callback and safely resume a stopped parent as documented in [AGENT_DELEGATION.md](./AGENT_DELEGATION.md). `GET /agents/{key}` and `GET /agents/{key}/conversation` remain available read-only after archival so stored relationship links continue to resolve. <!-- local-path-ok -->

Request:

```json
{
  "project_key": "web",
  "template_key": "implementer",
  "name": "Web Charlie",
  "prompt": "Work on the checkout bug.",
  "workspace": "HOME/Code/web",
  "sandbox_mode": "danger-full-access",
  "agent": "codex",
  "model": "gpt-5.1-codex-max",
  "reasoning_effort": "high",
  "start": false
}
```

Required fields:

- `project_key`

Optional fields:

- `template_key`: defaults to the project's first template.
- `name`: defaults to the template-created name unless overridden.
- `prompt`: defaults to the selected template prompt unless overridden.
- `workspace`: defaults to the project path on create.
- `sandbox_mode`: defaults to the selected template sandbox mode.
- `agent`: one of `codex`, `claude`, `opencode`, `pi`, or a configured `custom_harnesses` key. A custom key follows its declared built-in adapter.
- `model`: optional free-form per-agent model. Omit to inherit the template/project default; send an empty string when editing to clear the agent-level value.
- `reasoning_effort`: optional free-form per-agent effort. Omit to inherit the template/project default; send an empty string when editing to clear the agent-level value.
- `start`: when truthy, starts the agent immediately after creation.

Response:

```json
{
  "agent": {
    "key": "web-agent-9",
    "name": "Web Charlie",
    "status": "idle",
    "running": false
  }
}
```

### `GET /agents/{key}` <!-- local-path-ok -->

Returns the agent payload:

```bash
curl http://127.0.0.1:7373/agents/web-charlie-agent-8
```

Agent list, detail, and compact activity payloads include `context_pressure`:

```json
{
  "context_pressure": {
    "state": "warning",
    "level": "warning",
    "basis": "measured",
    "summary": "Context pressure is high",
    "detail": "The harness reported 90% active-context usage.",
    "warning": true,
    "acknowledged": false,
    "signal_id": "sha256-signal-id",
    "used_tokens": 90000,
    "limit_tokens": 100000,
    "utilization": 0.9,
    "source": "harness_context_window",
    "stale": false,
    "actions": {
      "keep_going": true,
      "clone_fresh": true,
      "clone_with_handoff": true,
      "archive": true
    }
  }
}
```

`basis` is `measured`, `reported`, or `unknown`. `state` can also be
`critical`, `normal`, `stale`, or `unknown`. Tycho shows a warning only for a
current active-window measurement at or above the threshold, a reported
compaction, or an explicit context overflow. It does not convert cumulative
usage totals into a context percentage. A later valid measurement replaces an
earlier one, and a later run without active-context telemetry makes an older
measurement stale.

For reliable measured usage with a reliable active-context limit, the
user-facing `detail` uses a percentage rounded to at most one decimal. The
exact `used_tokens`, `limit_tokens`, and `utilization` fields remain available
for machine use.
Reported compaction, overflow, stale telemetry, and unknown or unsupported
harness states do not get a calculated percentage when a reliable limit is
not available.

The Remote UI gives the operator four named choices for a warning:

- **Start New** makes a fresh clone, then archives the source after the clone
  is saved. It maps to the clone endpoint with `archive_source: true` and no
  context handoff.
- **Keep Going** acknowledges only the current signal.
- **Start with Handoff** makes and starts a fresh clone with a concise durable
  handoff, then archives the source after the replacement starts.
- **Archive** opens the normal confirmation flow. It stays disabled until the
  archive-safety checks permit the operation.

Start New and Keep Going are the primary actions. Start with Handoff and
Archive are in the warning's additional-actions menu.

### `POST /agents/{key}/context-pressure/acknowledge` <!-- local-path-ok -->

Persists **Keep Going** for one exact context-pressure signal:

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/context-pressure/acknowledge \
  -H 'Content-Type: application/json' \
  -d '{"signal_id":"sha256-signal-id"}'
```

The response contains the updated `agent` payload. The current warning is then
false and `acknowledged` is true. A new signal has a new ID and can warn again.
An empty, unknown, or changed signal returns `409 Conflict`; the client must
refresh the agent before it tries again.

### `PATCH /agents/{key}` <!-- local-path-ok -->

Updates an idle agent. Running agents return `409`.

Request:

```json
{
  "name": "Web Charlie Follow-up",
  "prompt": "Continue from the checkout bug.",
  "agent": "codex"
}
```

Response:

```json
{
  "agent": {
    "key": "web-charlie-agent-8",
    "name": "Web Charlie Follow-up",
    "prompt": "Continue from the checkout bug."
  }
}
```

### `GET /agents/{key}/conversation` <!-- local-path-ok -->

Returns conversation blocks for the agent:

```bash
curl http://127.0.0.1:7373/agents/web-charlie-agent-8/conversation
```

Response:

```json
{
  "conversation": [
    {
      "kind": "message",
      "role": "user",
      "content": "Read the code first."
    }
  ]
}
```

### `GET /attachments/{id}` <!-- local-path-ok -->

Returns one normalized attachment payload. File attachments include `agent_key`, `format`, and `blob_path`; text and Markdown files inline `content` up to the preview limit.

In the Remote UI, local Markdown images in Summary and attachment detail use authenticated image reads. Summary references resolve from the agent workspace. Attachment references resolve from the Markdown file directory. Relative paths, absolute local paths, and local file URIs can select a registered image attachment or a contained workspace image. An image outside the workspace must be registered as an image attachment. Filesystem metadata preserves literal `#`, `?`, and `%` characters. Each Markdown URL reference is decoded once in the browser. The resolved path is then encoded for query transport and decoded once by the HTTP handler. The workspace reader uses that filesystem path literally and does not decode it again. For example, `image%2523.svg` in Markdown selects the literal filename `image%23.svg`, distinct from `image#.svg`. Workspace reads check both the requested alias and the canonical target against the private-path policy. Safe internal symlinks remain readable; private targets and symlinks that leave the workspace are rejected. Remote URLs, inline data images, and unsupported references show an unavailable label. Image reads use the owning server route and credentials. A failed image read can be retried with Refresh. Blob URLs are released when their images leave the view.

```bash
curl http://127.0.0.1:7373/attachments/att_abc123
```

Response:

```jsonc
{
  "attachment": {
    "id": "att_abc123",
    "agent_key": "web-charlie-agent-8",
    "type": "file",
    "format": "markdown",
    "title": "Notes",
    "path": "HOME/project/docs/notes.md",
    "blob_path": "/attachments/att_abc123/blob", // <!-- local-path-ok -->
    "content": "# Notes\n\n- Check follow-up work"
  }
}
```

### `GET /attachments/{id}/blob` <!-- local-path-ok -->

Streams the file bytes for a file attachment. The response uses the detected or declared content type and sets `X-Content-Type-Options: nosniff`.

```bash
curl http://127.0.0.1:7373/attachments/att_abc123/blob --output attachment.bin
```

### `PUT /agents/{key}/reading` <!-- local-path-ok -->

Marks an agent as read after the user has visibly visited its rendered conversation. This is the explicit Remote UI mutation for clearing `unread` in `HOME/.tycho/logs/managed_agents.json`; `GET /agents/{key}/conversation` remains read-only, and polling data is not treated as reading. <!-- local-path-ok -->

```sh
curl -X PUT http://127.0.0.1:7373/agents/web-charlie-agent-8/reading
```

### Small message receipts

Agent detail and list responses advertise `prompt_receipt_version: 1`. The
browser requires this capability before sending to a peer; it does not fall
back to an older host's full-response retry behavior.

Opt in on `POST /agents/{key}/messages` with `response_mode: "receipt"`, a valid <!-- local-path-ok -->
`client_request_id`, and `expected_server_id` from the agent's delegation
metadata. The server rejects a mismatched instance before accepting a message.
Other callers retain the existing full response. No authentication credential is
included in the receipt.

A successful receipt returns `accepted: true`, `queued`, `resumed_schedules`
(key/name only), and `receipt` with:

- `version: 1`, `accepted: true`, the same `client_request_id`, raw `agent_key`,
  and stable `server_id`;
- `outcome`: `queued`, `accepted` for a new immediate acceptance, or `replayed`
  when a previously accepted message is no longer in the pending queue;
- `replayed`, `accepted_at`, original `source` and `authority`, current
  `revision` and `running`, and nullable `queue_entry`;
- for queued work, canonical `queue_entry.id`, `client_request_id`,
  `accepted_at`, `state: "queued"`, `source`, nullable `authority`, and nullable
  `not_before`. A replay still in the pending queue uses outcome `queued` and
  `replayed: true`.

HTTP 202 identifies queued acceptance; immediate and processed replays use 200.
Neither status alone is a validated receipt. The browser checks the explicit
shape and intent/agent/server binding before it confirms the message. Queued
work can still wait for its eligibility time or the target agent. Distinct agents can run in the same workspace.

The store persists a private `prompt_receipts` map in the agent record, in the
same transaction as acceptance. Each record has a request fingerprint and
acceptance stamp, not prompt or attachment content. Queue removal, queue reads,
and later ownership changes do not erase acceptance. Exact retry does not
reclaim ownership, append history, import attachments again, or start another
run. A different payload with the same ID conflicts. Accepted retries are found
before old PR snapshots or retired inquiry inputs are revalidated. Required
schedule resume and activity publication still finish before a receipt returns;
a later failure remains uncertain and can be retried with the same ID. The accepted
record binds schedule resume to the original awaiting-input stop IDs. Schedule
state commits the effect result with the resume, then the receipt records completion.
A retry recovers an interrupted original effect or its saved result. It cannot resume
a newer stop. Existing receipts without a bound stop never resume a later stop.

New PR context is validated under the acceptance lock after replay lookup. A removed
reference or replaced snapshot is a definite local input failure. An input validation
failure inside acceptance rolls back first, then records a rejection for that ID while the store lock is held. The API returns 409 with an
error and bound `rejection` containing version, request ID, agent key and server
ID. Only that verified rejection permits the browser to release the failed
intent for correction. Generic HTTP errors, invalid JSON, missing receipt data,
or lost replies retain the original ID and payload for Retry. The rejected ID
cannot later become an accepted write. Legacy error contracts stay unchanged.

The browser stores only pending message data and its destination in a dedicated
IndexedDB store. It stores no bearer token or resource catalog. Accepted payloads
are removed. Agent detail includes `prompt_acceptances`: read-only receipts from
that durable index, without payloads or fingerprints. Proofs retain the original
request/agent/server identity and report queued work as queued, not delivered.
Records with incomplete original schedule effects are excluded so an exact retry
can still finish those effects. A matching proof removes the local retry without
another POST. The browser also checks its original server URL. Equal text or a
nearby timestamp is never proof for an outbox intent. Missing proof and read/auth
errors keep uncertainty. Reloaded pending messages are never sent automatically.

Cancel retry persists a local cancellation marker before hiding that retry. It
makes no server queue mutation and cannot retract an accepted message. Late send
responses cannot restore or apply a cancelled intent. Newer drafts, files, and
other intents stay separate. Uncertain payloads stay in the outbox rather than
being copied back into a composer that could create another ID. Only a bound
rejection restores a correction draft.

The cancellation decision is shared by updated tabs on this browser origin.
IndexedDB read/write transactions preserve an existing stop during intent writes
and cleanup. After attachment encoding is saved, a final transaction reads the
stop and synchronously begins the HTTP request only if no stop exists. The
transaction ends without waiting for HTTP. Thus cancellation commits first and
prevents dispatch, or dispatch begins first and its already-issued request can
still be accepted. Cancellation does not abort that request. BroadcastChannel
(or a storage-event fallback) updates live views after checking the saved stop;
missed notifications cannot bypass the dispatch check. Tabs running older code
must reload to use this contract.

Each drain owns a lane token. A valid response or read proof settles that intent
and releases only its token, including when its old HTTP response is still held.
A late success, error, or invalid response cannot release a newer token or apply
the older intent's effects twice. A cancelled request with no acceptance proof
still owns its lane until HTTP settles; later proof can release it without
restoring its composer effects.

Cancellation markers contain only the intent ID and cancelled status. They have
no age expiry or fixed count bound: a suspended tab can retain a stale intent
indefinitely. Startup uses a cursor and collects/sorts only active entries, but
still scans stored markers. Retention is limited by the browser's origin quota;
no lifetime quota or startup-latency bound is claimed. A failed write reports
failure and leaves uncertainty. There is no automatic clearing, age-only cleanup,
or claim that a failed cancellation succeeded. Safe future collection requires
a way to fence every older writer before deleting its stop authority.

An uncertain message blocks
later writes to that agent. Each agent's write lane ends after receipt validation,
not after full resource refresh. Background refreshes coalesce, retain existing
401/offline/backoff handling, and use mutation/detail generations to reject
pre-acceptance reads. They never turn an accepted write into a rejected send or
force navigation back to the originating route. Canonical queue controls remain
disabled on local rows until a later canonical detail read replaces them.

Run the isolated service checks with `bundle exec ruby test/prompt_receipt_test.rb`
and `bundle exec ruby test/prompt_receipt_recovery_test.rb`. Run the browser checks
with `TYCHO_REMOTE_UI_PROMPT_RECEIPT_ONLY=1 bin/remote-ui-smoke`. They include removed
PRs, replaced snapshots, visible draft/context correction, and accepted replay after
context removal.

For lane ownership and shared IndexedDB cancellation checks, run
`TYCHO_REMOTE_UI_PROMPT_RECEIPT_ONLY=1 TYCHO_REMOTE_UI_PROMPT_CONCURRENCY_ONLY=1 bin/remote-ui-smoke`.
This runs held-response/proof/late-response ordering, two-tab waiting and stale
retry cases with and without notifications, both dispatch/cancel transaction
orders and concurrent races, cancellation during file preparation, and desktop/
mobile Dark/Nord Light two-tab composer preservation. Optional
`TYCHO_REMOTE_UI_PROMPT_CONCURRENCY_CASE=lane|tabs` selects the focused cases;
`TYCHO_REMOTE_UI_PROMPT_OUTBOX_BASELINE=path/to/path/prompt_submissions.js`
serves a pinned module for before checks. Use an outside-checkout capture path.

For delivery-proof and local cancellation checks, run
`TYCHO_REMOTE_UI_PROMPT_RECEIPT_ONLY=1 TYCHO_REMOTE_UI_PROMPT_RETRY_ONLY=1 bin/remote-ui-smoke`.
The fixture covers lost/malformed replies, a proof before the held response,
read/auth errors, same-text distinct IDs, multiple ordered intents, cancellation,
late replies, reload/navigation, and local/synthetic peer routes in desktop/mobile
Dark and Nord Light. Set `TYCHO_REMOTE_UI_CAPTURE_DIR` outside the checkout to
save screenshots and request-count evidence. For a before comparison,
`TYCHO_REMOTE_UI_PROMPT_RETRY_BASELINE=path/to/path/ui.js` serves the pinned
full UI bundle (prompt submissions, inquiry submissions, then app).
For a focused repeat of a timing case, set
`TYCHO_REMOTE_UI_PROMPT_RETRY_CASE=1440:dark:peer:immediate` and optional
`TYCHO_REMOTE_UI_PROMPT_RETRY_REPEATS=10` (1–20). Failure traces contain IDs,
receipt revisions, timing, and synthetic UI status, without prompt/file bodies.


### `POST /agents/{key}/messages` <!-- local-path-ok -->

Appends a user prompt. The agent is not started unless `start` is truthy.

Request:

```json
{
  "prompt": "Please continue with the next failing test.",
  "start": true
}
```

`content` is accepted as an alias for `prompt`.

Response:

```json
{
  "agent": {
    "key": "web-charlie-agent-8",
    "status": "running",
    "running": true
  },
  "conversation": [
    {
      "kind": "message",
      "role": "user",
      "content": "Please continue with the next failing test."
    }
  ]
}
```

Simple curl:

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/messages \
  -H "Content-Type: application/json" \
  -d '{"prompt":"Please continue with the next failing test.","start":true}'
```

Pass `"delay":60` to persist a delayed queue entry instead of starting immediately. The HTTP `202` response includes a stable queue entry ID plus exact `accepted_at` and `not_before` timestamps. A delayed entry never dispatches early. Once due, it joins the next eligible batch in acceptance order; future entries stay queued and cannot block due entries accepted before or after them. The same durable state survives server and scheduler restarts, and the store lock makes claim/dispatch idempotent across concurrent pollers.

When an authenticated managed agent uses the CLI to delay-send to its own key, the CLI supplies `sender_agent_key`. The server accepts that value only when it exactly equals the target and records an internal continuation without changing delegation ownership. Other sends keep the normal explicit `parent_agent_key` or user Takeover semantics.

### `POST /agents/{key}/prompt-queue/read` <!-- local-path-ok -->

Moves every currently pending delegated reply and user prompt into one FIFO-preserving durable QueueWork batch. The server records one Conversation block labeled **Read queue** on the first read; repeated reads return the same open batch idempotently. Reading does not complete the work. A concurrent entry accepted after the read lock remains queued for the next batch.

The response and Conversation event share the same structured `entries` representation, including normalized attachments, status, dispositions, and an instructions-first required-actions projection. In the Remote UI, the event appears as a warning-colored, right-aligned **Read queue** disclosure whose collapsed summary contains an eye icon, one concise instruction snippet, and its lifecycle state. Expanding it exposes canonical FIFO entry IDs, sources, normalized attachment titles and safe targets, and terminal dispositions without making the default Conversation view dense. While the receiving agent is processing that batch, its entries are omitted from the pending queue below the Conversation to avoid duplicate presentation. The durable batch remains intact and unresolved entries return to the pending queue as soon as the agent is no longer running. Failed, blocked, and input-required results keep those entries unresolved and expose `queue not processed since state is x` with the exact result state. Successful, no-action-needed, and partial results auto-complete delivered work; partial keeps its result label while later work continues.

A dispatch start failure remains readable through this endpoint even though its claim is already prepared. The response returns that failed claimed batch idempotently; newer entries remain listed behind it and are not folded into the failed batch.

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/prompt-queue/read
```

### `POST /agents/{key}/prompt-queue/process` <!-- local-path-ok -->

Processes selected unresolved queue entries in canonical FIFO order. Send stable `entry_ids` plus the complete `expected_entry_ids` snapshot currently shown to the operator. If any concurrent add, removal, or resolution changed that snapshot, the server returns `status: "stale"`, the current IDs, and an empty `processed_entry_ids` list without dispatching work. An accepted request claims exactly the selected entries and cannot start a duplicate run.

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/prompt-queue/process \
  -H "Content-Type: application/json" \
  -d '{"entry_ids":["ENTRY_ID"],"expected_entry_ids":["ENTRY_ID","OTHER_ID"]}'
```

For a linked paused or stopped schedule, this is an explicit one-time action.
The agent UI shows **Process queue once** and **Process selected**. Neither action
resumes the schedule or changes its saved state. Paused schedules continue to
suppress automatic queue dispatch. A stopped schedule blocks new scheduled ticks,
but due queued work continues automatically when the agent is eligible. Running
agents, active or suspended inquiries,
unavailable workspaces, and context or claim recovery block this action before
queue selection is saved. The response gives the blocker as a conflict (409).
Failed claims retain the existing guarded **Retry** action.

The supported local and remote CLI uses the same selected-entry operation:

```bash
bin/tycho queue-work process AGENT_KEY --entry-ids ENTRY_ID --expected-entry-ids ENTRY_ID,OTHER_ID --json
bin/tycho queue-work process AGENT_KEY --entry-ids ENTRY_ID --expected-entry-ids ENTRY_ID,OTHER_ID --server SERVER_KEY --json
```

The queue payload's `processing.manual_once` reports the linked schedule status
and a nullable `blocker`. This is a display snapshot. The store checks it again
under its lock before delivery. A blocked request saves no deferred permission
to launch later. Existing FIFO claims, authority stamps, native start recovery,
and expected-entry snapshot checks apply.

### `POST /agents/{key}/prompt-queue/remove` <!-- local-path-ok -->

Removes selected entries only when the same complete queue snapshot still applies. The operation records durable source-appropriate dispositions (`declined_with_reason` for user work and `superseded_with_reason` for delegated reports) instead of erasing audit history. A stale request returns no removed IDs and changes nothing.

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/prompt-queue/remove \
  -H "Content-Type: application/json" \
  -d '{"entry_ids":["ENTRY_ID"],"expected_entry_ids":["ENTRY_ID","OTHER_ID"],"reason":"No longer needed"}'
```

### `POST /agents/{key}/queue-work/{batch-id}/complete` <!-- local-path-ok -->

Records source-appropriate entry dispositions without changing the general agent result schema. Valid progress is durable, identical completion is idempotent, and the response lists unresolved IDs until every entry has one outcome.

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/queue-work/BATCH_ID/complete \
  -H "Content-Type: application/json" \
  -d '{"dispositions":[{"entry_id":"ENTRY_ID","outcome":"completed"}]}'
```

Resolving a batch also retires any matching failed dispatch claim and error. The next pending batch can then dispatch in FIFO order without replaying the resolved Read queue message.

### `POST /agents/{key}/prompt-queue/discard` <!-- local-path-ok -->

Records every entry in the failed claimed batch as `declined_with_reason`, retires its claim and dispatch error, and advances newer FIFO work. An optional `reason` is stored with every disposition. The endpoint rejects any batch containing a protected delegation callback; those batches must be retried.

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/prompt-queue/discard \
  -H "Content-Type: application/json" \
  -d '{"reason":"Obsolete recovery request"}'
```

### `POST /agents/{key}/start` <!-- local-path-ok -->

Starts one agent run unless it is already running:

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/start
```

### `POST /agents/{key}/stop` <!-- local-path-ok -->

Sends `TERM` to one running agent:

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/stop
```

### `DELETE /agents/{key}` <!-- local-path-ok -->

Archives an idle agent by moving its log artifacts to `HOME/.tycho/logs/agents/archive/` and removing it from `HOME/.tycho/logs/managed_agents.json`. A callback-only queue is archived without execution and preserved in read-only conversation history. Ordinary queued prompts and mixed queues return HTTP `409` with instructions to run or delete the ordinary work; running agents also return `409`.

```bash
curl -X DELETE http://127.0.0.1:7373/agents/web-charlie-agent-8
```

Response:

```json
{
  "archived": true,
  "agent_key": "web-charlie-agent-8",
  "archive_path": "HOME/Code/hq/HOME/.tycho/logs/agents/archive/20260508-001431-web-charlie-agent-8",
  "archived_delegation_callback_count": 2
}
```

### `GET /agents/archived` <!-- local-path-ok -->

Returns a newest-first, read-only archive index. This endpoint does not place archives back in the active agent catalog or polling loop.

Remote UI does not browse this unbounded index from the Agents page. It resolves individual archives only through a typed agent reference or direct route, then renders the existing read-only detail and conversation.

```bash
curl 'http://127.0.0.1:7373/agents/archived?page=1&per_page=50&q=auth&project_key=web'
```

The response contains `agents` plus `pagination.page`, `per_page`, `total`, `total_pages`, and `next_page`. Hidden project archives are omitted using visibility captured at archive time.

### `POST /agents/archive/preview` <!-- local-path-ok -->

Send selected agent keys in `keys`. The response contains `scope.root_keys`,
`scope.member_keys`, and an `agents` array with each target's `archive_work_token`.
The scope includes selected agents and all active descendants, including active
agents below archived intermediate nodes. Overlapping selections are deduplicated.
The server reads the agents and delegation ledger under the agent-store lock.
This preview does not stop or archive agents and does not dispatch pending work.

### `POST /agents/archive` <!-- local-path-ok -->

Archives the unique targets in `keys`, stops selected running agents, and records
pending work as aborted in archive history. Unguarded requests report individual
failures without undoing other successful targets. Peer requests use the same API.

For a confirmed batch, send `expected_work_states`, keyed by every target key.
For **Archive all descendants**, also send `expected_descendant_scope` with the
preview's `root_keys` and `member_keys`. Retain the full preview scope even when
question handling excludes some members from `keys`. The server checks both the
current scope and work states under the same exclusive lock used by archive,
before stopping agents or moving files. It never expands submitted targets.

A changed scope returns HTTP `409` with `details.scope_changed: true`. No target
in that server batch is archived. Obtain a fresh preview and require explicit
confirmation again. The UI restores the selected roots for retry; Cancel sends
no archive request. With **Archive all descendants** cleared, the UI sends only
the chosen targets and their work-state guard. Malformed scope confirmations
return HTTP `400`. Existing work-state conflicts and archive rollback behavior
remain in place.

```bash
curl -X POST http://127.0.0.1:7373/agents/archive \
  -H "Content-Type: application/json" \
  -d '{"keys":["web-charlie-agent-8","web-delta-agent-3"]}'
```

Response:

```json
{
  "archived": [
    {
      "agent_key": "web-charlie-agent-8",
      "archive_path": "HOME/.tycho/logs/agents/archive/20260508-001431-web-charlie-agent-8"
    }
  ],
  "skipped": [],
  "failed": [
    {
      "agent_key": "web-delta-agent-3",
      "error": "Agent not found"
    }
  ],
  "archive_count": 1
}
```

### `POST /agents/{key}/clone` <!-- local-path-ok -->

Creates a fresh managed agent from an existing one with a new key, empty logs, no runs, and no native session id. Form fields such as `name`, `template_key`, `agent`, `model`, `reasoning_effort`, `workspace`, `prompt`, and `sandbox_mode` may be supplied to edit the clone before it is saved.

The Remote UI **Start New** action sends `archive_source: true` and
`context_handoff: false`. It archives the source only after the new agent is
saved and opens the new agent.

Set `context_handoff: true` to add a durable first user message with the
source agent's semantic handoff or latest summary, queued-work count, inquiry
state, and schedule key. Tycho also copies the source PR catalog. For a
compaction replacement, the handoff records that the source becomes read-only
archived history after the replacement starts. It does not direct the
replacement to archive the source again. Set `start: true` to continue
immediately in the clone.
The Remote UI calls this operation **Start with Handoff**.

Run the disposable desktop/mobile Chrome regression with
`TYCHO_REMOTE_UI_ARCHIVE_CLONE_ONLY=1 bin/remote-ui-smoke`. Use
`TYCHO_REMOTE_UI_CAPTURE_DIR` to retain screenshots outside the repository.

The editable **Clone and archive** form also sends `archive_source: true`.
For a clone that does not start or replace a schedule target, the store saves
the independent clone and archives the source in one locked transaction.
An archive failure retains the source and does not publish a clone, so the
operator can retry. A retry after a committed archive is rejected as read-only
and cannot create a second clone. The client removes the source only when the
server confirms `archived: true`.

The source stays active by default for ordinary clone operations. The compaction
actions set `archive_source: true`. This option returns `409 Conflict` if the source is
running, has an unresolved active or suspended inquiry, or has ordinary or
mixed queued work. Callback-only queued work can use the documented
archive-with-history path.

```bash
curl -X POST http://127.0.0.1:7373/agents/web-charlie-agent-8/clone \
  -H 'Content-Type: application/json' \
  -d '{"name":"Web agent","context_handoff":true,"start":true,"archive_source":false}'
```

Response:

```json
{
  "agent": {
    "key": "web-agent-9",
    "name": "Web agent"
  },
  "source_agent_key": "web-charlie-agent-8",
  "archived": false
}
```

### `GET /push/config` <!-- local-path-ok -->

Returns browser push readiness for the Remote UI Settings screen. The public VAPID key is safe for the browser; the private key remains server-side.

```json
{
  "configured": true,
  "public_key": "BD...",
  "subject": "mailto:tycho@example.com",
  "subscription_count": 1,
  "secure_context_required": true,
  "localhost_allowed": true,
  "magic_dns_https_required": true
}
```

### `POST /push/subscriptions` <!-- local-path-ok -->

Saves or refreshes one browser push subscription. Send the browser's `PushSubscription.toJSON()` payload:

```json
{
  "endpoint": "https://push.example/subscription/1",
  "keys": {
    "p256dh": "base64url-key",
    "auth": "base64url-auth"
  }
}
```

### `POST /push/status` <!-- local-path-ok -->

Checks the current browser's subscription without exposing its capability URL in a query string:

```json
{
  "endpoint": "https://push.example/subscription/1"
}
```

The response includes `subscribed`, the global `subscription_count`, and redacted delivery diagnostics for that endpoint: subscription ID, provider host, browser user agent, lifecycle timestamps, last provider response code, last error class, failure count, and disabled time. The full endpoint and encryption keys are never returned. The Remote UI uses the endpoint-specific result to show the correct controls when other devices are also subscribed.

### `DELETE /push/subscriptions` <!-- local-path-ok -->

Disables one browser push subscription by endpoint:

```json
{
  "endpoint": "https://push.example/subscription/1"
}
```

### `POST /push/test` <!-- local-path-ok -->

Sends a test notification to an enabled subscription. Automatic agent-transition notifications are sent by the Remote server poll loop, de-duplicated in `HOME/.tycho/logs/push_notifications.json`, grouped through a shared notification tag, and mirrored to the installed-app badge when the browser exposes the Badging API.

`sent: 1` means the push provider returned HTTP 2xx. It does not prove that the service worker received the payload or that Windows displayed it. Provider response codes and acceptance/failure times are persisted with the subscription and logged with a hashed endpoint label.

```json
{
  "endpoint": "https://push.example/subscription/1"
}
```

### `GET /projects`

Returns active projects from cached state. Startup, compact project lists, and registry reloads do not refresh Git metadata. A project detail request schedules background work for that project. Requests from tabs and peers share one server cache, with a 10-second freshness/retry window and at most two Git workers. Workers leave when demand drains; queued demand older than 10 seconds is discarded. The UI requests completed work only while the same detail view is visible and focused. An inactive view does not schedule periodic Git work. Each metadata request captures its view token before it starts. Navigation, blur, hide, and page close invalidate the token, clear its timer, and abort pending reads. Late replies cannot update client project data or start a new poll, including after a return to the same route. The server checks that the request connection is open immediately before it queues metadata demand. Work accepted before cancellation can finish; completing or writing a response does not queue another refresh.

Each metadata Git call has a 5-second limit. A timed-out command is stopped with its process group. The live diff/status routes under `/projects/{key}/git/` keep their separate reads. Each successful field replaces its cached value. Failed fields retain their last good values. Detail responses include `git_metadata_state` (`unknown`, `fresh`, `stale`, or `failed`) and `git_metadata_refreshing`. `git_metadata_known` is true only for a fresh, complete successful attempt. Cold dirty values are null. Clients must show Loading, Stale, Unavailable, or Unknown instead of Clean when metadata is not current. Revision values kept from an earlier attempt carry the same state label. Requests never wait for metadata Git, even when Git hangs. <!-- local-path-ok -->

Archived-agent branch search is **cache-only**. It matches the last observed branch, including a stale value. A cold project has no branch match until a detail view loads it. Search never warms projects or scans their repositories. Project names, groups, and archived agent fields remain searchable on a cold server. Cache values do not survive a server restart. TUI and CLI consumers still call `Project#refresh_metadata!` directly.

```json
{
  "projects": [
    {
      "key": "web",
      "name": "Web",
      "group": "Core",
      "status": "configured",
      "agent_count": 2,
      "unread_agent_count": 1,
      "running_agent_count": 0
    }
  ]
}
```

### `GET /projects/{key}` <!-- local-path-ok -->

Returns the same cached git metadata as `GET /projects`, plus `git_metadata_known`. When it is `false`, `dirty`, `dirty_files`, `branch`, and `commit_hash` are placeholders, not a clean state. Cached branch, commit, and dirty counts can lag the workspace by up to one refresh interval. `GET /projects/{key}/git/status` still runs a live `git status` for the diff view. <!-- local-path-ok -->

### `GET /projects/{key}/workspace?path={relative}&offset={n}&limit={n}` <!-- local-path-ok -->

Returns one bounded, deterministically sorted page of safe directory entries. Paths in requests and responses are relative to the project's canonical workspace root. The server rejects absolute, traversing, encoded, NUL-containing, unavailable, and escaping-symlink paths; hides VCS internals, dependency/build/cache directories, and sensitive names; and never returns the host workspace path. The default page size is 100, the maximum is 200, and directories above the deterministic 5,000-entry scan cap return a sanitized size error.

### `GET /projects/{key}/workspace/preview?path={relative}` <!-- local-path-ok -->

Returns a UTF-8-safe text preview up to 256 KB. Supported image previews use the separate 20 MB image limit, matching ordinary managed-agent attachment uploads. Binary, oversized, sensitive, missing, and unreadable files return explicit sanitized errors. Both workspace endpoints are read-only and remain project-scoped when brokered to a peer server.

### `GET /projects/{key}/skills/{agent}` <!-- local-path-ok -->

Discovers skills for the project workspace and agent harness, reusing `HQ::SkillDiscovery`.

### `GET /setup`

Returns Remote UI readiness metadata: local URL, public Tailscale/MagicDNS URL, auth state, counts, harness readiness, skill installation status, schema/config readiness, log/storage summary, refresh intervals, and safety defaults. Built-ins and configured custom profiles appear separately; a profile's readiness and catalog use its declared adapter. Harness readiness entries may include `model_suggestions`, `reasoning_effort_suggestions`, and `catalog_source`; these are UI hints only and are not validation allowlists.

### `GET /setup/summary` <!-- local-path-ok -->

Returns the same shell, auth, counts, build, config, onboarding, log, push, refresh, and safety metadata without running harness catalogs or skill/tool diagnostics. Ordinary Remote UI routes use this endpoint during cold boot; Settings and agent/project forms load the full `/setup` payload before rendering diagnostic or catalog-dependent controls.

### `GET /skills`

Returns the source/version/verification guidance and missing, installed, outdated, blocked, or error state for built-ins and configured custom profiles. A profile uses its declared Codex, Claude Code, OpenCode, or Pi root. Paths are resolved against the Tycho server user's home directory.

### `POST /skills/{harness}/install` <!-- local-path-ok -->

Installs missing Tycho skills into the selected harness. The JSON body must contain `{"confirmed":true}`. A successful response includes `result.changed_skills`; a repeated install of a current version returns an empty list.

### `POST /skills/{harness}/update` <!-- local-path-ok -->

Updates an outdated skill only when its Tycho ownership marker and installed checksums prove that no local edits would be overwritten. The JSON body must contain `{"confirmed":true}`. Unowned collisions and locally edited managed skills return `409` without changing files.

When no projects are configured, the payload includes onboarding metadata so the
Remote UI can render a first-run screen without the normal header or footer.

### `GET /settings/response-style` <!-- local-path-ok -->

Returns the active global response-style file as `response_style`, including its `path`, `content`, UTF-8 byte count, and `exists` state. A missing file returns an empty, addable configuration instead of an error. The endpoint resolves `TYCHO_RESPONSE_STYLE_PATH` first and otherwise uses `HOME/.tycho/config/response_style.md`.

### `PATCH /settings/response-style` <!-- local-path-ok -->

Atomically replaces the global response-style file from a JSON `content` string and returns the saved `response_style` payload. Content may be empty and is limited to 64 KB. The previous file is retained with a `.bak` suffix.

### `DELETE /settings/response-style` <!-- local-path-ok -->

Removes the configured global response-style file and returns the empty `response_style` payload. An existing `.bak` file is retained for manual recovery.

### `GET /settings/session-loops` <!-- local-path-ok -->

Returns the default `interval_minutes`, local `end_time`, and editable prompt templates used by the Remote UI Loop session form.

### `PATCH /settings/session-loops` <!-- local-path-ok -->

Validates and saves Loop session defaults in `hq.yml`. Intervals must be between 1 and 59 minutes, cutoff times use `HH:MM`, and every template requires a name and prompt.

### `POST /agents/{key}/loop-schedule` <!-- local-path-ok -->

Adopts an idle, unscheduled managed agent as a normal schedule whose target includes that agent key. The request supplies a unique schedule key and name, interval, future ISO-8601 cutoff, and run message. Tycho appends the standard schedule system prompt to the existing session before the immediate first run, records the schedule in `schedules.yml`, and ensures the scheduler daemon is active for later runs. The schedule expires to `stopped` after its cutoff.

### Manual project creation

The Agents page and first-run screen provide **New project**. Only **Project Name**
is initially visible. **Options** contains **Project Key** and **Group**. The key
follows Name until explicitly edited. Input values and automatic/manual key
ownership survive reload. Focus and disclosure state survive polling. Clearing a custom key does not
restore automatic mode; **Use name** deliberately restores it. Native validation
opens Options before focusing an invalid field.

This form uses the default `HOME/tycho-projects/KEY` location. It has no folder
control or pre-submit destination preview. After a confirmed server receipt,
a native modal shows the project name, key, optional group and location. Its
only action is **Okay**, which navigates to the project. Polling cannot dismiss
it or create again. Keyboard focus stays in the modal until acknowledgment.

Before sending, the browser saves a UUID and immutable payload in session
storage. Uncertain replies keep that payload locked; **Create project** retries
the same UUID. A definite rejection restores editing and retains the input.
Unavailable session storage prevents submission. A confirmed modal survives
reload in the same tab. Clearing browser storage loses this recovery record;
a later attempt still cannot overwrite an existing project key.

`GET /setup/project-creation` returns the server home and starter directory. <!-- local-path-ok -->
`POST /projects` accepts `name`, `key`, `group`, optional `path` and optional UUID `creation_request_id`. <!-- local-path-ok -->
The manual form sends no path. Existing API/CLI custom-path capabilities stay
in place. For receipt-aware requests, project registration and the receipt are
saved in one atomic configuration write. Replaying the same UUID and payload
returns the original project without creating directories or publishing another
project-added hook. Different payloads, or a removed/archived original project,
are rejected. Durable `project_creation_receipts` metadata and each project's
`creation_request_id` are additive configuration fields; no live migration is
required. Receipts are retained. This is registration idempotency, not a
filesystem transaction: a directory can remain if registration fails.

The server rejects paths outside its user home, parent traversal, dangling
symlinks, and non-directory targets. Safe internal symlinks use their resolved
path. It walks the canonical parent with held no-follow directory handles,
uses descriptor-relative `mkdirat`, and writes Welcome files with exclusive
`openat`. Existing files and links are preserved. It never deletes outside
objects as recovery.

The approved boundary is `same_user_threat_model = Trust same-user and root
processes (recommended)`. Other users remain untrusted. This is a manual UI
path restriction, not lifetime isolation from the server UID, root processes,
storage administrators, or root disk-service actions. Trusted processes must
not move the target outside home during a request. Earlier whole-home storage,
VM and system-guard research concerned the superseded hostile same-UID model;
it is not a deployment requirement.

Each held directory, from the filesystem root through the target, must be
owned by the effective server UID or root. Group/world write is rejected unless
the directory is sticky; every child must still have a trusted owner. Thus
sticky temporary ancestors work without admitting foreign-owned entries.
Linux POSIX ACL effective named-user/group rights are bounded by the group
mode mask. New directories use mode 0700 and new files mode 0600, including
under inherited Linux default ACLs. On macOS the native descriptor ACL is read:
deny and read-only entries are accepted, but write/delete/metadata grant
entries are conservatively rejected, including grants whose principal cannot
be resolved safely. A private grant to the server user can therefore require
another folder. No permissions or ACLs on existing folders are changed.

The initial supported filesystem set is APFS/HFS on macOS and ext2/3/4, XFS,
Btrfs and tmpfs on Linux (including WSL when it exposes one of those types).
macOS also requires a local mount owned by root or the server UID with
ownership checks enabled. The native `fstatfs` layout is platform-specific; unknown platforms, FUSE,
network filesystems and overlay storage fail clearly before creation. This
qualification assumes the trusted OS/root manages the local filesystem and
its backing storage. It does not prove arbitrary remote-server permissions or
hostile backing-storage isolation. A mount or alias does not acquire trust
from device-number equality: its opened directories must pass all checks.
Root/same-user mount actors are trusted under the approved boundary.

See [Linux ACL mask semantics](https://man7.org/linux/man-pages/man5/acl.5.html),
[Apple descriptor ACL API](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man3/acl_get.3.html),
and [Apple ACL iteration](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man3/acl_get_entry.3.html).
Native calls use Fiddle; unavailable permission evidence fails with an error.
This policy applies only to manual Remote UI creation and the first-run
sandbox. CLI registration, agents and existing configured projects keep their
path behavior. No existing project or configuration path is moved.

### `POST /setup/welcome` <!-- local-path-ok -->

Creates the first-run welcome sandbox at `HOME/tycho-projects/welcome`, appends a
`welcome` project to `hq.yml`, and returns the project detail payload. This route
is only available before any project is configured.

### `GET /search`

Returns the same agent and project payloads used by the client-side search screen.

## Error Responses

Errors use a simple JSON shape:

```json
{
  "error": "Unknown agent: web-charlie-agent-8"
}
```

Skill mutation errors can also include `details.category` (`permission`, `network`, or `compatibility`) and `details.changed_skills` when an earlier skill completed before a later failure.

Common statuses:

- `400`: bad JSON body, missing required value, or unsupported agent harness.
- `401`: missing or invalid bearer token when `TYCHO_REMOTE_TOKEN` is set.
- `404`: route, project, or agent was not found.
- `409`: attempted to edit, archive, or clone-and-archive a running agent.
- `500`: unexpected server error.

## Operational Notes

- The server is single-process and handles one request at a time.
- It should be treated as a local development/control API, not a public internet service.
- Each request creates a fresh `RemoteService`, reloads config, and reads current agent state from disk.
- Agent start/stop behavior is still owned by `ManagedAgent`; the server does not implement separate process supervision.
- Request bodies that are absent or empty are treated as `{}`.
- Query strings are ignored by the router.
