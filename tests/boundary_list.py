"""Check docs/renewal-2026-11-29/boundaries.md against the tree, so the boundary list cannot drift from the code.

usage: python3 tests/boundary_list.py [doc]   (default: docs/renewal-2026-11-29/boundaries.md)

The table is the one whose header has the columns named in COLUMNS. In its cells every backticked token is a repo path
(check columns) or path:Scope.name (entry column); a row fails when
  (a) a backticked check path does not exist,
  (b) a check in the guard column is not reachable from tests/check.sh or .github/workflows/*.yml (see reached()),
  (c) an entry names a file or a function that does not exist, or a row names no entry or no guard;
and the known-issue list fails when
  (d) a top-level bullet under "## 既知の問題" does not start with 済み（#PR） or 未解決（what is left）.
The manual column lists checks a person runs; they only have to exist.
"""

import ast
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import boundary_entries as entries  # the Swift scope scanner is reused, not copied

ROOT = Path(__file__).resolve().parents[1]
DOC = ROOT / "docs/renewal-2026-11-29/boundaries.md"
COLUMNS = ("型にする入口", "守る検査", "手で走らせる検査")
ISSUES = "## 既知の問題"
STATUS = re.compile(r"- (?:済み（#\d+(?:・#\d+)*）|未解決（[^）]+）)")
TICK = re.compile(r"\x60([^\x60]+)\x60")
PATH = re.compile(r"[\w.\-]+(?:/[\w.\-]+)+/?")
DISCOVER = re.compile(r"unittest discover -s (\S+) -p '([^']+)'")


def commands():
    """The command text of the roots: step and model lines of tests/check.sh and run: values of the workflows.

    Only command positions count, so a path named in a comment or a message does not make a check reachable.
    model lines run with CHECK_FULL=1 (pre-push sets it, CI does not); they count, and the doc marks them.
    """
    out = [line for line in (ROOT / "tests/check.sh").read_text(encoding="utf-8").splitlines()
           if re.match(r"\s*(step|model)\s", line)]
    for workflow in sorted((ROOT / ".github/workflows").glob("*.yml")):
        block = None
        for line in workflow.read_text(encoding="utf-8").splitlines():
            indent = len(line) - len(line.lstrip())
            if block is not None and (indent > block or not line.strip()):
                out.append(line)
                continue
            block = None
            if m := re.match(r"\s*(?:- )?run:\s*(.*)", line):
                if m[1].strip() in ("|", ">", "|-", ">-"):
                    block = indent
                else:
                    out.append(m[1])
    return out


def named(text):
    """Existing repo paths written in text, normalized without a trailing slash."""
    found = set()
    for token in PATH.findall(text):
        path = token.rstrip("/.")
        if path and (ROOT / path).exists() and ".." not in Path(path).parts:
            found.add(path)
    return found


def code_lines(path):
    try:
        text = (ROOT / path).read_text(encoding="utf-8")
    except (UnicodeDecodeError, IsADirectoryError):
        return ""
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith(("#", "//")))


def reached():
    """Repo paths the roots run. Hops, in order:
    1. a path written in a root command;
    2. a unittest discover in a root command reaches the files its -s and -p match;
    3. a reached .csproj reaches every .cs under its folder (SDK projects compile all of them);
    4. one hop: a path written in a non-comment line of a file reached by 1-3 (a test file that names a path counts
       as running it; write a path a test only mentions as data so it does not read as one).
    A listed check is reachable when it is a reached path or a folder holding one (a verify-* skill folder whose
    check.sh a root runs counts).
    shortcut: make targets (make url-test) and calls two hops deep are not followed, so such a check reads as not run;
    follow the Makefile recipe if a guard needs one.
    """
    cmds = commands()
    first = set().union(*(named(c) for c in cmds))
    for c in cmds:
        for folder, pattern in DISCOVER.findall(c):
            first |= {str(p.relative_to(ROOT)) for p in (ROOT / folder).glob(pattern)}
    for project in [p for p in first if p.endswith(".csproj")]:
        first |= {str(p.relative_to(ROOT)) for p in (ROOT / project).parent.rglob("*.cs")
                  if "obj" not in p.parts and "bin" not in p.parts}
    hop = set().union(*(named(code_lines(p)) for p in first if (ROOT / p).is_file()))
    return first | hop


def reachable(check, paths):
    return any(p == check or p.startswith(check + "/") for p in paths)


def python_scopes(path):
    names = set()

    def visit(node, prefix):
        for child in ast.iter_child_nodes(node):
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                names.add(prefix + child.name)
                visit(child, prefix + child.name + ".")

    visit(ast.parse(path.read_text(encoding="utf-8")), "")
    return names


def swift_scopes(path):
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


def csharp_has(path, scope):
    """shortcut: a regex, so Type must be declared in the file and Method declared with a modifier somewhere in it,
    without checking that the method sits inside that type; upgrade to Roslyn if a cell names a nested type."""
    *types, method = scope.split(".")
    code = entries.swift_code(path.read_text(encoding="utf-8"))  # C# comments and strings blank the same way
    if any(not re.search(rf"\b(?:class|struct|record|interface|enum)\s+{re.escape(t)}\b", code) for t in types):
        return False
    modifiers = r"(?:public|private|protected|internal|static|async|sealed|override|virtual|readonly)"
    return re.search(rf"^\s*(?:{modifiers}\s+)+[^=;\n]*?\b{re.escape(method)}\s*(?:<[^>\n]*>)?\s*\(", code, re.M) is not None


def entry_exists(cell):
    path, _, scope = cell.partition(":")
    file = ROOT / path
    if not scope or not file.is_file():
        return False
    if file.suffix == ".py":
        return scope in python_scopes(file)
    if file.suffix == ".swift":
        return scope in swift_scopes(file)
    if file.suffix == ".cs":
        return csharp_has(file, scope)
    return False


def table(lines):
    """Rows of the boundary table as dicts keyed by header, with the 1-based line number under '_line'."""
    for i, line in enumerate(lines):
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.startswith("|") and all(c in cells for c in COLUMNS):
            rows = []
            for j in range(i + 2, len(lines)):
                if not lines[j].startswith("|"):
                    break
                values = [c.strip() for c in lines[j].strip().strip("|").split("|")]
                rows.append({**dict(zip(cells, values)), "_line": j + 1})
            return rows
    return None


def issues(lines):
    """(line number, text) of each top-level bullet under the known-issue heading."""
    out, inside = [], False
    for i, line in enumerate(lines, 1):
        if line.startswith("## "):
            inside = line.strip() == ISSUES
        elif inside and line.startswith("- "):
            out.append((i, line))
    return out


def check(doc=DOC):
    lines = doc.read_text(encoding="utf-8").splitlines()
    rows, errors = table(lines), []
    if rows is None:
        errors.append(f"{doc.name}: no table with the columns {', '.join(COLUMNS)}")
        rows = []
    paths = reached()
    for row in rows:
        where = f"{doc.name}:{row['_line']}"
        entry_cells = TICK.findall(row.get(COLUMNS[0], ""))
        guards = TICK.findall(row.get(COLUMNS[1], ""))
        manual = TICK.findall(row.get(COLUMNS[2], ""))
        if not entry_cells:
            errors.append(f"{where}: (c) no typed entry named")
        errors += [f"{where}: (c) typed entry {e} does not exist" for e in entry_cells if not entry_exists(e)]
        if not guards:
            errors.append(f"{where}: (b) no check guards this boundary")
        for path in guards + manual:
            if not (ROOT / path).exists():
                errors.append(f"{where}: (a) check {path} does not exist")
            elif path in guards and not reachable(path, paths):
                errors.append(f"{where}: (b) check {path} is not run by tests/check.sh or .github/workflows; move it to {COLUMNS[2]} or wire it in")
    bullets = issues(lines)
    if not bullets:
        errors.append(f"{doc.name}: no bullets under {ISSUES}")
    errors += [f"{doc.name}:{n}: (d) known issue without 済み（#PR） or 未解決（...）: {text[:40]}"
               for n, text in bullets if not STATUS.match(text)]
    for error in errors:
        print(f"FAIL {error}", file=sys.stderr)
    if errors:
        return 1
    print(f"PASS boundary list ({len(rows)} boundaries, {len(bullets)} known issues)")
    return 0


if __name__ == "__main__":
    raise SystemExit(check(Path(sys.argv[1]) if len(sys.argv) > 1 else DOC))
