#!/bin/sh
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
jar=${TLA2TOOLS_JAR:-${HOME}/.cache/tla2tools-v1.7.4/tla2tools.jar}
cd "${work}"
for model in Preserve Recording Recovery Busy; do
  cp "${dir}/${model}.tla" "${dir}/${model}.cfg" .
  if command -v everystate >/dev/null; then
    everystate "${model}.tla"
  else
    test -r "${jar}" || { echo "Install everystate or set TLA2TOOLS_JAR." >&2; exit 2; }
    java -cp "${jar}" tlc2.TLC "${model}.tla"
  fi
done
