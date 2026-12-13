#!/usr/bin/env python3
"""Score the classification gates with current questions and labeled utterances.

Each JSONL row needs "id", an "expect" or app "outcome" (drop, memo, route:<kind>),
and a journal "device" and "day" or an explicit "text". The latest label wins.
Use only cached answers with context. --recorded separately scores the answers
saved with each label, grouped by question hash. Never ask Jev or write a cache.
Assumes light routes for every kind, before extra verification or route limits.

With --proposals, count first recorded decisions and send attempts by trigger.
The optional labels file measures coverage only. Do not infer delivery or accuracy.
"""
from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from dataclasses import dataclass
from datetime import date, datetime
from itertools import product
from pathlib import Path
from typing import TYPE_CHECKING

if TYPE_CHECKING or __package__:
    from . import journal_triage as jt
else:
    import journal_triage as jt


@dataclass(frozen=True)
class _Label:
    expect: str
    target: str
    device: str
    day: str
    text: str | None
    digest: str | None
    saved: jt.Answers | None


def _labels(path: Path, *, recorded: bool) -> dict[str, _Label]:
    latest: dict[str, _Label] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        record = jt.json_object(json.loads(line)) if line.strip() else None
        row = {k: v for k, v in (record or {}).items() if isinstance(v, str)}
        expected = row.get("expect") or row.get("outcome")
        if not record or not expected:
            continue
        target = record.get("target")
        exact = expected
        if (jt.valid_destinations(target) and len(target) == 1
                and target[0].startswith("action:")):
            exact = target[0].replace("action:", "route:")
        latest[row["id"]] = _Label(
            expected, exact, row.get("device", ""), row.get("day", ""), row.get("text"),
            row.get("question_hash"),
            jt.triage_answers(record.get("answers")) if recorded else None,
        )
    return latest


def _journal_rows(
    root: Path, labels: dict[str, _Label], bands: jt.Thresholds,
) -> dict[str, jt.Classified]:
    if not root.exists():
        return {}
    sources = jt.sources_by_device(root, jt.configured_device())
    digest = jt.question_hash(jt.load_questions())
    rows: dict[str, jt.Classified] = {}
    days = {(r.device, r.day) for r in labels.values() if r.device and r.day}
    for device, stamp in sorted(days):
        if device not in sources:
            continue
        day = date.fromisoformat(stamp)
        cached = jt.cache_lines(
            jt.cache_path(device, day), digest, include_context=True,
        )
        for source in sources[device]:
            for entry in jt.journal_rows(source, day):
                if not entry or not entry.id:
                    continue
                label = labels.get(entry.id)
                if not label or label.device != device or label.day != stamp:
                    continue
                answers = jt.reused(cached.get(entry.id), digest, include_context=True)
                rows[entry.id] = (entry, device, jt.decide(answers, bands), answers)
    return rows


def _text_rows(
    labels: dict[str, _Label], bands: jt.Thresholds,
) -> dict[str, jt.Classified]:
    # Why: use the original scratch journal's cache without sending text on a miss.
    start = datetime.fromisoformat("2026-01-01T10:00:00+09:00")
    digest = jt.question_hash(jt.load_questions())
    cached = jt.cache_lines(jt.cache_path("eval", start.date()), digest,
                            include_context=True)
    rows: dict[str, jt.Classified] = {}
    for key, label in labels.items():
        if label.text:
            entry = jt.Utterance(start, label.text, "ウェイク", None, None, key)
            answers = jt.reused(cached.get(key), digest, include_context=True)
            rows[key] = (entry, "eval", jt.decide(answers, bands), answers)
    return rows


def _routing(labels: dict[str, _Label], predicted: dict[str, str]) -> jt.JsonObject:
    correct = {key for key, got in predicted.items() if labels[key].target == got}
    sends = {key for key, got in predicted.items() if got.startswith("route:")}
    unknown = sum(labels[key].target == "memo"
                  and jt.label_outcome(predicted[key]) == "memo" for key in sends)
    known = len(sends) - unknown
    right = len(sends & correct)
    counts = Counter(predicted.values())
    available = len(predicted) - counts["missing"]
    return {
        "labels": len(predicted), "missing": counts["missing"], "right": len(correct),
        "review": counts["review"],
        "review_rate": counts["review"] / available if available else None,
        "automatic": len(sends), "automatic_right": right, "automatic_unknown": unknown,
        "automatic_precision": right / known if known else None,
    }


def _recorded(
    labels: dict[str, _Label], rows: dict[str, jt.Classified], bands: jt.Thresholds,
) -> dict[str, jt.JsonObject]:
    by_hash: dict[str, dict[str, str]] = {}
    for key, label in labels.items():
        if not label.digest:
            continue
        got = "missing"
        if key in rows and label.saved:
            entry, device, _, _ = rows[key]
            row = (entry, device, jt.decide(label.saved, bands), label.saved)
            got = jt.outcome(row, thresholds=bands, exact_kind=True)
        by_hash.setdefault(label.digest, {})[key] = got
    return {digest: _routing(labels, values) for digest, values in by_hash.items()}


def _label_coverage(
    path: Path, first: dict[str, str], candidates: int,
) -> jt.JsonObject:
    outcomes = {"drop", "memo", *(f"route:{kind}" for kind in jt.KINDS)}
    known: set[str] = set()
    unreadable = 0
    for key, row, _ in jt.records(path, strict=True, unread=True):
        expected = row.get("expect") or row.get("outcome")
        target = row.get("target")
        valid = (isinstance(expected, str) and expected in outcomes) or (
            expected is None and jt.valid_destinations(target)
            and not target[0].startswith("unjudged:")
        )
        if key.strip() and jt.text(key) and valid:
            known.add(key)
        else:
            unreadable += 1
    counts = Counter(first.get(key, "unmatched") for key in known)
    matched = counts["pending"] + counts["review"]
    return {
        "pending": counts["pending"], "review": counts["review"],
        "other": len(known) - matched - counts["unmatched"],
        "unlabeled_candidates": candidates - matched, "unmatched": counts["unmatched"],
        "unreadable_lines": unreadable,
    }


def _proposals(path: Path, labels: Path | None) -> jt.JsonObject:
    stages = ("pending", "review", "listed", "hidden")
    first: dict[str, str] = {}
    held: set[str] = set()
    starts = {"timer": 0, "manual": 0, "unknown": 0}
    unreadable = 0
    for key, row, _ in jt.records(path, strict=True, unread=True):
        if not key.strip() or not jt.text(key):
            unreadable += 1
            continue
        stage = row.get("stage")
        if stage == "executing":
            trigger = row.get("sendTrigger")
            if not isinstance(trigger, str) or trigger not in starts:
                trigger = "unknown"
            starts[trigger] += 1
        # Why: a history starting mid-run cannot reveal the original decision.
        if key not in first:
            first[key] = (
                stage if isinstance(stage, str) and stage in stages else "unknown"
            )
        elif first[key] == "pending" and stage == "review":
            held.add(key)
    counts = Counter(first.values())
    candidates = counts["pending"] + counts["review"]
    return {
        "utterances": len(first),
        "initial": {stage: counts[stage] for stage in (*stages, "unknown")},
        "candidates": candidates,
        "initial_review_rate": counts["review"] / candidates if candidates else None,
        "pending_to_review": len(held), "unreadable_lines": unreadable,
        "send_starts": starts,
        "labels": _label_coverage(labels, first, candidates) if labels else None,
        "accuracy": None,
    }


def _scores(args: argparse.Namespace) -> jt.JsonObject:
    root = args.root or jt.configured_root()
    labels = _labels(args.labels, recorded=args.recorded)
    bands = jt.read_thresholds(jt.triage_directory(root) / "thresholds.json")
    rows = _journal_rows(root, labels, bands)
    loose = {k: r for k, r in labels.items() if r.text and not r.day and not r.device}
    if loose:
        rows.update(_text_rows(loose, bands))

    def predict(key: str, lines: dict[str, float]) -> str:
        row = rows.get(key)
        if not row:
            return "missing"
        return jt.outcome(row, lines, thresholds=bands, exact_kind=True)

    exact = {key: predict(key, jt.GATE_LINES) for key in labels}
    predictions = {key: jt.label_outcome(value) for key, value in exact.items()}
    wrong = {key: f"{labels[key].expect} -> {got}"
             for key, got in predictions.items() if labels[key].expect != got}
    result: jt.JsonObject = {
        "labels": len(labels), "right": len(labels) - len(wrong),
        "missing": sum(got == "missing" for got in predictions.values()),
        "wrong": Counter(wrong.values()), "wrong_ids": list(wrong),
        "routing": _routing(labels, exact),
    }
    if args.recorded:
        result["recorded"] = _recorded(labels, rows, bands)
    if args.sweep:
        tried: list[tuple[int, float, dict[str, float]]] = []
        for session, keep, automatic in product([0.5, 0.6, 0.7, 0.8, 0.9], repeat=3):
            if automatic < keep:
                continue
            lines = {**jt.GATE_LINES, "session": session,
                     "keep": keep, "keep_automatic": automatic}
            right = sum(label.expect == jt.label_outcome(predict(key, lines))
                        for key, label in labels.items())
            distance = sum(abs(lines[k] - jt.GATE_LINES[k]) for k in lines)
            tried.append((right, -distance, lines))
        tried.sort(key=lambda t: (t[0], t[1]), reverse=True)
        result["sweep"] = {
            "current": jt.GATE_LINES,
            "best": [
                {"right": n, **lines, "routing": _routing(
                    labels, {key: predict(key, lines) for key in labels},
                )}
                for n, _, lines in tried[:5]
            ],
        }
    return result


def main() -> None:
    """Score labels or summarize only the supplied history without identifiers."""
    parser = argparse.ArgumentParser(description=__doc__, exit_on_error=False)
    parser.add_argument("labels", type=Path, nargs="?")
    parser.add_argument("--proposals", type=Path)
    parser.add_argument("--root", type=Path)
    parser.add_argument("--sweep", action="store_true")
    parser.add_argument("--recorded", action="store_true")
    try:
        args, extra = parser.parse_known_args()
    except argparse.ArgumentError:
        parser.error("invalid arguments")
    if extra:
        parser.error("unexpected arguments")
    if args.proposals is not None:
        if args.root or args.sweep or args.recorded:
            parser.error("--proposals accepts only an optional label file")
        try:
            if not args.proposals.is_file():
                parser.error("proposal history unavailable")
            if args.labels and not args.labels.is_file():
                parser.error("label file unavailable")
            result = {"proposals": _proposals(args.proposals, args.labels)}
        except OSError:
            parser.error("unable to read input files")
    elif args.labels is not None:
        result = _scores(args)
    else:
        parser.error("provide labels or --proposals")
    sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
