#!/bin/sh
# Lint ratchet: fails on any diagnostic missing from tests/lint/<tool>-baseline.txt, and on baseline
# lines that no longer occur (delete them). A diagnostic is "path:rule:message:source line text" with
# line numbers dropped, so moving code keeps its key and editing the flagged line makes a new one.
# Lines are compared as a multiset: fixing one diagnostic and adding another never cancels out.
#   sh tests/lint/ratchet.sh            check every tool
#   sh tests/lint/ratchet.sh --update   rewrite the baselines from the current tree
# A missing tool, or a tool version other than the one in the baseline header, prints UNVERIFIED and
# continues; with CI=true it fails. Swift on another version is also compared with the merge base.
set -eu
cd "$(dirname "$0")/../.."
lint=tests/lint
update=0
[ "${1:-}" = --update ] && update=1
work=$(mktemp -d "${TMPDIR:-/tmp}/ratchet.XXXXXX")
trap 'rm -rf "$work"' EXIT
status=0

RUFF_VERSION=0.14.9
PYRIGHT_VERSION=1.1.407
SHELLCHECK_VERSION=$(sed -n 's/^shellcheck = "\(.*\)"$/\1/p' mise.toml)

unverified() { # tool reason
  if [ "${CI:-}" = true ]; then
    echo "FAIL $1: $2 (CI needs the pinned tool)"; status=1
  else
    echo "UNVERIFIED $1: $2"
  fi
}

# normalize <kind> <raw output> prints one key per diagnostic, deduplicated on path:line:col first.
normalize() {
  python3 - "$1" "$2" "${PWD}" <<'PY'
import json, re, sys
kind, raw, root = sys.argv[1], sys.argv[2], sys.argv[3] + "/"
text = open(raw, encoding="utf-8", errors="replace").read()
found = {}  # (path, line, col, message) -&gt; rule, in first-seen order
def add(path, line, col, rule, message):
    if path.startswith(root):
        path = path[len(root):]
    key = (path, int(line), int(col), " ".join(message.split()))
    # Why: Swift 6.4 sometimes repeats a warning without its [#Group] tag; keep one key, the tagged one.
    if key not in found or rule not in ("warning", "error"):
        found[key] = rule
if kind == "pyright":
    for d in json.loads(text)["generalDiagnostics"]:
        s = d["range"]["start"]
        add(d["file"], s["line"] + 1, s["character"] + 1, d.get("rule", d["severity"]), d["message"])
else:
    text = re.sub(r"\x1b\[[0-9;]*m", "", text)
    for l in text.splitlines():
        if kind == "swift":
            m = re.match(r"^(/.+?):(\d+):(\d+): (warning|error): (.*?)(?: \[#(\w+)\])?$", l)
            if m and m[1].startswith(root + "Sources/"):
                add(m[1], m[2], m[3], m[6] or m[4], m[5])
        elif kind == "ruff":
            m = re.match(r"^(.+?):(\d+):(\d+): (\S+) (?:\[\*\] )?(.*)$", l)
            if m:
                add(m[1], m[2], m[3], m[4], m[5])
        elif kind == "shellcheck":
            m = re.match(r"^(.+?):(\d+):(\d+): (\w+): (.*) \[(SC\d+)\]$", l)
            if m:
                add(m[1], m[2], m[3], m[6], m[5])
sources = {}
for (path, line, _col, message), rule in found.items():
    if path not in sources:
        try:
            sources[path] = open(path, encoding="utf-8", errors="replace").read().splitlines()
        except OSError:
            sources[path] = []
    src = sources[path]
    code = " ".join(src[line - 1].split()) if 0 < line <= len(src) else ""
    print(f"{path}:{rule}:{message}:{code}")
PY
}

# compare <tool> <version line> <raw output>
compare() {
  base=${lint}/$1-baseline.txt
  # Not piped into sort: sh has no pipefail, and a crash must not write an empty baseline.
  normalize "$1" "$3" > "${work}/$1.keys"
  LC_ALL=C sort "${work}/$1.keys" > "${work}/$1.now"
  n=$(wc -l < "${work}/$1.now")
  if [ "${update}" = 1 ]; then
    { echo "# $2"; cat "${work}/$1.now"; } > "${base}"
    echo "UPDATED ${base} ($((n)) diagnostics)"; return
  fi
  if [ ! -f "${base}" ]; then echo "FAIL $1: ${base} is missing (run with --update)"; status=1; return; fi
  want=$(sed -n 1p "${base}")
  if [ "${want}" != "# $2" ]; then
    unverified "$1" "baseline header is '${want}', this machine has '$2'; regenerate with --update on the pinned version"
    return
  fi
  sed 1d "${base}" | LC_ALL=C sort > "${work}/$1.base"
  LC_ALL=C comm -13 "${work}/$1.base" "${work}/$1.now" > "${work}/$1.new"
  LC_ALL=C comm -23 "${work}/$1.base" "${work}/$1.now" > "${work}/$1.gone"
  if [ -s "${work}/$1.new" ]; then
    echo "FAIL $1: new diagnostics (fix them; do not add them to the baseline):"; sed 's/^/  + /' "${work}/$1.new"; status=1
  fi
  if [ -s "${work}/$1.gone" ]; then
    echo "FAIL $1: fixed diagnostics still listed in ${base} (delete these lines):"; sed 's/^/  - /' "${work}/$1.gone"; status=1
  fi
  if [ ! -s "${work}/$1.new" ] && [ ! -s "${work}/$1.gone" ]; then
    echo "PASS $1 ($((n)) baseline diagnostics, none new)"
  fi
}

# swift_diagnostics <package path> <build path> <log> sets rc to the build's exit code.
# Fresh build path: an up-to-date build recompiles nothing and prints no warnings.
# Collects without -warnings-as-errors, which stops at VoiceSwitchCore before voice-switch compiles.
swift_diagnostics() {
  rc=0
  swift build --package-path "$1" --build-path "$2" -Xswiftc -strict-concurrency=complete \
      -Xswiftc -diagnostic-style=llvm -Xswiftc -no-color-diagnostics > "$3" 2>&1 || rc=$?
}

# Why: Xcode sets the Swift version, so a machine on another one only printed UNVERIFIED, and three changes met
# their strict-concurrency warnings first in CI (c7161aa, 2a20d83, f415c95). The merge base is built with this
# machine's compiler, and a diagnostic the change adds on top of it fails here.
swift_against_base() {
  base=$(git merge-base HEAD origin/main 2> /dev/null) || { echo "UNVERIFIED swift: no origin/main to compare with"; return; }
  mkdir "${work}/base"
  git archive -o "${work}/base.tar" "${base}"
  tar -xf "${work}/base.tar" -C "${work}/base"
  swift_diagnostics "${work}/base" "${work}/swift-build-base" "${work}/swift-base.log"
  if [ "${rc}" != 0 ]; then echo "UNVERIFIED swift: the merge base does not build with this compiler"; return; fi
  # cd -P: the compiler prints physical paths, and normalize strips the current directory from them.
  (cd -P "${work}/base" && normalize swift "${work}/swift-base.log") > "${work}/swift-base.keys"
  LC_ALL=C sort "${work}/swift-base.keys" > "${work}/swift.base"
  LC_ALL=C comm -13 "${work}/swift.base" "${work}/swift.now" > "${work}/swift.added"
  if [ -s "${work}/swift.added" ]; then
    echo "FAIL swift: this change adds diagnostics (against the merge base, with this machine's compiler; fix them):"
    sed 's/^/  + /' "${work}/swift.added"; status=1
  else
    echo "PASS swift against the merge base (this machine's compiler; CI checks the pinned version)"
  fi
}

swift_lint() {
  command -v swift > /dev/null || { unverified swift "swift not found"; return; }
  swift --version > "${work}/swift.version" 2>&1
  ver=$(grep -m 1 'Swift version' "${work}/swift.version")
  swift_diagnostics . "${work}/swift-build" "${work}/swift.log"
  if [ "${rc}" != 0 ]; then
    echo "FAIL swift: swift build failed"; if ! grep -E ': error: ' "${work}/swift.log"; then tail -n 30 "${work}/swift.log"; fi
    status=1; return
  fi
  compare swift "${ver}" "${work}/swift.log"
  want=$(sed -n 1p "${lint}/swift-baseline.txt")
  if [ "${update}" = 0 ] && [ "${CI:-}" != true ] && [ "${want}" != "# ${ver}" ]; then swift_against_base; fi
}

python_lint() {
  command -v uvx > /dev/null || { unverified ruff "uvx not found"; unverified pyright "uvx not found"; return; }
  if uvx "ruff@${RUFF_VERSION}" --version > /dev/null 2>&1; then
    rc=0
    uvx "ruff@${RUFF_VERSION}" check --isolated --no-cache --select ALL --target-version py312 --output-format concise \
      scripts/*.py scripts/memo-import scripts/memo-inbox-add > "${work}/ruff.log" 2> /dev/null || rc=$?
    if [ "${rc}" -gt 1 ]; then echo "FAIL ruff: exit ${rc}"; status=1; else compare ruff "ruff ${RUFF_VERSION}" "${work}/ruff.log"; fi
  else
    unverified ruff "uvx could not fetch ruff ${RUFF_VERSION}"
  fi
  if uvx --from "pyright==${PYRIGHT_VERSION}" pyright --version > /dev/null 2>&1; then
    rc=0
    uvx --from "pyright==${PYRIGHT_VERSION}" pyright -p "${PWD}/${lint}/pyrightconfig.json" --outputjson \
      scripts/*.py scripts/memo-import scripts/memo-inbox-add > "${work}/pyright.json" 2> /dev/null || rc=$?
    if [ "${rc}" -gt 1 ]; then echo "FAIL pyright: exit ${rc}"; status=1; else compare pyright "pyright ${PYRIGHT_VERSION}" "${work}/pyright.json"; fi
  else
    unverified pyright "uvx could not fetch pyright ${PYRIGHT_VERSION}"
  fi
}

shell_lint() {
  command -v shellcheck > /dev/null || { unverified shellcheck "shellcheck not found"; return; }
  have=$(shellcheck --version | sed -n 's/^version: //p')
  # git pathspec * also matches /, so nested run.sh files are included.
  git ls-files 'tests/*.sh' '.claude/skills/verify-*/*.sh' 'scripts/*.sh' scripts/mail-send > "${work}/shell.files"
  set --
  while IFS= read -r f; do set -- "$@" "${f}"; done < "${work}/shell.files"
  rc=0
  shellcheck -f gcc -o all "$@" > "${work}/shellcheck.log" 2>&1 || rc=$?
  if [ "${rc}" -gt 1 ]; then echo "FAIL shellcheck: exit ${rc}"; status=1; return; fi
  compare shellcheck "shellcheck ${have}" "${work}/shellcheck.log"
  [ "${have}" = "${SHELLCHECK_VERSION}" ] || unverified shellcheck "pinned ${SHELLCHECK_VERSION}, have ${have}"
}

swift_lint
python_lint
shell_lint
exit "${status}"
