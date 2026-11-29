#!/usr/bin/env python3
"""Merge gate: may the change between <base-ref> and HEAD merge without the human?

usage: python3 tests/merge_gate.py <base-ref>   (run inside the repository to judge)
Prints one line and exits 0 for "auto: <why>", 1 for "human: <reason>; <reason>...".
The change is the commits from merge-base(<base-ref>, HEAD) to HEAD, so a base that moved on is not counted.
The rules (this file, and the tests/diff_rules.sh next to it, which it reads and runs) come from this script's
own directory, and the repository from the current directory: CI runs the base branch's copies on the PR.
Fails closed: anything it cannot read with certainty prints "human".
Not judged here: CI results and an up-to-date branch (branch protection requires "check" and "windows").
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess
import sys

DIFF_RULES = Path(__file__).resolve().parent / "diff_rules.sh"
# Why: a change to the judge is never judged by the changed copy, so these are human by path, not via check_re.
JUDGE = frozenset({"tests/merge_gate.py", "tests/diff_rules.sh", "tests/boundary_entries.py", "tests/swift_scopes.py"})
UNVERIFIED = "tests/no-verification.txt"
# Why: a caller's GIT_DIR, GIT_CONFIG_COUNT or GIT_EXTERNAL_DIFF would point git at another repo or hide lines.
ENV = {**{k: v for k, v in os.environ.items() if not k.startswith("GIT_")}, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull}
# No --text: numstat must keep saying "-" for a file git will not read as text, which is then human.
DIFF = ("diff", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames", "-z")


def git(*args: str) -> str:
    run = subprocess.run(["git", *args], env=ENV, capture_output=True, text=True, check=False)
    if run.returncode != 0:
        raise RuntimeError(f"git {args[0]} exited {run.returncode}: {run.stderr.strip()}")
    return run.stdout


def shared_pattern(text: str, name: str) -> re.Pattern[str]:
    """The ERE that tests/diff_rules.sh assigns to <name>= (plain ERE, so Python reads it the same)."""
    m = re.search(rf"^{name}='([^']+)'$", text, re.MULTILINE)
    if m is None:
        raise ValueError(f"{DIFF_RULES.name} has no {name}= line")
    return re.compile(m[1])


@dataclass(frozen=True)
class Change:
    """One file in the net diff base..HEAD."""

    status: str  # A, M, D or T from --name-status --no-renames: a rename is a D plus an A
    path: str
    added: int | None  # lines added (--numstat); None when git reports the file as binary


def changes(base: str) -> list[Change]:
    fields = git(*DIFF, "--name-status", base, "HEAD").split("\0")
    if fields.pop() != "" or len(fields) % 2:
        raise ValueError("unreadable git diff --name-status output")
    added: dict[str, int | None] = {}
    for entry in filter(None, git(*DIFF, "--numstat", base, "HEAD").split("\0")):
        plus, _minus, path = entry.split("\t", 2)
        added[path] = int(plus) if plus.isdigit() else None
    found = [Change(status, path, added.get(path)) for status, path in zip(fields[::2], fields[1::2], strict=True)]
    if unread := [f"{c.status} {c.path}" for c in found if c.status not in "AMDT" or len(c.status) != 1 or c.path not in added]:
        raise ValueError(f"git diff entries without a status or line count: {', '.join(unread)}")
    return found


def unverified(base: str) -> frozenset[str]:
    """Every path listed in tests/no-verification.txt at base, whatever its note says."""
    if not git("ls-tree", "--name-only", base, "--", UNVERIFIED).strip():
        return frozenset()
    lines = git("show", f"{base}:{UNVERIFIED}").splitlines()
    return frozenset(line.split()[0] for line in lines if line.strip() and not line.startswith("#"))


BASELINE_GLOB = "tests/lint/*-baseline.txt)"  # the case pattern in diff_rules.sh that lets a baseline lose lines
BASELINE = re.compile(r"^tests/lint/[^/]*-baseline\.txt$")
DEPENDENCY = re.compile(
    r"(^|/)(Package\.swift|Package\.resolved|[^/]*\.csproj|[^/]*\.props|[^/]*\.targets|global\.json|(?i:nuget\.config)|\.gitmodules)$"
    r"|^Vendor/|^\.github/"
)
TOOLING = re.compile(
    r"(^|/)(\.gitattributes|\.?ruff\.toml|pyproject\.toml|setup\.cfg|pyrightconfig\.json|mypy\.ini|\.swiftlint\.yml|\.swiftformat"
    r"|\.swift-format|\.editorconfig|\.?shellcheckrc)$|^\.githooks/|^tests/lint/"
)
RESOURCE = re.compile(r"(^|/)Resources/|\.onnx$")  # Package.swift .copy("Resources/...") and the csproj embed the model
RULE_DOC = re.compile(r"^docs/renewal-[^/]*/|(^|/)(CLAUDE|AGENTS)\.md$")


def shadows_stdlib(c: Change) -> bool:
    """A new tests/ast.py is imported instead of the standard ast by every script in its directory."""
    p = Path(c.path)
    return c.status == "A" and p.suffix == ".py" and (p.parent.name if p.name == "__init__.py" else p.stem) in sys.stdlib_module_names


def file_rules(base: str) -> list[tuple[str, Callable[[Change], bool]]]:
    """Each rule: the reason shown to the human, and which changed files trigger it."""
    text = DIFF_RULES.read_text(encoding="utf-8")
    if BASELINE_GLOB not in text:
        raise ValueError(f"{DIFF_RULES.name} no longer has the case {BASELINE_GLOB}; update BASELINE here to match")
    check = shared_pattern(text, "check_re")
    listed = unverified(base)
    return [
        ("merge gate or its inputs changed", lambda c: c.path in JUDGE),
        ("existing check file modified or deleted", lambda c: c.status != "A" and bool(check.match(c.path)) and not BASELINE.match(c.path)),
        ("lint baseline gains lines, is deleted or changes type", lambda c: bool(BASELINE.match(c.path)) and (c.status != "M" or c.added != 0)),
        ("binary change", lambda c: c.added is None),
        ("dependency, build or CI surface changed", lambda c: bool(DEPENDENCY.search(c.path))),
        ("lint, type checker, git or hook config changed", lambda c: bool(TOOLING.search(c.path)) and not BASELINE.match(c.path)),
        ("committed model or resource changed", lambda c: bool(RESOURCE.search(c.path))),
        ("rule document changed (docs/renewal-*, CLAUDE.md, AGENTS.md)", lambda c: bool(RULE_DOC.search(c.path))),
        (f"unverified source touched ({UNVERIFIED})", lambda c: c.path in listed),
        ("new Python file shadows a standard library module", shadows_stdlib),
    ]


def reasons(base: str) -> tuple[list[str], int]:
    """Every reason the human must look, and how many files changed."""
    found: list[str] = []
    changed = changes(base)
    for reason, hit in file_rules(base):
        if paths := [c.path for c in changed if hit(c)]:
            found.append(f"{reason} ({', '.join(paths)})")
    # Why: diff_rules.sh reads the working tree too; tracked edits not in HEAD would make the two judge different trees.
    if dirty := git("status", "--porcelain", "--untracked-files=no", "-z").split("\0")[:-1]:
        found.append(f"tracked files differ from HEAD ({', '.join(entry[3:] for entry in dirty)})")
    run = subprocess.run(["sh", str(DIFF_RULES), base], env=ENV, capture_output=True, text=True, check=False)
    lines = run.stdout.splitlines()
    if run.returncode != 0 or not any(line.startswith("PASS diff rules") for line in lines):
        stderr = run.stderr.strip().splitlines()
        fails = [line for line in lines if line.startswith("FAIL")] or [f"exit {run.returncode}: {stderr[-1] if stderr else 'no PASS line'}"]
        found.append(f"diff_rules fails ({' / '.join(fails)})")
    return found, len(changed)


def one_line(text: str) -> str:
    """Escape backslashes, control characters and Unicode line breaks, so the verdict stays one line."""
    return re.sub(r"[\\\x00-\x1f\x7f-\x9f\u2028\u2029]", lambda m: m[0].encode("unicode_escape").decode("ascii"), text)


def verdict(argv: list[str]) -> tuple[int, str]:
    if len(argv) != 2:
        return 1, "human: usage: python3 tests/merge_gate.py <base-ref>"
    try:
        os.chdir(git("rev-parse", "--show-toplevel").strip())
        base = git("merge-base", argv[1], "HEAD").strip()
        found, count = reasons(base)
    except Exception as e:  # fail closed: any error is a human verdict, never a traceback without one
        return 1, f"human: merge gate could not judge ({type(e).__name__}: {e})"
    if found:
        return 1, "human: " + "; ".join(found)
    return 0, f"auto: {count} files changed, no check, baseline, binary, dependency, tooling, resource, rule or unverified change; diff_rules passes"


def main(argv: list[str]) -> int:
    code, line = verdict(argv)
    print(one_line(line))
    return code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
