#!/bin/sh
# Diff rules for the rebuild (docs/renewal-2026-11-29): a change may not weaken the checks that judge it.
#   1. A diff that touches production code may not modify or delete an existing check file
#      (new check files are fine: a behavior change brings its own new regression test).
#   2. No added line anywhere may introduce a suppression or a swallowed exit code.
# usage: sh tests/diff_rules.sh [base]   (default: merge-base with origin/main, else main)
set -eu
cd "$(dirname "$0")/.."
base=${1:-$(git merge-base HEAD origin/main 2>/dev/null || git merge-base HEAD main)}
fail=0
prod_re='^(Sources/|dotnet/VoiceSwitch\.Windows(\.Core)?/|scripts/|Package\.swift$|Vendor/)'
check_re='^(tests/|dotnet/VoiceSwitch\.Windows\.Tests/|\.claude/skills/verify-|\.github/|Makefile$)'
changed=$(git diff --name-status "$base" -- . | awk '{print $1" "$NF}')
prod=$(printf '%s\n' "$changed" | awk '{print $2}' | grep -E "$prod_re" || true)
if [ -n "$prod" ]; then
  # Why: a modified or deleted existing check file in the same diff as production code can hide a weakened check.
  touched=$(printf '%s\n' "$changed" | awk '$1 ~ /^(M|D|R)/ {print $2}' | grep -E "$check_re" || true)
  for f in $touched; do
    echo "FAIL $f: existing check file changed in a diff that also changes production code; land the check change on its own"
    fail=1
  done
fi
# Why: these patterns silence a tool or drop a failing exit code (audit items 2 and 3 were a "| tail").
# The lint baselines quote existing source lines as data; a suppression added to code shows in the code's own diff.
pat='swiftlint:disable|#pragma warning disable|\[SuppressMessage|# *type: *ignore|# *noqa|\|\| *true|\| *tail|nonisolated\(unsafe\)|@unchecked Sendable|try!'
added=$(git diff -U0 "$base" -- . ':(exclude)Vendor/' ':(exclude)tests/diff_rules.sh' ':(exclude)tests/lint/*-baseline.txt' | grep -E '^\+[^+]' | grep -E "$pat" || true)
if [ -n "$added" ]; then
  printf '%s\n' "$added" | sed 's/^/FAIL added suppression: /'
  fail=1
fi
[ "$fail" -eq 0 ] && echo "PASS diff rules (base $(git rev-parse --short "$base"))"
exit "$fail"
