#!/bin/sh
# Windows half: a config.json the base commit's ConfigLoader.Load accepted is still accepted by the working tree's.
# Usage: windows.sh [base-commit]   (default as check.sh, judged on dotnet/VoiceSwitch.Windows.Core instead of Sources)
#        windows.sh --tree <root>   the working tree is the base and <root> (a copy holding dotnet/) is current; mutants.sh
# Exit 1: some input was ACCEPT before and REJECT now (named in a FAIL line). Exit 2: the check itself could not run,
# including a harness run that failed and a base side that rejects one of its own committed examples as written.
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "${dir}/../../.." && pwd)
cd "${root}"
start=$(date +%s)
dotnet=${DOTNET:-dotnet}
command -v "${dotnet}" > /dev/null 2>&1 || dotnet="${HOME}/.dotnet/dotnet"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
work=$(mktemp -d)
# Why: exit 1 means a named regression only; any other step that stops the script with 1 is the check failing, so 2.
on_exit() {
  rc=$?
  rm -r "${work}"
  if [ "${rc}" = 1 ] && [ -z "${regressed:-}" ]; then
    echo "FAIL the check stopped on a failing step, not on a regression" >&2; exit 2
  fi
  exit "${rc}"
}
trap on_exit EXIT
core=dotnet/VoiceSwitch.Windows.Core
harness=.claude/skills/verify-config-launch/harness-cs

if [ "${1:-}" = --tree ]; then
  base_root=${root}; cur_root=$(cd "${2:?--tree needs a directory}" && pwd)
  mkdir "${work}/base-examples"
  cp config.example*.json "${work}/base-examples/"
  echo "base: working tree  (current: ${cur_root})"
else
  base=${1:-}
  if [ -z "${base}" ]; then
    base=$(git merge-base HEAD origin/main 2> /dev/null) || base=$(git merge-base HEAD main)
    head=$(git rev-parse HEAD)
    dirty=$(git status --porcelain -- "${core}")
    if [ "${base}" = "${head}" ] && [ -z "${dirty}" ]; then
      base=$(git rev-parse HEAD~1)
    fi
  fi
  base=$(git rev-parse --verify "${base}^{commit}")
  subject=$(git log -1 --format='%h %s' "${base}")
  echo "base: ${subject}  (current: working tree)"
  # Why: the Core project needs the shared props and the embedded VAD model at their relative paths, so keep the layout.
  base_root=${work}/base
  mkdir "${base_root}" "${work}/base-examples"
  # Why: the base builds with the SDK its own global.json picks, not the one the candidate's pins.
  sdk_pin=; git cat-file -e "${base}:global.json" 2> /dev/null && sdk_pin=global.json
  git archive -o "${work}/base.tar" "${base}" dotnet/Directory.Build.props "${core}" Sources/voice-switch/Resources/silero_vad.onnx ${sdk_pin:+"${sdk_pin}"} || {
    echo "FAIL base ${base} lacks ${core} or what it builds from; pass a newer base" >&2; exit 2
  }
  tar -xf "${work}/base.tar" -C "${base_root}"
  for f in $(git ls-tree --name-only "${base}"); do
    case ${f} in config.example*.json) git show "${base}:${f}" > "${work}/base-examples/${f}" ;; *) ;; esac
  done
  cur_root=${root}
fi

answers() { # $1 = tree root holding dotnet/, $2 = side name; writes $work/$2.txt
  if [ "$1" != "${root}" ]; then
    # Why: the working tree's harness is built against the other tree's Core, so a harness fix reaches both sides.
    mkdir -p "$1/${harness}"
    cp "${harness}/ConfigLaunch.csproj" "${harness}/Program.cs" "$1/${harness}/"
  fi
  # Why: dotnet looks for global.json from the working directory up, so build from inside the tree being built.
  (cd "$1/${harness}" && "${dotnet}" build ConfigLaunch.csproj -c Release -o "${work}/$2-out") > "${work}/$2.log" 2>&1 || {
    echo "FAIL harness did not build against $1/${core}" >&2; cat "${work}/$2.log" >&2; exit 2
  }
  "${dotnet}" "${work}/$2-out/config-launch.dll" "${work}/in" > "${work}/$2.raw" 2>&1 || {
    echo "FAIL the $2 harness did not run (exit $?)" >&2; cat "${work}/$2.raw" >&2; exit 2
  }
  grep -E '^(ACCEPT|REJECT) ' "${work}/$2.raw" > "${work}/$2.txt" || {
    echo "FAIL the $2 harness printed no answers" >&2; exit 2
  }
  answered=$(grep -c '' "${work}/$2.txt")
  [ "${answered}" = "${total}" ] || {
    echo "FAIL the $2 harness answered for a different number of files than the ${total} given" >&2; exit 2
  }
}
mkdir "${work}/in"
python3 "${dir}/make_inputs.py" "${work}/in" "${work}/base-examples"
total=$(find "${work}/in" -name '*.json' | wc -l | tr -d ' ')
answers "${base_root}" base
# Why: a run that is not the app's (no ICU, say) rejects nearly everything on both sides and would compare equal.
for f in "${work}"/base-examples/config.example*.json; do
  name=${f##*/}.json
  [ -e "${work}/in/base-${name}" ] && name=base-${name}
  grep -qxF "ACCEPT ${name}" "${work}/base.txt" || {
    echo "FAIL the base harness rejects its own committed example ${name} as written; this run cannot judge compatibility" >&2; exit 2
  }
done
answers "${cur_root}" cur

sh "${dir}/diff_accept.sh" "${work}/base.txt" "${work}/cur.txt" > "${work}/broken"
if [ -s "${work}/broken" ]; then
  while read -r name; do
    echo "FAIL ${name}: 前のコミットでは起動できたが、今の Windows 版は設定ファイルを読めない。この設定の利用者は何も変えていないのに、トレイを起動できなくなる。" >&2
  done < "${work}/broken"
  regressed=1
  exit 1
fi
end=$(date +%s)
echo "PASS every config the base ConfigLoader accepted is still accepted (${total} inputs, $((end - start)) s)"
