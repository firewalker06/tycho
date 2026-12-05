# Local CI signoff

Tycho uses a maintainer-run local test suite as its required merge attestation.
GitHub's enforced `signoff` ruleset on the default branch requires the
`signoff/tycho-bin-test` status for every pull request head. It also blocks
force pushes and branch deletion. This is a trusted-maintainer workflow, not a
replacement for independent review where that is needed.

The [Interaction Profiler](REMOTE_UI_INTERACTION_PROFILER.md) is optional verification for interaction feature work. Its profiling runs and Chrome smoke check are outside `bin/test`, normal CI, and the required signoff. Lightweight configuration and report-code checks remain in `bin/test`; they do not launch Chrome or run feature profiles.

See [test fixtures and prerequisites](TEST_FIXTURES.md) for normal checks,
optional browser tools, and installed harness checks.

## Markdown path check

`bin/test` first scans every line of every tracked Markdown file, including
root files, `docs/`, and bundled skill Markdown. There are no fenced-code,
inline-code, HTML, quote, list, or table exemptions. Use repository-relative
links, resolved from the file that contains the link.

The guard decodes backslash punctuation escapes and HTML named, decimal,
and hexadecimal character references once. It removes scheme URLs, including
their paths, queries, and fragments. File URIs and Windows drive paths remain
subject to the check. The named-reference table is local test data; no network
request is needed. Escaped ampersands and generated references are not decoded
again.

Remaining absolute local path tokens fail, including home-relative paths,
file URIs, Windows drive paths, and slash-rooted paths with a directory
separator or filename extension. Code formatting never exempts a token.

For examples, use relative placeholders such as `path/to/workspace` or
`HOME`. No token-level placeholder exemption exists. The end-of-line marker
below is the only allow mechanism.

If an exact literal is required, put `<!-- local-path-ok -->` at the end of
that source line. This is an explicit, line-only exception. Use it for a
required path literal, API route, or sample log route; it also works inside a
code block. Only trailing spaces or tabs may follow it. A marker on an earlier
line, a marker followed by more text, an encoded marker, or the old
`local-path-example` comment does not grant an exception.

The check prints each failed file, original line number, and source text,
then stops before the regression suite. `test/markdown_paths_test.rb` covers
the strict policy, marker scope, placeholders, URLs, decoding, and all review
reproductions, including code containers that end without a closing fence.

## Test notification safety

`bin/test` gives each command a fresh temporary HOME, Tycho home, skills home, and logs root,
clears inherited config-path overrides and per-run managed-agent variables
(`TYCHO_NATIVE_RELEASE_PATH`, `TYCHO_AGENT_KEY`, and the others listed in
`test/support/test_environment.rb`), and preloads
`test/support/push_safety.rb` for Ruby test files. The helper sets the root
before HQ constants load and blocks real Web Push transport. Scheduler
fixtures inject fake notifiers. Push delivery contract tests must install
their own explicit transport fake. Do not remove these boundaries when
adding a scheduler or notification fixture. The guard records denied transport
attempts and fails at process exit even if production code catches the exception.
Set `TYCHO_TEST_PUSH_AUDIT_FILE=path/to/temp/path.jsonl` to capture redacted
per-process attempt counts. An intentional guard probe clears only its own
expected denial. For standalone tests not already requiring the helper, use
`bundle exec ruby -r ./test/support/push_safety.rb test/NAME_test.rb`.
No production entry point loads this helper.

## Supported tool

Use [basecamp/gh-signoff](https://github.com/basecamp/gh-signoff) **v0.4.1**.
Install that exact release with GitHub CLI:

```bash
gh extension install basecamp/gh-signoff --pin v0.4.1
gh signoff version # gh-signoff 0.4.1
```

If it is already installed, use `--force` to replace it with the pinned
release. Upgrade the documented version only after checking the upstream
release and updating this runbook.

## Maintainer workflow

Push the final PR head before testing. Copy the full pushed SHA and use the
recipe below to test and sign that commit. Another trusted maintainer can use
the same recipe in a different registered Tycho clone. Start at the root of a
clean registered clone with the test prerequisites installed and `origin`
pointing to the PR repository. Keep the checkout idle during the test.

The recipe clears inherited `GIT_` variables in a subshell, as the runner does
when recording its Git metadata. This covers repository and index overrides,
config injection, and discovery settings. It also clears GitHub CLI repository
and host overrides so signoff uses the checkout's repository. The parent shell
keeps its environment.

```bash
(
  tested_sha=REPLACE_WITH_FULL_PR_HEAD_SHA

  for git_env_name in "${!GIT_@}"; do
    unset "$git_env_name" || exit 1
  done
  unset GH_REPO GH_HOST || exit 1
  cd -P -- . || exit 1
  checkout_root=$(pwd -P) || exit 1

  require_clean_checkout() {
    git_root=$(git rev-parse --show-toplevel) || return 1
    git_root=$(cd -P -- "$git_root" && pwd -P) || return 1
    if [ "$git_root" != "$checkout_root" ]; then
      printf '%s\n' 'Run signoff from the physical root of the Tycho clone.' >&2
      return 1
    fi

    state=$(git status --porcelain=v1 --untracked-files=all) || return 1
    if [ -n "$state" ]; then
      printf '%s\n' 'Signoff requires a clean checkout.' >&2
      return 1
    fi
  }

  require_exact_checkout() {
    actual_sha=$(git rev-parse --verify HEAD) || return 1
    if [ "$actual_sha" != "$tested_sha" ]; then
      printf 'Expected HEAD %s, found %s.\n' "$tested_sha" "$actual_sha" >&2
      return 1
    fi
    require_clean_checkout
  }

  require_clean_checkout || exit 1
  git fetch origin "$tested_sha" || exit 1
  actual_sha=$(git rev-parse --verify HEAD) || exit 1
  if [ "$actual_sha" != "$tested_sha" ]; then
    git switch --detach "$tested_sha" || exit 1
  fi
  require_exact_checkout || exit 1
  test_status=0
  bin/test --workers 1 || test_status=$?
  require_exact_checkout || exit 1
  if [ "$test_status" -ne 0 ]; then
    gh signoff fail --commit "$tested_sha" tycho-bin-test \
      --description "bin/test --workers 1 failed; see local output" || exit $?
    exit "$test_status"
  fi
  gh signoff --commit "$tested_sha" tycho-bin-test || exit $?
  gh signoff status --commit "$tested_sha"
)
```

`gh signoff` refuses an unpublished commit unless forced, so do not sign off
before the push. If another commit is pushed, repeat the complete sequence for
the new SHA. A green status belongs to one commit; it does not approve a later
head.

Use these read-only checks to confirm the repository configuration and the PR
head's attestation:

```bash
gh signoff check --branch main tycho-bin-test
gh signoff contexts --branch main
gh pr view --json headRefOid,mergeStateStatus,statusCheckRollup
```

The expected required context is `signoff/tycho-bin-test`.

## Test failures

The recipe posts a red status when the serial test fails and the checkout still
passes the same root, SHA, and clean-state checks. It returns the test's exit
status. If a checkout check fails, the recipe publishes no status.

Never use `-f` to bypass the published-commit safeguard for a merge
attestation.

## Ruleset maintenance

The repository owner installs the requirement once:

```bash
gh signoff install tycho-bin-test
```

This creates or updates the enforced default-branch `signoff` ruleset. It
manages only its own signoff requirements and preserves other GitHub rulesets
and automation. Check GitHub's Rules page or `gh api repos/OWNER/REPO/rulesets`
afterward; do not remove a workflow or another rule until the requirement is
active and a PR has demonstrated its pending and successful states.
