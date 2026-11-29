"""Lock the journal/triage boundary: raw JSON is parsed only at the places listed here.

Python (ast, so formatting does not matter): in scripts/journal_triage.py the json parser runs only inside
TRIAGE_ENTRIES; any other script under scripts/ that parses JSON is listed in SCRIPT_READERS, so a new
reader has to say why it does not go through journal_triage.py.
Swift (strings and comments blanked, braces tracked): every raw JSON decode in Sources/ is keyed by file and
enclosing declaration and must be in SWIFT_DECODERS. A regex cannot tell what type a decode reads, so the
list covers every decode site, not only the journal ones.
Not seen: Decodable init(from:) bodies (they run inside a listed decode), PropertyListDecoder, hand-rolled
parsing, and a wrapper that calls a listed function from a new place.
"""

import ast
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
TRIAGE = ROOT / "scripts/journal_triage.py"

# journal_triage.py: each function here is the typed entry for one input.
TRIAGE_ENTRIES = {
    "load_questions": "Resources/triage_questions.json",
    "configured_journal": "the app's config.json, for dictation.journalDir only",
    "parse_line": "one dictation journal line into an Utterance",
    "read_thresholds": "the saved thresholds file, checked by json_object",
    "ask_jev": "the Jev HTTP response, parsed as JSONDecoder reads it, then jev_nouls, valid_answers and both gates",
    "records": "the id-keyed JSONL files under .triage, checked by json_object; cache lines strictly, as ask_jev",
}

# Other scripts under scripts/ that parse JSON today. Only triage_gate_eval.py reads triage data itself.
SCRIPT_READERS = {
    "cough_acceptance.py": "not this boundary: the cough acceptance manifest",
    "memo-import": "not the journal: the memo inbox JSONL that memo-inbox-add writes",
    "pane_jev_probe.py": "not this boundary: the Jev response for the pane question",
    "pane_route_proof.py": "not this boundary: the pane route fixture",
    "superwhisper_mode_proof.py": "not this boundary: Superwhisper mode JSON",
    "triage_gate_eval.py": "offline eval: journal_triage.py --format json output and the hand-written label JSONL",
    "triage_probe.py": "not this boundary: the Jev response; journal rows come from journal_triage.journal_rows",
    "wake_acceptance.py": "not this boundary: the wake acceptance manifest",
    "wake_latency_eval.py": "not this boundary: its own manifest and results.jsonl",
}

# Swift: "<file>:<enclosing declaration>" -> what it decodes. The journal and triage entries come first.
SWIFT_DECODERS = {
    "TriageFiles.swift:TriageFiles.decoder": "the decoder TriageFiles.read uses",
    "TriageFiles.swift:TriageFiles.read": "proposals, labels and cache JSONL rows, typed by Row",
    "DictationJournal.swift:DictationJournal.parseTaskJson": "the task file a journal entry records",
    "TriageService.swift:TriageService.questions": "Resources/triage_questions.json",
    "JevAnswer.swift:parseJevAnswers": "every Jev response (triage classification and verification, pane and body pick), typed by JevAnswer",
    "TriageClassifier.swift:TriageClassifier.readThresholds": "the triage thresholds file",
    "main.swift:<top level>": "the --simulate triage fixture",
    "Config.swift:ConfigFile.load": "not this boundary: config.json",
    "Config.swift:UnknownConfigKeys.paths": "not this boundary: config.json keys no setting reads (same bytes as ConfigFile.load)",
    "MacApp.swift:Hotkeys.parseShortcut": "not this boundary: a Superwhisper shortcut setting",
    "MacWakeUI.swift:MacModeRestoreStore.read": "not this boundary: the saved Superwhisper mode",
    "SpeakerGate.swift:SpeakerGate.load": "not this boundary: the speaker enrollment",
    "SuperwhisperModes.swift:jsonStringField": "not this boundary: Superwhisper mode JSON",
    "SuperwhisperModes.swift:superwhisperAutoPasteDisabled": "not this boundary: Superwhisper settings",
    "SuperwhisperModes.swift:superwhisperRuns": "not this boundary: Superwhisper run metadata",
}

JSON_WRITERS = {"dump", "dumps", "JSONDecodeError"}  # json names that never parse


def python_parse_sites(source):
    """Yield (enclosing function, line) for each use of the json parser, including aliased imports."""
    sites = []

    def visit(node, scope):
        for child in ast.iter_child_nodes(node):
            inner = scope
            if isinstance(child, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
                inner = f"{scope}.{child.name}" if scope else child.name
            if isinstance(child, ast.Attribute) and isinstance(child.value, ast.Name) and child.value.id == "json":
                if child.attr not in JSON_WRITERS:
                    sites.append((scope or "<module>", child.lineno))
            elif isinstance(child, ast.Import):
                if any(a.name.startswith("json") and (a.asname or "." in a.name) for a in child.names):
                    sites.append((scope or "<module>", child.lineno))
            elif isinstance(child, ast.ImportFrom) and (child.module or "").split(".")[0] == "json":
                if any(a.name not in JSON_WRITERS for a in child.names):
                    sites.append((scope or "<module>", child.lineno))
            visit(child, inner)

    visit(ast.parse(source), "")
    return sites


def python_scripts():
    for path in sorted((ROOT / "scripts").iterdir()):
        if path.suffix == ".py" or (path.is_file() and not path.suffix and path.read_bytes()[:40].startswith(b"#!") and b"python" in path.read_bytes().split(b"\n", 1)[0]):
            yield path


def blank(text):
    return re.sub(r"[^\n]", " ", text)


def string_end(src, i):
    """Return the index after the Swift string literal starting at src[i] (# or quote)."""
    hashes = len(src[i:]) - len(src[i:].lstrip("#"))
    i += hashes
    quote = '"""' if src.startswith('"""', i) else '"'
    close, escape = quote + "#" * hashes, "\\" + "#" * hashes
    i += len(quote)
    while i < len(src) and not src.startswith(close, i):
        if src.startswith(escape + "(", i):
            i, depth = i + len(escape) + 1, 1
            while i < len(src) and depth:
                if src[i] in "\"#" and re.match(r'#*"', src[i:]):
                    i = string_end(src, i)
                    continue
                depth += {"(": 1, ")": -1}.get(src[i], 0)
                i += 1
        elif src.startswith(escape, i):
            i += len(escape) + 1
        else:
            i += 1
    return i + len(close)


def swift_code(src):
    """The source with comments and string literals blanked, same length and line breaks."""
    out, i = [], 0
    while i < len(src):
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = len(src) if j < 0 else j
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2)
            j = len(src) if j < 0 else j + 2
        elif re.match(r'#*"', src[i:i + 8]) and (src[i] == '"' or not re.match(r"\w", src[i - 1:i])):
            j = min(string_end(src, i), len(src))
        else:
            out.append(src[i])
            i += 1
            continue
        out.append(blank(src[i:j]))
        i = j
    return "".join(out)


DECODE = re.compile(r"JSONDecoder\b|JSONSerialization\s*\.\s*jsonObject\b|\.decode\s*\((?:[^()]|\([^()]*\))*?\bfrom\s*:")
TOKEN = re.compile(
    r"(?P<type>\b(?:struct|class|enum|extension|protocol|actor)\s+(?!(?:func|var|let|subscript|init)\b)(?P<tname>[\w.]+))"
    r"|(?P<func>\b(?:func\s+(?P<fname>[^\s(<]+)|(?<!\.)\binit\b|deinit\b|subscript\b))"
    r"|(?P<prop>\b(?:var|let)\s+(?P<pname>\w+))"
    r"|(?P<open>\{)|(?P<close>\})|(?P<nl>\n)|(?P<decode>" + DECODE.pattern + ")"
)


def swift_decode_sites(src):
    """Yield (enclosing declaration, line) for each raw JSON decode in one Swift file."""
    code, stack, pending, sites = swift_code(src), [], None, []
    for m in TOKEN.finditer(code):
        in_type = not stack or stack[-1][1] == "type"
        if m["type"]:
            pending = (m["tname"], "type")
        elif m["func"]:
            pending = (m["fname"] or m["func"].split()[0], "func")
        elif m["prop"] and in_type:  # only properties name a scope; a local let is part of its function
            pending = (m["pname"], "prop")
        elif m["open"]:
            stack.append(pending or (None, "block"))
            pending = None
        elif m["close"]:
            if stack:
                stack.pop()
            pending = None
        elif m["nl"] and pending and pending[1] == "prop":
            pending = None  # a stored property ends at its line; a computed one opens { on it
        elif m["decode"]:
            names = [name for name, _ in stack if name] + ([pending[0]] if pending and pending[1] != "type" else [])
            sites.append((".".join(names) or "<top level>", code.count("\n", 0, m.start()) + 1))
    return sites


def check():
    errors = []
    seen = set()
    for scope, line in python_parse_sites(TRIAGE.read_text(encoding="utf-8")):
        seen.add(scope)
        if scope not in TRIAGE_ENTRIES:
            errors.append(f"scripts/journal_triage.py:{line}: json parsing in {scope}; parse at a typed entry ({', '.join(TRIAGE_ENTRIES)}) and pass its result")
    errors += [f"scripts/journal_triage.py: {name} no longer parses JSON; delete it from TRIAGE_ENTRIES" for name in TRIAGE_ENTRIES.keys() - seen]

    readers = {}
    for path in python_scripts():
        if path != TRIAGE and (sites := python_parse_sites(path.read_text(encoding="utf-8"))):
            readers[path.name] = sites[0][1]
    for name, line in readers.items():
        if name not in SCRIPT_READERS:
            errors.append(f"scripts/{name}:{line}: new JSON reader; read journal or triage data through journal_triage.py, or add it to SCRIPT_READERS with the reason it may not")
    errors += [f"scripts/{name}: no longer parses JSON; delete it from SCRIPT_READERS" for name in SCRIPT_READERS.keys() - readers.keys()]

    found = {}
    for path in sorted((ROOT / "Sources").rglob("*.swift")):
        for scope, line in swift_decode_sites(path.read_text(encoding="utf-8")):
            found.setdefault(f"{path.name}:{scope}", f"{path.relative_to(ROOT)}:{line}")
    for key, where in found.items():
        if key not in SWIFT_DECODERS:
            errors.append(f"{where}: JSON decode in {key.split(':', 1)[1]}; decode journal and proposals data in TriageFiles or DictationJournal, or add {key!r} to SWIFT_DECODERS with what it reads")
    errors += [f"{key}: no longer decodes JSON; delete it from SWIFT_DECODERS" for key in SWIFT_DECODERS.keys() - found.keys()]

    if errors:
        for error in errors:
            print(f"FAIL {error}", file=sys.stderr)
        return 1
    print(f"PASS journal boundary entries ({len(TRIAGE_ENTRIES)} triage entries, {len(SCRIPT_READERS)} script readers, {len(SWIFT_DECODERS)} Swift decoders)")
    return 0


if __name__ == "__main__":
    raise SystemExit(check())
