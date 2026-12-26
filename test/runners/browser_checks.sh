#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
  echo "Usage: test/runners/browser_checks.sh EVIDENCE_DIRECTORY" >&2
  exit 2
fi

evidence=$1
: "${ENTRY_PLAYWRIGHT:?Set ENTRY_PLAYWRIGHT to the installed Playwright module path}"
: "${CHROME_PATH:=/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
if [ ! -x "$CHROME_PATH" ]; then
  printf 'Chrome executable unavailable at %s\n' "$CHROME_PATH" >&2
  exit 2
fi
node -e 'require.resolve(process.argv[1])' "$ENTRY_PLAYWRIGHT"
RUBY_PATH=$(command -v ruby)
TMPDIR=/private/tmp
export ENTRY_PLAYWRIGHT CHROME_PATH RUBY_PATH TMPDIR
mkdir -p "$evidence"

result=0
run_check() {
  name=$1
  shift
  if "$@" > "$evidence/$name.log" 2>&1; then
    printf '%s exit 0\n' "$name"
  else
    status=$?
    printf '%s exit %s\n' "$name" "$status"
    result=1
  fi
}

run_check settings test/browser/settings_check.cjs --ruby "$RUBY_PATH"
run_check workspace test/browser/workspace_check.cjs
run_check operator test/browser/operator/operator-probes
run_check parity node test/runners/parity_browser.cjs --receipt "$evidence/parity.json"
run_check main-pages "$RUBY_PATH" test/runners/verify_host.rb --target ruby --group main-pages
run_check conversation-menu node test/browser/project_changes_browser.cjs --ruby app/server.rb --conversation-menu
run_check project-actions "$RUBY_PATH" test/runners/verify_host.rb --target ruby --group projects \
  --fixture test/browser/project_actions_browser.cjs
run_check draft-attachments "$RUBY_PATH" test/runners/verify_host.rb --target ruby --group composer \
  --fixture test/browser/composer_browser.cjs --fixture test/browser/draft_attachments_browser.cjs
run_check additional "$RUBY_PATH" test/runners/verify_host.rb --target ruby \
  --group access --group focus --group schedules \
  --fixture test/browser/original_access.cjs --fixture test/browser/focus_browser.cjs \
  --fixture test/browser/agent_panels_browser.cjs --fixture test/browser/schedule_browser.cjs

exit "$result"
