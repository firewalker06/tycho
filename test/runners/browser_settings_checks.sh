#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
  echo "Usage: $0 --ruby /absolute/path/to/ruby | --binary /absolute/path/to/tycho-next" >&2
  exit 2
fi
case "$1" in
  --ruby)
    export TYCHO_TEST_RUBY="$2"
    export PATH="$(dirname "$2"):$PATH"
    ;;
  --binary) ;;
  *) exit 2 ;;
esac
cd "$(dirname "$0")/../.."

check() {
  if [ -n "${TYCHO_HOST_CHECK_SLOT:-}" ]; then
    "$TYCHO_HOST_CHECK_SLOT" "$@"
  else
    "$@"
  fi
}

git rev-parse HEAD
check node test/http/backdrop_http.cjs "$@"
TYCHO_APPEARANCE_BOOT_ONLY=1 check node test/browser/backdrop_browser.cjs "$@"
check node test/browser/notifications_browser.cjs "$@" --local-smoke
