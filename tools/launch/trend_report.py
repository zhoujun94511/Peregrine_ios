#!/usr/bin/env python3
"""Cross-run stability trend analyzer & SVG HTML dashboard for Peregrine.

Aggregates historical ``run-*`` directories grouped by ``bundle_id``, detects
gradual regressions across consecutive runs (memory creep, throughput drop,
latency creep), and renders a zero-dependency dark-mode HTML dashboard with
inline SVG sparklines.
"""
from __future__ import annotations

import argparse
import html
import json
import re
import statistics
import sys
from pathlib import Path
from typing import Any

LAUNCH_DIR = Path(__file__).resolve().parent
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

from regression_report import DEFAULT_ROUNDS_DIR, parse_round  # noqa: E402

RUN_ID_RE = re.compile(r"^run-[0-9]{8}-[0-9]{6}(?:-[A-Za-z0-9._-]+)?$")


def detect_trend_alerts(points: list[dict[str, Any]]) -> list[str]:
    """Detect gradual multi-run regressions for a single app's chronological runs."""
    alerts: list[str] = []
    if len(points) < 2:
        return alerts

    # 1. Memory creep: last 3 consecutive runs strictly increasing with >= +50 MiB total rise
    mem_pts = [p["peak_mb"] for p in points if isinstance(p.get("peak_mb"), (int, float))]
    if len(mem_pts) >= 3:
        m1, m2, m3 = mem_pts[-3], mem_pts[-2], mem_pts[-1]
        if m1 < m2 < m3 and (m3 - m1) >= 50.0:
            alerts.append(f"内存连续3轮上涨 ({m1:.1f}→{m2:.1f}→{m3:.1f} MiB)")

    # 2. Throughput drop: latest actions/min < 75% of historical median (>= 3 runs)
    apm_pts = [p["actions_per_min"] for p in points if isinstance(p.get("actions_per_min"), (int, float)) and p["actions_per_min"] > 0]
    if len(apm_pts) >= 3:
        hist_med = statistics.median(apm_pts[:-1])
        if hist_med > 0 and apm_pts[-1] < hist_med * 0.75:
            alerts.append(f"吞吐下降 ({apm_pts[-1]:.1f}/m < 历史中位 {hist_med:.1f}/m)")

    # 3. Latency creep: last 3 consecutive runs rising and latest > 20 ms
    lat_pts = [p["median_ms"] for p in points if isinstance(p.get("median_ms"), (int, float))]
    if len(lat_pts) >= 3:
        l1, l2, l3 = lat_pts[-3], lat_pts[-2], lat_pts[-1]
        if l1 < l2 < l3 and l3 > 20.0:
            alerts.append(f"推理耗时连涨 ({l1:.1f}→{l2:.1f}→{l3:.1f} ms)")

    # 4. Recent crash or visual defect
    latest = points[-1]
    if latest.get("crashes", 0) > 0:
        alerts.append(f"最新轮出现崩溃 ({latest['crashes']})")
    if latest.get("visual_defects", 0) > 0:
        alerts.append(f"最新轮出现视觉异常 ({latest['visual_defects']})")

    return alerts


def _median_or_none(vals: list[Any]) -> float | None:
    nums = [float(v) for v in vals if isinstance(v, (int, float))]
    return round(statistics.median(nums), 2) if nums else None


def build_version_comparisons(apps: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Build per-app cross-version comparisons (previous version vs current version)."""
    comparisons: list[dict[str, Any]] = []
    for app in apps:
        pts = app.get("points") or []
        by_ver: dict[str, list[dict[str, Any]]] = {}
        order: list[str] = []
        for p in pts:
            ver = str(p.get("app_version") or "").strip()
            if not ver:
                continue
            if ver not in by_ver:
                by_ver[ver] = []
                order.append(ver)
            by_ver[ver].append(p)
        if len(order) < 2:
            continue
        prev_ver, curr_ver = order[-2], order[-1]
        prev_pts, curr_pts = by_ver[prev_ver], by_ver[curr_ver]

        def _agg(bucket: list[dict[str, Any]]) -> dict[str, Any]:
            return {
                "runs": len(bucket),
                "peak_mb": _median_or_none([x.get("peak_mb") for x in bucket]),
                "median_ms": _median_or_none([x.get("median_ms") for x in bucket]),
                "change_rate": _median_or_none([x.get("change_rate") for x in bucket]),
                "actions_per_min": _median_or_none([x.get("actions_per_min") for x in bucket]),
                "crashes": sum(int(x.get("crashes") or 0) for x in bucket),
                "latest_verdict": bucket[-1].get("verdict") or "PASS",
            }

        prev_m = _agg(prev_pts)
        curr_m = _agg(curr_pts)

        def _delta(a: float | None, b: float | None) -> float | None:
            return round(b - a, 2) if (a is not None and b is not None) else None

        comparisons.append({
            "bundle_id": app["bundle_id"],
            "app_name": app.get("app_name") or app["bundle_id"],
            "prev_version": prev_ver,
            "curr_version": curr_ver,
            "prev": prev_m,
            "curr": curr_m,
            "delta": {
                "peak_mb": _delta(prev_m["peak_mb"], curr_m["peak_mb"]),
                "median_ms": _delta(prev_m["median_ms"], curr_m["median_ms"]),
                "change_rate": _delta(prev_m["change_rate"], curr_m["change_rate"]),
                "actions_per_min": _delta(prev_m["actions_per_min"], curr_m["actions_per_min"]),
                "crashes": curr_m["crashes"] - prev_m["crashes"],
            },
        })
    return comparisons


def build_trends(rounds_dir: Path | None = None, limit_per_app: int = 20) -> dict[str, Any]:
    root = Path(rounds_dir) if rounds_dir is not None else Path(DEFAULT_ROUNDS_DIR)
    by_app: dict[str, list[dict[str, Any]]] = {}
    app_names: dict[str, str] = {}
    if root.is_dir():
        dirs = sorted(
            (p for p in root.iterdir() if p.is_dir() and RUN_ID_RE.match(p.name)),
            key=lambda p: p.name,
        )
        for d in dirs:
            try:
                row = parse_round(d)
            except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
                continue
            bid = str(row.get("bundle_id") or "")
            if not bid or bid == row.get("run_id"):
                continue
            if row.get("app_name"):
                app_names[bid] = str(row["app_name"])
            by_app.setdefault(bid, []).append({
                "run_id": row["run_id"],
                "app_version": row.get("app_version") or "",
                "verdict": row["verdict"],
                "actions": row["actions"],
                "actions_per_min": row["actions_per_min"],
                "change_rate": row["change_rate"],
                "median_ms": row["median_ms"],
                "peak_mb": row["peak_mb"],
                "crashes": row["crashes"],
                "visual_defects": row.get("visual_defects", 0),
            })

    from models import resolve_app_name
    apps: list[dict[str, Any]] = []
    safe_limit = max(1, int(limit_per_app))
    for bid, pts in sorted(by_app.items(), key=lambda kv: (-len(kv[1]), kv[0])):
        trimmed = pts[-safe_limit:]
        alerts = detect_trend_alerts(trimmed)
        apps.append({
            "bundle_id": bid,
            "app_name": resolve_app_name(bid, app_names.get(bid, "")),
            "run_count": len(trimmed),
            "latest_verdict": trimmed[-1]["verdict"],
            "alerts": alerts,
            "points": trimmed,
        })
    return {
        "total_apps": len(apps),
        "apps": apps,
        "version_comparisons": build_version_comparisons(apps),
    }


def _sparkline_svg(values: list[float | None], color: str, unit: str = "") -> str:
    clean = [float(v) for v in values if isinstance(v, (int, float))]
    if len(clean) < 2:
        val_txt = f"{clean[0]:.1f}{unit}" if clean else "-"
        return f'<span class="muted">{val_txt}</span>'
    w, h, pad = 160, 36, 4
    lo, hi = min(clean), max(clean)
    span = max(hi - lo, 1e-3)
    pts = []
    for idx, val in enumerate(clean):
        x = pad + (idx / max(1, len(clean) - 1)) * (w - 2 * pad)
        y = (h - pad) - ((val - lo) / span) * (h - 2 * pad)
        pts.append(f"{x:.1f},{y:.1f}")
    return (
        f'<svg width="{w}" height="{h}" viewBox="0 0 {w} {h}" style="vertical-align:middle">'
        f'<polyline fill="none" stroke="{color}" stroke-width="2" points="{" ".join(pts)}" />'
        f"</svg> <span class=\"muted\">{clean[0]:.1f}→<strong>{clean[-1]:.1f}{unit}</strong></span>"
    )


def render_trends_html(trends: dict[str, Any]) -> str:
    rows_html: list[str] = []
    for app in trends.get("apps", []):
        pts = app["points"]
        mem_svg = _sparkline_svg([p.get("peak_mb") for p in pts], "#f59e0b", " MiB")
        lat_svg = _sparkline_svg([p.get("median_ms") for p in pts], "#38bdf8", " ms")
        chg_svg = _sparkline_svg([p.get("change_rate") for p in pts], "#34d399", "")
        alerts_html = "<br>".join(f'<span class="alert">⚠ {html.escape(a)}</span>' for a in app["alerts"]) or '<span class="muted">平稳</span>'
        verdict = html.escape(app["latest_verdict"])
        latest_ver = pts[-1].get("app_version") or ""
        ver_tag = f" v{html.escape(latest_ver)}" if latest_ver else ""
        from models import format_app_label
        app_label = format_app_label(app["bundle_id"], app.get("app_name") or "")
        rows_html.append(
            f"<tr>"
            f"<td><strong>{html.escape(app_label)}{ver_tag}</strong><br><span class=\"muted\">{app['run_count']} 轮 · 最新 {html.escape(pts[-1]['run_id'])}</span></td>"
            f"<td><span class=\"badge {verdict}\">{verdict}</span></td>"
            f"<td>{mem_svg}</td>"
            f"<td>{lat_svg}</td>"
            f"<td>{chg_svg}</td>"
            f"<td>{alerts_html}</td>"
            f"</tr>"
        )
    vc_rows: list[str] = []
    for vc in trends.get("version_comparisons") or []:
        from models import format_app_label
        lbl = format_app_label(vc["bundle_id"], vc.get("app_name") or "")
        pm, cm, dm = vc["prev"], vc["curr"], vc["delta"]

        def _fmt_cmp(a: float | None, b: float | None, d: float | None, unit: str, higher_is_worse: bool) -> str:
            if a is None or b is None:
                return '<span class="muted">-</span>'
            sign = "+" if (d or 0) > 0 else ""
            cls = ""
            if d is not None and abs(d) >= (15.0 if unit == " MiB" else (2.0 if unit == " ms" else 0.05)):
                bad = (d > 0) if higher_is_worse else (d < 0)
                cls = "alert" if bad else "ok"
            return f"{a:.1f} → <strong>{b:.1f}{unit}</strong> <span class=\"{cls}\">({sign}{d:.1f}{unit})</span>"

        vc_rows.append(
            f"<tr>"
            f"<td><strong>{html.escape(lbl)}</strong><br><span class=\"muted\">v{html.escape(vc['prev_version'])} ({pm['runs']}轮) → v{html.escape(vc['curr_version'])} ({cm['runs']}轮)</span></td>"
            f"<td><span class=\"badge {html.escape(cm['latest_verdict'])}\">{html.escape(cm['latest_verdict'])}</span></td>"
            f"<td>{_fmt_cmp(pm['peak_mb'], cm['peak_mb'], dm['peak_mb'], ' MiB', True)}</td>"
            f"<td>{_fmt_cmp(pm['median_ms'], cm['median_ms'], dm['median_ms'], ' ms', True)}</td>"
            f"<td>{_fmt_cmp(pm['change_rate'], cm['change_rate'], dm['change_rate'], '', False)}</td>"
            f"<td>{_fmt_cmp(pm['actions_per_min'], cm['actions_per_min'], dm['actions_per_min'], '/m', False)}</td>"
            f"<td>{pm['crashes']} → <strong>{cm['crashes']}</strong></td>"
            f"</tr>"
        )
    vc_section = ""
    if vc_rows:
        vc_section = (
            '<h2>跨版本横评（上个版本 vs 当前版本）</h2>'
            '<table><thead><tr><th>应用 / 版本对比</th><th>当前判定</th><th>中位峰值内存</th><th>中位视觉耗时</th><th>中位换屏率</th><th>中位吞吐</th><th>崩溃数</th></tr></thead>'
            f'<tbody>{"".join(vc_rows)}</tbody></table>'
        )
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>Peregrine 跨版本趋势监控看板</title>
<style>
  :root {{ color-scheme: dark; --bg: #0b1220; --panel: #121b2d; --line: #23314d; --fg: #e6eefc; --muted: #8fa2c4; }}
  body {{ margin: 0; padding: 20px 24px; background: var(--bg); color: var(--fg); font: 13px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; }}
  h1 {{ margin: 0 0 6px; }}
  h2 {{ margin: 22px 0 8px; font-size: 16px; }}
  .ok {{ color: #52e3a4; font-size: 12px; }}
  .muted {{ color: var(--muted); font-size: 12px; }}
  table {{ width: 100%; border-collapse: collapse; margin-top: 14px; background: var(--panel); border: 1px solid var(--line); }}
  th, td {{ padding: 10px; border-bottom: 1px solid var(--line); text-align: left; vertical-align: middle; }}
  th {{ background: #162238; color: var(--muted); font-size: 12px; }}
  .badge {{ padding: 2px 8px; border-radius: 4px; font-weight: 700; font-size: 11px; }}
  .badge.PASS {{ background: #143d2b; color: #52e3a4; }}
  .badge.WARN {{ background: #3f3011; color: #f6c453; }}
  .badge.FAIL {{ background: #44181e; color: #ff8b94; }}
  .alert {{ color: #fbbf24; font-size: 12px; }}
</style>
</head>
<body>
  <h1>Peregrine 跨版本趋势监控看板</h1>
  <div class="muted">共追踪 {trends.get('total_apps', 0)} 款应用 · 自动识别连续 3 轮内存缓升 / 耗时连涨 / 吞吐退化</div>
  <table>
    <thead><tr><th>应用</th><th>最新判定</th><th>内存峰值趋势</th><th>视觉耗时趋势</th><th>换屏率趋势</th><th>趋势告警</th></tr></thead>
    <tbody>{''.join(rows_html) or '<tr><td colspan="6" class="muted">暂无历史轮次数据</td></tr>'}</tbody>
  </table>
  {vc_section}
</body>
</html>
"""


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--rounds-dir", type=Path, default=DEFAULT_ROUNDS_DIR)
    ap.add_argument("--out", type=Path, default=None, help="Output HTML path")
    ap.add_argument("--format", choices=("html", "json"), default="html")
    args = ap.parse_args(argv)
    trends = build_trends(args.rounds_dir)
    if args.format == "json":
        print(json.dumps(trends, ensure_ascii=False, indent=2))
        return 0
    doc = render_trends_html(trends)
    if args.out is not None:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(doc, encoding="utf-8")
        print(f"Trend dashboard written to {args.out}")
    else:
        print(doc)
    return 0


if __name__ == "__main__":
    sys.exit(main())
