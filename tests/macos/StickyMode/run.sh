#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
python3 tests/core_sources.py sticky Sources/voice-switch swiftc tests/macos/StickyMode/main.swift -o "${work}/sticky"
"${work}/sticky"
