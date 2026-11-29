#!/bin/sh
# Diff rules for the rebuild (docs/renewal-2026-11-29): a change may not weaken the checks that judge it.
#   1. A commit (or the uncommitted work) that touches production code may not modify or delete an existing
#      check file. New check files are fine: a behavior change brings its own new regression test.
#      Checked per commit so a stack of PRs (checks first, then the production change) passes; merges are skipped.
#   2. No added line between base and the working tree may introduce a suppression or a swallowed exit code.
# usage: sh tests/diff_rules.sh [base]   (default: merge-base with origin/main, else main)
# Judges the repository of the current directory, so a copy of this script kept elsewhere (CI runs the base
# branch's copy) reads the change as data. Any git failure stops the script before it can print PASS.
set -eu
# Why: a caller's GIT_DIR, GIT_CONFIG_COUNT or GIT_EXTERNAL_DIFF would point git at another repo or hide lines.
for v in $(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "${v}"; done
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
top=$(git rev-parse --show-toplevel)
cd "${top}"
# Why: --text so a .gitattributes "-diff" or "binary" cannot turn added lines into "Binary files differ".
d() { git diff --no-color --no-ext-diff --no-textconv --no-renames --text "$@"; }
# grep that treats "no match" as success but still fails on a grep error.
match() { grep -aE "$1" || [ "$?" -eq 1 ]; }
if [ -n "${1:-}" ]; then
  base=$1
else
  base=$(git merge-base HEAD origin/main 2>/dev/null) || base=$(git merge-base HEAD main)
fi
git rev-parse --verify --quiet "${base}^{commit}" > /dev/null
fail=0
prod_re='^(Sources/|dotnet/VoiceSwitch\.Windows(\.Core)?/|scripts/|Package\.swift$|Vendor/)'
check_re='^(tests/|dotnet/VoiceSwitch\.Windows\.Tests/|\.claude/skills/verify-|\.github/|Makefile$)'
judge() { # $1 = label, $2 = old revision, $3 = new revision (empty: the working tree), $4 = git diff --name-status
  changed=$(printf '%s\n' "$4" | awk '{print $1" "$NF}')
  prod=$(printf '%s\n' "${changed}" | awk '{print $2}' | match "${prod_re}")
  [ -n "${prod}" ] || return 0
  # Why: a modified or deleted existing check file in the same unit as production code can hide a weakened check.
  touched=$(printf '%s\n' "${changed}" | awk '$1 ~ /^(M|D|T)/ {print $2}' | match "${check_re}")
  for f in ${touched}; do
    # Why: a fixed diagnostic must leave the lint baseline in the same change; removing lines only tightens the check.
    case "${f}" in
      tests/lint/*-baseline.txt)
        lines=$(d -U0 "$2" ${3:+"$3"} -- "${f}")
        added_lines=$(printf '%s\n' "${lines}" | match '^\+[^+]')
        if [ -z "${added_lines}" ]; then continue; fi ;;
      *) ;;
    esac
    echo "FAIL $1 ${f}: existing check file changed together with production code; land the check change in its own commit"
    fail=1
  done
}
commits=$(git rev-list --no-merges "${base}..HEAD")
for c in ${commits}; do
  short=$(git rev-parse --short "${c}")
  names=$(d --name-status "${c}^" "${c}")
  judge "${short}" "${c}^" "${c}" "${names}"
done
names=$(d --name-status HEAD)
judge "working-tree" HEAD "" "${names}"
# Why: these patterns silence a tool or drop a failing exit code (audit items 2 and 3 were a "| tail").
# The lint baselines quote existing source lines as data; a suppression added to code shows in the code's own diff.
pat='swiftlint:disable|swiftformat:disable|swift-format-ignore|shellcheck +disable|#pragma warning disable|#nullable disable|SuppressMessage|# *type: *ignore|# *noqa|ruff: *noqa|pyright: *(basic|ignore)|pylint: *disable|@preconcurrency|\|\| *true|\|\| *:|\| *tail|nonisolated\(unsafe\)|@unchecked Sendable|try!'
diff=$(d -U0 "${base}" -- . ':(exclude)Vendor/' ':(exclude)tests/diff_rules.sh' ':(exclude)tests/lint/*-baseline.txt')
added=$(printf '%s\n' "${diff}" | match '^\+[^+]' | match "${pat}")
if [ -n "${added}" ]; then
  printf '%s\n' "${added}" | sed 's/^/FAIL added suppression: /'
  fail=1
fi
if [ "${fail}" -eq 0 ]; then
  short=$(git rev-parse --short "${base}")
  echo "PASS diff rules (base ${short})"
fi
exit "${fail}"
