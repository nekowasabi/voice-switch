#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
swiftc Sources/voice-switch/Transcript.swift tests/macos/SpokenStop/main.swift -o "${work}/spoken-stop"
"${work}/spoken-stop"
