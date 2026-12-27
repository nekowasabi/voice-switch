#!/usr/bin/env python3
"""Classify and review dictation journal entries."""

from __future__ import annotations

import argparse
import hashlib
import html
import http.client
import json
import math
import os
import re
import sys
import tempfile
import urllib.request
from bisect import bisect_left
from dataclasses import dataclass

try:
    from datetime import UTC, date, datetime, timedelta
except ImportError:  # macOS's own python3 is 3.9
    sys.exit(f"journal_triage.py needs Python 3.11, not {sys.version.split()[0]}")
from enum import StrEnum
from itertools import pairwise
from pathlib import Path
from typing import (
    TYPE_CHECKING,
    Literal,
    NoReturn,
    NotRequired,
    TypedDict,
    TypeGuard,
    cast,
)

if TYPE_CHECKING:
    from collections.abc import (
        Container,
        Iterable,
        Iterator,
        Mapping,
        Sequence,
    )

QUESTIONS_PATH = (
    Path(__file__).resolve().parents[1] / "Resources" / "triage_questions.json"
)

JsonObject = dict[str, object]
Answers = dict[str, float]  # Noul probability by question id
Band = dict[str, float]  # {"no": edge, "yes": edge}
Thresholds = dict[str, Band]


class Question(TypedDict):
    """One Jev question, as the app decodes it (TriageClassifier.Question)."""

    type: str
    instructions: str
    criteria: dict[str, str]


Questions = dict[str, Question]


class CacheLine(TypedDict, total=False):
    """The fields of a cache line this script reads; one of another type is left out."""

    journal_hash: str
    question_hash: str
    context: bool
    answers: Answers  # only when the app could reuse them


class LabelLine(TypedDict):
    """A label line whose target and timestamp are readable."""

    target: list[str]
    timestamp: str
    answers: object  # checked when scored


Record = tuple[str, CacheLine, bytes]  # a cache line's id, fields and bytes as written


def json_object(value: object) -> JsonObject | None:
    """Return a decoded JSON value as an object, or None when it is not one."""
    # JSON object keys are always strings.
    return cast("JsonObject", value) if isinstance(value, dict) else None


def json_list(value: object) -> list[object] | None:
    """Return a decoded JSON value as a list, or None when it is not one."""
    return cast("list[object]", value) if isinstance(value, list) else None


def load_questions() -> Questions:
    """Read the Jev questions this script asks, keyed by question id.

    Checks only the ids this script asks: each must be an object whose type and
    instructions are strings and whose criteria is an object of strings, else a
    ValueError. Other keys are dropped, so the hash matches the app's for the
    same wording. The app decodes the whole file, so a broken question this
    script does not ask stops the app but not this script.
    """
    stored = json_object(json.loads(QUESTIONS_PATH.read_text(encoding="utf-8")))
    questions: Questions = {}
    for qid in (*QUESTION_IDS, *GATE_IDS):
        question = json_object((stored or {}).get(qid)) or {}
        kind, instructions = question.get("type"), question.get("instructions")
        criteria = json_object(question.get("criteria"))
        strings = {key: value for key, value in (criteria or {}).items()
                   if isinstance(value, str)}
        if not (isinstance(kind, str) and isinstance(instructions, str)
                and criteria is not None and len(strings) == len(criteria)):
            message = f"invalid question {qid} in {QUESTIONS_PATH}"
            raise ValueError(message)
        questions[qid] = {
            "type": kind, "instructions": instructions, "criteria": strings,
        }
    return questions


LOCAL_MARKERS = {
    "self_task": (
        r"\b(?:task|todo)\s*[:\uff1a]|(?:タスク|やること)\s*[:\uff1a]"
        r"|タスクに(?:追加|登録)"
    ),
    "look_up": r"\bresearch\s*[:\uff1a]|(?:調査|リサーチ)\s*[:\uff1a]|調べて",
    "write_text": (
        r"\bdraft\s*[:\uff1a]|(?:下書き|ドラフト)(?:\s*[:\uff1a]|を(?:書いて|作って))"
    ),
    "computer_change": (
        r"\bagent\s*[:\uff1a]|エージェント\s*[:\uff1a]"
        r"|(?:エージェント|Claude|Codex|Grok|クロード)(?:に頼|に依頼)"
    ),
}
KINDS = (*LOCAL_MARKERS, "delegate")
LEGACY_QUESTION_IDS = (
    "wants_action",
    "is_filler",
    *(f"kind_{kind}" for kind in LOCAL_MARKERS),
)
QUESTION_IDS = (*LEGACY_QUESTION_IDS, "kind_delegate")
# Asked with the table, not part of it (TriageClassifier.gateIDs).
GATE_IDS = ("needs_local", "keep_note")
DEFAULT_BAND: Band = {"no": 0.3, "yes": 0.7}
INVALID_THRESHOLDS = "invalid thresholds"
ENTRY_NOT_FOUND = "entry not found"
STARTED = {"自動", "ウェイク", "手動"}
DESTINATIONS = {
    *(f"action:{kind}" for kind in KINDS),
    "thought",
    "filler",
    *(f"unjudged:{stage}"
      for stage in ("intent", "content", "kind", "error", "no-jev")),
}
TRAINING_BUCKETS = 7  # of 10: the rest is the holdout
MIN_LABELS = 30
PREVIOUS_SECONDS = 60


class Delivery(StrEnum):
    """Where the app sent an utterance (JournalDelivery in DictationJournal.swift)."""

    PASTE = "paste"
    STICKY = "sticky"
    PANE = "pane"
    ACTION = "action"
    HISTORY = "history"
    OTHER = "other"  # any value this reader does not know, a non-string included


DELIVERIES = {delivery.value: delivery for delivery in Delivery}
# Rows the user may still want to act on: kept in history only, or written before
# the app recorded a delivery.
LISTED_DELIVERIES = (None, Delivery.HISTORY)


@dataclass(frozen=True)
class Utterance:
    """One readable journal line."""

    timestamp: datetime
    text: str
    origin: str | None
    focus_app: str | None
    task_name: str | None
    id: str | None = None
    delivery: Delivery | None = None

    @property
    def instant(self) -> float:
        """Seconds since the epoch."""
        return self.timestamp.timestamp()


def default_journal_dir() -> Path:
    """Return the app's default journal folder on this platform."""
    if os.name == "nt":
        local = Path(
            os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local",
        )
    else:
        local = Path.home() / "Library" / "Application Support"
    return local / "voice-switch" / "journal"


def configured_journal() -> Path:
    """Return dictation.journalDir from the app's config, else the default."""
    config_path = Path.home() / ".config" / "voice-switch" / "config.json"
    try:
        config = json.loads(config_path.read_text(encoding="utf-8"))
        configured = config["dictation"]["journalDir"]
    except (OSError, ValueError, KeyError, TypeError):
        return default_journal_dir()
    if not isinstance(configured, str) or not configured.strip():
        return default_journal_dir()
    return Path(os.path.expandvars(configured.strip())).expanduser()


def configured_root() -> Path:
    """Return the journal root: a .jsonl file, or the folder above the device."""
    journal = configured_journal()
    if journal.suffix.lower() == ".jsonl" or journal == default_journal_dir():
        return journal
    return journal.parent


def configured_device() -> str:
    """Return the name of this device's journal folder."""
    journal = configured_journal()
    device = (journal.parent if journal.suffix.lower() == ".jsonl" else journal).name
    return device if device and device != ".." else default_journal_dir().name


def journal_sources(path: Path) -> list[tuple[str | None, Path]]:
    """Return a .jsonl file, or a folder and each folder one level below it.

    Each folder below is labeled by its name.
    """
    if path.suffix.lower() == ".jsonl":
        return [(None, path)]
    try:
        children = sorted(
            child for child in path.iterdir()
            if not child.name.startswith(".") and child.is_dir()
        )
    except FileNotFoundError:
        children = []
    sources: list[tuple[str | None, Path]] = [(None, path)]
    return sources + [(child.name, child) for child in children]


def display_name(metadata: object) -> str | None:
    """Return the "name" of a focusApp or taskchute object."""
    fields = json_object(metadata)
    name = fields.get("name") if fields is not None else None
    return name if isinstance(name, str) else None


def parse_delivery(value: object) -> Delivery | None:
    """Return the delivery a journal line records; None when it records none."""
    if value is None:
        return None
    return DELIVERIES.get(value, Delivery.OTHER) if isinstance(value, str) else (
        Delivery.OTHER
    )


def parse_line(line: bytes) -> Utterance | None:
    """Parse one journal line, or return None when it is not a whole record."""
    try:
        row = json_object(json.loads(line.decode("utf-8")))
    except (ValueError, RecursionError):
        return None
    if row is None:
        return None
    stamp, text = row.get("timestamp"), row.get("text")
    if (not isinstance(stamp, str) or "T" not in stamp
            or not isinstance(text, str) or not text.strip()):
        return None
    try:
        text.encode("utf-8")
        timestamp = datetime.fromisoformat(re.sub(r"(\.\d{6})\d+", r"\1", stamp))
    except ValueError:
        return None
    origin, entry_id = row.get("origin"), row.get("id")
    return Utterance(
        timestamp, text, origin if isinstance(origin, str) else None,
        display_name(row.get("focusApp")), display_name(row.get("taskchute")),
        entry_id if isinstance(entry_id, str) and entry_id else None,
        parse_delivery(row.get("delivery")),
    )


def journal_rows(path: Path, day: date | None) -> Iterator[Utterance | None]:
    """Yield the listed utterances of a day, and None for each unreadable line."""
    single_file = path.suffix.lower() == ".jsonl"
    source = path if single_file else path / f"{day}.jsonl"
    try:
        stream = source.open("rb")
    except FileNotFoundError:
        if single_file:
            raise
        return
    with stream:
        for line in stream:
            entry = parse_line(line)
            if entry is None:
                yield None
            elif ((day is None or entry.timestamp.date() == day)
                  and entry.delivery in LISTED_DELIVERIES):
                yield entry


def markdown(value: str | None) -> str:
    """Escape text for one Markdown list line."""
    text = (value or "").encode("utf-8", errors="replace").decode("utf-8")
    escaped_html = html.escape(" ".join(text.split()), quote=False)
    return re.sub(r"([\\`*_\[\]~])", r"\\\1", escaped_html) or "—"


def probability(value: object) -> TypeGuard[float]:
    """Tell whether a value is a number from 0 to 1 (a bool is not)."""
    return (isinstance(value, int | float) and not isinstance(value, bool)
            and 0 <= value <= 1)


def valid_answers(answers: object, *, legacy_label: bool = False) -> TypeGuard[Answers]:
    """Tell whether every table question has a probability."""
    fields = json_object(answers)
    if fields is None:
        return False
    legacy = legacy_label and "kind_delegate" not in fields
    questions = LEGACY_QUESTION_IDS if legacy else QUESTION_IDS
    return all(probability(fields.get(qid)) for qid in questions)


def read_thresholds(path: Path) -> Thresholds:
    """Read the saved thresholds, with the default band for any question left out."""
    try:
        stored = json_object(json.loads(path.read_text(encoding="utf-8")))
    except FileNotFoundError:
        stored = {}
    if stored is None or stored.keys() - set(QUESTION_IDS):
        raise ValueError(INVALID_THRESHOLDS)
    thresholds: Thresholds = {}
    for qid in QUESTION_IDS:
        band = json_object(stored.get(qid, DEFAULT_BAND))
        if band is None or band.keys() != DEFAULT_BAND.keys():
            raise ValueError(INVALID_THRESHOLDS)
        edges = {edge: value for edge, value in band.items() if probability(value)}
        if len(edges) != len(band) or edges["no"] >= edges["yes"]:
            raise ValueError(INVALID_THRESHOLDS)
        thresholds[qid] = edges
    return thresholds


def decide(
    answers: object, thresholds: Mapping[str, Band], *, legacy_label: bool = False,
) -> list[str]:
    """Return the destinations for the Noul probabilities, or an error verdict."""
    if not valid_answers(answers, legacy_label=legacy_label):
        return ["unjudged:error"]
    intent = answers["wants_action"]
    intent_band = thresholds.get("wants_action", DEFAULT_BAND)
    if intent >= intent_band["yes"]:
        actions = [
            f"action:{kind}" for kind in KINDS
            if f"kind_{kind}" in answers
            and answers[f"kind_{kind}"]
            >= thresholds.get(f"kind_{kind}", DEFAULT_BAND)["yes"]
        ]
        return actions or ["unjudged:kind"]
    if intent > intent_band["no"]:
        return ["unjudged:intent"]
    filler = answers["is_filler"]
    filler_band = thresholds.get("is_filler", DEFAULT_BAND)
    if filler >= filler_band["yes"]:
        return ["filler"]
    if filler <= filler_band["no"]:
        return ["thought"]
    return ["unjudged:content"]


def request_state(
    entry: Utterance, previous: Iterable[Utterance], *, include_context: bool = True,
) -> JsonObject:
    """Return the state sent to Jev for one utterance."""
    started = entry.origin if entry.origin in STARTED else "不明"
    state: JsonObject = {"utterance": {"text": entry.text, "started": started}}
    if not include_context:
        return state
    state["context"] = {
        k: v for k, v in (
            ("app", entry.focus_app), ("task", entry.task_name),
            ("time", entry.timestamp.strftime("%H:%M")),
        ) if v
    }
    if previous:
        state["previous"] = [
            {"text": prior.text, "seconds_before": int(entry.instant - prior.instant)}
            for prior in previous
        ]
    return state


def number(value: object) -> TypeGuard[float]:
    """Tell whether a value is a finite JSON number (a bool is not)."""
    # Why: JSONDecoder cannot read 1e999 or 10**309 as a Double; Python reads
    # the first as inf and the second as an int that has no float.
    try:
        return (isinstance(value, int | float) and not isinstance(value, bool)
                and math.isfinite(value))
    except OverflowError:
        return False


def text(value: object) -> TypeGuard[str]:
    """Tell whether a value is a string JSONDecoder can read (no lone surrogate)."""
    return isinstance(value, str) and LONE_SURROGATE.search(value) is None


LONE_SURROGATE = re.compile("[\ud800-\udfff]")  # json pairs the valid ones
MAX_NESTING = 512  # JSONDecoder fails a body nested deeper, read or not


def first_key(pairs: list[tuple[str, object]]) -> JsonObject:
    """Build an object that keeps the first of repeated keys, as JSONDecoder does."""
    fields: JsonObject = {}
    for key, value in pairs:
        fields.setdefault(key, value)
    return fields


def json_float(literal: str) -> float:
    """Read a JSON fraction or exponent; NaN when it may underflow to zero."""
    value = float(literal)
    # Why: JSONDecoder cannot read 1e-400 as a Double, nor some zeros with an
    # exponent (0e5, 0.000e5). NaN fails number() only where the value is read,
    # as the app fails only a field it decodes. A zero with a nonzero digit
    # anywhere (0e-5 too) is unreadable here, which only asks Jev again.
    if value == 0 and any(digit in "123456789" for digit in literal):
        return math.nan
    return value


def nested_too_deep(body: str) -> bool:
    """Tell whether a JSON text nests deeper than JSONDecoder reads."""
    # Why: counted on the text, so a value a repeated key drops counts too.
    depth = 0
    for bracket in BRACKET.findall(JSON_STRING.sub("", body)):
        depth += 1 if bracket in "[{" else -1
        if depth > MAX_NESTING:
            return True
    return False


JSON_STRING = re.compile(r'"(?:[^"\\]|\\.)*"', re.DOTALL)
BRACKET = re.compile(r"[\[\]{}]")


def non_json_constant(name: str) -> NoReturn:
    """Reject NaN and Infinity: JSONDecoder fails the whole body on them."""
    raise ValueError(name)


def triage_answers(answers: object) -> Answers | None:
    """Return the table and gate probabilities, or None for an invalid answer.

    The app's rule for a reply and a cache line alike (TriageClassifier.complete):
    a gate read as missing counts as 0 and would hide session talk or a memo.
    """
    if not valid_answers(answers) or not all(
        probability(answers.get(qid)) for qid in GATE_IDS
    ):
        return None
    return {qid: answers[qid] for qid in (*QUESTION_IDS, *GATE_IDS)}


def jev_nouls(raw: object) -> Answers | None:
    """Return each Noul answer by id, or None when any answer is unreadable.

    The app's strict read (parseJevAnswers): an unasked id counts too, and a
    choice is read by its type, never as a Noul.
    """
    answers = json_object(raw)
    if answers is None:
        return None
    nouls: Answers = {}
    for qid, value in answers.items():
        answer = json_object(value)
        if answer is None or not (text(qid) and all(map(text, answer))):
            return None
        kind, noul = answer.get("type"), answer.get("noul")
        if kind == "choice":
            if not (text(answer.get("choice"))
                    and number(answer.get("confidence"))):
                return None
        elif (kind is None or text(kind)) and number(noul):
            nouls[qid] = noul
        else:
            return None
    return nouls


def cache_line(row: JsonObject) -> CacheLine:
    """Read a cache line; its answers only when the app could reuse them.

    The app's rule (TriageFiles.cached): the line decodes as TriageFiles.Cached,
    so one unreadable answer drops the whole line, and the answers are complete.
    """
    line: CacheLine = {}
    if isinstance(journal_hash := row.get("journal_hash"), str):
        line["journal_hash"] = journal_hash
    if isinstance(question_hash := row.get("question_hash"), str):
        line["question_hash"] = question_hash
    if isinstance(context := row.get("context"), bool):
        line["context"] = context
    answers = json_object(row.get("answers"))
    if (answers is not None and all(map(text, row))
            and all(text(row.get(field))
                    for field in ("id", "question_hash", "journal_hash"))
            and all(text(qid) and number(value) for qid, value in answers.items())
            and (complete := triage_answers(answers)) is not None):
        line["answers"] = complete
    return line


def reused(
    row: CacheLine | None, digest: str | None, *, include_context: bool,
) -> Answers | None:
    """Return the answers list reuses from a cache line, else None."""
    # Why: an answer given without context must not stand in for one asked
    # with it (and the reverse).
    if not (row is not None and row.get("context") == include_context
            and row.get("question_hash") == digest):
        return None
    return row.get("answers")


def cache_lines(
    path: Path, digest: str | None, *, include_context: bool,
) -> dict[str, CacheLine]:
    """Read a cache file by id: the last line list reuses, else the last line."""
    lines: dict[str, CacheLine] = {}
    for entry_id, line, _ in cache_records(path, strict=True):
        # Why: the app reuses the last line it can, so a later line it cannot
        # use must not hide an earlier one it can.
        if (reused(lines.get(entry_id), digest, include_context=include_context) is None
                or reused(line, digest, include_context=include_context) is not None):
            lines[entry_id] = line
    return lines


jev_failures: list[str] = []  # the first failure of this process, reported once


def ask_jev(
    key: str, state: JsonObject, questions: Mapping[str, Question],
) -> Answers | None:
    """Ask Jev the table questions and both gates about a state."""
    body = json.dumps(
        {"state": state, "model": "jev-latest", "questions": questions},
    ).encode("utf-8")
    try:
        with urllib.request.urlopen(
            urllib.request.Request(
                "https://api.typesafe.ai/v1/systemone", data=body, method="POST",
                headers={
                    "Authorization": f"Bearer {key}",
                    "Content-Type": "application/json",
                },
            ),
            timeout=10,
        ) as response:
            raw = response.read()
            body = raw.decode(json.detect_encoding(raw), "surrogatepass")
            reply = None if nested_too_deep(body) else json.loads(
                body, parse_constant=non_json_constant,
                parse_float=json_float, object_pairs_hook=first_key,
            )
        # Why: JSONDecoder reads every key of the reply, so a lone surrogate in
        # one fails it, as does nesting past its limit.
        answers = (triage_answers(jev_nouls(reply["answers"]))
                   if reply is not None and all(map(text, reply)) else None)
        if answers is not None:
            return answers
    except (
        OSError, http.client.HTTPException, ValueError, KeyError, TypeError,
        RecursionError,
    ) as error:
        # Why: a bad key or a dead network otherwise shows only as unjudged:error
        # rows with no reason.
        if not jev_failures:
            jev_failures.append(str(getattr(error, "code", "") or type(error).__name__))
            sys.stderr.write(f"jev request failed: {jev_failures[0]}\n")
    return None


def local_category(text: str) -> list[str]:
    """Return the one action a local marker names, else unjudged:no-jev."""
    matches = [
        f"action:{kind}" for kind, marker in LOCAL_MARKERS.items()
        if re.search(marker, text, re.IGNORECASE)
    ]
    return matches if len(matches) == 1 else ["unjudged:no-jev"]


def question_hash(questions: Mapping[str, Question]) -> str:
    """Hash the question wording, so a reworded question asks again."""
    encoded = json.dumps(questions, sort_keys=True).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def cache_directory() -> Path:
    """Return the folder of saved Jev answers."""
    return Path.home() / "Library" / "Caches" / "voice-switch" / "triage"


def cache_path(device: str, day: date) -> Path:
    """Return the cache file of a device's day."""
    return cache_directory() / device / f"{day}.jsonl"


def records(
    path: Path, *, strict: bool = False, unread: bool = False,
) -> Iterator[tuple[str, JsonObject, bytes]]:
    """Yield (id, object, bytes) for each JSON object line that has an id.

    A repeated key keeps its first value, as JSONDecoder does. strict also reads
    numbers and nesting as JSONDecoder does (see ask_jev). unread also yields
    each other line as ("", {}, bytes), for a rewrite to keep.
    """
    try:
        stream = path.open("rb")
    except FileNotFoundError:
        return
    with stream:
        for line in stream:
            try:
                body = line.decode(json.detect_encoding(line), "surrogatepass")
                if not strict:
                    parsed = json.loads(body, object_pairs_hook=first_key)
                elif nested_too_deep(body):
                    parsed = None
                else:
                    parsed = json.loads(
                        body, parse_constant=non_json_constant,
                        parse_float=json_float, object_pairs_hook=first_key,
                    )
            except (ValueError, RecursionError):
                parsed = None
            row = json_object(parsed)
            entry_id = row.get("id") if row is not None else None
            if row is not None and isinstance(entry_id, str) and entry_id:
                yield entry_id, row, line
            elif unread:
                yield "", {}, line


def cache_records(
    path: Path, *, strict: bool = False, unread: bool = False,
) -> Iterator[Record]:
    """Yield records(path) with each object read as a cache line."""
    for entry_id, row, line in records(path, strict=strict, unread=unread):
        yield entry_id, cache_line(row), line


def write_atomic(path: Path, content: str | bytes) -> None:
    """Replace a file's content in one rename."""
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        pending = Path(tmp.name)
        try:
            tmp.write(content.encode("utf-8") if isinstance(content, str) else content)
            tmp.close()
            pending.replace(path)
        finally:
            pending.unlink(missing_ok=True)


def write_cache(path: Path, lines: Iterable[Record]) -> None:
    """Write the cache lines of a device's day, each as its bytes."""
    write_atomic(path, b"".join(
        line if line.endswith(b"\n") else line + b"\n" for _, _, line in lines
    ))


def sources_by_device(journal: Path, device: str) -> dict[str, list[Path]]:
    """Group the journal sources by device; the root folder is this device."""
    sources: dict[str, list[Path]] = {}
    for label, path in journal_sources(journal):
        sources.setdefault(label or device, []).append(path)
    return sources


def prior_entries(
    entry: Utterance, history: Sequence[Utterance], instants: Sequence[float],
) -> Sequence[Utterance]:
    """Return up to two utterances from the minute before an utterance."""
    end = bisect_left(instants, entry.instant)
    start = bisect_left(instants, entry.instant - 60, max(0, end - 2), end)
    return history[start:end]


def context_history(
    paths: Sequence[Path], day: date, entries: Sequence[Utterance],
) -> tuple[list[Utterance], list[float]]:
    """Return a day's utterances by time, with yesterday's for one right after 0:00."""
    history = list(entries)
    if day > date.min and any(
        e.timestamp.hour == e.timestamp.minute == 0 for e in entries
    ):
        yesterday = day - timedelta(days=1)
        history.extend(
            entry for source in paths for entry in journal_rows(source, yesterday)
            if entry
        )
    history.sort(key=lambda entry: entry.instant)
    return history, [entry.instant for entry in history]


def prune_cache(
    stored: Iterable[Record], ids: Container[str | None], journal_hash: str,
) -> list[Record]:
    """Drop this journal's cache lines whose utterance is gone; keep the rest as is."""
    # Why: the app reads these files too; a line rewritten from its read values
    # (1e-400 read as NaN) or one of several lines of an id dropped could be the
    # line it reuses.
    return [(entry_id, row, line) for entry_id, row, line in stored
            if entry_id in ids or row.get("journal_hash") != journal_hash]


def prune_other_days(
    sources: Mapping[str, Sequence[Path]], journal_hash: str, day: date,
) -> None:
    """Prune the cache files of the other days and devices of this journal."""
    for path in cache_directory().glob("*/*.jsonl"):
        try:
            cached_day = date.fromisoformat(path.stem)
        except ValueError:
            continue
        paths = sources.get(path.parent.name, [])
        if paths and cached_day == day:
            continue
        stored = list(cache_records(path, unread=True))
        if not any(row.get("journal_hash") == journal_hash for _, row, _ in stored):
            continue
        ids = {
            entry.id for source in paths
            for entry in journal_rows(source, cached_day) if entry
        }
        kept = prune_cache(stored, ids, journal_hash)
        if kept != stored:
            write_cache(path, kept)


Classified = tuple[Utterance, str, list[str], Answers | None]


def classify_day(
    journal: Path, day: date, thresholds: Mapping[str, Band], *,
    use_jev: bool, include_context: bool,
) -> tuple[list[Classified], int]:
    """Classify a day of every device; return the rows and the unreadable count."""
    api_key = os.environ.get("TYPESAFE_API_KEY") or os.environ.get("JEV_API_KEY")
    key = api_key if use_jev else None
    questions = load_questions() if key else {}
    digest = question_hash(questions) if questions else None
    output: list[Classified] = []
    skipped = 0
    journal_hash = hashlib.sha256(os.fsencode(journal.resolve())).hexdigest()
    sources = sources_by_device(journal, configured_device())

    for device, paths in sources.items():
        rows = [entry for source in paths for entry in journal_rows(source, day)]
        entries = [entry for entry in rows if entry is not None]
        skipped += len(rows) - len(entries)
        history, instants = (
            context_history(paths, day, entries) if key and include_context
            else ([], [])
        )
        path = cache_path(device, day)
        stored = cache_lines(path, digest, include_context=include_context)
        asked: dict[str, JsonObject] = {}
        for entry in entries:
            answers = None
            if not key:
                destinations = local_category(entry.text)
            else:
                answers = reused(
                    stored.get(entry.id) if entry.id else None, digest,
                    include_context=include_context,
                )
                if answers is None:
                    previous = (
                        prior_entries(entry, history, instants) if include_context
                        else ()
                    )
                    state = request_state(
                        entry, previous, include_context=include_context,
                    )
                    answers = ask_jev(key, state, questions)
                    if answers is not None and entry.id is not None:
                        asked[entry.id] = {
                            "id": entry.id, "answers": answers, "question_hash": digest,
                            "context": include_context, "journal_hash": journal_hash,
                        }
                destinations = decide(answers, thresholds)
            output.append((entry, device, destinations, answers))
        written = list(cache_records(path, unread=True))
        # Why: the app reads this file too; a re-asked id keeps only its lines
        # asked the other way, so a --no-context run keeps the app's line, and
        # drops the lines nobody can reuse (no context, or one not a bool).
        kept = [(entry_id, row, line) for entry_id, row, line in prune_cache(
                    written, {entry.id for entry in entries}, journal_hash)
                if entry_id not in asked
                or row.get("context") == (not include_context)]
        kept += [(entry_id, cache_line(row), (json.dumps(row) + "\n").encode("utf-8"))
                 for entry_id, row in asked.items()]
        if kept != written:
            write_cache(path, kept)
    prune_other_days(sources, journal_hash, day)
    output.sort(key=lambda item: item[0].instant)
    return output, skipped


OTHER_ASSISTANT = re.compile(
    r"^\s*(?:アレクサ|alexa|ok[、,]?\s*(?:グーグル|google)|hey\s*siri|ヘイ\s*シリ)",
    re.IGNORECASE,
)


# The app's lines (TriageClassifier.sessionTalk / maybeSessionTalk / worthKeeping).
# triage_gate_eval.py --sweep tries others.
GATE_LINES = {"session": 0.7, "review": 0.3, "keep": 0.7, "keep_automatic": 0.8}


def talks_to_session(
    text: str, answers: Mapping[str, float], lines: Mapping[str, float],
) -> bool:
    """Tell whether a row is talk to the work session or another voice assistant."""
    return (answers.get("needs_local", 0) >= lines["session"]
            or OTHER_ASSISTANT.search(text) is not None)


def gate(
    text: str, destinations: Sequence[str], answers: Mapping[str, float] | None,
    origin: str | None = None, lines: Mapping[str, float] = GATE_LINES,
) -> str | None:
    """Return what the app lets leave the journal.

    "session" for talk to the work session on screen or another voice assistant,
    "memo" for a note worth keeping, else None.
    """
    if destinations == ["filler"] or answers is None:
        return None
    keep = answers.get("keep_note", 0)
    if talks_to_session(text, answers, lines):
        # A note said to the session is still a note.
        return "memo" if keep >= lines["keep_automatic"] else "session"
    keep_line = lines["keep_automatic"] if origin == "自動" else lines["keep"]
    return "memo" if keep >= keep_line else None


def label_outcome(prediction: str) -> str:
    """Map an exact route to the broader outcome stored by TriageFiles.label."""
    if prediction in ("route:self_task", "route:write_text"):
        return "memo"
    return prediction


def route(
    kind: str, answers: Mapping[str, float] | None, lines: Mapping[str, float],
    *, exact_kind: bool = False,
) -> str:
    """Return where the app sends a row with exactly one action kind."""
    if (kind in ("look_up", "delegate")
            and (answers or {}).get("needs_local", 0) >= lines["review"]):
        return "review"
    prediction = f"route:{kind}"
    return prediction if exact_kind else label_outcome(prediction)


def _light_kind(
    kinds: list[str], answers: Mapping[str, float], thresholds: Mapping[str, Band],
) -> str | None:
    """Resolve a light route with all kinds configured, before verification."""
    rescue_score, rescue_lead = 0.55, 0.30
    dominant_score, dominant_lead = 0.85, 0.15
    rival_score, rival_distance = 0.5, 0.25

    def score(kind: str) -> float:
        return answers.get(f"kind_{kind}", 0)

    best = max(kinds or KINDS, key=score)
    top = score(best)
    for kind in KINDS:
        if kind == best:
            continue
        rival = score(kind)
        lead = math.nextafter(top, math.inf) - rival
        no = thresholds.get(f"kind_{kind}", DEFAULT_BAND)["no"]
        if not kinds:
            if top < rescue_score or rival > no or lead < rescue_lead:
                return None
        elif top >= dominant_score and lead >= dominant_lead:
            continue
        elif (kind in kinds
              or (rival > no and (rival >= rival_score or lead < rival_distance))):
            return None
    return best


def outcome(
    row: Classified, lines: Mapping[str, float] = GATE_LINES,
    *, thresholds: Mapping[str, Band] | None = None, exact_kind: bool = False,
) -> str:
    """Estimate the classification gates before verification and route exceptions.

    Assume all kinds have light routes. The app labels self_task and write_text
    as "memo". Missing answers are not a prediction of "drop".
    """
    entry, _, destinations, answers = row
    if answers is None:
        return "missing"
    if destinations == ["filler"]:
        return "drop"
    kept = gate(entry.text, destinations, answers, entry.origin, lines)
    if talks_to_session(entry.text, answers, lines):
        return "memo" if kept == "memo" else "drop"  # never a bot route
    kinds = [d.removeprefix("action:") for d in destinations if d.startswith("action:")]
    if (destinations == ["unjudged:kind"]
            and answers.get("keep_note", 0) >= lines["keep"]):
        return "memo"
    if kinds or destinations == ["unjudged:kind"]:
        chosen = _light_kind(kinds, answers, thresholds or {})
        return (route(chosen, answers, lines, exact_kind=exact_kind)
                if chosen else "review")
    return "memo" if kept == "memo" else "drop"


class ResultRow(TypedDict):
    """One classified row as the list and review commands print it."""

    id: str | None
    device: str
    timestamp: str
    text: str
    origin: str | None
    app: str | None
    task: str | None
    destinations: list[str]
    answers: Answers | None
    gate: str | None


class ReviewRow(ResultRow):
    """A row with its distance to the nearest threshold edge."""

    distance: float | None


Group = Literal["actions", "thoughts", "unjudged"]
GROUPS: dict[str, Group] = {
    "action": "actions", "thought": "thoughts", "unjudged": "unjudged",
}
GROUP_TITLES: tuple[tuple[str, Group], ...] = (
    ("依頼", "actions"), ("考え", "thoughts"), ("未判定", "unjudged"),
)


class Listing(TypedDict):
    """The output of the list command."""

    day: str
    actions: list[ResultRow]
    thoughts: list[ResultRow]
    unjudged: list[ResultRow]
    filler_count: int
    skipped: int


class Review(TypedDict):
    """The output of the review command."""

    day: str
    candidates: list[ReviewRow]
    skipped: int


def result_row(
    entry: Utterance, device: str, destinations: list[str], answers: Answers | None,
) -> ResultRow:
    """Return the printed form of a classified row."""
    return {
        "id": entry.id, "device": device, "timestamp": entry.timestamp.isoformat(),
        "text": entry.text, "origin": entry.origin, "app": entry.focus_app,
        "task": entry.task_name, "destinations": destinations, "answers": answers,
        "gate": gate(entry.text, destinations, answers, entry.origin),
    }


def describe_row(row: ResultRow) -> str:
    """Return one Markdown list line for a row."""
    destinations = ", ".join(row["destinations"])
    question = {
        "unjudged:intent": "wants_action", "unjudged:content": "is_filler",
    }.get(destinations)
    answers = row["answers"]
    if question is not None and answers is not None:
        destinations += f"({answers[question]:.2f})"
    return (
        f"- {datetime.fromisoformat(row['timestamp']):%H:%M:%S} · "
        f"{markdown(row['device'])} · {destinations} · {markdown(row['app'])} · "
        f"{markdown(row['task'])} — {markdown(row['text'])}"
    )


def listing(rows: Iterable[Classified], day: date, skipped: int) -> Listing:
    """Group a day's rows for the list command."""
    result: Listing = {
        "day": str(day), "actions": [], "thoughts": [], "unjudged": [],
        "filler_count": 0, "skipped": skipped,
    }
    for entry, device, destinations, answers in rows:
        if destinations == ["filler"]:
            result["filler_count"] += 1
        else:
            group = GROUPS[destinations[0].partition(":")[0]]
            result[group].append(result_row(entry, device, destinations, answers))
    return result


def list_text(result: Listing) -> str:
    """Return the list command's Markdown."""
    lines = [f"## {result['day']}"]
    for title, group in GROUP_TITLES:
        lines.append(f"### {title}")
        lines.extend(describe_row(row) for row in result[group])
    lines.append(
        f"フィラー {result['filler_count']} 件 / 読めなかった行 {result['skipped']} 件",
    )
    return "\n".join(lines)


def review(
    rows: Iterable[Classified], day: date, skipped: int, thresholds: Thresholds,
) -> Review:
    """Rank a day's rows: unjudged first, then the nearest to a threshold edge."""
    candidates: list[ReviewRow] = []
    for entry, device, destinations, answers in rows:
        distance = None
        if answers is not None:
            distance = min(abs(answers[qid] - boundary) for qid in QUESTION_IDS
                           for boundary in thresholds[qid].values())
        candidates.append(
            {**result_row(entry, device, destinations, answers), "distance": distance},
        )
    candidates.sort(key=lambda row: (
        not row["destinations"][0].startswith("unjudged:"), row["distance"] is None,
        row["distance"] or 0,
    ))
    return {"day": str(day), "candidates": candidates, "skipped": skipped}


def journal_days(path: Path) -> Iterator[date | None]:
    """Yield the days of a journal folder, newest first (None for one file)."""
    if path.suffix.lower() == ".jsonl":
        yield None
        return
    for daily in sorted(path.glob("*.jsonl"), reverse=True):
        try:
            yield date.fromisoformat(daily.stem)
        except ValueError:
            continue


def find_utterance(
    journal: Path, entry_id: str, local_device: str,
) -> tuple[Utterance, str]:
    """Return the utterance with an id and its device."""
    for device, paths in sources_by_device(journal, local_device).items():
        for path in paths:
            for day in journal_days(path):
                for entry in journal_rows(path, day):
                    if entry is not None and entry.id == entry_id:
                        return entry, device
    raise ValueError(ENTRY_NOT_FOUND)


def valid_destinations(destinations: object) -> TypeGuard[list[str]]:
    """Tell whether a label target is one verdict or distinct actions."""
    values = json_list(destinations)
    if not values:
        return False
    names = [value for value in values if isinstance(value, str)
             and value in DESTINATIONS]
    return (len(names) == len(values) and len(set(names)) == len(names)
            and (len(names) == 1 or all(name.startswith("action:") for name in names)))


class LabelRecord(TypedDict):
    """One line of a labels file."""

    id: str
    target: list[str]
    observed: list[str]
    answers: Answers | None
    question_hash: object
    device: str
    timestamp: str


def triage_directory(journal: Path) -> Path:
    """Return the folder of labels, thresholds and reports for a journal root."""
    root = journal.parent if journal.suffix.lower() == ".jsonl" else journal
    return root / ".triage"


def add_label(
    journal: Path, entry_id: str, destinations: list[str], thresholds: Thresholds,
    *, use_jev: bool,
) -> LabelRecord:
    """Append the expected destinations of an utterance to this device's labels."""
    local_device = configured_device()
    entry, device = find_utterance(journal, entry_id, local_device)
    digest = question_hash(load_questions()) if use_jev else None
    answers: Answers | None = None
    if digest is not None:
        # Why: label observes what list shows; label has no --no-context, so
        # that is list's default, the answers asked with context.
        lines = cache_lines(cache_path(device, entry.timestamp.date()), digest,
                            include_context=True)
        answers = reused(lines.get(entry_id), digest, include_context=True)
    row: LabelRecord = {
        "id": entry_id, "target": destinations,
        "observed": (
            decide(answers, thresholds) if answers is not None
            else local_category(entry.text)
        ),
        "answers": answers,
        "question_hash": digest if answers is not None else None,
        "device": device, "timestamp": datetime.now(UTC).isoformat(),
    }
    directory = triage_directory(journal) / "labels"
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / f"{local_device}-cli.jsonl"
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    with os.fdopen(fd, "wb") as stream:
        stream.write((json.dumps(row) + "\n").encode("utf-8"))
    return row


class Label(TypedDict):
    """The latest label of an utterance; its answers are checked when scored."""

    id: str
    target: list[str]
    answers: object


class ScoredLabel(TypedDict):
    """A label whose saved answers cover the table."""

    id: str
    target: list[str]
    answers: Answers


def label_line(row: JsonObject) -> LabelLine | None:
    """Read a label line, or None when its target or timestamp is unreadable."""
    target, timestamp = row.get("target"), row.get("timestamp")
    if not valid_destinations(target) or not isinstance(timestamp, str):
        return None
    return {"target": target, "timestamp": timestamp, "answers": row.get("answers")}


def read_labels(directory: Path) -> list[Label]:
    """Return the latest label of each utterance."""
    latest: dict[str, tuple[str, Label]] = {}
    for path in sorted(directory.glob("*.jsonl")):
        for entry_id, line, _ in records(path):
            if (row := label_line(line)) is None:
                continue
            if entry_id not in latest or row["timestamp"] >= latest[entry_id][0]:
                latest[entry_id] = row["timestamp"], {
                    "id": entry_id, "target": row["target"], "answers": row["answers"],
                }
    return [label for _, label in latest.values()]


def scored_labels(labels: Iterable[Label]) -> list[ScoredLabel]:
    """Return the labels whose answers can be scored."""
    scored: list[ScoredLabel] = []
    for label in labels:
        answers = label["answers"]
        if valid_answers(answers, legacy_label=True):
            scored.append(
                {"id": label["id"], "target": label["target"], "answers": answers},
            )
    return scored


class Score(TypedDict):
    """How far the decisions are from the labels."""

    count: int
    weight: float
    filler_misses: int


class Evaluation(Score):
    """The output of the eval command."""

    unscored: int
    report: NotRequired[str]


class Tuning(TypedDict):
    """The output of the tune command."""

    training_count: int
    holdout_count: int
    proposal: Thresholds | None
    baseline: NotRequired[Score]
    candidate: NotRequired[Score]
    applied: NotRequired[bool]


def score(labels: Sequence[ScoredLabel], thresholds: Mapping[str, Band]) -> Score:
    """Weigh the misses: filler 10, an action as a thought 3, unjudged 0.5, else 1."""
    weight: float = 0
    filler_misses = 0
    for label in labels:
        expected = label["target"]
        actual = decide(label["answers"], thresholds, legacy_label=True)
        if set(expected) == set(actual):
            continue
        if actual == ["filler"]:
            filler_misses += 1
            weight += 10
        elif actual == ["thought"] and expected[0].startswith("action:"):
            weight += 3
        elif actual[0].startswith("unjudged:"):
            weight += 0.5
        else:
            weight += 1
    return {"count": len(labels), "weight": weight, "filler_misses": filler_misses}


def split_labels(
    labels: Iterable[ScoredLabel],
) -> tuple[list[ScoredLabel], list[ScoredLabel]]:
    """Split labels into training and holdout by a hash of the id."""
    training: list[ScoredLabel] = []
    holdout: list[ScoredLabel] = []
    for label in labels:
        bucket = int(hashlib.sha256(label["id"].encode("utf-8")).hexdigest(), 16) % 10
        (training if bucket < TRAINING_BUCKETS else holdout).append(label)
    return training, holdout


def find_thresholds(
    training: Sequence[ScoredLabel], thresholds: Thresholds,
) -> Thresholds:
    """Move one edge at a time while the training weight drops."""
    # Among candidates of equal weight, the one nearest the current thresholds wins:
    # the labels pick how far an edge moves, and a tie must not push it to the
    # smallest value tried (a wants_action yes edge of 0.025 once came out).
    def key(candidate: Thresholds) -> tuple[float, float]:
        weight = score(training, candidate)["weight"]
        return weight, sum(
            abs(candidate[q][b] - thresholds[q][b])
            for q in QUESTION_IDS for b in ("no", "yes")
        )

    best = dict(thresholds)
    best_key = key(best)
    while True:
        before = best_key
        for qid in QUESTION_IDS:
            current = best[qid]
            points = sorted({
                0, 1, *current.values(),
                *(label["answers"][qid] for label in training
                  if qid in label["answers"]),
            })
            middles = {(a + b) / 2 for a, b in pairwise(points)}
            boundaries = sorted(set(points) | middles)
            lower = [current["no"]] if qid.startswith("kind_") else boundaries
            for no in lower:
                for yes in boundaries:
                    if no >= yes:
                        continue
                    candidate = {**best, qid: {"no": no, "yes": yes}}
                    candidate_key = key(candidate)
                    if candidate_key < best_key:
                        best, best_key = candidate, candidate_key
        if best_key == before:
            return best


def tune(labels: Sequence[ScoredLabel], thresholds: Thresholds) -> Tuning:
    """Propose thresholds that lower the holdout weight without more filler misses."""
    training, holdout = split_labels(labels)
    result: Tuning = {
        "training_count": len(training), "holdout_count": len(holdout),
        "proposal": None,
    }
    if len(labels) < MIN_LABELS or not training or not holdout:
        return result
    candidate = find_thresholds(training, thresholds)
    baseline = score(holdout, thresholds)
    adjusted = score(holdout, candidate)
    result["baseline"] = baseline
    result["candidate"] = adjusted
    if (adjusted["weight"] < baseline["weight"]
            and adjusted["filler_misses"] <= baseline["filler_misses"]):
        result["proposal"] = candidate
    return result


def eval_text(result: Evaluation) -> str:
    """Return the eval command's text."""
    return (
        f"採点 {result['count']} 件 / 答えなし {result['unscored']} 件\n"
        f"誤りの重さ {result['weight']} / "
        f"フィラーへの取りこぼし {result['filler_misses']} 件"
    )


def common_options(parser: argparse.ArgumentParser) -> None:
    """Add the options every command takes."""
    parser.add_argument("--root", type=Path, default=argparse.SUPPRESS,
                        help="journal root or a single .jsonl file")
    parser.add_argument("--format", choices=("json", "text"), default=argparse.SUPPRESS)


def classification_options(parser: argparse.ArgumentParser) -> None:
    """Add the options of the commands that classify."""
    parser.add_argument("--no-jev", action="store_true", help="use local markers only")
    parser.add_argument("--no-context", action="store_true",
                        help="send only the utterance to Jev")


def build_parser() -> argparse.ArgumentParser:
    """Return the command line parser."""
    parser = argparse.ArgumentParser(description=__doc__)
    shared = argparse.ArgumentParser(add_help=False)
    common_options(parser)
    common_options(shared)
    commands = parser.add_subparsers(dest="command", required=True)
    list_parser = commands.add_parser(
        "list", parents=[shared], help="list a day of journal entries",
    )
    list_parser.add_argument("day", type=date.fromisoformat, metavar="YYYY-MM-DD")
    list_parser.add_argument("journal_dir", type=Path, nargs="?")
    classification_options(list_parser)
    label_parser = commands.add_parser(
        "label", parents=[shared], help="record the expected destinations for an entry",
    )
    label_parser.add_argument("id")
    label_parser.add_argument("destinations", nargs="+", metavar="destination")
    label_parser.add_argument("--no-jev", action="store_true",
                              help="record a label for a local-marker result")
    review_parser = commands.add_parser(
        "review", parents=[shared], help="rank candidates for review",
    )
    review_parser.add_argument(
        "day", type=date.fromisoformat, nargs="?",
        default=datetime.now(UTC).astimezone().date(), metavar="YYYY-MM-DD",
    )
    classification_options(review_parser)
    commands.add_parser(
        "eval", parents=[shared], help="score the answers saved with labels",
    )
    tune_parser = commands.add_parser(
        "tune", parents=[shared], help="propose thresholds using saved labels",
    )
    tune_parser.add_argument("--apply", action="store_true",
                             help="write an accepted proposal")
    return parser


def main(argv: Sequence[str] | None = None) -> None:
    """Run one command and print its JSON (or text with --format text)."""
    parser = build_parser()
    args = parser.parse_args(argv)

    journal = (
        getattr(args, "root", None) or getattr(args, "journal_dir", None)
        or configured_root()
    ).expanduser()
    directory = triage_directory(journal)
    threshold_path = directory / "thresholds.json"
    result: Listing | Review | LabelRecord | Evaluation | Tuning
    try:
        thresholds = read_thresholds(threshold_path)
        if args.command in ("list", "review"):
            rows, skipped = classify_day(journal, args.day, thresholds,
                                         use_jev=not args.no_jev,
                                         include_context=not args.no_context)
            if args.command == "list":
                result = listing(rows, args.day, skipped)
                text_output = list_text(result)
            else:
                result = review(rows, args.day, skipped, thresholds)
                lines = [f"{describe_row(row)} · ID {markdown(row['id'])}"
                         for row in result["candidates"]]
                text_output = "\n".join([f"## {result['day']}", *lines])
        elif args.command == "label":
            if not valid_destinations(args.destinations):
                parser.error("invalid destination")
            result = add_label(journal, args.id, args.destinations, thresholds,
                               use_jev=not args.no_jev)
            text_output = f"{result['id']} · {', '.join(result['target'])}"
        else:
            labels = read_labels(directory / "labels")
            scored = scored_labels(labels)
            if args.command == "eval":
                evaluation: Evaluation = {**score(scored, thresholds),
                                          "unscored": len(labels) - len(scored)}
                text_output = eval_text(evaluation)
                stamp = datetime.now(UTC).strftime("%Y%m%dT%H%M%S.%fZ")
                report = directory / "reports" / f"{stamp}.md"
                write_atomic(report, f"# {stamp}\n\n{text_output}\n")
                evaluation["report"] = str(report)
                result = evaluation
            else:
                result = tune(scored, thresholds)
                result["applied"] = bool(args.apply and result["proposal"])
                if result["applied"]:
                    write_atomic(threshold_path,
                                 json.dumps(result["proposal"], indent=2) + "\n")
                if result["proposal"] is None:
                    text_output = "採用条件を満たすしきい値の案はありません。"
                else:
                    saved_title = "しきい値を保存しました。"
                    title = saved_title if result["applied"] else "しきい値の案"
                    proposal = json.dumps(result["proposal"], indent=2)
                    text_output = f"{title}\n{proposal}"
    except (OSError, ValueError, RecursionError):
        parser.error(
            "could not read or write triage data, or the requested entry was not found",
        )
    is_text = getattr(args, "format", "json") == "text"
    sys.stdout.write((text_output if is_text else json.dumps(result)) + "\n")


if __name__ == "__main__":
    main()
