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

import swift_scopes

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
    "triage_gate_eval.py": "offline eval: labels and the first stage per id in proposals.jsonl (journal_triage.records)",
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
    "MacApp.swift:stopEval": "not this boundary: the --stop-eval offline manifest JSONL",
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


DECODE = re.compile(r"JSONDecoder\b|JSONSerialization\s*\.\s*jsonObject\b|\.decode\s*\((?:[^()]|\([^()]*\))*?\bfrom\s*:")


def swift_decode_sites(src):
    """Yield (enclosing declaration, line) for each raw JSON decode in one Swift file."""
    return [(scope, line) for _, scope, line in swift_scopes.scan(src, DECODE.pattern)[1]]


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
