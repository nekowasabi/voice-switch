"""Check docs/renewal-2026-11-29/boundaries.md against the tree, so the boundary list cannot drift from the code.

usage: python3 tests/boundary_list.py [--root DIR]   (default: this repository; the doc is DOC under DIR)

Scope: this guards against careless drift (a check unregistered, renamed or made build-only, a list row lost), not
a hostile edit. It promises that each listed check is invoked as written, not that the check guards its boundary.

What runs is read once into Runs, by narrow rules and without following text that only names a path:
  - tests/check.sh: a line that starts with step or model (column 0); the label, then the command. The command
    runs a path when it is sh/bash/python3 SCRIPT (SCRIPT first: sh -n SCRIPT or python3 -m ... do not run it)
    or the unittest discover below. A command does not run after false or exit, nor before a true joined by
    || or ; (the true hides its exit code).
    model lines run with CHECK_FULL=1 only (pre-push sets it, CI does not).
  - .github/workflows/*.yml whose on: lists pull_request (see triggers for the forms read; others fail closed):
    the non-comment lines of run: values, of steps and jobs without if: or continue-on-error:, up to a line that
    runs exit or return. sh/bash/python SCRIPT and dotnet run --project P run a path; dotnet build does not.
  - tests/test_*.py run through the check.sh step python3 -m unittest discover -s tests -p 'test_*.py', which must exist.
  - a .cs under the Windows test project runs when CI dotnet-runs that project and the file is its Program.cs or
    declares a class the runner list in Program.cs (var tests = ... };) calls as Class.Method(...) or passes as
    ("name", Class.Method); nameof(Class.Method) does not count.
  - a .claude/skills/verify-* folder runs when a script inside it runs.
Then the doc fails when
  (a) a backticked path does not exist,
  (b) a guard does not run as written: not run at all, run only by a model line without （CHECK_FULL）, or marked
      （CHECK_FULL） while every change runs it,
  (c) an entry names no file or function (C#: Type.Method with Method inside Type's body), or a row names none,
  (d) a top-level bullet under "## 既知の問題" lacks 済み（#PR） or 未解決（what is left）, a 済み PR is neither a
      "Merge pull request #N" in git history, a first-parent subject ending in (#N) (a squash merge), nor
      BOUNDARY_LIST_PR (CI sets it to the PR's own number; outside CI an unmerged number prints UNVERIFIED instead
      of failing), or a non-blank line of that section is not a top-level "- " bullet,
  (e) a manual check is run by check.sh or CI,
  (f) the table has another shape: ids 1..8 once each in order, the header's column count, no empty cell, the
      separator row with the header's column count, no column name twice, not inside an HTML comment, no table
      line after the rows end,
  (g) a check or entry cell holds text outside its backticked items (items are joined with 、).
"""

import argparse
import ast
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
from typing import NamedTuple

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boundary_entries as entries  # the Swift scope scanner is reused, not copied

REPO = Path(__file__).resolve().parents[1]
DOC = "docs/renewal-2026-11-29/boundaries.md"
COLUMNS = ("型にする入口", "守る検査", "手で走らせる検査")
IDS = [str(n) for n in range(1, 9)]
ISSUES = "## 既知の問題"
STATUS = re.compile(r"- (?:済み（(#\d+(?:・#\d+)*)）|未解決（[^）]+）)")
SEPARATOR = re.compile(r"\|(?:\s*:?-+:?\s*\|)+")
ITEM = re.compile(r"\x60([^\x60]+)\x60")
GUARD_ITEM = re.compile(r"\x60([^\x60]+)\x60(（CHECK_FULL）)?")
RUNNER = "dotnet/VoiceSwitch.Windows.Tests/Program.cs"
RUNNER_PROJECT = "dotnet/VoiceSwitch.Windows.Tests/VoiceSwitch.Windows.Tests.csproj"
DISCOVER = ["-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"]
OPERATORS = {"&&", "||", ";", "|", "&", ";;"}
KEYWORDS = {"then", "do", "else", "if", "while", "until", "!"}


class Runs(NamedTuple):
    step: frozenset[str]  # run by every change: a check.sh step, a CI run line, or the discover step
    model: frozenset[str]  # run by a check.sh model line (CHECK_FULL=1)
    discover: bool
    registered: frozenset[str]  # classes the Windows runner list calls


def segments(line: str) -> list[list[str]]:
    """Simple commands of one shell line that run and decide its exit code, in order.

    Nothing after false (false && x), nothing after exit or return (which end the list, so a caller can stop
    the run: value there), and nothing before a true joined by || or ; (the true hides their exit code).
    """
    lexer = shlex.shlex(line, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    lexer.commenters = "#"
    try:
        tokens = list(lexer)
    except ValueError:
        return []
    out, current, joined_by = [], [], ";"
    for token in [*tokens, ";"]:
        if token in OPERATORS:
            while current and (current[0] in KEYWORDS or re.match(r"\w+=", current[0])):
                current.pop(0)
            if current[:1] == ["false"]:
                break
            if current[:1] in (["true"], [":"]) and joined_by in ("||", ";"):
                out = []
            elif current:
                out.append(current)
            if current[:1] in (["exit"], ["return"]):
                break
            current, joined_by = [], token
        else:
            current.append(token)
    return out


def ran(root: Path, command: list[str]) -> set[str]:
    """Repo paths one simple command runs: sh/bash/python SCRIPT or dotnet run --project P."""
    if command[:2] == ["dotnet", "run"] and "--project" in command[:-1]:
        found = [command[command.index("--project") + 1]]
    elif command and command[0] in ("sh", "bash", "python3", "python"):
        # An option before SCRIPT can stop it running (sh -n, python3 -m py_compile), so only SCRIPT first counts.
        found = command[1:2] if command[1:2] and not command[1].startswith("-") else []
    else:
        found = []
    return {p.removeprefix("./") for p in found if (root / p).exists() and ".." not in Path(p).parts}


def check_sh(root: Path) -> tuple[set[str], set[str], bool]:
    step, model, discover = set(), set(), False
    for line in (root / "tests/check.sh").read_text(encoding="utf-8").splitlines():
        if not re.match(r"(step|model) ", line):
            continue  # shortcut: step/model inside an if or a function body is not seen; none sits there today
        first = segments(line)[:1]
        if not first or len(first[0]) < 3:
            continue
        kind, command = first[0][0], first[0][2:]
        (step if kind == "step" else model).update(ran(root, command))
        if kind == "step" and command[:1] == ["python3"] and command[1:] == DISCOVER:
            discover = True
            step.update(str(p.relative_to(root)) for p in (root / "tests").glob("test_*.py"))
    return step, model, discover


def triggers(block: list[str]) -> set[str]:
    """Events of a workflow's on: block (its line, then the lines up to the next top-level key).

    Handled forms: on: NAME, on: [A, B], and on: followed by one indented NAME: line per event (deeper lines are
    that event's settings). Any other form yields no events, so its checks count as not run (fail closed).
    """
    value = re.sub(r"(^|\s)#.*", "", block[0].split(":", 1)[1]).strip()
    if value:
        m = re.fullmatch(r"\[([\w\s,-]*)\]|([\w-]+)", value)
        names = "" if not m else m[2] or m[1]
        return {n.strip() for n in names.split(",") if n.strip()}
    events, indent = set(), None
    for line in block[1:]:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        width = len(line) - len(line.lstrip())
        indent = width if indent is None else indent
        if width > indent:
            continue
        m = re.fullmatch(r"([\w-]+):(?:\s.*)?", line.strip()) if width == indent else None
        if not m:
            return set()
        events.add(m[1])
    return events


def run_values(text: str) -> list[list[str]]:
    """Non-comment lines of each run: value of the steps that run on every pull request push."""
    lines = text.splitlines()
    top = [i for i, line in enumerate(lines) if re.match(r"[\w\"']", line)]
    on = next((i for i in top if re.match(r"[\"']?on[\"']?:", lines[i])), None)
    if on is None:
        return []
    end = next((i for i in top if i > on), len(lines))
    if "pull_request" not in triggers(lines[on:end]):
        return []
    out: list[list[str]] = []
    job_skips, job, step_skips, step_indent, pending = False, [], False, -1, []

    def skips(key: str, value: str) -> bool:
        # Any if: may skip the step on a PR (if: false switches it off); continue-on-error: false is the default.
        return key == "if" or value.strip() != "false"

    def end_step():
        if not step_skips and pending:
            job.append(pending)

    def end_job():
        end_step()
        if not job_skips:
            out.extend(job)

    i = 0
    while i < len(lines):
        line = lines[i]
        indent = len(line) - len(line.lstrip())
        stripped = line.strip()
        if re.match(r"  [\w-]+:\s*$", line):  # a job under jobs:
            end_job()
            job_skips, job, step_skips, step_indent, pending = False, [], False, -1, []
        elif indent == 4 and (m := re.match(r"(if|continue-on-error):\s*(.*)", stripped)):
            job_skips = job_skips or skips(m[1], m[2])
        elif stripped.startswith("- ") and (step_indent < 0 or indent <= step_indent):
            end_step()
            step_skips, step_indent, pending = False, indent, []
        key = re.match(r"(?:- )?(if|continue-on-error|run):\s*(.*)", stripped)
        if key and step_indent >= 0 and indent in (step_indent, step_indent + 2):
            if key[1] != "run":
                step_skips = step_skips or skips(key[1], key[2])
            elif key[2].strip() in ("|", ">", "|-", ">-"):
                j = i + 1
                while j < len(lines) and (not lines[j].strip() or len(lines[j]) - len(lines[j].lstrip()) > indent):
                    pending.append(lines[j])
                    j += 1
                i = j
                continue
            else:
                pending.append(key[2])
        i += 1
    end_job()
    joined = ["\n".join(line for line in value if not line.strip().startswith("#")) for value in out]
    return [value.replace("\\\n", " ").splitlines() for value in joined]


def csharp_code(src: str) -> str:
    """C# source with comments, strings and char literals blanked, same length and line breaks."""
    out, i, n = list(src), 0, len(src)

    def blank(a: int, b: int) -> None:
        for k in range(a, min(b, n)):
            if out[k] != "\n":
                out[k] = " "

    def string_end(j: int) -> int:
        """Index after the literal whose opening prefix starts at j."""
        k = j
        while src[k] in "$@":
            k += 1
        dollars = src[j:k].count("$")
        if src.startswith('"""', k):
            q = k
            while q < n and src[q] == '"':
                q += 1
            quotes = q - k
            end = src.find('"' * quotes, q)
            return n if end < 0 else end + quotes
        verbatim, k = "@" in src[j:k], k + 1
        while k < n:
            c = src[k]
            if c == "\\" and not verbatim:
                k += 2
                continue
            if c == '"':
                if verbatim and src.startswith('""', k):
                    k += 2
                    continue
                return k + 1
            if dollars and c == "{" and not src.startswith("{{", k):
                depth, k = 1, k + 1
                while k < n and depth:
                    if src[k] == '"' or (src[k] in "$@" and src[k + 1:k + 2] in ('"', "$", "@")):
                        k = string_end(k)
                        continue
                    depth += {"{": 1, "}": -1}.get(src[k], 0)
                    k += 1
                continue
            k += 2 if dollars and c == "{" else 1
        return n

    while i < n:
        if src.startswith("//", i):
            end = src.find("\n", i)
            end = n if end < 0 else end
        elif src.startswith("/*", i):
            end = src.find("*/", i + 2)
            end = n if end < 0 else end + 2
        elif src[i] == '"' or (src[i] in "$@" and src[i + 1:i + 2] in ('"', "$", "@")):
            end = string_end(i)
        elif src[i] == "'" and (m := re.match(r"'(?:\\.[^']*|[^\\'])'", src[i:])):
            end = i + m.end()
        else:
            i += 1
            continue
        blank(i, end)
        i = end
    return "".join(out)


def registered(root: Path) -> set[str]:
    path = root / RUNNER
    if not path.is_file():
        return set()
    code = csharp_code(path.read_text(encoding="utf-8"))
    m = re.search(r"\bvar tests\s*=\s*new\b[^{;]*\{", code)
    body = braced(code, m.end() - 1) if m else ""
    # A test counts when the list calls it (Class.Method(...)) or passes it as the tuple's test, ("name", Class.Method);
    # nameof(Class.Method) or other mentions do not. Strings are blanked, so the name shows as spaces before the comma.
    called = re.findall(r"\b([A-Z]\w*)\.\w+\s*(?:<[^<>;]*>)?\s*\(", body)
    passed = re.findall(r"\(\s*,\s*([A-Z]\w*)\.\w+\s*\)", body)
    return set(called + passed)


def runs(root: Path) -> Runs:
    step, model, discover = check_sh(root)
    for workflow in sorted((root / ".github/workflows").glob("*.yml")):
        for value in run_values(workflow.read_text(encoding="utf-8")):
            for line in value:
                commands = segments(line)
                for command in commands:
                    step |= ran(root, command)
                if commands and commands[-1][0] in ("exit", "return"):
                    break  # the rest of this run: value does not run
    return Runs(frozenset(step), frozenset(model), discover, frozenset(registered(root)))


def how_run(root: Path, path: str, r: Runs) -> str | None:
    """"step" when every change runs path, "model" when only CHECK_FULL=1 does, None when nothing does."""
    if path.endswith(".cs") and path.startswith(str(Path(RUNNER).parent) + "/"):
        if RUNNER_PROJECT not in r.step:
            return None
        declared = set(re.findall(r"\bclass\s+(\w+)", (root / path).read_text(encoding="utf-8")))
        return "step" if path == RUNNER or declared & r.registered else None
    folder = path.startswith(".claude/skills/verify-") and (root / path).is_dir()
    for kind, paths in (("step", r.step), ("model", r.model)):
        if path in paths or (folder and any(p.startswith(path.rstrip("/") + "/") for p in paths)):
            return kind
    return None


def braced(code: str, start: int) -> str:
    """The text between the brace at start and its match."""
    depth = 0
    for i in range(start, len(code)):
        depth += {"{": 1, "}": -1}.get(code[i], 0)
        if depth == 0:
            return code[start + 1:i]
    return ""


def python_scopes(path: Path) -> set[str]:
    names = set()

    def visit(node, prefix):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                names.add(prefix + child.name)
                visit(child, prefix + child.name + ".")

    visit(ast.parse(path.read_text(encoding="utf-8")), "")
    return names


def swift_scopes(path: Path) -> set[str]:
    """Dotted names of every Swift function or property with a body, using boundary_entries' scanner."""
    names, stack, pending = set(), [], None
    for m in entries.TOKEN.finditer(entries.swift_code(path.read_text(encoding="utf-8"))):
        in_type = not stack or stack[-1][1] == "type"
        if m["type"]:
            pending = (m["tname"], "type")
        elif m["func"]:
            pending = (m["fname"] or m["func"].split()[0], "func")
        elif m["prop"] and in_type:
            pending = (m["pname"], "prop")
        elif m["open"]:
            if pending and pending[1] in ("func", "prop"):  # a lazy or computed property can be an entry too
                names.add(".".join([n for n, _ in stack if n] + [pending[0]]))
            stack.append(pending or (None, "block"))
            pending = None
        elif m["close"]:
            if stack:
                stack.pop()
            pending = None
        elif m["nl"] and pending and pending[1] == "prop":
            pending = None
    return names


def csharp_has(path: Path, scope: str) -> bool:
    """Type.Method: Method is declared inside the body of Type (nested types by dotted path)."""
    *types, method = scope.split(".")
    if not types:
        return False
    code = csharp_code(path.read_text(encoding="utf-8"))
    for name in types:
        m = re.search(rf"\b(?:class|struct|record|interface)\s+{re.escape(name)}\b[^{{;]*\{{", code)
        if not m:
            return False
        code = braced(code, m.end() - 1)
    modifiers = r"(?:public|private|protected|internal|static|async|sealed|override|virtual|readonly)"
    return re.search(rf"^\s*(?:{modifiers}\s+)+[^=;\n]*?\b{re.escape(method)}\s*(?:<[^>\n]*>)?\s*\(", code, re.M) is not None


def entry_exists(root: Path, cell: str) -> bool:
    path, _, scope = cell.partition(":")
    file = root / path
    if not scope or not file.is_file():
        return False
    if file.suffix == ".py":
        return scope in python_scopes(file)
    if file.suffix == ".swift":
        return scope in swift_scopes(file)
    if file.suffix == ".cs":
        return csharp_has(file, scope)
    return False


def commented(lines: list[str]) -> set[int]:
    """Indexes of the lines that start inside an HTML comment or open one first (GitHub shows neither as a table)."""
    out, inside = set(), False
    for i, line in enumerate(lines):
        if inside or line.lstrip().startswith("<!--"):
            out.add(i)
        pos = 0
        while (k := line.find(mark := "-->" if inside else "<!--", pos)) >= 0:
            inside, pos = not inside, k + len(mark)
    return out


def cells(line: str) -> list[str]:
    return [c.strip() for c in line.strip().strip("|").split("|")]


def table(lines: list[str], errors: list[str], name: str) -> list[dict[str, str]]:
    """Rows of the boundary table keyed by header, with the 1-based line number under '_line'."""
    for i, line in enumerate(lines):
        header = cells(line)
        if not (line.startswith("|") and all(c in header for c in COLUMNS)):
            continue
        if len(set(header)) != len(header):
            errors.append(f"{name}:{i + 1}: (f) a column name repeats in the header")
            return []
        if i + 1 >= len(lines) or not SEPARATOR.fullmatch(lines[i + 1].strip()):
            errors.append(f"{name}:{i + 2}: (f) no separator row under the header")
            return []
        if len(cells(lines[i + 1])) != len(header):
            errors.append(f"{name}:{i + 2}: (f) the separator row has {len(cells(lines[i + 1]))} columns, the header has {len(header)}")
            return []
        rows, j = [], i + 2
        while j < len(lines) and lines[j].startswith("|"):
            values = cells(lines[j])
            if len(values) != len(header):
                errors.append(f"{name}:{j + 1}: (f) {len(values)} cells, the header has {len(header)}")
            elif "" in values:
                errors.append(f"{name}:{j + 1}: (f) empty cell under {header[values.index('')]}")
            rows.append({**dict(zip(header, values)), "_line": str(j + 1)})
            j += 1
        for k in range(j, len(lines)):
            if lines[k].startswith("## "):
                break
            if lines[k].lstrip().startswith("|"):
                errors.append(f"{name}:{k + 1}: (f) table line after the table ended at line {j}")
        if hidden := sorted(commented(lines) & set(range(i, j))):
            errors.append(f"{name}:{hidden[0] + 1}: (f) the table is inside an HTML comment, which GitHub does not show")
        ids = [row.get("#", "") for row in rows]
        if ids != IDS:
            errors.append(f"{name}: (f) boundary ids are {ids}, want {IDS}")
        return rows
    errors.append(f"{name}: (f) no table with the columns {', '.join(COLUMNS)}")
    return []


def items(cell: str, pattern: re.Pattern[str]) -> list[re.Match[str]] | None:
    """The 、-joined items of a cell, or None when any item is not a whole match of pattern."""
    found = [pattern.fullmatch(part.strip()) for part in cell.split("、")]
    return None if None in found else [m for m in found if m]


def merged_prs(root: Path) -> set[str] | None:
    """PR numbers merged into root's git history: a "Merge pull request #N" merge, or a first-parent commit whose
    subject ends in (#N), as GitHub writes a squash merge."""
    git = ["git", "-C", str(root), "log", "--format=%s"]
    merges = subprocess.run([*git, "--merges"], capture_output=True, text=True, check=False)
    first = subprocess.run([*git, "--first-parent", "--no-merges"], capture_output=True, text=True, check=False)
    if merges.returncode or first.returncode:
        return None
    return set(re.findall(r"^Merge pull request (#\d+) ", merges.stdout, re.M)) | set(re.findall(r"\((#\d+)\)$", first.stdout, re.M))


def issues(root: Path, lines: list[str], errors: list[str], name: str) -> int:
    inside, bullets, known = False, 0, None
    own = os.environ.get("BOUNDARY_LIST_PR", "").strip()  # empty on push runs
    for n, line in enumerate(lines, 1):
        if line.startswith("## "):
            inside = line.strip() == ISSUES
            continue
        if not inside or not line.strip():
            continue
        if not line.startswith("- "):
            errors.append(f"{name}:{n}: (d) not a top-level - bullet with a status: {line.strip()[:40]}")
            continue
        bullets += 1
        m = STATUS.match(line)
        if not m:
            errors.append(f"{name}:{n}: (d) known issue without 済み（#PR） or 未解決（...）: {line[:40]}")
            continue
        for pr in m[1].split("・") if m[1] else []:
            if pr == f"#{own}":
                continue
            known = merged_prs(root) if known is None else known
            if known is None:
                errors.append(f"{name}:{n}: (d) no git history to check {pr}")
            elif pr not in known and os.environ.get("CI") == "true":
                errors.append(f"{name}:{n}: (d) {pr} is not a merged PR in git history nor BOUNDARY_LIST_PR")
            elif pr not in known:
                # Why: a branch's own PR is not merged yet; locally that is unverified, CI (which sets BOUNDARY_LIST_PR) fails.
                print(f"UNVERIFIED {name}:{n}: (d) {pr} is not a merged PR in git history; CI checks it")
    if not bullets:
        errors.append(f"{name}: (d) no bullets under {ISSUES}")
    return bullets


def check_row(root: Path, row: dict[str, str], r: Runs, where: str) -> list[str]:
    errors = []
    entry = items(row.get(COLUMNS[0], ""), ITEM)
    guard = items(row.get(COLUMNS[1], ""), GUARD_ITEM)
    manual = [] if row.get(COLUMNS[2]) == "なし" else items(row.get(COLUMNS[2], ""), ITEM)
    for column, value in zip(COLUMNS, (entry, guard, manual)):
        if value is None:
            errors.append(f"{where}: (g) {column} holds text outside its backticked items joined with 、")
    if row.get(COLUMNS[0]) == "なし":
        errors.append(f"{where}: (c) no typed entry named")
    if row.get(COLUMNS[1]) == "なし":
        errors.append(f"{where}: (b) no check guards this boundary")
    for m in entry or []:
        if not entry_exists(root, m[1]):
            errors.append(f"{where}: (c) typed entry {m[1]} does not exist")
    for m in [*(guard or []), *(manual or [])]:
        path, full = m[1], m.re is GUARD_ITEM and bool(m[2])
        if not (root / path).exists() or ".." in Path(path).parts:
            errors.append(f"{where}: (a) check {path} does not exist")
            continue
        kind = how_run(root, path, r)
        if m.re is ITEM:
            if kind:
                errors.append(f"{where}: (e) manual check {path} is run by tests/check.sh or CI; list it under {COLUMNS[1]}")
        elif kind is None:
            errors.append(f"{where}: (b) check {path} is not run by tests/check.sh or .github/workflows; move it to {COLUMNS[2]} or wire it in")
        elif kind == "model" and not full:
            errors.append(f"{where}: (b) check {path} runs only with CHECK_FULL=1; mark it （CHECK_FULL）")
        elif kind == "step" and full:
            errors.append(f"{where}: (b) check {path} runs on every change; drop （CHECK_FULL）")
    return errors


def check(root: Path = REPO) -> int:
    doc = root / DOC
    lines = doc.read_text(encoding="utf-8").splitlines()
    errors: list[str] = []
    rows = table(lines, errors, doc.name)
    r = runs(root)
    if not r.discover:
        errors.append("tests/check.sh: no step runs python3 " + " ".join(DISCOVER))
    for row in rows:
        errors += check_row(root, row, r, f"{doc.name}:{row['_line']}")
    bullets = issues(root, lines, errors, doc.name)
    for error in errors:
        print(f"FAIL {error}", file=sys.stderr)
    if errors:
        return 1
    print(f"PASS boundary list ({len(rows)} boundaries, {bullets} known issues)")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Check the boundary list against the tree.")
    parser.add_argument("--root", type=Path, default=REPO)
    raise SystemExit(check(parser.parse_args().root.resolve()))
