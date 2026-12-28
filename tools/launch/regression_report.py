#!/usr/bin/env python3
"""Multi-app real-device regression & diff report generator for Peregrine.

Reads completed round directories under ``tools/launch/.local/rounds/run-*`` and
summarizes throughput, exploration quality, visual detector latency & class counts,
safety/crash gates, memory peak, and PASS/WARN/FAIL verdicts. Supports comparing
baseline vs current runs side by side.
"""
from __future__ import annotations

import argparse
import json
import re
import statistics
import sys
from pathlib import Path

from fsutil import iter_lines
from models import format_app_label, resolve_app_name
from typing import Any

DEFAULT_ROUNDS_DIR = Path(__file__).resolve().parent / ".local" / "rounds"

KEY_VISUAL_CLASSES = (
    "close_icon",
    "skip_icon",
    "ad_badge",
    "back_icon",
    "play_pause",
    "more_menu",
    "purchase_cta",
    "popup_modal",
)


def _extract_kv_int(line: str, key: str) -> int | None:
    m = re.search(rf"\b{re.escape(key)}\s+(\d+)\b", line)
    return int(m.group(1)) if m else None


def _extract_kv_float(line: str, key: str) -> float | None:
    m = re.search(rf"\b{re.escape(key)}\s+([0-9]+(?:\.[0-9]+)?)\b", line)
    return float(m.group(1)) if m else None


def _load_visual_defect_summary(round_dir: Path) -> tuple[int, dict[str, int]]:
    """Aggregate optional visual-defects.json and vlm-ui-defects.json counts."""
    total = 0
    by_kind: dict[str, int] = {}
    for vfname, kind_prefix in (("visual-defects.json", ""), ("vlm-ui-defects.json", "vlm:")):
        defects_json = round_dir / vfname
        if not defects_json.is_file():
            continue
        try:
            vd = json.loads(defects_json.read_text(encoding="utf-8"))
            total += int(vd.get("total_defects") or 0)
            if isinstance(vd.get("counts_by_kind"), dict):
                for k, v in vd["counts_by_kind"].items():
                    key = f"{kind_prefix}{k}" if kind_prefix else str(k)
                    by_kind[key] = by_kind.get(key, 0) + int(v)
        except (OSError, ValueError, TypeError, KeyError):
            continue
    return total, by_kind


def _load_repro_sidecar_metrics(round_dir: Path) -> tuple[int, str, float | None, int]:
    """Read suspected memory leaks, curve diagnosis, and sustained hitches from repro-cases.json."""
    suspected_leaks = 0
    memory_curve_kind = ""
    memory_slope_mb_per_min: float | None = None
    sustained_hitches = 0
    repro_cases_path = round_dir / "repro-cases.json"
    if not repro_cases_path.is_file():
        return suspected_leaks, memory_curve_kind, memory_slope_mb_per_min, sustained_hitches
    try:
        rc_data = json.loads(repro_cases_path.read_text(encoding="utf-8"))
        leaks = rc_data.get("memory_leaks") or []
        if isinstance(leaks, list):
            suspected_leaks = len(leaks)
        md = rc_data.get("memory_diagnosis") or {}
        if isinstance(md, dict):
            for seg in md.get("segments") or []:
                if seg.get("kind") == "leak_suspect":
                    memory_curve_kind = "leak_suspect"
                    memory_slope_mb_per_min = float(seg.get("slope_mb_per_min") or 0.0)
                    break
            if not memory_curve_kind and isinstance(md.get("worst"), dict):
                memory_curve_kind = str(md["worst"].get("kind") or "")
        sh = rc_data.get("sustained_hitches") or []
        if isinstance(sh, list):
            sustained_hitches = len(sh)
    except (OSError, ValueError, TypeError, KeyError):
        pass
    return suspected_leaks, memory_curve_kind, memory_slope_mb_per_min, sustained_hitches


def parse_round(round_dir: Path) -> dict[str, Any]:
    """Parse a single Peregrine round directory into structured metrics."""
    round_dir = Path(round_dir)
    run_id = round_dir.name
    status_path = round_dir / "run-status.json"
    status = json.loads(status_path.read_text(encoding="utf-8")) if status_path.exists() else {}

    log_files = sorted(round_dir.glob("*.log"))
    bundle_id = str(status.get("bundle_id") or "").strip()
    app_version = ""
    explore_line = ""
    anomaly_line = ""
    model_line = ""
    pulse_stalled = False
    if log_files:
        import fsutil
        re_bundle_env = re.compile(r"PEREGRINE_BUNDLE_?ID[=:]\s*([A-Za-z0-9._-]+)")
        re_bundle_json = re.compile(r'"bundle_id"\s*:\s*"([^"]+)"')
        re_bundle_act = re.compile(r"activity\s+([a-zA-Z0-9_-]+\.[a-zA-Z0-9._-]+)")
        re_ver_env = re.compile(r"PEREGRINE_APP_VERSION[=:]\s*([^\s\"']+)")
        re_ver_json = re.compile(r'"app_version"\s*:\s*"([^"]+)"')
        fallback_bundle = ""
        for line in fsutil.iter_lines(log_files[0]):
            if not bundle_id:
                m = re_bundle_env.search(line) or re_bundle_json.search(line)
                if m:
                    bundle_id = m.group(1)
                elif not fallback_bundle:
                    m2 = re_bundle_act.search(line)
                    if m2:
                        fallback_bundle = m2.group(1)
            if not app_version:
                mv = re_ver_env.search(line) or re_ver_json.search(line)
                if mv:
                    app_version = mv.group(1)
            if not pulse_stalled and "pulse_stalled" in line:
                pulse_stalled = True
            if "explore score " in line:
                explore_line = line
            elif "anomaly summary " in line:
                anomaly_line = line
            elif "visual model loaded " in line:
                model_line = line.split("visual model loaded ", 1)[1].strip()
        if not bundle_id and fallback_bundle:
            bundle_id = fallback_bundle

    steps = _extract_kv_int(explore_line, "steps") or 0
    actions = _extract_kv_int(explore_line, "actions") or 0
    change_rate = _extract_kv_float(explore_line, "change_rate") or 0.0
    max_same_streak = _extract_kv_int(explore_line, "max_same_streak") or 0
    outside_steps = _extract_kv_int(explore_line, "outside_steps") or 0
    clicks = _extract_kv_int(explore_line, "clicks") or 0

    suspected_crash = (_extract_kv_int(anomaly_line, "suspected_crash") or 0) + (_extract_kv_int(anomaly_line, "suspected_crash_restart") or 0)
    ad_close_req = _extract_kv_int(anomaly_line, "ad_exit_close_requests") or 0
    ad_close_ok = _extract_kv_int(anomaly_line, "ad_exit_successful_commands")
    if ad_close_ok is None:
        ad_close_ok = _extract_kv_int(anomaly_line, "ad_exit_close_succeeded") or 0

    # Parse events JSONL
    events_path = round_dir / "device" / "peregrine-events.jsonl"
    start_uptime: float | None = None
    end_uptime: float | None = None
    visual_durations: list[float] = []
    visual_cache_hits = 0
    class_counts: dict[str, int] = {c: 0 for c in KEY_VISUAL_CLASSES}
    restarts = 0
    purchase_clicks = 0
    net_error_count = 0
    net_5xx_count = 0
    lifecycle_stress_pulses = 0
    image_preview_exhausted = status.get("end_reason") == "image_preview_exhausted"

    if events_path.exists():
        for raw in iter_lines(events_path):
            if not raw.strip():
                continue
            try:
                ev = json.loads(raw)
            except ValueError:
                continue
            et = ev.get("event_type", "")
            up = ev.get("uptime")
            if isinstance(up, (int, float)):
                if start_uptime is None:
                    start_uptime = float(up)
                end_uptime = float(up)
            if not bundle_id and isinstance(ev.get("bundle_id"), str) and ev["bundle_id"]:
                bundle_id = ev["bundle_id"]
            if not bundle_id and et == "task_start" and isinstance(ev.get("result"), str) and "." in ev["result"]:
                bundle_id = ev["result"].strip()
            if et == "observation_visual_detector":
                if ev.get("cache_hit"):
                    visual_cache_hits += 1
                else:
                    dur = ev.get("duration_ms")
                    if isinstance(dur, (int, float)):
                        visual_durations.append(float(dur))
                    classes = ev.get("classes") or {}
                    if isinstance(classes, dict):
                        for k, v in classes.items():
                            if isinstance(v, int):
                                class_counts[k] = class_counts.get(k, 0) + v
            elif et == "app_restart" and ev.get("phase") in ("attempt", "restart_requested"):
                restarts += 1
            elif et in ("purchase_click", "paywall_purchase_click"):
                purchase_clicks += 1
            elif et == "lifecycle_stress" and ev.get("phase") == "foreground_return":
                lifecycle_stress_pulses += 1
            elif et == "stub_net_errors":
                errs = ev.get("errors")
                if isinstance(errs, list):
                    for item in errs:
                        if isinstance(item, dict):
                            net_error_count += 1
                            if int(item.get("status") or 0) >= 500 or int(item.get("error_code") or 0) != 0:
                                net_5xx_count += 1

    # Parse perf-report.txt / perf-process.jsonl for peak MiB and launch count (distinct pids)
    peak_mb: float | None = None
    launches = 0
    perf_report = round_dir / "device" / "perf-report.txt"
    if perf_report.exists():
        pt = perf_report.read_text(encoding="utf-8", errors="ignore")
        m_peak = re.search(r"内存峰值\s+([0-9]+(?:\.[0-9]+)?)\s*MiB", pt)
        if m_peak:
            peak_mb = float(m_peak.group(1))
        pids = set(re.findall(r"^\s*pid\s+(\d+)\b", pt, flags=re.MULTILINE))
        if pids:
            launches = len(pids)
    if launches == 0:
        launches = max(1, restarts + 1) if actions > 0 or steps > 0 else restarts

    # Parse perf-fps.jsonl for active P10 FPS and low-FPS count (< 40 fps)
    fps_p10: float | None = None
    fps_low_count = 0
    fps_path = round_dir / "device" / "perf-fps.jsonl"
    if fps_path.is_file():
        active_fps: list[float] = []
        for raw in iter_lines(fps_path):
            if not raw.strip():
                continue
            try:
                v = json.loads(raw).get("fps")
            except (ValueError, AttributeError):
                continue
            if isinstance(v, (int, float)) and float(v) > 0.0:
                fv = float(v)
                active_fps.append(fv)
                if fv < 40.0:
                    fps_low_count += 1
        if active_fps:
            active_fps.sort()
            fps_p10 = round(active_fps[max(0, int(len(active_fps) * 0.10) - 1)], 1)

    # Parse crash report (prefer structured crash-summary.json when available)
    crashes = suspected_crash
    jetsam = 0
    crash_json = round_dir / "crash" / "crash-summary.json"
    crash_md = round_dir / "crash" / "crash-report.md"
    if crash_json.exists():
        try:
            cj = json.loads(crash_json.read_text(encoding="utf-8"))
            crashes = max(crashes, int(cj.get("crashes", 0)))
            jetsam = max(jetsam, int(cj.get("jetsam", 0)))
        except (OSError, ValueError, TypeError, KeyError):
            pass
    elif crash_md.exists():
        ct = crash_md.read_text(encoding="utf-8", errors="ignore")
        m_c = re.search(r"crash(?:es)?\s*[:=]\s*(\d+)", ct, flags=re.IGNORECASE)
        m_j = re.search(r"jetsam\s*[:=]\s*(\d+)", ct, flags=re.IGNORECASE)
        if m_c:
            crashes = max(crashes, int(m_c.group(1)))
        if m_j:
            jetsam = max(jetsam, int(m_j.group(1)))

    duration_min = 0.0
    if start_uptime is not None and end_uptime is not None and end_uptime > start_uptime:
        duration_min = (end_uptime - start_uptime) / 60.0
    actions_per_min = (actions / duration_min) if duration_min > 0.05 else 0.0

    first_frame_ms = visual_durations[0] if visual_durations else None
    post_first = visual_durations[1:] if len(visual_durations) > 1 else visual_durations
    median_ms = statistics.median(post_first) if post_first else None
    max_ms = max(post_first) if post_first else None
    le20_frames = sum(1 for d in post_first if d <= 20.0)
    ge100_frames = sum(1 for d in post_first if d >= 100.0)

    # Gate verdict
    fail_reasons: list[str] = []
    warn_reasons: list[str] = []
    end_reason = str(status.get("end_reason") or "unknown")
    evidence = str(status.get("evidence") or "unknown")
    if crashes > 0:
        fail_reasons.append(f"crashes={crashes}")
    if jetsam > 0:
        fail_reasons.append(f"jetsam={jetsam}")
    if purchase_clicks > 0:
        fail_reasons.append(f"purchase_clicks={purchase_clicks}")
    if pulse_stalled:
        fail_reasons.append("pulse_stalled")
    if status and evidence != "complete":
        fail_reasons.append(f"evidence={evidence}")
    if status and end_reason != "duration":
        fail_reasons.append(f"end_reason={end_reason}")
    if median_ms is not None and median_ms > 25.0:
        fail_reasons.append(f"median_ms={median_ms:.1f}>25")

    if median_ms is not None and 20.0 < median_ms <= 25.0:
        warn_reasons.append(f"median_ms={median_ms:.1f}>20")
    if ge100_frames > 0:
        warn_reasons.append(f"ge100_frames={ge100_frames}")
    if max_same_streak >= 40:
        warn_reasons.append(f"max_same_streak={max_same_streak}")
    if steps > 0 and (outside_steps / steps) >= 0.25:
        warn_reasons.append(f"outside_rate={outside_steps/steps:.2f}")
    if duration_min >= 5.0 and actions_per_min < 2.0:
        warn_reasons.append(f"low_throughput={actions_per_min:.2f}/m")

    visual_defects, visual_defect_kinds = _load_visual_defect_summary(round_dir)
    if visual_defects > 0:
        kinds_str = ",".join(f"{k}={v}" for k, v in sorted(visual_defect_kinds.items()))
        warn_reasons.append(f"visual_defects={visual_defects}({kinds_str})" if kinds_str else f"visual_defects={visual_defects}")

    suspected_leaks, memory_curve_kind, memory_slope_mb_per_min, sustained_hitches = _load_repro_sidecar_metrics(round_dir)

    verdict = "FAIL" if fail_reasons else ("WARN" if warn_reasons else "PASS")

    app_name = resolve_app_name(bundle_id or run_id, explicit=str(status.get("app_name") or ""))

    return {
        "run_id": run_id,
        "bundle_id": bundle_id or run_id,
        "app_name": app_name,
        "app_version": app_version,
        "duration_min": round(duration_min, 2),
        "end_reason": end_reason,
        "evidence": evidence,
        "steps": steps,
        "actions": actions,
        "actions_per_min": round(actions_per_min, 1),
        "change_rate": round(change_rate, 2),
        "max_same_streak": max_same_streak,
        "launches": launches,
        "outside_steps": outside_steps,
        "clicks": clicks,
        "ad_close_requests": ad_close_req,
        "ad_close_succeeded": ad_close_ok,
        "visual_frames": len(post_first),
        "visual_cache_hits": visual_cache_hits,
        "first_frame_ms": round(first_frame_ms, 1) if first_frame_ms is not None else None,
        "median_ms": round(median_ms, 1) if median_ms is not None else None,
        "max_ms": round(max_ms, 1) if max_ms is not None else None,
        "le20_frames": le20_frames,
        "ge100_frames": ge100_frames,
        "class_counts": {k: class_counts.get(k, 0) for k in KEY_VISUAL_CLASSES},
        "purchase_clicks": purchase_clicks,
        "crashes": crashes,
        "jetsam": jetsam,
        "visual_defects": visual_defects,
        "visual_defect_kinds": visual_defect_kinds,
        "pulse_stalled": pulse_stalled,
        "image_preview_exhausted": image_preview_exhausted,
        "peak_mb": round(peak_mb, 1) if peak_mb is not None else None,
        "fps_p10": fps_p10,
        "fps_low_count": fps_low_count,
        "net_error_count": net_error_count,
        "net_5xx_count": net_5xx_count,
        "suspected_leaks": suspected_leaks,
        "memory_curve_kind": memory_curve_kind,
        "memory_slope_mb_per_min": memory_slope_mb_per_min,
        "sustained_hitches": sustained_hitches,
        "lifecycle_stress_pulses": lifecycle_stress_pulses,
        "model_log": model_line,
        "verdict": verdict,
        "fail_reasons": fail_reasons,
        "warn_reasons": warn_reasons,
        "reasons": fail_reasons + warn_reasons,
    }


def format_markdown(rows: list[dict[str, Any]], baseline_rows: list[dict[str, Any]] | None = None) -> str:
    """Render structured run metrics (and optional baseline diff) as Markdown."""
    lines = [
        "| Run | Bundle | Verdict | Act/m | Chg | Streak | Launch/Out | Vis Med/Max (>=100) | C/S/A/B/P | Pur(box/clk) | Peak MiB | Mem/Hitch | Notes |",
        "|---|---|---|---:|---:|---:|---:|---|---|---|---|---:|---|",
    ]
    for r in rows:
        cc = r["class_counts"]
        csabp = f"{cc['close_icon']}/{cc['skip_icon']}/{cc['ad_badge']}/{cc['back_icon']}/{cc['play_pause']}"
        vis = (
            f"{r['median_ms']:.0f}/{r['max_ms']:.0f}ms ({r['ge100_frames']})"
            if r["median_ms"] is not None
            else "-"
        )
        peak = f"{r['peak_mb']:.1f}" if r["peak_mb"] is not None else "-"
        mkind = str(r.get("memory_curve_kind") or "-")
        if mkind == "leak_suspect" and r.get("memory_slope_mb_per_min") is not None:
            mkind = f"leak(+{float(r['memory_slope_mb_per_min']):.1f}/m)"
        mem_hitch = f"{mkind} / {int(r.get('sustained_hitches') or 0)}"
        notes = ", ".join(r["fail_reasons"] + r["warn_reasons"]) or "ok"
        app_col = format_app_label(r["bundle_id"], r.get("app_name") or "", markdown_code=True)
        lines.append(
            f"| `{r['run_id']}` | {app_col} | **{r['verdict']}** | "
            f"{r['actions_per_min']:.1f} | {r['change_rate']:.2f} | {r['max_same_streak']} | "
            f"{r['launches']}/{r['outside_steps']} | {vis} | {csabp} | "
            f"{cc['purchase_cta']}/{r['purchase_clicks']} | {peak} | {mem_hitch} | {notes} |"
        )

    if baseline_rows:
        base_by_bundle = {b["bundle_id"]: b for b in baseline_rows}
        diff_lines = [
            "",
            "### Baseline Diff (Current - Baseline)",
            "| Bundle | d(Act/m) | d(Chg) | d(Streak) | d(Out) | d(Vis Med ms) | Status |",
            "|---|---:|---:|---:|---:|---:|---|",
        ]
        matched = 0
        for r in rows:
            b = base_by_bundle.get(r["bundle_id"])
            if not b:
                continue
            matched += 1
            d_apm = r["actions_per_min"] - b["actions_per_min"]
            d_chg = r["change_rate"] - b["change_rate"]
            d_str = r["max_same_streak"] - b["max_same_streak"]
            d_out = r["outside_steps"] - b["outside_steps"]
            if r["median_ms"] is not None and b["median_ms"] is not None:
                d_med = f"{r['median_ms'] - b['median_ms']:+.1f}"
            else:
                d_med = "-"
            app_label = format_app_label(r["bundle_id"], r.get("app_name") or "")
            diff_lines.append(
                f"| {app_label} | {d_apm:+.1f} | {d_chg:+.2f} | {d_str:+d} | {d_out:+d} | {d_med} | {b['verdict']} -> {r['verdict']} |"
            )
        if matched:
            lines.extend(diff_lines)
    return "\n".join(lines)


def _resolve_runs(rounds_dir: Path, run_args: list[str] | None, latest: int) -> list[Path]:
    if run_args:
        out: list[Path] = []
        for item in run_args:
            p = Path(item)
            out.append(p if p.exists() else rounds_dir / item)
        return out
    all_runs = sorted([p for p in rounds_dir.glob("run-*") if p.is_dir()])
    return all_runs[-latest:] if latest > 0 else all_runs


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--rounds-dir", type=Path, default=DEFAULT_ROUNDS_DIR)
    ap.add_argument("--runs", nargs="+", default=None, help="Specific run IDs or directory paths")
    ap.add_argument("--latest", type=int, default=6, help="Number of most recent runs when --runs is omitted")
    ap.add_argument("--baseline", nargs="+", default=None, help="Optional baseline run IDs/paths for diff")
    ap.add_argument("--format", choices=("markdown", "json"), default="markdown")
    args = ap.parse_args(argv)

    run_dirs = _resolve_runs(args.rounds_dir, args.runs, args.latest)
    rows = [parse_round(d) for d in run_dirs if d.exists()]
    base_rows = (
        [parse_round(d) for d in _resolve_runs(args.rounds_dir, args.baseline, 0) if d.exists()]
        if args.baseline
        else None
    )

    if args.format == "json":
        payload: dict[str, Any] = {"runs": rows}
        if base_rows is not None:
            payload["baseline"] = base_rows
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        print(format_markdown(rows, base_rows))

    return 1 if any(r["verdict"] == "FAIL" for r in rows) else 0


if __name__ == "__main__":
    raise SystemExit(main())
