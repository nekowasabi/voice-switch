#!/bin/sh
# Usage: diff_accept.sh <base answers> <current answers>
# Prints the names the base ACCEPTs and the current code REJECTs. Judges accept/reject only, never error text.
set -eu
grep '^ACCEPT ' "$1" | cut -d' ' -f2- | sort > "$1.acc"
grep '^REJECT ' "$2" | cut -d' ' -f2- | sort > "$2.rej"
comm -12 "$1.acc" "$2.rej"
