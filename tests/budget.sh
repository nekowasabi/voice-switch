#!/bin/sh
# Keeps formal checks small (2026-11-22, after one fix took an hour of verification).
# A new TLA+ model gets at most 150 lines; an existing one may not grow past its size on 2026-11-22
# (HudBlip: raised from 104 to 125 by the owner on 2026-12-28).
# Skill docs may not add more "at the sync commit" counts: each one forces a docs commit on every change.
set -eu
cd "$(dirname "$0")/.."
fail=0
limit() {
  case "$1" in
    */TriageExec.tla) echo 210 ;; */MicFallback.tla) echo 176 ;; */MeetPauseWindows.tla) echo 173 ;;
    */StickyDelivery.tla) echo 161 ;;
    */HudBlip.tla) echo 125 ;; */HudNoise.tla) echo 92 ;; */MeetPause.tla) echo 120 ;; *) echo 150 ;;
  esac
}
for f in $(git ls-files "*.tla"; git ls-files --others --exclude-standard "*.tla"); do
  n=$(wc -l < "$f" | tr -d " "); max=$(limit "$f")
  if [ "$n" -gt "$max" ]; then
    echo "budget: $f has $n lines, over $max. Cut the model to the rule the user asked to protect; put other rules in a reducer test (tests/triage/main.swift)." >&2
    fail=1
  fi
done
sync=$(cat .claude/skills/*/SKILL.md | grep -c "sync commit" || true)
if [ "$sync" -gt 16 ]; then
  echo "budget: .claude/skills/*/SKILL.md mention the sync commit $sync times, over 16. Do not write state counts or mutant counts pinned to a commit." >&2
  fail=1
fi
# Why: line numbers in skill docs rot on the next edit of the file; they were wrong in 2026-11-30 and 2026-12-17 sweeps.
if git grep -nE '[A-Za-z]+\.(swift|cs|py|sh|mjs):[0-9]+' -- '.claude/skills/*.md' >&2; then
  echo "budget: the skill docs above cite file:line. Cite the function or type name instead." >&2
  fail=1
fi
# Why: four skills pinned the author's checkout or machine (6fac9e6, 9ce1b60, c10b8ae, 1a07164); f2d1894 fixed one copy and the next came a day later.
# A Japanese one (086ec7e: this Mac has no dotnet) passed the English pattern and stayed after 8ed0623 pinned dotnet in mise.toml.
if git grep -nE '(/workspace|/home/[a-z]+/repos|/Users/[a-z]+/repos)/|[Tt]his (Linux box|Linux host|box)|on this box|[Tt]his (machine|Mac(Book)?|PC|WSL)([^A-Za-z-]|$)|この ?(Mac(Book)?|PC)([^A-Za-z]|$)|この ?マシン' -- '.claude/skills/*.md' >&2; then
  echo "budget: the skill docs above describe one machine. Write paths from the repo root (\$PWD/.claude/skills/...) and name the missing tool (swiftc, rundll32), not the box." >&2
  fail=1
fi
# Why: three skill cleanups looked for a leftover process in /proc and never stopped one on macOS (d47ea95 fixed the first).
if git grep -nE '/proc/' -- '.claude/skills/*.sh' '.cursor/skills/*.sh' >&2; then
  echo "budget: the skill scripts above read /proc, which macOS lacks. Use: ps -p PID -o command= (its command line), kill -0 PID (still running)." >&2
  fail=1
fi
exit $fail
