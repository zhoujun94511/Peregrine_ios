"""Metric, incident, timeline, and SVG chart helpers extracted from tools/launch/repro_report.py."""
from __future__ import annotations

import json
from datetime import datetime
from pathlib import Path
from typing import Any

from fsutil import iter_lines

MEMORY_SPIKE_DELTA_MB = 80.0


def parse_iso_ts(raw: str) -> float | None:
    if not raw:
        return None
    try:
        return datetime.fromisoformat(raw.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


_parse_iso_ts = parse_iso_ts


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


def minimize_steps_bfs(raw_steps: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Collapse state cycles in a replay step list via 0-1 BFS over exact page fingerprints.

    Preserves consecutive intra-page steps (e.g. form inputs on the same screen) and never
    collapses steps lacking an explicit fingerprint/state_id or wiping out start == goal prerequisites.
    """
    steps = [s for s in raw_steps if isinstance(s, dict)]
    n = len(steps)
    if n <= 2:
        return steps
    state_keys: list[str] = []
    has_fp: list[bool] = []
    for idx, s in enumerate(steps):
        act_name = str(s.get("activity") or "").strip()
        fp = str(s.get("fingerprint") or s.get("state_id") or "").strip()
        if fp:
            state_keys.append(f"{act_name}|{fp}")
            has_fp.append(True)
        else:
            state_keys.append(f"__uniq_{idx}")
            has_fp.append(False)
    # 0-1 BFS on step indices 0 .. n-1:
    # - Normal edge i -> i+1 (cost 1, executes steps[i])
    # - Cycle shortcut i -> j (cost 0, skips detour i..j-1) ONLY when state_keys[i] == state_keys[j]
    #   with a real fingerprint, j > i + 1, an intermediate state differs (not intra-page consecutive),
    #   and we don't wipe out the entire trace via (i == 0 and j == n - 1).
    from collections import deque
    positions_by_state: dict[str, list[int]] = {}
    for idx, key in enumerate(state_keys):
        if has_fp[idx]:
            positions_by_state.setdefault(key, []).append(idx)

    dist = [n + 1] * n
    parent: list[tuple[int, bool] | None] = [None] * n
    dist[0] = 0
    dq: deque[int] = deque([0])
    while dq:
        i = dq.popleft()
        if i == n - 1:
            break
        # Normal forward step (cost 1)
        if dist[i] + 1 < dist[i + 1]:
            dist[i + 1] = dist[i] + 1
            parent[i + 1] = (i, True)
            dq.append(i + 1)
        # Zero-cost cycle skip to a later occurrence of the exact same fingerprinted state
        if has_fp[i]:
            for j in positions_by_state.get(state_keys[i], ()):
                if j <= i + 1:
                    continue
                if dist[i] == 0 and j == n - 1:
                    continue
                if state_keys[i + 1] == state_keys[i]:
                    continue
                if dist[i] < dist[j]:
                    dist[j] = dist[i]
                    parent[j] = (i, False)
                    dq.appendleft(j)

    if parent[n - 1] is None:
        return steps
    kept_indices: list[int] = []
    cur = n - 1
    while cur != 0 and parent[cur] is not None:
        prev, took_step = parent[cur]  # type: ignore[misc]
        if took_step:
            kept_indices.append(prev)
        cur = prev
    kept_indices.reverse()
    minimized = [steps[i] for i in kept_indices]
    minimized.append(steps[-1])
    return minimized


def build_replay_cases_config(repro_cases_path: Path, step_gap_seconds: int = 2, *, minimize: bool = False) -> dict[str, Any]:
    """Convert repro-cases.json into both summary cases and native PGCaseSchedule runner_cases."""
    data = json.loads(Path(repro_cases_path).read_text(encoding="utf-8"))
    raw_steps = data.get("steps") if isinstance(data, dict) else data
    if not isinstance(raw_steps, list):
        raise ValueError("repro-cases.json 缺少 steps 列表")
    min_steps = minimize_steps_bfs(raw_steps)
    effective_steps = min_steps if minimize else raw_steps
    gap_s = max(1, int(step_gap_seconds))
    scheduled: list[dict[str, Any]] = []
    native_steps: list[dict[str, Any]] = []
    for idx, step in enumerate(effective_steps, start=1):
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
        "raw_steps_count": len(raw_steps),
        "minimal_steps_count": len(min_steps),
        "cases": scheduled,
        "runner_cases": runner_cases,
    }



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
