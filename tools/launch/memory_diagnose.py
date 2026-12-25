"""Classify the app-under-test memory curve of finished rounds (leak / sawtooth / step / flat).

Source: device/perf-process.jsonl (``physFootprint`` of the app process sampled by the Stub, so the
numbers are the *app's* memory - not Runner, not host screenshot caches).
"""
from __future__ import annotations

import json
import sys
from pathlib import Path
from typing import Any

from repro_report import load_perf_series, detect_memory_spikes

SLOPE_LEAK_MB_PER_MIN = 1.0   # sustained growth
TAIL_RISE_MB = 30.0           # floor of last quarter vs floor of first quarter
TAIL_QUARTER_RISE_MB = 20.0   # Q4 floor must still rise >= 20 MiB above Q3 floor (excludes plateaus)
STEP_MB = 80.0
WARMUP_S = 90.0               # launch/first-screens allocation is not a leak
MIN_SPAN_S = 240.0            # need a few minutes of steady state to judge a trend


def _slope_mb_per_min(points: list[tuple[float, float]]) -> float:
    n = len(points)
    if n < 3:
        return 0.0
    mt = sum(t for t, _ in points) / n
    mm = sum(m for _, m in points) / n
    den = sum((t - mt) ** 2 for t, _ in points)
    if den <= 0:
        return 0.0
    return sum((t - mt) * (m - mm) for t, m in points) / den * 60.0


def classify_segment(seg: list[dict[str, Any]]) -> dict[str, Any]:
    t0 = float(seg[0]["t"])
    full_peak = round(max(float(p["mb"]) for p in seg), 1)
    span = float(seg[-1]["t"]) - t0
    seg = [p for p in seg if float(p["t"]) - t0 >= WARMUP_S]
    if not seg or float(seg[-1]["t"]) - float(seg[0]["t"]) < MIN_SPAN_S - WARMUP_S:
        pid = seg[0]["pid"] if seg else 0
        return {"kind": "too_short", "samples": len(seg), "pid": pid, "span_s": round(span),
                "peak_mb": full_peak, "slope_mb_per_min": 0.0, "second_half_slope_mb_per_min": 0.0,
                "floor_rise_mb": 0.0, "tail_floor_rise_mb": 0.0,
                "biggest_step_mb": 0.0, "start_mb": 0.0, "end_mb": 0.0}
    pts = [(float(p["t"]), float(p["mb"])) for p in seg]
    mbs = [m for _, m in pts]
    q = max(1, len(mbs) // 4)
    head_floor, tail_floor = min(mbs[:q]), min(mbs[-q:])
    q3_slice = mbs[2 * q : 3 * q] if len(mbs) >= 8 else mbs[len(mbs) // 2 :]
    q3_floor = min(q3_slice) if q3_slice else head_floor
    slope = _slope_mb_per_min(pts)
    second_half_slope = _slope_mb_per_min(pts[len(pts) // 2 :])
    rise = tail_floor - head_floor
    tail_floor_rise = tail_floor - q3_floor
    biggest_step = max((b - a for a, b in zip(mbs, mbs[1:])), default=0.0)
    if len(mbs) < 6:
        kind = "too_few_samples"
    elif (
        slope >= SLOPE_LEAK_MB_PER_MIN
        and rise >= TAIL_RISE_MB
        and second_half_slope >= SLOPE_LEAK_MB_PER_MIN
        and tail_floor_rise >= TAIL_QUARTER_RISE_MB
    ):
        kind = "leak_suspect"        # floor keeps rising through Q3->Q4: memory is not stabilizing
    elif (biggest_step >= STEP_MB or rise >= STEP_MB) and rise >= TAIL_RISE_MB:
        kind = "step_growth"         # one heavy page/scene/level loaded then stabilized
    elif rise >= TAIL_RISE_MB:
        kind = "warmup_plateau"      # gradual cache warm-up that plateaued in the second half
    elif max(mbs) - min(mbs) >= STEP_MB:
        kind = "sawtooth"            # grows and gets reclaimed: normal cache behaviour
    else:
        kind = "flat"
    return {
        "kind": kind, "samples": len(mbs), "pid": seg[0]["pid"], "span_s": round(span),
        "start_mb": round(mbs[0], 1), "end_mb": round(mbs[-1], 1), "peak_mb": full_peak,
        "slope_mb_per_min": round(slope, 2), "second_half_slope_mb_per_min": round(second_half_slope, 2),
        "floor_rise_mb": round(rise, 1), "tail_floor_rise_mb": round(tail_floor_rise, 1),
        "biggest_step_mb": round(biggest_step, 1),
    }


def diagnose_round(round_dir: Path) -> dict[str, Any]:
    series = load_perf_series(round_dir)
    segments: list[list[dict[str, Any]]] = []
    for p in series:  # a relaunch changes pid and resets memory: analyse each process life separately
        if segments and segments[-1][-1]["pid"] == p["pid"]:
            segments[-1].append(p)
        else:
            segments.append([p])
    results = [classify_segment(s) for s in segments if s]
    worst = max(results, key=lambda r: r["peak_mb"], default=None)
    return {
        "run_id": Path(round_dir).name,
        "segments": results,
        "worst": worst,
        "spikes": [s["title"] for s in detect_memory_spikes(series)],
    }


def main(argv: list[str] | None = None) -> int:
    paths = [Path(a) for a in (argv if argv is not None else sys.argv[1:])]
    if not paths:
        print("usage: memory_diagnose.py <round_dir> [...]", file=sys.stderr)
        return 2
    for rd in paths:
        d = diagnose_round(rd)
        print(json.dumps(d, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
