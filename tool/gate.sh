#!/usr/bin/env bash
# The repository's gate: what CI's dart job runs. The grid station runs it as a bead's validation
# plan.
set -euo pipefail
cd "$(dirname "$0")/.."

step() { echo; echo "gate: $*"; }

# The analysis server keeps its plugins' state here in place of the home directory, which the
# station's sandbox refuses it.
export ANALYZER_STATE_LOCATION_OVERRIDE="${TMPDIR:-/tmp}/dart-server"

# The station runs a plan offline first: its package cache already holds what a build resolved.
fetch() { dart pub get --offline >/dev/null 2>&1 || dart pub get; }

step workspace; fetch
dart analyze --fatal-infos
dart format --output=none --set-exit-if-changed .
dart run tool/test_entry.dart --check
for d in packages/*/; do
  [[ -d $d/test ]] || continue
  step "test $d"
  (cd "$d" && dart test)
done
