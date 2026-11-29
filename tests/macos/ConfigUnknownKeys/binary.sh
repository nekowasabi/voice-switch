#!/bin/sh
# --check through the real binary that make build leaves in .build/release: main.swift must load the config strictly,
# so an unknown key stops --check before any audio is read, with an error naming the key. Run after make build.
set -eu
cd "$(dirname "$0")/../../.."
bin=.build/release/voice-switch
[ -x "${bin}" ] || { echo "FAIL ${bin} is missing; run make build first"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
python3 - "${work}/config.json" <<'PY'
import json, sys
config = json.load(open("config.example.json", encoding="utf-8"))
config["typoKey"] = 1
json.dump(config, open(sys.argv[1], "w", encoding="utf-8"))
PY
# Why: HOME and VOICE_SWITCH_CONFIG point into the scratch dir so the user's config and log are never read or written.
rc=0
HOME="${work}" VOICE_SWITCH_CONFIG="${work}/config.json" "${bin}" --check "${work}/absent.wav" > "${work}/out.txt" 2>&1 || rc=$?
if [ "${rc}" != 0 ] && grep -q "unknown config keys, no setting reads them: typoKey" "${work}/out.txt"; then
  echo "PASS voice-switch --check fails naming the unknown key typoKey (exit ${rc})"
else
  echo "FAIL voice-switch --check did not fail naming typoKey (exit ${rc}):"
  cat "${work}/out.txt"
  exit 1
fi
