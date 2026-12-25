#!/usr/bin/env python3
"""Generate a self-contained visual reproduction report (HTML + replay cases JSON)
for a completed Peregrine round.

Combines:
  - regression_report metrics & PASS/WARN/FAIL verdict
  - Crash / Jetsam / Hang / Memory-spike / Visual-defect incident detection
  - Inline SVG memory footprint curve from device/perf-process.jsonl
  - Base64-embedded annotated step screenshots from device/peregrine-shots.zip
  - Replayable action sequence JSON (repro-cases.json) for the last N steps before incidents

Zero third-party dependencies (pure Python stdlib).
"""
from __future__ import annotations

import argparse
import base64
import html
import json
import shutil
import subprocess
import math
import sys
import zipfile
from datetime import datetime
from pathlib import Path

from fsutil import atomic_write_text, iter_lines
from models import format_app_label
from typing import Any

LAUNCH_DIR = Path(__file__).resolve().parent
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

from regression_report import parse_round  # noqa: E402
from issue_draft import build_issue_draft  # noqa: E402

MEMORY_SPIKE_DELTA_MB = 80.0
MEMORY_HIGH_PEAK_MB = 600.0


def _parse_iso_ts(raw: str) -> float | None:
    if not raw:
        return None
    try:
        return datetime.fromisoformat(raw.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def load_perf_series(round_dir: Path) -> list[dict[str, Any]]:
    """Read (t_rel_s, mb, pid, threads) points from device/perf-process.jsonl."""
    perf_path = Path(round_dir) / "device" / "perf-process.jsonl"
    if not perf_path.is_file():
        return []
    raw_points: list[tuple[float, float, int, int]] = []
    for line in iter_lines(perf_path):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except ValueError:
            continue
        fp = row.get("physFootprint")
        ts = _parse_iso_ts(row.get("timestamp") or "")
        if not isinstance(fp, (int, float)) or fp <= 0 or ts is None:
            continue
        raw_points.append((ts, round(float(fp) / (1024 * 1024), 1), int(row.get("pid") or 0), int(row.get("threadCount") or 0)))
    if not raw_points:
        return []
    t0 = raw_points[0][0]
    return [
        {"t": round(ts - t0, 1), "epoch": ts, "mb": mb, "pid": pid, "threads": thr}
        for ts, mb, pid, thr in raw_points
    ]


def detect_memory_spikes(series: list[dict[str, Any]], delta_mb: float = MEMORY_SPIKE_DELTA_MB) -> list[dict[str, Any]]:
    spikes: list[dict[str, Any]] = []
    if len(series) < 2:
        return spikes
    # Track max jump within a 15-second sliding window for the same PID.
    for i in range(1, len(series)):
        cur = series[i]
        prev = series[i - 1]
        if cur["pid"] != prev["pid"]:
            continue
        jump = round(cur["mb"] - prev["mb"], 1)
        if jump >= delta_mb:
            spikes.append({
                "kind": "memory_spike",
                "t": cur["t"],
                "epoch": cur["epoch"],
                "title": f"单步内存暴涨 +{jump:.1f} MiB ({prev['mb']:.1f} → {cur['mb']:.1f} MiB)",
                "detail": f"t={cur['t']}s, pid={cur['pid']}, threads={cur['threads']}",
            })
    return spikes[:5]


def attribute_memory_growth(
    series: list[dict[str, Any]],
    shots: list[dict[str, Any]],
    *,
    min_delta_mb: float = 5.0,
    top_k: int = 5,
) -> list[dict[str, Any]]:
    """Align per-sample memory jumps with the nearest preceding action/activity."""
    if len(series) < 2:
        return []
    indexed_shots: list[tuple[float, dict[str, Any]]] = []
    for s in shots:
        raw_t = s.get("time")
        if isinstance(raw_t, (int, float)) and raw_t > 0:
            # Shot timestamps are ms epoch; normalize to seconds.
            sec = float(raw_t) / 1000.0 if raw_t > 1e11 else float(raw_t)
            indexed_shots.append((sec, s))
    indexed_shots.sort(key=lambda pair: pair[0])

    jumps: list[dict[str, Any]] = []
    for i in range(1, len(series)):
        prev, cur = series[i - 1], series[i]
        if cur["pid"] != prev["pid"]:
            continue
        delta = round(cur["mb"] - prev["mb"], 1)
        if delta < min_delta_mb:
            continue
        matched: dict[str, Any] | None = None
        if indexed_shots:
            # Find latest shot within [epoch - 15s, epoch + 1s]
            for ts, s in reversed(indexed_shots):
                if cur["epoch"] - 15.0 <= ts <= cur["epoch"] + 1.0:
                    matched = s
                    break
        jumps.append({
            "delta_mb": delta,
            "before_mb": prev["mb"],
            "after_mb": cur["mb"],
            "t": cur["t"],
            "pid": cur["pid"],
            "step": matched.get("step") if matched else None,
            "act": (matched.get("act") or "") if matched else "",
            "text": (matched.get("text") or "") if matched else "",
            "activity": (matched.get("activity") or "") if matched else "",
        })
    jumps.sort(key=lambda item: item["delta_mb"], reverse=True)
    return jumps[:top_k]


def load_fps_series(round_dir: Path) -> list[dict[str, Any]]:
    """Read active FPS samples from device/perf-fps.jsonl."""
    fps_path = Path(round_dir) / "device" / "perf-fps.jsonl"
    if not fps_path.is_file():
        return []
    raw_pts: list[tuple[float, float]] = []
    for line in iter_lines(fps_path):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except ValueError:
            continue
        fps = row.get("fps")
        ts = _parse_iso_ts(row.get("timestamp") or "")
        if isinstance(fps, (int, float)) and ts is not None:
            raw_pts.append((ts, round(float(fps), 1)))
    if not raw_pts:
        return []
    t0 = raw_pts[0][0]
    return [{"t": round(ts - t0, 1), "epoch": ts, "fps": fps} for ts, fps in raw_pts]


def attribute_fps_drops(
    fps_series: list[dict[str, Any]],
    shots: list[dict[str, Any]],
    *,
    low_fps_threshold: float = 40.0,
    top_k: int = 5,
) -> list[dict[str, Any]]:
    """Align active low-FPS samples (0 < fps < threshold) with nearest preceding action."""
    if not fps_series:
        return []
    indexed_shots: list[tuple[float, dict[str, Any]]] = []
    for s in shots:
        raw_t = s.get("time")
        if isinstance(raw_t, (int, float)) and raw_t > 0:
            sec = float(raw_t) / 1000.0 if raw_t > 1e11 else float(raw_t)
            indexed_shots.append((sec, s))
    indexed_shots.sort(key=lambda pair: pair[0])

    drops: list[dict[str, Any]] = []
    for pt in fps_series:
        fps = pt["fps"]
        if fps <= 0.0 or fps >= low_fps_threshold:
            continue
        matched: dict[str, Any] | None = None
        for ts, s in reversed(indexed_shots):
            if pt["epoch"] - 10.0 <= ts <= pt["epoch"] + 1.0:
                matched = s
                break
        drops.append({
            "fps": fps,
            "t": pt["t"],
            "step": matched.get("step") if matched else None,
            "act": (matched.get("act") or "") if matched else "",
            "text": (matched.get("text") or "") if matched else "",
            "activity": (matched.get("activity") or "") if matched else "",
        })
    drops.sort(key=lambda item: item["fps"])
    return drops[:top_k]


def detect_sustained_hitches(
    fps_series: list[dict[str, Any]],
    shots: list[dict[str, Any]],
    *,
    low_fps_threshold: float = 15.0,
    min_duration_s: float = 3.0,
    max_gap_s: float = 2.5,
    warmup_s: float = 15.0,
    top_k: int = 5,
) -> list[dict[str, Any]]:
    """Detect sustained low-FPS hitch windows (< 15 fps for >= 3s, skipping initial cold launch) and align each to the preceding action."""
    if not fps_series:
        return []
    indexed_shots: list[tuple[float, dict[str, Any]]] = []
    for s in shots:
        raw_t = s.get("time")
        if isinstance(raw_t, (int, float)) and raw_t > 0:
            sec = float(raw_t) / 1000.0 if raw_t > 1e11 else float(raw_t)
            indexed_shots.append((sec, s))
    indexed_shots.sort(key=lambda pair: pair[0])

    windows: list[list[dict[str, Any]]] = []
    cur: list[dict[str, Any]] = []
    for pt in fps_series:
        if float(pt.get("t") or 0.0) < warmup_s:
            continue
        fps = float(pt.get("fps") or 0.0)
        if 0.0 < fps < low_fps_threshold:
            if cur and (float(pt["epoch"]) - float(cur[-1]["epoch"])) <= max_gap_s:
                cur.append(pt)
            else:
                if cur:
                    windows.append(cur)
                cur = [pt]
        else:
            if cur:
                windows.append(cur)
                cur = []
    if cur:
        windows.append(cur)

    hitches: list[dict[str, Any]] = []
    for win in windows:
        dur = round(float(win[-1]["epoch"]) - float(win[0]["epoch"]), 1)
        # Samples are ~1Hz, so 3 contiguous samples spans >= 2s (~3s of low fps); accept dur >= min_duration_s or len >= 4
        if dur < min_duration_s and len(win) < 4:
            continue
        effective_dur = max(dur, float(len(win)))
        min_fps = round(min(float(p["fps"]) for p in win), 1)
        avg_fps = round(sum(float(p["fps"]) for p in win) / len(win), 1)
        start_epoch = float(win[0]["epoch"])
        matched: dict[str, Any] | None = None
        for ts, s in reversed(indexed_shots):
            if start_epoch - 15.0 <= ts <= start_epoch + 1.0:
                matched = s
                break
        step_hint = int(matched.get("step") or 0) if matched else None
        act = str(matched.get("act") or "") if matched else ""
        activity = str(matched.get("activity") or "") if matched else ""
        text = str(matched.get("text") or "")[:40] if matched else ""
        where = f"#{step_hint} {act} {text} ({activity})".strip() if matched else "未匹配到具体动作"
        hitches.append({
            "kind": "sustained_hitch",
            "t": win[0]["t"],
            "epoch": start_epoch,
            "duration_s": round(effective_dur, 1),
            "min_fps": min_fps,
            "avg_fps": avg_fps,
            "samples": len(win),
            "step_hint": step_hint,
            "act": act,
            "activity": activity,
            "text": text,
            "title": f"严重持续掉帧 {min_fps:.1f} fps (均值 {avg_fps:.1f}, 持续 {effective_dur:.1f}s)",
            "detail": f"t={win[0]['t']}s · 触发动作: {where}",
        })
    hitches.sort(key=lambda item: (-item["duration_s"], item["min_fps"]))
    return hitches[:top_k]


def build_replay_cases_config(repro_cases_path: Path, step_gap_seconds: int = 2) -> dict[str, Any]:
    """Convert repro-cases.json into both summary cases and native PGCaseSchedule runner_cases."""
    data = json.loads(Path(repro_cases_path).read_text(encoding="utf-8"))
    raw_steps = data.get("steps") if isinstance(data, dict) else data
    if not isinstance(raw_steps, list):
        raise ValueError("repro-cases.json 缺少 steps 列表")
    gap_s = max(1, int(step_gap_seconds))
    scheduled: list[dict[str, Any]] = []
    native_steps: list[dict[str, Any]] = []
    for idx, step in enumerate(raw_steps, start=1):
        if not isinstance(step, dict):
            continue
        act = str(step.get("act") or "CLICK").upper()
        label = str(step.get("text") or step.get("activity") or f"repro-step-{idx}")
        entry: dict[str, Any] = {
            "time": idx * gap_s,
            "act": act,
            "name": label,
        }
        native_step: dict[str, Any] = {
            "act": act,
            "name": label[:64],
            "throttle": gap_s * 1000,
        }
        rect = step.get("rect")
        if isinstance(rect, list) and len(rect) == 4:
            native_step["pos"] = [round(float(v), 1) for v in rect]
        elif "x" in step and "y" in step:
            x, y = float(step["x"]), float(step["y"])
            native_step["pos"] = [round(max(0.0, x - 12.0), 1), round(max(0.0, y - 12.0), 1), 24.0, 24.0]
        if "x" in step and "y" in step:
            entry["x"] = step["x"]
            entry["y"] = step["y"]
        scheduled.append(entry)
        native_steps.append(native_step)

    run_id = data.get("run_id", "") if isinstance(data, dict) else ""
    runner_cases = [{
        "name": f"repro-{run_id}" if run_id else "repro",
        "timeout": max(30, len(native_steps) * (gap_s + 2)),
        "restart": False,
        "steps": native_steps,
    }] if native_steps else []

    return {
        "source_run_id": run_id,
        "bundle_id": data.get("bundle_id", "") if isinstance(data, dict) else "",
        "cases": scheduled,
        "runner_cases": runner_cases,
    }


def load_shots_index(round_dir: Path) -> tuple[list[dict[str, Any]], Path | None]:
    zip_path = Path(round_dir) / "device" / "peregrine-shots.zip"
    if not zip_path.is_file():
        return [], None
    entries: list[dict[str, Any]] = []
    try:
        with zipfile.ZipFile(zip_path, "r") as zf:
            idx_name = next((n for n in zf.namelist() if n.endswith("index.jsonl")), None)
            if not idx_name:
                return [], zip_path
            for raw in zf.read(idx_name).decode("utf-8", errors="ignore").splitlines():
                if not raw.strip():
                    continue
                try:
                    entries.append(json.loads(raw))
                except ValueError:
                    continue
    except (OSError, zipfile.BadZipFile, KeyError):
        return [], None
    return entries, zip_path


def load_event_incidents(round_dir: Path) -> list[dict[str, Any]]:
    events_path = Path(round_dir) / "device" / "peregrine-events.jsonl"
    if not events_path.is_file():
        return []
    incidents: list[dict[str, Any]] = []
    action_idx = 0
    for raw in iter_lines(events_path):
        if not raw.strip():
            continue
        try:
            ev = json.loads(raw)
        except ValueError:
            continue
        et = ev.get("event_type", "")
        if et == "action_start":
            action_idx += 1
        elif et == "app_state_changed" and "crash" in str(ev.get("result") or "").lower():
            incidents.append({
                "kind": "crash",
                "step_hint": action_idx,
                "title": f"疑似崩溃 ({ev.get('result')})",
                "detail": f"after action #{action_idx}, state={ev.get('app_state')}, activity={ev.get('activity', '')}",
            })
        elif et == "hang_detected":
            incidents.append({
                "kind": "hang",
                "step_hint": action_idx,
                "title": f"卡死/慢步触发恢复 ({ev.get('reason', 'unknown')})",
                "detail": f"after action #{action_idx}, recovery={ev.get('recovery', '')}, activity={ev.get('activity', '')}",
            })
    return incidents


def load_visual_defects(round_dir: Path) -> list[dict[str, Any]]:
    merged: list[dict[str, Any]] = []
    for fname in ("visual-defects.json", "vlm-ui-defects.json"):
        path = Path(round_dir) / fname
        if not path.is_file():
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            items = data.get("defects") if isinstance(data, dict) else data
            if isinstance(items, list):
                merged.extend(items)
        except (OSError, ValueError, TypeError):
            continue
    return merged


def build_repro_cases(shots: list[dict[str, Any]], max_steps: int = 15) -> list[dict[str, Any]]:
    """Convert shot index entries into a replayable Peregrine action case list."""
    selected = shots[-max_steps:] if len(shots) > max_steps else list(shots)
    cases: list[dict[str, Any]] = []
    for entry in selected:
        act = str(entry.get("act") or "CLICK")
        target = entry.get("target")
        item: dict[str, Any] = {
            "step": entry.get("step"),
            "act": act,
            "activity": entry.get("activity") or "",
            "text": entry.get("text") or "",
        }
        if isinstance(target, list) and len(target) == 4:
            x, y, w, h = target
            item["x"] = round(float(x) + float(w) / 2.0, 1)
            item["y"] = round(float(y) + float(h) / 2.0, 1)
            item["rect"] = target
        cases.append(item)
    return cases


def _render_memory_svg(series: list[dict[str, Any]]) -> str:
    if len(series) < 2:
        return '<p class="muted">无内存采样数据（运行加 --perf 可开启）</p>'
    width, height, pad = 760, 180, 34
    max_t = max(p["t"] for p in series) or 1.0
    max_mb = max(p["mb"] for p in series) or 1.0
    min_mb = min(p["mb"] for p in series)
    span_mb = max(max_mb - min_mb, 10.0)
    # Downsample to <= 200 SVG vertices
    stride = max(1, len(series) // 200)
    sampled = series[::stride]
    if sampled[-1] is not series[-1]:
        sampled.append(series[-1])
    pts = []
    for p in sampled:
        x = pad + (p["t"] / max_t) * (width - 2 * pad)
        y = (height - pad) - ((p["mb"] - min_mb) / span_mb) * (height - 2 * pad)
        pts.append(f"{x:.1f},{y:.1f}")
    poly = " ".join(pts)
    return (
        f'<svg viewBox="0 0 {width} {height}" class="mem-chart" role="img" aria-label="Memory footprint">'
        f'<line x1="{pad}" y1="{height - pad}" x2="{width - pad}" y2="{height - pad}" stroke="#2b3a55" />'
        f'<line x1="{pad}" y1="{pad}" x2="{pad}" y2="{height - pad}" stroke="#2b3a55" />'
        f'<polyline fill="none" stroke="#38d399" stroke-width="2" points="{poly}" />'
        f'<text x="{pad + 4}" y="{pad + 12}" fill="#8fa2c4" font-size="11">Peak: {max_mb:.1f} MiB</text>'
        f'<text x="{pad + 4}" y="{height - pad - 4}" fill="#8fa2c4" font-size="11">Min: {min_mb:.1f} MiB</text>'
        f'<text x="{width - pad - 56}" y="{height - 10}" fill="#8fa2c4" font-size="11">{max_t:.0f}s</text>'
        f"</svg>"
    )


def build_page_transition_graph(round_dir: Path, max_nodes: int = 12, max_edges: int = 24) -> dict[str, Any]:
    """Extract top visited pages and directed transitions from peregrine-events.jsonl."""
    events_path = Path(round_dir) / "device" / "peregrine-events.jsonl"
    if not events_path.is_file():
        return {"nodes": [], "edges": [], "total_unique_pages": 0}
    visits: dict[str, int] = {}
    edge_counts: dict[tuple[str, str], int] = {}
    prev_page = ""
    for raw in iter_lines(events_path):
        if not raw.strip():
            continue
        try:
            ev = json.loads(raw)
        except ValueError:
            continue
        if ev.get("event_type") != "action_start":
            continue
        page = str(ev.get("activity") or "").strip()
        if not page:
            continue
        visits[page] = visits.get(page, 0) + 1
        if prev_page and prev_page != page:
            edge_counts[(prev_page, page)] = edge_counts.get((prev_page, page), 0) + 1
        prev_page = page

    top_pages = sorted(visits.items(), key=lambda kv: (-kv[1], kv[0]))[:max_nodes]
    kept = {name for name, _ in top_pages}
    edges = [
        {"src": s, "dst": d, "count": c}
        for (s, d), c in sorted(edge_counts.items(), key=lambda kv: (-kv[1], kv[0]))
        if s in kept and d in kept
    ][:max_edges]
    return {
        "total_unique_pages": len(visits),
        "nodes": [{"name": n, "visits": v} for n, v in top_pages],
        "edges": edges,
    }


def _render_transition_graph_svg(graph: dict[str, Any]) -> str:
    nodes = graph.get("nodes") or []
    edges = graph.get("edges") or []
    if not nodes:
        return '<p class="muted">无页面跳转轨迹数据</p>'
    w, h = 760, 320
    cx, cy, rx, ry = w / 2.0, h / 2.0, 270.0, 115.0
    pos: dict[str, tuple[float, float]] = {}
    n = len(nodes)
    for i, node in enumerate(nodes):
        angle = (2.0 * math.pi * i / max(1, n)) - math.pi / 2.0
        pos[node["name"]] = (cx + rx * math.cos(angle), cy + ry * math.sin(angle))

    parts = [
        f'<svg viewBox="0 0 {w} {h}" class="mem-chart" role="img" aria-label="Page transition graph">',
        '<defs><marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse">'
        '<path d="M 0 1 L 10 5 L 0 9 z" fill="#60a5fa" /></marker></defs>',
    ]
    for e in edges:
        x1, y1 = pos[e["src"]]
        x2, y2 = pos[e["dst"]]
        dx, dy = x2 - x1, y2 - y1
        dist = math.hypot(dx, dy) or 1.0
        sx, sy = x1 + (dx / dist) * 28.0, y1 + (dy / dist) * 14.0
        ex, ey = x2 - (dx / dist) * 28.0, y2 - (dy / dist) * 14.0
        mx, my = (sx + ex) / 2.0, (sy + ey) / 2.0
        parts.append(f'<line x1="{sx:.1f}" y1="{sy:.1f}" x2="{ex:.1f}" y2="{ey:.1f}" stroke="#3b82f6" stroke-opacity="0.7" stroke-width="1.5" marker-end="url(#arr)" />')
        parts.append(f'<text x="{mx:.1f}" y="{my - 3:.1f}" fill="#93c5fd" font-size="10" text-anchor="middle">{e["count"]}</text>')

    for node in nodes:
        x, y = pos[node["name"]]
        short = node["name"].split(".")[-1][:18]
        label = html.escape(f"{short} ({node['visits']})")
        parts.append(f'<rect x="{x - 62:.1f}" y="{y - 12:.1f}" width="124" height="24" rx="5" fill="#18253a" stroke="#38bdf8" stroke-width="1" />')
        parts.append(f'<text x="{x:.1f}" y="{y + 4:.1f}" fill="#e6eefc" font-size="10" text-anchor="middle">{label}</text>')

    parts.append("</svg>")
    return "".join(parts)


MAX_EMBED_SOURCE_BYTES = 12 * 1024 * 1024  # without any scaler available, originals above this are not inlined
HARD_SOURCE_LIMIT_BYTES = 64 * 1024 * 1024  # never even read an entry bigger than this
THUMB_MAX_EDGE = 720  # longest side in pixels; the aspect ratio is always preserved
THUMB_TARGET_BYTES = 300 * 1024


def _scale_once(raw: bytes, edge: int) -> bytes | None:
    """Proportionally scale ``raw`` so its longest side is ``edge`` px (Pillow, else macOS ``sips``)."""
    try:
        from PIL import Image  # type: ignore

        import io

        with Image.open(io.BytesIO(raw)) as img:
            img = img.convert("RGB")
            img.thumbnail((edge, edge))  # keeps the aspect ratio
            out = io.BytesIO()
            img.save(out, format="JPEG", quality=62, optimize=True)
            return out.getvalue()
    except ImportError:
        pass
    except (OSError, ValueError, TypeError, AttributeError):
        return None
    sips = shutil.which("sips")
    if not sips:
        return None
    try:
        import tempfile

        with tempfile.TemporaryDirectory(prefix="pg-thumb-") as td:
            src = Path(td) / "in.jpg"
            dst = Path(td) / "out.jpg"
            src.write_bytes(raw)
            proc = subprocess.run(
                [sips, "-Z", str(edge), "-s", "format", "jpeg", "-s", "formatOptions", "62", str(src), "--out", str(dst)],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15, check=False,
            )
            if proc.returncode == 0 and dst.is_file() and dst.stat().st_size > 0:
                return dst.read_bytes()
    except (OSError, subprocess.SubprocessError):
        pass
    return None


def _thumbnail_jpeg(raw: bytes) -> bytes | None:
    """Proportionally shrink a screenshot for embedding; keeps shrinking (x0.75) until it is small enough.

    Returns the original bytes when no scaler exists and the image is already modest, ``None`` when it cannot
    be scaled and is too large to inline.
    """
    edge = THUMB_MAX_EDGE
    best: bytes | None = None
    for _ in range(4):
        scaled = _scale_once(raw, edge)
        if scaled is None:
            break
        best = scaled
        if len(scaled) <= THUMB_TARGET_BYTES or edge <= 240:
            return scaled
        edge = int(edge * 0.75)
    if best is not None:
        return best
    return raw if len(raw) <= MAX_EMBED_SOURCE_BYTES else None


def _read_shot_data_uri(zf: zipfile.ZipFile | None, filename: str) -> str:
    if zf is None or not filename:
        return ""
    candidates = [f"peregrine-shots/{filename}", filename]
    for name in candidates:
        try:
            info = zf.getinfo(name)
        except KeyError:
            continue
        if info.file_size > HARD_SOURCE_LIMIT_BYTES:
            return ""
        scaled = _thumbnail_jpeg(zf.read(name))
        if scaled is None:
            return ""
        return "data:image/jpeg;base64," + base64.b64encode(scaled).decode("ascii")
    return ""


def classify_memory_leaks(
    perf_series: list[tuple[float, float]],
    shots: list[dict[str, Any]],
    *,
    min_visits: int = 3,
    min_growth_mb: float = 15.0,
) -> list[dict[str, Any]]:
    """Distinguish one-time initial scene loads from suspected memory leaks across revisited pages.

    A page (activity) is flagged as ``suspected_leak`` only when it is visited at least
    ``min_visits`` times, its memory footprint on the final visit exceeds its first visit
    by ``>= min_growth_mb``, and its later visits remain elevated above baseline.
    """
    if not perf_series or not shots:
        return []
    pts: list[tuple[float, float]] = []
    for p in perf_series:
        if isinstance(p, dict):
            pts.append((float(p.get("t") or 0.0), float(p.get("mb") or 0.0)))
        elif isinstance(p, (list, tuple)) and len(p) >= 2:
            pts.append((float(p[0]), float(p[1])))
    if not pts:
        return []
    t0 = pts[0][0]
    t_end = pts[-1][0]
    span = max(1.0, t_end - t0)
    n_shots = max(1, len(shots))

    by_activity: dict[str, list[tuple[int, float]]] = {}
    for idx, s in enumerate(shots):
        actv = str(s.get("activity") or "").strip()
        if not actv:
            continue
        est_t = t0 + (idx / max(1, n_shots - 1)) * span if n_shots > 1 else t0
        nearest = min(pts, key=lambda p: abs(p[0] - est_t))
        by_activity.setdefault(actv, []).append((int(s.get("step") or (idx + 1)), float(nearest[1])))

    leaks: list[dict[str, Any]] = []
    for actv, visits in by_activity.items():
        if len(visits) < min_visits:
            continue
        first_mb = visits[0][1]
        last_mb = visits[-1][1]
        tail_min = min(v[1] for v in visits[1:])
        net_growth = last_mb - first_mb
        # Must stay above baseline on revisits (never reclaimed back to first + 5 MiB)
        if net_growth >= min_growth_mb and tail_min >= first_mb - 2.0 and last_mb > visits[len(visits) // 2][1] - 2.0:
            leaks.append({
                "activity": actv,
                "classification": "suspected_leak",
                "visits": len(visits),
                "first_mb": round(first_mb, 1),
                "last_mb": round(last_mb, 1),
                "net_growth_mb": round(net_growth, 1),
            })
    leaks.sort(key=lambda x: -x["net_growth_mb"])
    return leaks[:5]


def load_net_errors(round_dir: Path) -> dict[str, Any]:
    """Extract redacted Stub HTTP anomalies from peregrine-events.jsonl (or events.jsonl)."""
    events_path = round_dir / "device" / "peregrine-events.jsonl"
    if not events_path.is_file():
        events_path = round_dir / "device" / "events.jsonl"
    seen: set[tuple[str, int, int, int]] = set()
    items: list[dict[str, Any]] = []
    if events_path.is_file():
        for raw in iter_lines(events_path):
            raw = raw.strip()
            if not raw or "stub_net_errors" not in raw:
                continue
            try:
                ev = json.loads(raw)
            except ValueError:
                continue
            if (ev.get("event_type") or ev.get("type")) != "stub_net_errors":
                continue
            errs = ev.get("errors")
            if not isinstance(errs, list):
                continue
            for row in errs:
                if not isinstance(row, dict):
                    continue
                url_path = str(row.get("url_path") or "")
                status = int(row.get("status") or 0)
                err_code = int(row.get("error_code") or 0)
                dur_ms = float(row.get("duration_ms") or 0.0)
                ts = int(row.get("ts") or 0)
                key = (url_path, status, err_code, ts)
                if key in seen:
                    continue
                seen.add(key)
                items.append({
                    "url_path": url_path,
                    "status": status,
                    "error_code": err_code,
                    "duration_ms": round(dur_ms, 1),
                    "ts": ts,
                })
    http_5xx = sum(1 for x in items if x["status"] >= 500)
    http_4xx = sum(1 for x in items if 400 <= x["status"] < 500)
    transport = sum(1 for x in items if x["error_code"] != 0)
    slow = sum(1 for x in items if x["duration_ms"] >= 3000.0)
    # Sort worst-first: 5xx/transport -> 4xx -> slow duration
    ranked = sorted(
        items,
        key=lambda x: (
            0 if (x["status"] >= 500 or x["error_code"] != 0) else (1 if x["status"] >= 400 else 2),
            -x["duration_ms"],
        ),
    )
    return {
        "total": len(items),
        "http_5xx": http_5xx,
        "http_4xx": http_4xx,
        "transport_errors": transport,
        "slow_3s": slow,
        "top": ranked[:10],
    }


def correlate_net_with_defects(net_summary: dict[str, Any], incidents: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Annotate blank_screen / infinite_loading / error_surface incidents when backend 5xx/errors co-occur."""
    severe = [x for x in net_summary.get("top", []) if x.get("status", 0) >= 500 or x.get("error_code", 0) != 0]
    if not severe:
        return incidents
    sample = ", ".join(
        f"{x['url_path']} ({'HTTP ' + str(x['status']) if x['status'] else 'err=' + str(x['error_code'])})"
        for x in severe[:2]
    )
    hint = f" · 同轮捕获后端异常: {sample}"
    for inc in incidents:
        if str(inc.get("kind") or "") in ("blank_screen", "infinite_loading", "error_surface", "visual_defect"):
            detail = str(inc.get("detail") or "")
            if "同轮捕获后端异常" not in detail:
                inc["detail"] = detail + hint
    return incidents


def generate_repro_report(
    round_dir: Path,
    window: int = 15,
    html_out: Path | None = None,
    cases_out: Path | None = None,
) -> dict[str, Any]:
    round_dir = Path(round_dir)
    summary = parse_round(round_dir)
    perf_series = load_perf_series(round_dir)
    shots, zip_path = load_shots_index(round_dir)
    incidents = load_event_incidents(round_dir)
    incidents.extend(detect_memory_spikes(perf_series))
    defects = load_visual_defects(round_dir)
    for d in defects:
        incidents.append({
            "kind": "visual_defect",
            "step_hint": d.get("step"),
            "title": f"视觉异常 [{d.get('kind', 'unknown')}]",
            "detail": d.get("detail") or d.get("file") or "",
        })

    fps_series = load_fps_series(round_dir)
    fps_top = attribute_fps_drops(fps_series, shots, top_k=5)
    sustained_hitches = detect_sustained_hitches(fps_series, shots, top_k=5)
    incidents.extend(sustained_hitches)

    # Choose steps to display: around first incident if step_hint is known, else last `window` steps.
    focus_shots = shots[-window:] if len(shots) > window else list(shots)
    for inc in incidents:
        hint = inc.get("step_hint")
        if isinstance(hint, int) and hint > 0 and shots:
            before = [s for s in shots if int(s.get("step") or 0) <= hint]
            if before:
                focus_shots = before[-window:]
                break

    cases = build_repro_cases(focus_shots, max_steps=window)
    mem_top = attribute_memory_growth(perf_series, shots, top_k=5)
    mem_leaks = classify_memory_leaks(perf_series, shots)
    memory_diagnosis: dict[str, Any] | None = None
    try:
        import memory_diagnose as _md
        memory_diagnosis = _md.diagnose_round(round_dir)
        for seg in memory_diagnosis.get("segments") or []:
            if seg.get("kind") == "leak_suspect":
                incidents.append({
                    "kind": "memory_leak_curve",
                    "title": (
                        f"疑似内存泄漏 (+{seg['slope_mb_per_min']:.1f} MiB/min, "
                        f"底线抬升 +{seg['floor_rise_mb']:.1f} MiB, 峰值 {seg['peak_mb']:.1f} MiB)"
                    ),
                    "detail": f"pid={seg.get('pid', 0)}, span={seg.get('span_s', 0)}s, samples={seg.get('samples', 0)}",
                })
                break
    except (OSError, ImportError, TypeError, ValueError, KeyError, AttributeError):
        memory_diagnosis = None
    net_summary = load_net_errors(round_dir)
    correlate_net_with_defects(net_summary, incidents)
    cases_path = Path(cases_out) if cases_out else (round_dir / "repro-cases.json")
    repro_payload = {
        "run_id": summary["run_id"],
        "bundle_id": summary["bundle_id"],
        "incidents": incidents,
        "memory_attribution": mem_top,
        "memory_leaks": mem_leaks,
        "memory_diagnosis": memory_diagnosis,
        "fps_attribution": fps_top,
        "sustained_hitches": sustained_hitches,
        "net_errors": net_summary,
        "steps": cases,
    }
    atomic_write_text(cases_path, json.dumps(repro_payload, ensure_ascii=False, indent=2) + "\n")
    issue_md = build_issue_draft(round_dir, repro_data=repro_payload)["body"]

    # Render shot cards with embedded base64 thumbnails
    cards_html: list[str] = []
    zf = zipfile.ZipFile(zip_path, "r") if zip_path and zip_path.is_file() else None
    try:
        for entry in focus_shots:
            uri = _read_shot_data_uri(zf, str(entry.get("file") or ""))
            step = entry.get("step", "?")
            act = html.escape(str(entry.get("act") or ""))
            txt = html.escape(str(entry.get("text") or ""))
            actv = html.escape(str(entry.get("activity") or ""))
            img_tag = f'<img src="{uri}" loading="lazy" alt="step {step}">' if uri else '<div class="no-img">无截图</div>'
            cards_html.append(
                f'<figure class="shot-card">{img_tag}'
                f'<figcaption><strong>#{step} {act}</strong> {txt}<br><span class="muted">{actv}</span></figcaption>'
                f"</figure>"
            )
    finally:
        if zf is not None:
            zf.close()

    crash_md = ""
    crash_path = round_dir / "crash" / "crash-report.md"
    if crash_path.is_file():
        crash_md = crash_path.read_text(encoding="utf-8", errors="ignore")[:80_000]
    perf_txt = ""
    perf_path = round_dir / "device" / "perf-report.txt"
    if perf_path.is_file():
        perf_txt = perf_path.read_text(encoding="utf-8", errors="ignore")[:80_000]

    inc_html = "".join(
        f'<li class="inc-{html.escape(str(i.get("kind", "")))}"><strong>{html.escape(str(i.get("title", "")))}</strong>'
        f' <span class="muted">{html.escape(str(i.get("detail", "")))}</span></li>'
        for i in incidents
    ) or '<li class="muted">本轮未检测到崩溃、卡死、单步内存暴涨或视觉异常</li>'

    verdict = html.escape(str(summary.get("verdict") or "PASS"))
    reasons = html.escape("; ".join(summary.get("reasons") or []) or "全部门禁通过")
    med_ms = summary.get("median_ms")
    max_ms = summary.get("max_ms")
    peak_mb = summary.get("peak_mb")

    page_graph = build_page_transition_graph(round_dir)
    mem_top_items: list[str] = []
    for m in mem_top:
        if m.get("step"):
            ctx = f"#{m['step']} {m['act']} {m['text']} · {m['activity']}"
        else:
            ctx = "无对齐截图步骤"
        mem_top_items.append(
            f"<li><strong>+{m['delta_mb']:.1f} MiB</strong> "
            f"({m['before_mb']:.1f} → {m['after_mb']:.1f} MiB, t={m['t']}s) "
            f'<span class="muted">{html.escape(ctx)}</span></li>'
        )
    mem_top_html = "".join(mem_top_items) or '<li class="muted">无明显单步内存增长（< 5 MiB）</li>'
    mem_leak_html = "".join(
        f"<li><strong>+{lk['net_growth_mb']:.1f} MiB（疑似泄漏）</strong> "
        f"<code>{html.escape(lk['activity'])}</code> "
        f"<span class=\"muted\">回访 {lk['visits']} 次 · {lk['first_mb']:.1f} → {lk['last_mb']:.1f} MiB（未回落）</span></li>"
        for lk in mem_leaks
    ) or '<li class="muted">未检测到回访不回落的疑似内存泄漏（单步尖峰多为首次场景加载）</li>'

    fps_top_items: list[str] = []
    for f in fps_top:
        ctx = f"#{f['step']} {f['act']} {f['text']} · {f['activity']}" if f.get("step") else "无对齐截图步骤"
        fps_top_items.append(
            f"<li><strong>{f['fps']:.1f} fps</strong> (t={f['t']}s) "
            f'<span class="muted">{html.escape(ctx)}</span></li>'
        )
    fps_top_html = "".join(fps_top_items) or '<li class="muted">无明显活跃掉帧（0 < fps < 40）</li>'

    net_section_html = ""
    if net_summary.get("total", 0) > 0:
        net_rows = "".join(
            f"<li><strong>{html.escape('HTTP ' + str(n['status']) if n['status'] else 'ERR ' + str(n['error_code']))}</strong> "
            f"<code>{html.escape(n['url_path'])}</code> "
            f"<span class=\"muted\">{n['duration_ms']:.0f} ms</span></li>"
            for n in net_summary.get("top", [])
        )
        net_section_html = (
            f'<div class="section"><h2>Stub 脱敏网络异常 Top-10 '
            f'(总 {net_summary["total"]} · 5xx={net_summary["http_5xx"]} · '
            f'4xx={net_summary["http_4xx"]} · 慢请求={net_summary["slow_3s"]})</h2>'
            f'<ul class="incidents">{net_rows}</ul></div>'
        )

    mem_curve_label = "-"
    if isinstance(memory_diagnosis, dict):
        for seg in memory_diagnosis.get("segments") or []:
            if seg.get("kind") == "leak_suspect":
                mem_curve_label = f"leak_suspect (+{float(seg.get('slope_mb_per_min') or 0):.1f} MiB/m)"
                break
        if mem_curve_label == "-" and isinstance(memory_diagnosis.get("worst"), dict):
            mem_curve_label = str(memory_diagnosis["worst"].get("kind") or "-")

    page = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>Peregrine 复现报告 · {html.escape(summary['run_id'])}</title>
<style>
  :root {{ color-scheme: dark; --bg: #0b1220; --panel: #121b2d; --line: #23314d; --fg: #e6eefc; --muted: #8fa2c4; }}
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; padding: 20px 24px; background: var(--bg); color: var(--fg); font: 13px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; }}
  h1, h2 {{ margin: 0 0 10px; }}
  .head {{ display: flex; justify-content: space-between; align-items: center; gap: 12px; flex-wrap: wrap; border-bottom: 1px solid var(--line); padding-bottom: 12px; margin-bottom: 16px; }}
  .badge {{ padding: 3px 10px; border-radius: 4px; font-weight: 700; font-size: 13px; }}
  .badge.PASS {{ background: #143d2b; color: #52e3a4; }}
  .badge.WARN {{ background: #3f3011; color: #f6c453; }}
  .badge.FAIL {{ background: #44181e; color: #ff8b94; }}
  .kpi {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 10px; margin-bottom: 18px; }}
  .card {{ background: var(--panel); border: 1px solid var(--line); border-radius: 6px; padding: 10px 12px; }}
  .card .val {{ font-size: 18px; font-weight: 700; margin-top: 2px; }}
  .muted {{ color: var(--muted); font-size: 12px; }}
  .section {{ background: var(--panel); border: 1px solid var(--line); border-radius: 6px; padding: 14px; margin-bottom: 16px; }}
  .mem-chart {{ width: 100%; max-width: 820px; height: auto; display: block; }}
  ul.incidents {{ margin: 0; padding-left: 18px; }}
  ul.incidents li {{ margin-bottom: 6px; }}
  .shots {{ display: grid; grid-template-columns: repeat(auto-fill, minmax(180px, 1fr)); gap: 12px; }}
  .shot-card {{ margin: 0; background: #0d1526; border: 1px solid var(--line); border-radius: 6px; overflow: hidden; }}
  .shot-card img {{ width: 100%; display: block; cursor: zoom-in; }}
  .shot-card figcaption {{ padding: 6px 8px; font-size: 11px; word-break: break-all; }}
  .no-img {{ height: 180px; display: grid; place-items: center; color: var(--muted); }}
  #shot-lightbox {{ max-width: 92vw; max-height: 92vh; padding: 12px; background: #0d1526; color: var(--fg); border: 1px solid var(--line); border-radius: 8px; }}
  #shot-lightbox::backdrop {{ background: rgba(4, 8, 16, 0.82); }}
  #shot-lightbox img {{ max-width: 86vw; max-height: 78vh; display: block; margin: 0 auto; border-radius: 4px; }}
  #shot-lightbox .lb-head {{ display: flex; justify-content: space-between; align-items: center; gap: 12px; margin-bottom: 8px; font-size: 12px; color: var(--muted); }}
  #shot-lightbox button {{ height: 26px; padding: 0 10px; background: #18253a; color: var(--fg); border: 1px solid var(--line); border-radius: 4px; cursor: pointer; }}
  pre {{ margin: 8px 0 0; padding: 10px; background: #0a101d; border: 1px solid var(--line); border-radius: 4px; overflow: auto; max-height: 360px; font: 12px/1.45 ui-monospace, Menlo, monospace; }}
</style>
</head>
<body>
  <div class="head">
    <div>
      <h1>{html.escape(summary['run_id'])} · {html.escape(format_app_label(summary.get('bundle_id') or 'Unknown App', summary.get('app_name') or ''))}</h1>
      <div class="muted">门禁说明: {reasons}</div>
    </div>
    <div>
      <button id="copy-issue" type="button" style="height:30px;padding:0 12px;margin-right:8px;background:#18253a;color:#e6eefc;border:1px solid #2b3e60;border-radius:4px;cursor:pointer;" onclick="(function(btn){{var el=document.getElementById('issue-md');var txt=el?el.value:'';function ok(){{btn.textContent='已复制 Bug 单';setTimeout(function(){{btn.textContent='复制 Bug 单 Markdown';}},1800);}}if(navigator.clipboard&&navigator.clipboard.writeText){{navigator.clipboard.writeText(txt).then(ok).catch(function(){{el.hidden=false;el.select();document.execCommand('copy');el.hidden=true;ok();}});}}else{{el.hidden=false;el.select();document.execCommand('copy');el.hidden=true;ok();}}}})(this)">复制 Bug 单 Markdown</button>
      <span class="badge {verdict}">{verdict}</span>
    </div>
  </div>
  <textarea id="issue-md" hidden>{html.escape(issue_md)}</textarea>

  <div class="kpi">
    <div class="card"><div class="muted">动作 / 换屏率</div><div class="val">{summary['actions']} / {summary['change_rate']:.2f}</div></div>
    <div class="card"><div class="muted">视觉中位 / 最大</div><div class="val">{f'{med_ms} / {max_ms} ms' if med_ms is not None else '-'}</div></div>
    <div class="card"><div class="muted">内存峰值</div><div class="val">{f'{peak_mb} MiB' if peak_mb is not None else '-'}</div></div>
    <div class="card"><div class="muted">内存曲线 / 持续掉帧</div><div class="val">{html.escape(mem_curve_label)} / {len(sustained_hitches)} 次</div></div>
    <div class="card"><div class="muted">崩溃 / Jetsam / 误购</div><div class="val">{summary['crashes']} / {summary['jetsam']} / {summary['purchase_clicks']}</div></div>
    <div class="card"><div class="muted">重启 / 门外步数</div><div class="val">{summary['launches']} / {summary['outside_steps']}</div></div>
  </div>

  <div class="section">
    <h2>异常与事件焦点 ({len(incidents)})</h2>
    <ul class="incidents">{inc_html}</ul>
  </div>
  {net_section_html}

  <div class="section">
    <h2>内存曲线 (physFootprint)</h2>
    {_render_memory_svg(perf_series)}
    <h3 style="margin:12px 0 6px;font-size:13px;">内存增长 Top-5 页面 / 动作归因</h3>
    <ul class="incidents">{mem_top_html}</ul>
    <h3 style="margin:12px 0 6px;font-size:13px;">内存分级诊断（首次加载 vs 疑似泄漏）</h3>
    <ul class="incidents">{mem_leak_html}</ul>
    <h3 style="margin:12px 0 6px;font-size:13px;">活跃掉帧 (&lt; 40 fps) Top-5 页面 / 动作归因</h3>
    <ul class="incidents">{fps_top_html}</ul>
  </div>

  <div class="section">
    <h2>关键步骤时间轴（共展示 {len(focus_shots)} 步 · 复现用例已导出至 repro-cases.json）</h2>
    <div class="shots">{''.join(cards_html) or '<p class="muted">本轮未保存步骤截图（运行加 --shots change 可开启）</p>'}</div>
  </div>

  <details class="section"><summary><strong>页面覆盖与跳转路径图（共访问 {page_graph['total_unique_pages']} 个唯一页面）</strong></summary>{_render_transition_graph_svg(page_graph)}</details>
  <details class="section"><summary><strong>崩溃报告 (crash-report.md)</strong></summary><pre>{html.escape(crash_md or '无崩溃日志')}</pre></details>
  <details class="section"><summary><strong>性能采样摘要 (perf-report.txt)</strong></summary><pre>{html.escape(perf_txt or '无性能采样报告')}</pre></details>
  <dialog id="shot-lightbox">
    <div class="lb-head"><span id="lb-caption"></span><button type="button" onclick="document.getElementById('shot-lightbox').close()">关闭 (ESC)</button></div>
    <img id="lb-img" alt="step screenshot preview">
  </dialog>
  <script>
  (function(){{
    var dlg=document.getElementById('shot-lightbox');
    var img=document.getElementById('lb-img');
    var cap=document.getElementById('lb-caption');
    if(!dlg||!img)return;
    document.querySelectorAll('.shot-card img').forEach(function(el){{
      el.addEventListener('click',function(){{
        img.src=el.src;
        var fc=el.parentElement&&el.parentElement.querySelector('figcaption');
        if(cap)cap.textContent=fc?fc.textContent:(el.alt||'');
        dlg.showModal();
      }});
    }});
    dlg.addEventListener('click',function(e){{if(e.target===dlg)dlg.close();}});
  }})();
  </script>
</body>
</html>
"""
    html_path = Path(html_out) if html_out else (round_dir / "repro-report.html")
    atomic_write_text(html_path, page)
    return {
        "run_id": summary["run_id"],
        "verdict": summary["verdict"],
        "incidents": len(incidents),
        "steps_exported": len(cases),
        "html_path": str(html_path),
        "cases_path": str(cases_path),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Generate visual HTML repro report and replay cases JSON for a round.")
    parser.add_argument("round_dir", help="Path to a run-* directory")
    parser.add_argument("--window", type=int, default=15, help="Max steps before incident to include (default 15)")
    parser.add_argument("--out", default="", help="Output HTML path (default <round_dir>/repro-report.html)")
    parser.add_argument("--cases-out", default="", help="Output replay JSON path (default <round_dir>/repro-cases.json)")
    args = parser.parse_args(argv)

    result = generate_repro_report(
        Path(args.round_dir),
        window=max(1, args.window),
        html_out=Path(args.out) if args.out else None,
        cases_out=Path(args.cases_out) if args.cases_out else None,
    )
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
