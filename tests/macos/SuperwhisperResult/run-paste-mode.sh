#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
swiftc Sources/voice-switch/SuperwhisperModes.swift tests/macos/SuperwhisperResult/paste-mode.swift -o "${work}/paste-mode"
"${work}/paste-mode"
