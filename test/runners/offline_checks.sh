#!/bin/sh
set -eu

if [ "$#" -lt 1 ]; then
  echo "Usage: test/runners/offline_checks.sh EVIDENCE_DIRECTORY [--spinel COMPILER]" >&2
  exit 2
fi
evidence=$1
shift
mkdir -p "$evidence"

node test/runners/parity_browser.cjs --check-map
node --test test/unit/fixture_chrome_test.cjs
node test/http/queue_http.cjs "$(command -v ruby)" "$PWD/app/server.rb"
ruby test/http/lifecycle.rb --observe > "$evidence/lifecycle.jsonl"
ruby test/unit/tnext_delegation_test.rb
ruby test/unit/delegation_report_view_test.rb
ruby test/unit/summary_attachment_numbers_test.rb
ruby test/unit/private_trial_launcher_test.rb
ruby test/unit/tycho_launcher_test.rb
ruby test/unit/appearance_photo_credits_test.rb
ruby test/runners/host_checks.rb --evidence "$evidence/host" "$@"
