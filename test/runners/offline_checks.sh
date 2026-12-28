#!/bin/sh
set -eu

if [ "$#" -lt 1 ]; then
  echo "Usage: test/runners/offline_checks.sh EVIDENCE_DIRECTORY [--spinel COMPILER]" >&2
  exit 2
fi
evidence=$1
shift
mkdir -p "$evidence"

ruby test/runners/offline_checks.rb "$evidence"
ruby test/runners/host_checks.rb --evidence "$evidence/host" "$@"
