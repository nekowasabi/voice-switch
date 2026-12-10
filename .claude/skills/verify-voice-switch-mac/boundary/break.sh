#!/bin/sh
# Require DeliveredNotListed to fail in scratch copies that journal a delivered text as history.
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
for step in PaneTakesIt ActionRuns; do
  awk -v step="${step}" '
    index($0, step " ==") == 1 {
      changed = sub(/journal. = "pane"/, "journal\047 = \"history\"") || sub(/<<cfgFile, running, journal, ReqVars>>/, "<<cfgFile, running, ReqVars>> /\\ journal\047 = \"history\"")
    }
    { print }
    END { exit !changed }
  ' "${dir}/Boundary.tla" > "${work}/Boundary.tla"
  status=0
  sh "${dir}/check.sh" "${work}/Boundary.tla" > "${work}/check.log" 2>&1 || status=$?
  if [ "${status}" -eq 0 ] || ! grep -Fq 'Invariant DeliveredNotListed is violated' "${work}/check.log"; then
    cat "${work}/check.log"
    echo "FAIL ${step} journaled as history was not caught" >&2
    exit 1
  fi
  echo "PASS ${step} journaled as history breaks DeliveredNotListed"
done
