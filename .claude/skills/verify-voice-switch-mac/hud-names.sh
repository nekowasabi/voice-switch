#!/bin/sh
# hud-names.sh <out dir>: the glyph names of the Mac and Windows HUD sources must match. Reads sources only; tests/check.sh runs it.
# Both HUDs draw vector paths, so a shared name contract is what keeps the two platforms showing the same states.
# Only the Mac has listening: Windows hides its HUD until an automatic recording is confirmed.
set -eu
REPO=$(cd "$(dirname "$0")/../../.." && pwd)
out=${1:?usage: hud-names.sh <out dir>}
mkdir -p "${out}"
rc=0
awk '/^(public )?enum HUDLabel/ { inside = 1 } inside && /case / { gsub(/^[ \t]*case[ \t]+/, ""); gsub(/[ \t]*\{.*/, ""); n = split($0, names, /,[ \t]*/); for (i = 1; i <= n; i++) print names[i] } inside && /^}/ { inside = 0 }' \
  "${REPO}/Sources/voice-switch/HudView.swift" | tr '[:upper:]' '[:lower:]' | LC_ALL=C sort > "${out}/mac-glyphs.txt"
awk '/^public enum HudGlyph/ { inside = 1; next } inside && /^}/ { inside = 0 } inside { print }' \
  "${REPO}/dotnet/VoiceSwitch.Windows/Tray/DictationHud.cs" | grep -v '^[[:space:]]*{' | sed 's/[[:space:],]//g' | sed '/^$/d' \
  | tr '[:upper:]' '[:lower:]' | LC_ALL=C sort > "${out}/windows-glyphs.txt"
sed '/^listening$/d' "${out}/mac-glyphs.txt" > "${out}/shared-glyphs.txt"
if [ -s "${out}/shared-glyphs.txt" ] && diff "${out}/shared-glyphs.txt" "${out}/windows-glyphs.txt" > "${out}/parity.diff"; then
  echo "ok   Mac and Windows HUD glyph names match (listening is Mac only)"
else
  echo "FAIL Mac and Windows HUD glyph names differ: HUDLabel (HudView.swift) and HudGlyph (DictationHud.cs), see ${out}/parity.diff"; rc=1
fi
# Regression guard: the HUD must not go back to emoji or text labels.
if grep -nE 'label\.Text|labelWithString' "${REPO}/Sources/voice-switch/MacApp.swift" "${REPO}/dotnet/VoiceSwitch.Windows/Tray/DictationHud.cs" > "${out}/text-labels.txt"; then
  echo "FAIL the HUD still draws text labels (text-labels.txt)"; rc=1
else
  echo "ok   both HUDs draw vector glyphs, not text"
fi
exit "${rc}"
