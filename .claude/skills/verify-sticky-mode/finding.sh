#!/bin/sh
# Keep the original field fallback as a negative control for the terminal guard.
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp)
if sh "$dir/check.sh" "$dir/FindingTmuxMiss.cfg" >"$out" 2>&1; then
  echo "FAIL F1: the unsafe field fallback no longer produces a counterexample"
  rm -f "$out"; exit 1
fi
if grep -q "Invariant NeverWrongPaste is violated" "$out"; then
  echo "PASS F1: enabling the old terminal field fallback violates NeverWrongPaste"
  rm -f "$out"; exit 0
fi
echo "F1 check failed for another reason"; tail -n 20 "$out"; rm -f "$out"; exit 1
