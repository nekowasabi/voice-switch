#!/bin/sh
# 前のコミットで起動できた設定ファイルが、今のコードでも起動できるかを見る。
# Usage: check.sh [base-commit]   (default: merge-base with origin/main, else main; HEAD~1 when that would compare HEAD with itself)
set -eu
dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$dir/../../.." && pwd)
cd "$root"
start=$(date +%s)

base=${1:-}
if [ -z "$base" ]; then
  # Why: nothing updates the local main in a worktree, so it was 22 commits behind (2027-01-02).
  base=$(git merge-base HEAD origin/main 2>/dev/null) || base=$(git merge-base HEAD main)
  if [ "$base" = "$(git rev-parse HEAD)" ] && [ -z "$(git status --porcelain -- Sources)" ]; then
    base=$(git rev-parse HEAD~1)
  fi
fi
base=$(git rev-parse --verify "$base^{commit}")
echo "base: $(git log -1 --format='%h %s' "$base")  (current: working tree)"

work=$(mktemp -d)
trap 'rm -r "$work"' EXIT

# Why: each side is built from its own commit's harness file list, so moving a type to a new file is not a break.
base_list="$work/base_core_sources.py"
if git show "$base:tests/core_sources.py" > "$base_list" 2>/dev/null &&
  files=$(python3 "$base_list" config-launch Sources/voice-switch echo 2>/dev/null) && [ -n "$files" ]; then
  :
else
  echo "note: base has no config-launch list in tests/core_sources.py; using the working tree's list for the base"
  base_list=tests/core_sources.py
  files=$(python3 "$base_list" config-launch Sources/voice-switch echo)
  [ -n "$files" ] || { echo "FAIL tests/core_sources.py config-launch lists no files" >&2; exit 1; }
fi
mkdir "$work/base-src"
for f in $files; do
  git show "$base:$f" > "$work/base-src/$(basename "$f")" 2>/dev/null || {
    echo "FAIL base $base has no $f, which the harness needs. Pass an older or newer base, or update the harness inputs in tests/core_sources.py." >&2
    exit 1
  }
done

build() { # $1 = core_sources.py to list the inputs, $2 = source dir, $3 = output binary
  python3 "$1" config-launch "$2" swiftc -module-name voice_switch -package-name voice-switch \
    "$dir/harness/main.swift" -o "$3" > "$3.log" 2>&1 || { echo "FAIL harness did not compile against $2" >&2; cat "$3.log" >&2; return 1; }
}
build "$base_list" "$work/base-src" "$work/base-h" & p1=$!
build tests/core_sources.py Sources/voice-switch "$work/cur-h" & p2=$!
wait $p1 && wait $p2

# Why: inputs are the union of the base's and the current examples, so an example deleted here is still checked.
mkdir "$work/in" "$work/base-examples"
for f in $(git ls-tree --name-only "$base"); do
  case $f in config.example*.json) git show "$base:$f" > "$work/base-examples/$f" ;; esac
done
python3 "$dir/make_inputs.py" "$work/in" "$work/base-examples"
total=$(ls "$work/in" | wc -l | tr -d ' ')
for side in base cur; do
  "$work/$side-h" "$work/in" | grep -E '^(ACCEPT|REJECT) ' | sort > "$work/$side.txt" || true
  [ "$(wc -l < "$work/$side.txt" | tr -d ' ')" = "$total" ] || { echo "FAIL the $side harness answered for a different number of files than the $total given" >&2; exit 1; }
done
sh "$dir/diff_accept.sh" "$work/base.txt" "$work/cur.txt" > "$work/broken"
if [ -s "$work/broken" ]; then
  while read -r name; do
    echo "FAIL $name: 前のコミットでは起動できたが、今のコードでは設定ファイルを読めない。この設定の利用者は何も変えていないのに、アプリを起動できなくなる。" >&2
  done < "$work/broken"
  exit 1
fi
echo "PASS every config the base accepted is still accepted ($total inputs from the committed examples)"

mkdir "$work/reload"
"$work/cur-h" --reload "$work/reload"

# TLA+ model: Design (Gate = TRUE) must pass, Mutant (Gate = FALSE) must fail.
ver=v1.7.4
sha=936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88
jar="$HOME/.cache/tla2tools-$ver/tla2tools.jar"
[ -f "$jar" ] || gh release download -R tlaplus/tlaplus "$ver" -p tla2tools.jar -D "$(dirname "$jar")"
shasum -a 256 -c - <<EOF >/dev/null
$sha  $jar
EOF
cp "$dir/ConfigLaunch.tla" "$dir/Design.cfg" "$dir/Mutant.cfg" "$work/"
tlc() { (cd "$work" && java -XX:+UseParallelGC -cp "$jar" tlc2.TLC -workers auto -config "$1.cfg" ConfigLaunch.tla); }
echo "== Design =="; tlc Design || { echo "FAIL ConfigLaunch Design should pass" >&2; exit 1; }
echo "== Mutant =="
if tlc Mutant > "$work/mutant.log" 2>&1; then echo "FAIL ConfigLaunch Mutant should fail, but passed" >&2; exit 1; fi
grep -q 'Invariant NoLockout is violated' "$work/mutant.log" || { cat "$work/mutant.log" >&2; echo "FAIL Mutant failed for a reason other than NoLockout" >&2; exit 1; }
echo "PASS Mutant is rejected by NoLockout, as designed"
echo "PASS config launch compat ($(( $(date +%s) - start )) s)"
