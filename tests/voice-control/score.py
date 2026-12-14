"""Score JSONL trials in acquisition order, without printing transcripts.

Run python3 tests/voice-control/score.py trials.jsonl. Exit 0 means the report
was computed, not that a goal passed. Null means unobserved or inconclusive.

Each row has id (unique per variant), context (e.g. video), source (device or
replay), kind (wake, auto, stop, none or task), correct (true, false or null)
and variant (candidate by default, baseline or manual). Label the final state,
not a tentative decision. For tasks, correct must include the destination.

Use one clock for anchor_ms (cue end, speaker onset for auto), confirmed_ms
(correct state change) and painted_ms (first visible frame of that state).
Internal decision_ms, audio_ms and draw_ms are not physical observations.
The separate replay_hud section measures AppKit draws and provisional cues
relative to the scheduled anchor. Auto draw_ms is the initial indication.
Negative trials (none) use exposure_ms, false_wakes and false_stops.

Optional text pairs: reference/raw and expected_body/body. Use "" for silence
or lost text, null for missing evidence. critical_terms lists literal tokens
to count separately. expected_sends is 0 or 1. sends is the actual count.

For comparisons repeat the same input_id and start_state at least five times.
Use matching id across variants per repetition. Alternate variants in file
order. For tasks, elapsed_ms spans start through all corrections. Speedup
is the median of paired manual/candidate times. Error factors compare
baseline/candidate counts for identical references. Report no factor for
a zero count, missing comparison data or replay.
"""
import argparse
import json
import math
from collections import defaultdict
from pathlib import Path
from statistics import median

TRIGGERS = ("auto", "wake", "stop")
VARIANTS = ("baseline", "manual", "candidate")
CLOCK = ("anchor_ms", "confirmed_ms", "painted_ms")


def _validate(row):
    if not isinstance(row, dict):
        raise ValueError("expected a trial object")
    for key in ("id", "context"):
        if not isinstance(row.get(key), str) or not row[key].strip():
            raise ValueError(f"missing {key}")
    if row.get("source") not in ("device", "replay") or row.get("variant") not in VARIANTS:
        raise ValueError("invalid source or variant")
    if row.get("kind") not in (*TRIGGERS, "none", "task"):
        raise ValueError("invalid kind")
    if row.get("correct") is not None and type(row["correct"]) is not bool:
        raise ValueError("invalid correct")
    for key in (*CLOCK, "exposure_ms", "elapsed_ms", "draw_ms", "preview_draw_ms", "capture_ms"):
        value = row.get(key)
        if value is not None and (type(value) not in (float, int)
                                  or not math.isfinite(value) or value < 0
                                  or (key == "elapsed_ms" and value == 0)):
            raise ValueError(f"invalid {key}")
    times = [row[key] for key in CLOCK if row.get(key) is not None]
    if times != sorted(times):
        raise ValueError("expected anchor <= confirmation <= paint")
    for key in ("expected_sends", "sends", "false_wakes", "false_stops", "early_previews",
                "auto_candidates", "auto_confirmations", "rejected_source"):
        value = row.get(key)
        if value is not None and (type(value) is not int or value < 0):
            raise ValueError(f"invalid {key}")
    if row.get("expected_sends") not in (None, 0, 1):
        raise ValueError("expected_sends must be 0 or 1")
    for key in ("reference", "raw", "expected_body", "body", "input_id", "start_state"):
        if row.get(key) is not None and not isinstance(row[key], str):
            raise ValueError(f"invalid {key}")
    terms = row.get("critical_terms", [])
    if not isinstance(terms, list) or not all(isinstance(t, str) and t for t in terms):
        raise ValueError("invalid critical_terms")


def _distribution(values):
    values = sorted(values)
    if not values:
        return None
    n = len(values)
    return {"n": n, "min": values[0], "median": median(values),
            "p95": values[math.ceil(0.95 * n) - 1], "max": values[-1]}


def _edits(reference, actual):
    """Levenshtein counts, preferring substitutions in ties. Keep two rows."""
    previous = [(0, 0, j) for j in range(len(actual) + 1)]
    for i, a in enumerate(reference, 1):
        current = [(0, i, 0)]
        for j, b in enumerate(actual, 1):
            if a == b:
                current.append(previous[j - 1])
                continue
            s, d, add = previous[j - 1]
            ds, dd, da = previous[j]
            ins, ind, ina = current[-1]
            current.append(min((s + 1, d, add), (ds, dd + 1, da),
                               (ins, ind, ina + 1), key=sum))
        previous = current
    return previous[-1]


def _text(rows, expected, actual):
    sub = delete = insert = chars = missing = 0
    critical = None
    for row in rows:
        a, b = row.get(expected), row.get(actual)
        if a is None or b is None:
            missing += 1
            continue
        s, d, i = _edits(a, b)
        sub += s
        delete += d
        insert += i
        chars += len(a)
        if row.get("critical_terms"):
            terms = set(row["critical_terms"])
            critical = (critical or 0) + sum(abs(a.count(t) - b.count(t)) for t in terms)
    errors = sub + delete + insert
    return {"missing": missing, "characters": chars, "substitutions": sub,
            "deletions": delete, "insertions": insert, "errors": errors,
            "critical_errors": critical, "cer": errors / chars if chars and not missing else None}


def _timing(rows, misses, unknown):
    confirmed, painted = [], []
    within = late = 0
    for row in rows:
        if row.get("correct") is not True or row.get("anchor_ms") is None:
            continue
        anchor = row["anchor_ms"]
        state = row.get("confirmed_ms")
        frame = row.get("painted_ms") if row["source"] == "device" else None
        if state is not None:
            confirmed.append(state - anchor)
        if frame is not None:
            painted.append(frame - anchor)
        if state is not None and frame is not None:
            if state - anchor <= 100 and frame - anchor <= 100:
                within += 1
            else:
                late += 1
    n = len(rows)
    observed = rows[0]["source"] == "device" and (within + late + misses)
    return {"confirmed_ms": _distribution(confirmed), "painted_ms": _distribution(painted),
            "within_100ms": within, "rate": within / n if observed else None,
            "misses": misses, "miss_rate": None if unknown else misses / n, "late": late,
            "confirmed_late": sum(t > 100 for t in confirmed),
            "painted_late": sum(t > 100 for t in painted),
            "missing": n - misses - within - late}


def _outcome(row):
    if row["kind"] == "none":
        if any(row.get(k) for k in ("false_wakes", "false_stops", "sends")):
            return False
        if row.get("body") is not None and row["body"] != row.get("expected_body", ""):
            return False
        if row.get("correct") is True:
            if row.get("expected_body") is not None and row.get("body") is None:
                return None
            if not row.get("exposure_ms") or None in (row.get("false_wakes"), row.get("false_stops")):
                return None
    if row["kind"] != "task" or row.get("correct") is not True:
        return row.get("correct")
    if any(row.get(k) is None for k in ("expected_body", "body", "expected_sends", "sends")):
        return None
    return row["body"] == row["expected_body"] and row["sends"] == row["expected_sends"]


def _replay_hud(rows, kind):
    # A waiting indication is observable even when word agreement never completes.
    eligible = [r for r in rows if r.get("anchor_ms") is not None and r.get("complete") is True
                and (kind == "auto" or (r.get("correct") is True and r.get("confirmed_ms") is not None))]
    clocks = ["draw_ms"]
    if kind == "auto":
        clocks.append("capture_ms")
    if kind == "stop":
        clocks.append("preview_draw_ms")
    samples = {}
    for clock in clocks:
        delays = [r[clock] - r["anchor_ms"] for r in eligible
                  if r.get(clock) is not None and r[clock] >= r["anchor_ms"]]
        samples[clock] = {"distribution": _distribution(delays), "within_100ms": sum(t <= 100 for t in delays),
                          "unscored": len(rows) - len(delays)}
    return samples


def _summary(rows):
    n = len(rows)
    outcomes = [_outcome(row) for row in rows]
    successes = outcomes.count(True)
    failures = outcomes.count(False)
    unknown = n - successes - failures
    counts = [r["sends"] for r in rows if r.get("sends") is not None]
    sends = [r["sends"] - r["expected_sends"] for r in rows
             if r.get("expected_sends") is not None and r.get("sends") is not None]
    result = {"n": n, "correct": successes, "failures": failures,
              "unknown": unknown, "success_rate": None if unknown else successes / n,
              "elapsed_ms": _distribution(r["elapsed_ms"] for r in rows if r.get("elapsed_ms") is not None),
              "raw": _text(rows, "reference", "raw"), "body": _text(rows, "expected_body", "body"),
              "sends": {"actual": sum(counts) if len(counts) == n else None,
                        "unobserved": n - len(sends),
                        "extra": sum(max(d, 0) for d in sends) if sends else None,
                        "missing": sum(max(-d, 0) for d in sends) if sends else None}}
    kind = rows[0]["kind"]
    if kind in TRIGGERS and rows[0]["variant"] != "manual":
        result["timing"] = _timing(rows, failures, unknown)
        if rows[0]["source"] == "replay":
            result["replay_hud"] = _replay_hud(rows, kind)
    if rows[0]["source"] == "replay":
        for key in ("early_previews", "auto_candidates", "auto_confirmations", "rejected_source"):
            if all(row.get(key) is not None for row in rows):
                result[key] = sum(row[key] for row in rows)
    if kind == "none":
        for key in ("exposure_ms", "false_wakes", "false_stops"):
            result[key] = sum(r[key] for r in rows) if all(r.get(key) is not None for r in rows) else None
        exposure = result["exposure_ms"]
        wakes = result["false_wakes"]
        result["false_wakes_per_hour"] = wakes * 3600000 / exposure if exposure and wakes is not None else None
    return result


def _paired(rows, other):
    seq = [r for r in rows if r["variant"] in (other, "candidate")]
    if len(seq) < 10 or len(seq) % 2 or seq[0]["source"] != "device":
        return False
    for key in ("input_id", "start_state"):
        if not (seq[0].get(key) or "").strip() or any(r.get(key) != seq[0][key] for r in seq):
            return False
    return (all(a["variant"] != b["variant"] for a, b in zip(seq, seq[1:]))
            and all(a["id"] == b["id"] for a, b in zip(seq[::2], seq[1::2])))


def _group(rows):
    report = {k: rows[0][k] for k in ("source", "context", "kind")}
    by_variant = defaultdict(list)
    for row in rows:
        by_variant[row["variant"]].append(row)
    report.update({v: _summary(items) for v, items in by_variant.items()})
    report.update(raw_error_factor=None, body_error_factor=None, manual_speedup=None)
    if _paired(rows, "baseline"):
        trials = by_variant["baseline"] + by_variant["candidate"]
        for field, label in (("raw", "reference"), ("body", "expected_body")):
            old, new = report["baseline"][field], report["candidate"][field]
            if old["cer"] and new["cer"] and len({t[label] for t in trials}) == 1:
                report[field + "_error_factor"] = old["errors"] / new["errors"]
    if report["kind"] == "task" and _paired(rows, "manual"):
        tasks = by_variant["manual"] + by_variant["candidate"]
        if (all(_outcome(t) and t.get("elapsed_ms") for t in tasks)
                and len({(r["expected_body"], r["expected_sends"]) for r in tasks}) == 1):
            report["manual_speedup"] = median(m["elapsed_ms"] / c["elapsed_ms"] for m, c in
                                              zip(by_variant["manual"], by_variant["candidate"]))
    return report


def evaluate(rows):
    """Report each source, context and operation separately, retaining misses."""
    groups = defaultdict(list)
    seen = set()
    for item in rows:
        row = {"variant": "candidate", **item} if isinstance(item, dict) else item
        _validate(row)
        key = (row["variant"], row["id"])
        if key in seen:
            raise ValueError("duplicate trial id for variant")
        seen.add(key)
        groups[row["source"], row["context"], row["kind"]].append(row)
    return {"n": len(seen), "groups": [_group(items) for items in groups.values()]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trials", type=Path)
    args = parser.parse_args()
    try:
        with args.trials.open(encoding="utf-8") as stream:
            report = evaluate(json.loads(line) for line in stream if line.strip())
        print(json.dumps(report, ensure_ascii=False, indent=2, allow_nan=False))
    except (OSError, ValueError, OverflowError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
