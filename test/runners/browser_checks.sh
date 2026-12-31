#!/bin/sh
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "Usage: test/runners/browser_checks.sh EVIDENCE_DIRECTORY [--extended]" >&2
  exit 2
fi

evidence=$1
shift
if [ "$#" -eq 1 ] && [ "$1" != "--extended" ]; then
  echo "Usage: test/runners/browser_checks.sh EVIDENCE_DIRECTORY [--extended]" >&2
  exit 2
fi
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

exec "$RUBY_PATH" test/runners/browser_checks.rb "$evidence" "$@"
