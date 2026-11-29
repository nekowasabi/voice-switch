#!/bin/sh
# Windows half: a config.json the base commit's ConfigLoader.Load accepted is still accepted by the working tree's.
# Usage: windows.sh [base-commit]   (default as check.sh, judged on dotnet/VoiceSwitch.Windows.Core instead of Sources)
#        windows.sh --tree <root>   the working tree is the base and <root> (a copy holding dotnet/) is current; mutants.sh
# Exit 1: some input was ACCEPT before and REJECT now. Exit 2: the check itself could not run.
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "${dir}/../../.." && pwd)
cd "${root}"
start=$(date +%s)
dotnet=${DOTNET:-dotnet}
command -v "${dotnet}" > /dev/null 2>&1 || dotnet="${HOME}/.dotnet/dotnet"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
work=$(mktemp -d)
trap 'rm -r "${work}"' EXIT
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
    base=$(git merge-base HEAD main)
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
  git archive -o "${work}/base.tar" "${base}" dotnet/Directory.Build.props "${core}" Sources/voice-switch/Resources/silero_vad.onnx || {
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
  "${dotnet}" build "$1/${harness}/ConfigLaunch.csproj" -c Release -o "${work}/$2-out" > "${work}/$2.log" 2>&1 || {
    echo "FAIL harness did not build against $1/${core}" >&2; cat "${work}/$2.log" >&2; exit 2
  }
  "${dotnet}" "${work}/$2-out/config-launch.dll" "${work}/in" > "${work}/$2.raw"
  grep -E '^(ACCEPT|REJECT) ' "${work}/$2.raw" > "${work}/$2.txt" || {
    echo "FAIL the $2 harness printed no answers" >&2; exit 2
  }
  answered=$(grep -c '' "${work}/$2.txt")
  [ "${answered}" = "${total}" ] || {
    echo "FAIL the $2 harness answered for a different number of files than the ${total} given" >&2; exit 2
  }
}
mkdir "${work}/in"
python3 "${dir}/make_inputs.py" "${work}/in" "${work}/base-examples" 2> /dev/null
total=$(find "${work}/in" -name '*.json' | wc -l | tr -d ' ')
answers "${base_root}" base
answers "${cur_root}" cur

sh "${dir}/diff_accept.sh" "${work}/base.txt" "${work}/cur.txt" > "${work}/broken"
if [ -s "${work}/broken" ]; then
  while read -r name; do
    echo "FAIL ${name}: 前のコミットでは起動できたが、今の Windows 版は設定ファイルを読めない。この設定の利用者は何も変えていないのに、トレイを起動できなくなる。" >&2
  done < "${work}/broken"
  exit 1
fi
end=$(date +%s)
echo "PASS every config the base ConfigLoader accepted is still accepted (${total} inputs, $((end - start)) s)"
