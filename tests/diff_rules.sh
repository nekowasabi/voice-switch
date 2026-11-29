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
# Why: in a UTF-8 locale, macOS tr and sed stop at a path byte that is not UTF-8 and drop the rest of the list.
export LC_ALL=C
top=$(git rev-parse --show-toplevel)
cd "${top}"
# Why: --text so a .gitattributes "-diff" or "binary" cannot turn added lines into "Binary files differ".
# Each caller picks its rename mode: the file rules need a rename as delete+add, the line scan needs moves unchanged.
d() { git diff --no-color --no-ext-diff --no-textconv --text "$@"; }
# grep that treats "no match" as success but still fails on a grep error.
match() { grep -aE "$1" || [ "$?" -eq 1 ]; }
# Added lines of a diff: "+" lines inside hunks only, so a line whose own text starts with "+" still counts.
added() { awk '/^diff --git /{h=1} /^@@/{h=0; next} !h && /^\+/'; }
tmp=$(mktemp)
trap 'rm -f "${tmp}"' EXIT
# Why: -z keeps paths with spaces or non-ASCII bytes whole; a newline in a path becomes "?", which never gets the
# baseline exception. Writes one "STATUS PATH" line per file to stdout.
names() {
  d --no-renames -z --name-status "$@" > "${tmp}"
  tr '\n\000' '?\n' < "${tmp}" | awk 'NR % 2 { s = $0; next } { print s " " $0 }'
}
if [ -n "${1:-}" ]; then
  base=$1
else
  base=$(git merge-base HEAD origin/main 2>/dev/null) || base=$(git merge-base HEAD main)
fi
git rev-parse --verify --quiet "${base}^{commit}" > /dev/null
fail=0
prod_re='^(Sources/|dotnet/VoiceSwitch\.Windows(\.Core)?/|scripts/|Package\.swift$|Vendor/)'
check_re='^(tests/|dotnet/VoiceSwitch\.Windows\.Tests/|\.claude/skills/verify-|\.github/|Makefile$)'
judge() { # $1 = label, $2 = old revision, $3 = new revision (empty: the working tree), $4 = names output
  prod=$(printf '%s\n' "$4" | sed 's/^[^ ]* //' | match "${prod_re}")
  [ -n "${prod}" ] || return 0
  # Why: a modified or deleted existing check file in the same unit as production code can hide a weakened check.
  touched=$(printf '%s\n' "$4" | match "^[MDT] ${check_re#^}")
  while IFS= read -r entry; do
    [ -n "${entry}" ] || continue
    f=${entry#* }
    # Why: a fixed diagnostic must leave the lint baseline in the same change; removing lines only tightens the check.
    # Only a modified direct child of tests/lint, as in merge_gate.py: a delete or type change is never a removed line.
    if [ "${entry%% *}" = M ]; then
      case "${f}" in
        tests/lint/*/* | *'?'*) ;;
        tests/lint/*-baseline.txt)
          lines=$(d --no-renames -U0 "$2" ${3:+"$3"} -- ":(literal)${f}")
          added_lines=$(printf '%s\n' "${lines}" | added)
          if [ -z "${added_lines}" ]; then continue; fi ;;
        *) ;;
      esac
    fi
    echo "FAIL $1 ${f}: existing check file changed together with production code; land the check change in its own commit"
    fail=1
  done <<EOF
${touched}
EOF
}
commits=$(git rev-list --no-merges "${base}..HEAD")
for c in ${commits}; do
  short=$(git rev-parse --short "${c}")
  changed=$(names "${c}^" "${c}")
  judge "${short}" "${c}^" "${c}" "${changed}"
done
changed=$(names HEAD)
judge "working-tree" HEAD "" "${changed}"
# Why: these patterns silence a tool or drop a failing exit code (audit items 2 and 3 were a "| tail").
# The lint baselines quote existing source lines as data; a suppression added to code shows in the code's own diff.
pat='swiftlint:disable|swiftformat:disable|swift-format-ignore|shellcheck +disable|# *pragma +warning +disable|#nullable disable|SuppressMessage|# *type: *ignore|# *[Nn][Oo][Qq][Aa]|ruff: *noqa|pyright: *(basic|standard|off|ignore|report)|pylint: *disable|@preconcurrency|\|\| *true|\|\| *:|\| *tail|nonisolated\(unsafe\)|@unchecked +Sendable|try!'
# Why: -M so a renamed file shows only its edited lines; a pure move adds nothing and is judged by the file rules.
diff=$(d -M -U0 "${base}" -- . ':(exclude)Vendor/' ':(exclude)tests/diff_rules.sh' ':(exclude)tests/lint/*-baseline.txt')
added=$(printf '%s\n' "${diff}" | added | match "${pat}")
if [ -n "${added}" ]; then
  printf '%s\n' "${added}" | sed 's/^/FAIL added suppression: /'
  fail=1
fi
if [ "${fail}" -eq 0 ]; then
  short=$(git rev-parse --short "${base}")
  echo "PASS diff rules (base ${short})"
fi
exit "${fail}"
