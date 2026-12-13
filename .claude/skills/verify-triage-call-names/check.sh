#!/bin/sh
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
if command -v everystate >/dev/null; then
  exec everystate "${dir}/NamedRoute.tla"
fi
jar=${TLA2TOOLS_JAR:-${HOME}/.cache/tla2tools-v1.7.4/tla2tools.jar}
test -r "${jar}" || { echo "Install everystate or set TLA2TOOLS_JAR." >&2; exit 2; }
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
cp "${dir}/NamedRoute.tla" "${dir}/NamedRoute.cfg" "${work}/"
cd "${work}"
java -cp "${jar}" tlc2.TLC NamedRoute.tla
