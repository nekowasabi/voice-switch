#!/bin/sh
# Unknown keys in config.json on macOS: launch logs one warning per key path and starts; --check fails naming it.
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
python3 tests/core_sources.py config-launch Sources/voice-switch swiftc \
  -module-name voice_switch -package-name voice-switch tests/macos/ConfigUnknownKeys/main.swift -o "${work}/unknown-keys"
"${work}/unknown-keys" "${PWD}" "${work}"
