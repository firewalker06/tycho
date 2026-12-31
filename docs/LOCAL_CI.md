# Local CI signoff

Before opening a pull request, contributors should push their branch to `origin`
and run the default CI suite from a clean checkout:

```sh
bin/ci --no-signoff
```

You can open a pull request without CI signoff. A trusted maintainer must review
the code and run `bin/ci` to test the final pushed commit and post the
`signoff/tycho-next-ci` commit status for it. The status is the CI evidence for
merge.

During the promotion to main, `bin/ci` also publishes `signoff/tycho-bin-test`
because main still requires that name. Both statuses report the same Next suite
result on the same pushed SHA. The alias does not run the legacy `bin/test`.
After the rule on main requires `signoff/tycho-next-ci`, remove the alias from
`CONTEXTS` in `bin/ci` and update the tests and this guide in a separate PR.

For changes to `next`, do not merge a pull request unless `signoff/tycho-next-ci` is
green on its current head. Do not run `gh signoff install`. This is a
trusted-maintainer workflow. It does not replace independent review.

## Run it

For maintainer signoff, push the final pull request head. Start on the pull request branch at the root
of a clean clone. Keep the checkout idle during the run.

Run this block to test the pushed head in a detached checkout. It detaches even
when your checkout is already at the same SHA.

```sh
(
  set -eu
  ci_state=$(git status --porcelain=v1 --untracked-files=all)
  if [ -n "$ci_state" ]; then
    printf '%s\n' 'Start with a clean checkout.' >&2
    exit 2
  fi
  ci_sha=$(gh pr view --json headRefOid --jq .headRefOid)
  git fetch origin "$ci_sha"
  git switch --detach "$ci_sha"
  bin/ci --commit "$ci_sha"
)
```

Use `git switch -` to return to the pull request branch after the detached run.
A green status belongs to one commit. After a new push, run the block again.

You can also use `bin/ci` to test the current pushed `HEAD` from a clean checkout.
If you pass `--commit` with a different SHA, the script fetches that commit,
detaches the checkout, and uses the runner and tool versions from that commit.

## Prerequisites

- macOS. `browser_checks.sh` uses `/private/tmp` as `TMPDIR`. This is verified
  on Apple silicon only.
- CRuby 4.0.10 and Node.js 26.
- For signoff, `gh`, signed in with permission to write commit statuses, and
  [basecamp/gh-signoff](https://github.com/basecamp/gh-signoff) **v0.4.1**:

```sh
gh extension install basecamp/gh-signoff --pin v0.4.1
```

`bin/ci` stops with a clear message if a prerequisite is missing or has the
wrong version. Use `--force` with the install command to replace another version.

## Options

| Option | Meaning |
| --- | --- |
| `--commit REV` | Test this commit instead of `HEAD`. Use a full SHA for a commit that is not in your clone. It must be on `origin`. |
| `--no-signoff` | Run the suites and post no status. Use it before opening a pull request. |
| `--extended` | Add the full draft attachment fault matrix at desktop and phone widths. |
| `-h`, `--help` | Show the usage. |

## Draft attachment coverage

Default CI runs these individual workflows at both 1440 × 900 and 390 × 844:

| Case | Expected behavior |
| --- | --- |
| `sendDraft` | Attach two files, reload, remove one, reload, send, and download the retained file with identical bytes. The draft clears after acceptance. |
| `isolation` | Restore a file-only draft in its own tab, keep other and copied tabs isolated, and persist removal. |
| `keepNewTextAfterAcceptedSend:normal` | Keep newly typed text when an earlier send is accepted, including after reload. |
| `retry` | Recover a rejected/lost response using the original prompt and file bytes, publish one run and one user message, and keep the newer draft. |
| `queue` | Reload and queue an attachment while the first run is busy, then execute the queued work and clear the accepted draft. |

The extended profile retains the existing additional scenarios at both widths:

- Offline upload storage labels and delayed confirmation.
- Storage read/write failures, partial or evicted records, expiry, and quota replacement/removal/deadlines.
- Full session/web storage at startup, after reload, and during repeated sends.
- Five additional cleanup modes for newer text: retry, replacement, write failure, shared file and removal record.
- Four pending-cleanup send orderings: draft-only, second outbox, first outbox and stalled read.
- Stalled outbox reads, unsaved sends, unreadable session storage, fallback stores and denied send state.
- Delayed/cross-owner copies, closed source tabs, late copied metadata and cached expiry.
- Cross-tab receipt/marker quota combinations and rejection recovery.
- Interrupted preparation and removal of the last visible file with full metadata.

Run the extended profile explicitly:

```sh
TEST_WORKERS=8 bin/ci --no-signoff --extended
```

The raw `test/browser/draft_attachments_browser.cjs` fixture still runs the full
matrix by default. Its optional final `--smoke` argument selects the five default
cases for a named `desktop` or `phone` screen. Serial and parallel CI pass the
same arguments. Each fixture reports its profile; `ci.txt` also records the CI
profile. Both profiles retain all other CI suites, including API authorization,
file safety, delegation, restart recovery and the working-tree runtime check.

Browser observation helpers use one shared assertion. Its fast unit test checks
matching values, changed nested fields and a custom comparator once. Browser
fixtures continue to compare every actual observation with its expected value.

## Parallel runs

The default is one worker. For a parallel run, set a positive integer.

```sh
TEST_WORKERS=8 bin/ci --no-signoff
```

The limit counts test jobs. A job can start multiple processes, such as Chrome,
a local host and a test worker. Reduce the limit if the machine runs out of
memory or a test times out. Use `TEST_WORKERS=1` for the original serial order.

With two or more workers, the runtime check starts alongside the offline suite.
The offline suite reserves half the workers, rounded down. The browser suite
uses the rest as soon as capacity is available. With three or more workers,
the offline checkout tests use the spare browser slots during the runtime
check. The exported host has its own directory. The exported Ruby checks use
separate home and temporary directories. The runtime CLI cases run in four
groups. The browser runner schedules each parity fixture separately and checks
the desktop and phone draft scenarios independently.

Each run gets a unique evidence directory, even for the same commit and start
second. See `ci.txt` for the worker limit and elapsed time. The timer starts
before checkout checks and includes tool setup and signoff when enabled.
If the runner switches commits, timing starts again in the new runner.
The target of less than five minutes does not affect the exit code or signoff.

See the suite logs for individual times. The
browser evidence directory contains per-job logs and the combined
`parity.json` for a successful parity run. Failed jobs retain their own logs.
All three suites must pass for signoff. If more than one suite fails, the
exit status follows the serial suite order.

## What it does

- Clears inherited `GIT_*`, `GH_REPO` and `GH_HOST` variables for its own process.
- Requires the repository root and a clean checkout.
- Fetches the commit from `origin` and detaches at that exact SHA when needed.
- Installs Playwright 1.56.1 and `chrome-headless-shell` 149.0.7827.155 in
  `build/ci-tools`. It reuses them on later runs.
- Sets `CHROME_PATH`, `TASK_CHROME`, `ENTRY_CHROME` and `ENTRY_PLAYWRIGHT`. It
  stops if one of them is already set to something else. It never uses another
  browser silently.
- Prints the commit, the tool versions and the browser version, and saves them in
  `build/ci/*/ci.txt`.
- Runs the local suites from the README [Verification](../README.md#verification)
  section. The default order follows this list. It runs all three even if one fails.
  - `ruby test/runners/verify_host.rb --target ruby --offline --group runtime --fixture test/http/host_runtime_test.rb`
  - `test/runners/offline_checks.sh`
  - `test/runners/browser_checks.sh`
- The runtime step checks HTTP and process behavior in the checkout. The offline export runs the full runtime group, including each CLI fixture once. The parity group owns the project diff and deletion checks at both widths.
- Checks again that `HEAD` and the clean state did not change.
- Posts both statuses and prints `gh signoff status` when signoff is enabled.

Logs and evidence stay in `build/ci/`. Git ignores `build/`. The native build is
not part of the signoff.

## What it posts

- Green: `gh signoff --commit SHA tycho-next-ci`. gh-signoff 0.4.1 sets the
  description of a green status itself, so it has no browser version. The pinned
  versions are in `bin/ci` at that commit, and `ci.txt` has the run record.
- Red: `gh signoff fail --commit SHA tycho-next-ci`. The description has the names
  of the failed suites and the browser version.
- Nothing: if a prerequisite, the clean checkout, the fetch or the final check
  fails. The script prints the reason and `No status was posted`, and exits with
  status 2.

For each result, the runner repeats the command with `tycho-bin-test` in place
of `tycho-next-ci`. If either write fails, the runner attempts the other write,
reports the error and exits with status 2. Check both statuses before merge.

The script returns the exit status of the first failed suite. If it switched the
checkout, it stays detached. Use `git switch -` to return.

Never use `gh signoff -f` to bypass the published-commit check for a merge
attestation.

## Read-only checks

```sh
gh signoff status --commit COMMIT_SHA
gh pr view --json headRefOid,mergeStateStatus,statusCheckRollup
```

- `gh signoff status` shows both names. It also shows `✗ signoff`
  for the bare default context. This repository does not use that context.
  Ignore it.
- `gh pr view` shows the pull request head. The status must be on that SHA.
  Give `gh pr view` the pull request number if the checkout is detached.
- Use `gh signoff contexts --branch main` to check which name the rule requires.

## Browser decision

The browser checks use a pinned `chrome-headless-shell` from Chrome for
Testing, not the local Google Chrome.

- `bin/ci` stops if the browser does not report version 149.0.7827.155.
- Google Chrome 158 closes between browser contexts and fails several stages.
- The full Chrome for Testing app crashes with SIGBUS when it closes a window in
  a shell without a GUI session, for example an SSH session. All browser stages
  then fail with `browser.newContext: Target page, context or browser has been
  closed`. `chrome-headless-shell` has no windows, so it runs in any session.
- Every fixture that the signoff runs uses `CHROME_PATH`. Fixtures in groups that
  the signoff does not run, for example `shell`, can still launch the local
  Google Chrome.
- Stability of 149.0.7827.155: six full runs passed in a row on macOS Apple
  silicon, including three repeated browser-stage runs. Another workspace
  reported one run where this build closed between contexts. That run did not
  repeat here. If you see `browser.newContext: Target page, context or browser
  has been closed`, run `bin/ci` again and report both results. Do not change
  the browser by hand. `bin/ci` stops if you set a different browser.
- Change a pinned version in `bin/ci` only after a full run passes with the new
  version. Update this document in the same pull request.
