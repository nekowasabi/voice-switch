#!/usr/bin/env python3
"""Boundary checks for the stop-word acceptance criteria."""
from verify import device, supported, timely

assert not supported(298, 298) and supported(299, 299)
assert not supported(100, 99) and supported(1000, 999)
assert not supported(0, 0)

stop = dict(kind="stop", correct=True, anchor_ms=1000, confirmed_ms=1090, painted_ms=1100,
            expected_body="本文", body="本文", expected_sends=0, sends=0, false_wakes=0, false_stops=0)
negative = dict(stop, kind="none", exposure_ms=2000)
assert timely(stop, "painted_ms")
assert not timely(dict(stop, painted_ms=1100.01), "painted_ms")
assert not timely(dict(stop, painted_ms=None, preview_draw_ms=1020, draw_ms=1090), "painted_ms")
assert not timely(dict(stop, confirmed_ms=999), "painted_ms")
assert device([negative] + [stop] * 299)
for fault in (dict(false_stops=1), dict(sends=1), dict(body="本文入力ストップ")):
    assert not device([dict(negative, **fault)] + [stop] * 299)
for fault in (dict(painted_ms=None), dict(painted_ms=1101), dict(correct=None)):
    assert not device([negative, dict(stop, **fault)] + [stop] * 999)
