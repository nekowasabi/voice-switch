#!/bin/sh
# Diff rules for the rebuild (docs/renewal-2026-11-29): a change may not weaken the checks that judge it.
#   1. A commit (or the uncommitted work) that touches production code may not modify or delete an existing
#      check file. New check files are fine: a behavior change brings its own new regression test.
#      Checked per commit so a stack of PRs (checks first, then the production change) passes; merges are skipped.
#   2. No added line between base and the working tree may introduce a suppression or a swallowed exit code.
# usage: sh tests/diff_rules.sh [base]   (default: merge-base with origin/main, else main)
set -eu
cd "$(dirname "$0")/.."
base=${1:-$(git merge-base HEAD origin/main 2>/dev/null || git merge-base HEAD main)}
fail=0
prod_re='^(Sources/|dotnet/VoiceSwitch\.Windows(\.Core)?/|scripts/|Package\.swift$|Vendor/)'
check_re='^(tests/|dotnet/VoiceSwitch\.Windows\.Tests/|\.claude/skills/verify-|\.github/|Makefile$)'
judge() { # $1 = label, $2 = diff range for git diff, stdin = git diff --name-status
  changed=$(awk '{print $1" "$NF}')
  prod=$(printf '%s\n' "$changed" | awk '{print $2}' | grep -E "$prod_re" || true)
  [ -n "$prod" ] || return 0
  # Why: a modified or deleted existing check file in the same unit as production code can hide a weakened check.
  touched=$(printf '%s\n' "$changed" | awk '$1 ~ /^(M|D|R)/ {print $2}' | grep -E "$check_re" || true)
  for f in $touched; do
    # Why: a fixed diagnostic must leave the lint baseline in the same change; removing lines only tightens the check.
    case "${f}" in
      tests/lint/*-baseline.txt)
        added_lines=$(git diff "${2}" -- "${f}" | grep -E '^\+[^+]' || true)
        if [ -z "${added_lines}" ]; then continue; fi ;;
      *) ;;
    esac
    echo "FAIL $1 $f: existing check file changed together with production code; land the check change in its own commit"
    fail=1
  done
}
for c in $(git rev-list --no-merges "$base"..HEAD); do
  short=$(git rev-parse --short "${c}")
  judge "${short}" "${c}^..${c}" <<EOF
$(git diff --name-status "$c^" "$c")
EOF
done
judge "working-tree" "HEAD" <<EOF
$(git diff --name-status HEAD)
EOF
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
