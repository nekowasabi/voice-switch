#!/bin/sh
# Before a PR: break Config.swift in a temp copy on purpose and expect check.sh's comparison to catch each break.
# The mutant is the "current" side; the unmutated working tree is the base. Usage: mutants.sh
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$dir/../../.." && pwd)
cd "$root"
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT

build() { # $1 = source dir, $2 = output binary
  python3 tests/core_sources.py config-launch "$1" swiftc -module-name voice_switch -package-name voice-switch \
    "$dir/harness/main.swift" -o "$2" > "$2.log" 2>&1 || { echo "FAIL harness did not compile against $1" >&2; cat "$2.log" >&2; return 1; }
}
mkdir "$work/in" "$work/tree"
for f in $(python3 tests/core_sources.py config-launch Sources/voice-switch echo); do cp "$f" "$work/tree/"; done
python3 "$dir/make_inputs.py" "$work/in" 2>/dev/null
build "$work/tree" "$work/base-h"
"$work/base-h" "$work/in" | grep -E '^(ACCEPT|REJECT) ' | sort > "$work/base.txt"

status=0
n=0
# mutant <name> <file> <old text> <new text>: replace <old> exactly once in a copy of the tree, then compare.
mutant() {
  n=$((n + 1)); m="$work/m$n"; mkdir "$m"; cp "$work"/tree/*.swift "$m/"
  python3 - "$m/$2" "$3" "$4" <<'PY' || { echo "FAIL $1: the text to mutate was not found exactly once in $2 (the source moved; update mutants.sh)"; status=1; return; }
import sys
path, old, new = sys.argv[1:]
s = open(path, encoding="utf-8").read()
if s.count(old) != 1:
    sys.exit(1)
open(path, "w", encoding="utf-8").write(s.replace(old, new))
PY
  build "$m" "$m-h" || { echo "FAIL $1: the mutant did not compile (not a valid mutant)"; status=1; return; }
  "$m-h" "$work/in" | grep -E '^(ACCEPT|REJECT) ' | sort > "$m.txt"
  caught=$(sh "$dir/diff_accept.sh" "$work/base.txt" "$m.txt" | wc -l | tr -d ' ')
  if [ "$caught" -gt 0 ]; then echo "PASS $1: caught"; else echo "FAIL $1: no input was ACCEPT before and REJECT after"; status=1; fi
}

mutant "optional key becomes required (MacOSActions.stickyTarget, synthesized decoder)" Config.swift \
  'public var stickyTarget: Bool?' 'public var stickyTarget: Bool'
mutant "optional key becomes required (hangoverMs checked in ConfigFile.load)" Config.swift \
  'config.applyDefaultStopWords()' 'if config.hangoverMs == nil { throw NSError(domain: "mutant", code: 1) }; config.applyDefaultStopWords()'
mutant "range check tightened (endSilenceMs above 2000 rejected in ConfigFile.load)" Config.swift \
  'config.applyDefaultStopWords()' 'if (config.dictation?.endSilenceMs ?? 0) > 2000 { throw NSError(domain: "mutant", code: 1) }; config.applyDefaultStopWords()'
mutant "range check tightened (noWakeWord followupMs 1000...5000)" WakeSafety.swift \
  '(1000...30000).contains(followupMs ?? 8000)' '(1000...5000).contains(followupMs ?? 8000)'

# Windows: the working tree's ConfigLoader is the base and a mutated copy of dotnet/VoiceSwitch.Windows.Core is current.
git ls-files global.json dotnet/Directory.Build.props dotnet/VoiceSwitch.Windows.Core Sources/voice-switch/Resources/silero_vad.onnx > "${work}/cs.files"
cs_mutant() { # cs_mutant <name> <old text> <new text>: replace <old> exactly once in VoiceSwitchConfig.cs, expect windows.sh to exit 1 naming an input.
  n=$((n + 1)); m="${work}/cs${n}"
  while IFS= read -r f; do mkdir -p "${m}/${f%/*}"; cp "${f}" "${m}/${f}"; done < "${work}/cs.files"
  python3 -c 'import sys; p, o, w = sys.argv[1:]; s = open(p, encoding="utf-8").read(); sys.exit(1) if s.count(o) != 1 else open(p, "w", encoding="utf-8").write(s.replace(o, w))' \
    "${m}/dotnet/VoiceSwitch.Windows.Core/VoiceSwitchConfig.cs" "$2" "$3" || {
    echo "FAIL $1: the text to mutate was not found exactly once in VoiceSwitchConfig.cs (update mutants.sh)"; status=1; return
  }
  rc=0; sh "${dir}/windows.sh" --tree "${m}" > "${m}.log" 2>&1 || rc=$?
  # Why: only exit 1 with a FAIL line naming an input is a caught break; a harness that failed to run proves nothing.
  if [ "${rc}" = 1 ] && grep -Eq '^FAIL [^ ]+\.json: ' "${m}.log"; then
    echo "PASS $1: caught"
  elif [ "${rc}" = 0 ]; then
    echo "FAIL $1: no input was ACCEPT before and REJECT after"; status=1
  else
    echo "FAIL $1: windows.sh could not run (exit ${rc})"; cat "${m}.log"; status=1
  fi
}
cs_mutant "optional key becomes required (hangoverMs checked in ConfigLoader.Validate)" \
  'if (string.IsNullOrWhiteSpace(config.Command))' \
  'if (config.HangoverMs is null) { throw new InvalidDataException("mutant"); } if (string.IsNullOrWhiteSpace(config.Command))'
cs_mutant "trailing commas no longer read (AllowTrailingCommas off in ConfigLoader)" \
  'AllowTrailingCommas = true,' 'AllowTrailingCommas = false,'
exit $status
