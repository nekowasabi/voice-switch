#!/usr/bin/env python3
"""Merge gate: may the change between <base-ref> and HEAD merge without the human?

usage: python3 tests/merge_gate.py <base-ref>
Prints one line and exits 0 for "auto: <why>", 1 for "human: <reason>; <reason>...".
The change is the commits from merge-base(<base-ref>, HEAD) to HEAD, so a base that moved on is not counted.
Production and check paths come from tests/diff_rules.sh, which this script also runs, so the two never drift.
Fails closed: anything it cannot judge prints "human".
Not judged here: CI results and an up-to-date branch (branch protection requires "check" and "windows").
"""

from __future__ import annotations

import ast
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DIFF_RULES = "tests/diff_rules.sh"
REGISTRY = "tests/boundary_entries.py"


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def shared_pattern(text: str, name: str) -> re.Pattern[str]:
    """The ERE that tests/diff_rules.sh assigns to <name>= (plain ERE, so Python reads it the same)."""
    m = re.search(rf"^{name}='([^']+)'$", text, re.MULTILINE)
    if m is None:
        raise ValueError(f"{DIFF_RULES} has no {name}= line")
    return re.compile(m[1])


@dataclass(frozen=True)
class Change:
    """One file in the net diff base..HEAD."""

    status: str  # A, M, D or T from --name-status --no-renames: a rename is a D plus an A
    path: str
    added: int  # lines added (--numstat); 0 for a binary file


def changes(base: str) -> list[Change]:
    fields = git("diff", "--name-status", "--no-renames", "-z", base, "HEAD").split("\0")
    added: dict[str, int] = {}
    for entry in git("diff", "--numstat", "--no-renames", "-z", base, "HEAD").split("\0"):
        if entry:
            plus, _minus, path = entry.split("\t", 2)
            added[path] = int(plus) if plus.isdigit() else 0
    return [Change(fields[i][0], fields[i + 1], added.get(fields[i + 1], 0)) for i in range(0, len(fields) - 1, 2)]


BASELINE_GLOB = "tests/lint/*-baseline.txt)"  # the case pattern in diff_rules.sh that lets a baseline lose lines
BASELINE = re.compile(r"^tests/lint/[^/]*-baseline\.txt$")
DEPENDENCY = re.compile(r"(^|/)(Package\.swift|Package\.resolved|[^/]*\.csproj|Directory\.Build\.props)$|^Vendor/|^\.github/")
RULE_DOC = re.compile(r"^docs/renewal-[^/]*/|(^|/)CLAUDE\.md$")

def file_rules() -> list[tuple[str, Callable[[Change], bool]]]:
    """Each rule: the reason shown to the human, and which changed files trigger it."""
    text = (ROOT / DIFF_RULES).read_text(encoding="utf-8")
    if BASELINE_GLOB not in text:
        raise ValueError(f"{DIFF_RULES} no longer has the case {BASELINE_GLOB}; update BASELINE here to match")
    check = shared_pattern(text, "check_re")
    return [
        ("existing check file modified or deleted", lambda c: c.status != "A" and bool(check.match(c.path)) and not BASELINE.match(c.path)),
        ("lint baseline gains lines", lambda c: bool(BASELINE.match(c.path)) and c.added > 0),
        ("dependency or CI surface changed", lambda c: bool(DEPENDENCY.search(c.path))),
        ("rule document changed (docs/renewal-*, CLAUDE.md)", lambda c: bool(RULE_DOC.search(c.path))),
    ]


def registries(source: str) -> dict[str, object]:
    """Top-level NAME = {...} literals of tests/boundary_entries.py."""
    found: dict[str, object] = {}
    for node in ast.parse(source).body:
        if isinstance(node, ast.Assign) and isinstance(node.value, ast.Dict):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    found[target.id] = ast.literal_eval(node.value)
    return found


def registry_at(rev: str) -> dict[str, object]:
    if not git("ls-tree", "--name-only", rev, "--", REGISTRY).strip():
        return {}
    return registries(git("show", f"{rev}:{REGISTRY}"))


def reasons(base: str) -> tuple[list[str], int]:
    """Every reason the human must look, and how many files changed."""
    found: list[str] = []
    changed = changes(base)
    for reason, hit in file_rules():
        if paths := [c.path for c in changed if hit(c)]:
            found.append(f"{reason} ({', '.join(paths)})")
    before, after = registry_at(base), registry_at("HEAD")
    if names := sorted(n for n in before.keys() | after.keys() if before.get(n) != after.get(n)):
        found.append(f"boundary registry changed ({REGISTRY}: {', '.join(names)})")
    run = subprocess.run(["sh", DIFF_RULES, base], cwd=ROOT, capture_output=True, text=True, check=False)
    if run.returncode != 0:
        fails = [line for line in run.stdout.splitlines() if line.startswith("FAIL")] or [f"exit {run.returncode}"]
        found.append(f"diff_rules fails ({' / '.join(fails)})")
    return found, len(changed)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("human: usage: python3 tests/merge_gate.py <base-ref>")
        return 1
    try:
        base = git("merge-base", argv[1], "HEAD").strip()
        found, count = reasons(base)
    except Exception as e:  # fail closed: any error is a human verdict, never a traceback without one
        print(f"human: merge gate could not judge ({type(e).__name__}: {e})")
        return 1
    if found:
        print("human: " + "; ".join(found))
        return 1
    print(f"auto: {count} files changed, no check, baseline, dependency, CI, rule or registry change; diff_rules passes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
