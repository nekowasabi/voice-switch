#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
skill=.claude/skills/verify-voice-input
mode=${1:-quick}
case "${mode}" in
  full|quick|doctor|model) ;;
  *) echo "usage: $0 [doctor|quick|full|model]" >&2; exit 2 ;;
esac
TLA2TOOLS_JAR=${TLA2TOOLS_JAR:-${HOME}/.cache/tla2tools-v1.7.4/tla2tools.jar}
if command -v everystate >/dev/null; then
  checker=everystate
elif command -v java >/dev/null && test -r "${TLA2TOOLS_JAR:-}"; then
  checker=tlc
else
  echo "Install everystate or set TLA2TOOLS_JAR for Java." >&2
  exit 2
fi
if [ "${mode}" != model ]; then
  for tool in python3 swift swiftc say afconvert; do
    command -v "${tool}" >/dev/null || { echo "missing ${tool}" >&2; exit 2; }
  done
  # Why: macOS's own python3 is 3.9; routes.py then died inside the triage scripts, after doctor had passed (2026-12-28).
  python3 scripts/triage_gate_eval.py --help >/dev/null || { echo "python3 cannot run the triage scripts; try: mise exec -- sh $0 ${mode}" >&2; exit 2; }
  if [ "${mode}" != doctor ]; then make build; fi
  test -x .build/release/voice-switch || { echo "run make build" >&2; exit 2; }
  git rev-parse HEAD
  [ "${mode}" != doctor ] || exit 0
fi
# macOS sets TMPDIR with a trailing slash; NSHomeDirectory() drops the double one and the HOME check below failed.
tmp=${TMPDIR:-/tmp}
out=$(mktemp -d "${tmp%/}/voice-input.XXXXXXXX")
echo "evidence=${out}"
mkdir "${out}/home"
export HOME="${out}/home" CFFIXED_USER_HOME="${out}/home" VOICE_SWITCH_DISABLE_SPEECH_CPP=1
unset TYPESAFE_API_KEY JEV_API_KEY VS_VAD_TRACE
status=0
check() {
  name=$1
  shift
  "$@" > "${out}/${name}.log" 2>&1 || status=1
  cat "${out}/${name}.log"
}
if [ "${mode}" = full ]; then
  swift -e 'import Foundation; import Speech
    let t = SpeechTranscriber(locale: Locale(identifier: "ja_JP"), preset: .transcription)
    guard NSHomeDirectory() == ProcessInfo.processInfo.environment["HOME"],
          try await AssetInventory.assetInstallationRequest(supporting: [t]) == nil
    else { print("Check isolated HOME and install Japanese Apple Speech first."); exit(2) }'
  check routes python3 -B "${skill}/routes.py" "${out}/triage"
  check audio python3 -B "${skill}/audio.py" "${out}/audio"
fi
if [ "${mode}" != model ]; then
  python3 tests/core_sources.py superwhisper-result Sources/voice-switch swiftc \
    -module-name voice_switch -package-name voice-switch "${skill}/main.swift" -o "${out}/text"
  check text "${out}/text" "${out}/recordings"
fi
cp "${skill}"/AutoRoute.* "${skill}"/AnswerReview.* "${skill}"/ProposalCounts.* "${skill}"/SendStarts.* "${out}/"
cd "${out}"
if [ "${checker}" = everystate ]; then
  check model everystate AutoRoute.tla
  check answers everystate AnswerReview.tla
  check counts everystate ProposalCounts.tla
  check starts everystate SendStarts.tla
else
  check model java -cp "${TLA2TOOLS_JAR}" tlc2.TLC AutoRoute.tla
  check answers java -cp "${TLA2TOOLS_JAR}" tlc2.TLC AnswerReview.tla
  check counts java -cp "${TLA2TOOLS_JAR}" tlc2.TLC ProposalCounts.tla
  check starts java -cp "${TLA2TOOLS_JAR}" tlc2.TLC SendStarts.tla
fi
exit "${status}"
