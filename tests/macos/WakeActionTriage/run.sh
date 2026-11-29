#!/bin/sh
# A wake action that failed before anything left the machine reaches triage once; one that ran stays an action row.
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
python3 tests/core_sources.py journal Sources/voice-switch swiftc \
  -module-name voice_switch -package-name voice-switch tests/macos/WakeActionTriage/main.swift -o "${work}/wake-action-triage"
WAKE_ACTION_JOURNAL="${work}/journal.jsonl" "${work}/wake-action-triage"
