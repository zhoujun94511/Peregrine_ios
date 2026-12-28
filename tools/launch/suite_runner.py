#!/usr/bin/env python3
"""Manifest-driven multi-app real-device regression suite orchestrator.

Runs a sequence of apps via ``tools/launch/cli.py run`` and automatically
generates a combined Markdown/JSON scorecard + optional baseline diff via
``tools/launch/regression_report.py``.

Examples:
    python3 tools/launch/suite_runner.py --apps com.zhihu.ios:10 com.happyelements.1OSAnimal:5 --perf --shots change
    python3 tools/launch/suite_runner.py --config suite.json --report-out /tmp/suite-report.md
"""
from __future__ import annotations

import argparse
import concurrent.futures
import html as _html
import json
import os
import queue
import re
import signal
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path
from typing import Any

LAUNCH_DIR = Path(__file__).resolve().parent
DEFAULT_ROUNDS_DIR = LAUNCH_DIR / ".local" / "rounds"
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import build_fetch
import http_util
import regression_report as rr
from defect_ledger import update_ledger
from models import format_app_label, resolve_app_name
from repro_report import generate_repro_report
from visual_defects import scan_round_visual_defects


_tls_context = http_util.tls_context
_is_ssl_cert_error = http_util.is_ssl_cert_error


def parse_app_spec(spec: str, default_duration: int = 10) -> dict[str, Any]:
    """Parse ``bundle_id[:duration_min]`` into a normalized suite entry."""
    raw = spec.strip()
    if ":" in raw:
        bid, dur_s = raw.rsplit(":", 1)
        return {"bundle_id": bid.strip(), "duration": max(1, int(dur_s.strip()))}
    return {"bundle_id": raw, "duration": default_duration}


def load_suite_entries(
    config_path: Path | None,
    app_specs: list[str] | None,
    default_duration: int = 10,
) -> list[dict[str, Any]]:
    entries: list[dict[str, Any]] = []
    if config_path is not None:
        data = json.loads(config_path.read_text(encoding="utf-8"))
        items = data.get("apps", data) if isinstance(data, dict) else data
        for item in items:
            if isinstance(item, str):
                entries.append(parse_app_spec(item, default_duration))
            elif isinstance(item, dict) and item.get("bundle_id"):
                entry = dict(item)
                entry.setdefault("duration", default_duration)
                entries.append(entry)
    for spec in app_specs or []:
        entries.append(parse_app_spec(spec, default_duration))
    return entries


def build_cli_command(
    entry: dict[str, Any],
    *,
    udid: str | None = None,
    perf: bool = True,
    shots: str = "change",
    keep: int = 0,
    team: str | None = None,
    extra_args: list[str] | None = None,
) -> list[str]:
    cmd = [
        sys.executable,
        str(LAUNCH_DIR / "cli.py"),
        "run",
        "--bundle-id",
        str(entry["bundle_id"]),
        "--duration",
        str(int(entry.get("duration", 10))),
    ]
    if udid:
        cmd += ["--udid", udid]
    if team:
        cmd += ["--team", team]
    if entry.get("perf", perf):
        cmd.append("--perf")
    shot_mode = str(entry.get("shots", shots))
    if shot_mode and shot_mode != "off":
        cmd += ["--shots", shot_mode]
    keep_val = entry.get("keep", keep)
    if keep_val is not None:
        cmd += ["--keep", str(int(keep_val))]
    seeds_path = entry.get("seeds")
    if seeds_path:
        cmd += ["--seeds", str(seeds_path)]
    ipa_path = entry.get("ipa")
    if ipa_path:
        cmd += ["--ipa", str(ipa_path)]
    login_pause = entry.get("pause_for_login")
    if login_pause:
        cmd += ["--pause-for-login", str(int(login_pause))]
    if entry.get("net_watch"):
        cmd.append("--net-watch")
    dsym_path = entry.get("dsym")
    if dsym_path:
        cmd += ["--dsym", str(dsym_path)]
    lifecycle_stress = entry.get("lifecycle_stress")
    if lifecycle_stress:
        cmd += ["--lifecycle-stress", str(int(lifecycle_stress))]
    pre_steps_spec = entry.get("pre_steps")
    if pre_steps_spec:
        if isinstance(pre_steps_spec, (str, Path)):
            cmd += ["--pre-steps", str(pre_steps_spec)]
        else:
            import pre_steps as _pre_steps
            encoded = _pre_steps.encode_runner_cases_env(pre_steps_spec)
            if encoded and encoded != "[]":
                cmd += ["--env", f"PEREGRINE_REPLAY_CASES_JSON={encoded}"]
    for arg in extra_args or []:
        cmd.append(arg)
    return cmd


FEISHU_CARD_COLOR_MAP = {
    "red": "red",
    "orange": "orange",
    "yellow": "yellow",
    "green": "green",
    "blue": "blue",
    "grey": "grey",
}


def _truncate_for_card(text: str, max_len: int = 240) -> str:
    s = str(text or "").strip()
    return s if len(s) <= max_len else s[:max_len] + "…"


def _feishu_header_style(counts: dict[str, int], defect_summary: dict[str, Any] | None) -> tuple[str, str]:
    """Compute card header color template & prefix (red > yellow > green), mirroring Applereviewscraping."""
    reopened = int((defect_summary or {}).get("reopened_count") or 0)
    new_cnt = int((defect_summary or {}).get("new_count") or 0)
    if counts.get("FAIL", 0) > 0 or reopened > 0:
        return "red", "🚨 发现阻断/回归"
    if counts.get("WARN", 0) > 0 or new_cnt > 0:
        return "yellow", "🟡 存在告警"
    return "green", "✅ 巡检全绿"


def build_feishu_card_payload(
    rows: list[dict[str, Any]],
    base_rows: list[dict[str, Any]] | None = None,
    defect_summary: dict[str, Any] | None = None,
    report_url: str = "",
) -> dict[str, Any]:
    """Build a Feishu V2 interactive card payload modeled after Applereviewscraping."""
    counts = {"PASS": 0, "WARN": 0, "FAIL": 0}
    for r in rows:
        v = str(r.get("verdict") or "PASS")
        counts[v] = counts.get(v, 0) + 1
    base_by_bundle = {str(b.get("bundle_id") or ""): b for b in (base_rows or [])}

    # Sort high-risk first: FAIL -> WARN -> PASS
    rank_map = {"FAIL": 0, "WARN": 1, "PASS": 2}
    sorted_rows = sorted(rows, key=lambda r: rank_map.get(str(r.get("verdict") or "PASS"), 2))

    color_key, header_prefix = _feishu_header_style(counts, defect_summary)
    card_template = FEISHU_CARD_COLOR_MAP.get(color_key, "blue")

    total_crashes = sum(int(r.get("crashes") or 0) for r in rows)
    total_jetsam = sum(int(r.get("jetsam") or 0) for r in rows)
    total_vd = sum(int(r.get("visual_defects") or 0) for r in rows)
    total_pur = sum(int(r.get("purchase_clicks") or 0) for r in rows)
    now_str = datetime.now().strftime("%Y-%m-%d %H:%M")

    overview_lines = [
        f"**📊 门禁结论**：✅ PASS **{counts['PASS']}** ｜ 🟡 WARN **{counts['WARN']}** ｜ 🚨 FAIL **{counts['FAIL']}**",
        f"**🛡️ 全局安全**：Crash **{total_crashes}** ｜ Jetsam **{total_jetsam}** ｜ 视觉缺陷 **{total_vd}** ｜ 误购 **{total_pur}**",
        f"**🕒 完成时间**：{now_str}",
    ]
    if defect_summary and (
        defect_summary.get("new_count")
        or defect_summary.get("known_count")
        or defect_summary.get("reopened_count")
        or defect_summary.get("resolved_count")
    ):
        reopened_cnt = int(defect_summary.get("reopened_count") or 0)
        resolved_cnt = int(defect_summary.get("resolved_count") or 0)
        reopen_part = f" ｜ 🔁 回归 **{reopened_cnt}**" if reopened_cnt else ""
        resolved_part = f" ｜ ✅ 自动消单 **{resolved_cnt}**" if resolved_cnt else ""
        overview_lines.append(
            f"**📋 缺陷台账**：🆕 新增 **{defect_summary.get('new_count', 0)}**{reopen_part} ｜ 已知未修 **{defect_summary.get('known_count', 0)}**{resolved_part}"
        )
        for rd_item in (defect_summary.get("reopened_defects") or [])[:5]:
            issue_link = f" [#{rd_item['gitlab_issue_iid']}]({rd_item['gitlab_issue_url']})" if rd_item.get("gitlab_issue_url") else ""
            d_app = format_app_label(rd_item["bundle_id"], markdown_code=True)
            overview_lines.append(f"  🔁 {d_app} · {rd_item['kind']}：{_truncate_for_card(rd_item['title'], 90)}{issue_link}")
        for nd in (defect_summary.get("new_defects") or [])[:5]:
            issue_link = f" [#{nd['gitlab_issue_iid']}]({nd['gitlab_issue_url']})" if nd.get("gitlab_issue_url") else ""
            d_app = format_app_label(nd["bundle_id"], markdown_code=True)
            overview_lines.append(f"  🆕 {d_app} · {nd['kind']}：{_truncate_for_card(nd['title'], 90)}{issue_link}")

    elements: list[dict[str, Any]] = [
        {"tag": "div", "text": {"tag": "lark_md", "content": "\n".join(overview_lines)}},
        {"tag": "hr"},
    ]

    max_card_apps = 10
    verdict_icon = {"FAIL": "🚨", "WARN": "🟡", "PASS": "✅"}
    for r in sorted_rows[:max_card_apps]:
        bid = str(r.get("bundle_id") or r.get("run_id") or "")
        run_id = str(r.get("run_id") or "")
        verdict = str(r.get("verdict") or "PASS")
        icon = verdict_icon.get(verdict, "✅")
        med = f"{r['median_ms']} ms" if r.get("median_ms") is not None else "-"
        max_ms = f"{r['max_ms']} ms" if r.get("max_ms") is not None else "-"
        peak = f"{r['peak_mb']} MiB" if r.get("peak_mb") is not None else "-"
        fps_p10 = f"{r['fps_p10']} fps" if r.get("fps_p10") is not None else "-"
        chg = f"{float(r.get('change_rate') or 0.0):.2f}"
        apm = f"{float(r.get('actions_per_min') or 0.0):.1f}/min"
        streak = int(r.get("max_same_streak") or 0)

        alerts: list[str] = []
        if r.get("crashes"):
            alerts.append(f"crash={r['crashes']}")
        if r.get("jetsam"):
            alerts.append(f"jetsam={r['jetsam']}")
        if r.get("visual_defects"):
            alerts.append(f"visual_defects={r['visual_defects']}")
        if r.get("net_5xx_count"):
            alerts.append(f"net_5xx={r['net_5xx_count']}")
        if r.get("suspected_leaks"):
            alerts.append(f"疑似内存泄漏={r['suspected_leaks']}页")
        if r.get("memory_curve_kind") == "leak_suspect":
            slope = r.get("memory_slope_mb_per_min")
            alerts.append(f"内存曲线疑似泄漏(+{slope:.1f}MiB/m)" if slope is not None else "内存曲线疑似泄漏")
        if r.get("sustained_hitches"):
            alerts.append(f"严重持续掉帧={r['sustained_hitches']}次")
        if r.get("fps_p10") is not None and float(r["fps_p10"]) < 40.0:
            alerts.append(f"fps_p10={r['fps_p10']}")
        base = base_by_bundle.get(bid)
        if base and base.get("actions") and r.get("actions") < base["actions"] * 0.8:
            alerts.append(f"动作退化 {base['actions']}→{r['actions']}")
        if base and base.get("peak_mb") and r.get("peak_mb") and r["peak_mb"] > base["peak_mb"] + 120:
            alerts.append(f"内存上升 {base['peak_mb']}→{r['peak_mb']}MiB")
        if r.get("reasons"):
            alerts.append("; ".join(str(x) for x in r["reasons"]))

        block: list[str] = []
        if verdict == "FAIL":
            block.append("🚨 **【高风险阻断】需要尽快跟进**")
        app_disp = format_app_label(bid, str(r.get("app_name") or ""), markdown_code=True)
        block.append(f"{icon} **{verdict}** ｜ **{app_disp}**" + (f"  (`{run_id}`)" if run_id and run_id != bid else ""))
        block.append(f"**⚡ 探索**：动作 **{r.get('actions', 0)}** ({apm}) ｜ 换屏率 **{chg}** ｜ 最长连击 **{streak}**")
        block.append(f"**🧠 性能**：视觉中位 **{med}** / 最大 **{max_ms}** ｜ 峰值 **{peak}** ｜ P10 帧率 **{fps_p10}**")
        net_part = f" ｜ 接口5xx **{r['net_5xx_count']}**" if r.get("net_5xx_count") else ""
        block.append(
            f"**🛡️ 安全**：Crash **{r.get('crashes', 0)}** ｜ Jetsam **{r.get('jetsam', 0)}** ｜ "
            f"视觉缺陷 **{r.get('visual_defects', 0)}** ｜ 误购 **{r.get('purchase_clicks', 0)}**{net_part}"
        )
        if alerts:
            block.append(f"**⚠️ 告警/详情**：{_truncate_for_card(' · '.join(alerts), 240)}")

        elements.append({"tag": "div", "text": {"tag": "lark_md", "content": "\n".join(block)}})
        elements.append({"tag": "hr"})

    if len(sorted_rows) > max_card_apps:
        elements.append({
            "tag": "div",
            "text": {"tag": "lark_md", "content": f"… 其余 {len(sorted_rows) - max_card_apps} 款应用请查看完整 HTML 报告"},
        })

    link_url = report_url or os.environ.get("PEREGRINE_REPORT_URL") or ""
    if link_url:
        elements.append({
            "tag": "action",
            "actions": [{
                "tag": "button",
                "text": {"tag": "plain_text", "content": "📊 查看完整回归报告"},
                "url": link_url,
                "type": "primary",
            }],
        })

    return {
        "msg_type": "interactive",
        "card": {
            "config": {"wide_screen_mode": True, "enable_forward": True},
            "header": {
                "template": card_template,
                "title": {
                    "tag": "plain_text",
                    "content": f"{header_prefix} · Peregrine 真机回归报告（共 {len(rows)} 款）",
                },
            },
            "elements": elements,
        },
    }


def build_webhook_payload(
    webhook_url: str,
    rows: list[dict[str, Any]],
    base_rows: list[dict[str, Any]] | None = None,
    defect_summary: dict[str, Any] | None = None,
    report_url: str = "",
) -> dict[str, Any]:
    """Build a Feishu interactive card (for Feishu/Lark URLs) or generic JSON summary payload."""
    lower_url = (webhook_url or "").lower()
    if "feishu.cn" in lower_url or "larksuite.com" in lower_url:
        return build_feishu_card_payload(rows, base_rows, defect_summary=defect_summary, report_url=report_url)

    counts = {"PASS": 0, "WARN": 0, "FAIL": 0}
    for r in rows:
        v = str(r.get("verdict") or "PASS")
        counts[v] = counts.get(v, 0) + 1
    base_by_bundle = {str(b.get("bundle_id") or ""): b for b in (base_rows or [])}

    lines = [
        f"Peregrine 夜间真机回归完成（共 {len(rows)} 款）",
        f"结论：PASS {counts['PASS']} | WARN {counts['WARN']} | FAIL {counts['FAIL']}",
    ]
    if defect_summary and (
        defect_summary.get("new_count")
        or defect_summary.get("known_count")
        or defect_summary.get("reopened_count")
    ):
        reopened_cnt = int(defect_summary.get("reopened_count") or 0)
        reopen_part = f" | 🔁 回归 {reopened_cnt}" if reopened_cnt else ""
        lines.append(
            f"缺陷台账：🆕 新增 {defect_summary.get('new_count', 0)}{reopen_part} | 已知未修 {defect_summary.get('known_count', 0)}"
        )
        for rd_item in (defect_summary.get("reopened_defects") or [])[:5]:
            lbl = format_app_label(rd_item["bundle_id"], rd_item.get("app_name") or "")
            lines.append(f"  🔁 [{lbl}] {rd_item['kind']}: {rd_item['title']}")
        for nd in (defect_summary.get("new_defects") or [])[:5]:
            lbl = format_app_label(nd["bundle_id"], nd.get("app_name") or "")
            lines.append(f"  🆕 [{lbl}] {nd['kind']}: {nd['title']}")
    for r in rows:
        bid = str(r.get("bundle_id") or r.get("run_id") or "")
        verdict = str(r.get("verdict") or "PASS")
        med = f"{r['median_ms']}ms" if r.get("median_ms") is not None else "-"
        peak = f"{r['peak_mb']}MiB" if r.get("peak_mb") is not None else "-"
        extra: list[str] = []
        if r.get("crashes"):
            extra.append(f"crash={r['crashes']}")
        if r.get("jetsam"):
            extra.append(f"jetsam={r['jetsam']}")
        if r.get("visual_defects"):
            extra.append(f"visual_defects={r['visual_defects']}")
        if r.get("net_5xx_count"):
            extra.append(f"net_5xx={r['net_5xx_count']}")
        if r.get("fps_p10") is not None and float(r["fps_p10"]) < 40.0:
            extra.append(f"fps_p10={r['fps_p10']}")
        base = base_by_bundle.get(bid)
        if base and base.get("actions") and r.get("actions") < base["actions"] * 0.8:
            extra.append(f"动作退化 {base['actions']}→{r['actions']}")
        if base and base.get("peak_mb") and r.get("peak_mb") and r["peak_mb"] > base["peak_mb"] + 120:
            extra.append(f"内存上升 {base['peak_mb']}→{r['peak_mb']}MiB")
        if r.get("reasons"):
            extra.append("; ".join(r["reasons"]))
        suffix = f" ({', '.join(extra)})" if extra else ""
        lbl = format_app_label(bid, str(r.get("app_name") or ""))
        lines.append(f"- [{verdict}] {lbl}: 动作 {r.get('actions', 0)}, 中位 {med}, 峰值 {peak}{suffix}")

    return {
        "title": lines[0],
        "counts": counts,
        "summary": "\n".join(lines),
        "runs": rows,
    }


def _feishu_response_ok(raw: str) -> tuple[bool, str]:
    if not raw.strip():
        return True, ""
    try:
        obj = json.loads(raw)
        if isinstance(obj, dict):
            code = obj.get("code", obj.get("StatusCode", 0))
            if code not in (0, "0", None):
                return False, f"feishu code={code} msg={obj.get('msg') or obj.get('StatusMessage') or ''}"
    except (TypeError, ValueError, json.JSONDecodeError, AttributeError):
        pass
    return True, ""


def post_webhook(webhook_url: str, payload: dict[str, Any], timeout: float = 15.0) -> tuple[bool, str]:
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    headers = {"Content-Type": "application/json; charset=utf-8"}
    try:
        status, body, used_curl = http_util.post_raw(webhook_url, data, headers, timeout=timeout)
        ok_body, msg = _feishu_response_ok(body)
        if not ok_body:
            return False, f"curl {msg}" if used_curl else msg
        if used_curl:
            return True, "HTTP 200 (via curl)"
        return 200 <= status < 300, f"HTTP {status}"
    except (urllib.error.URLError, OSError, RuntimeError) as exc:
        return False, str(exc)


def render_suite_html(
    rows: list[dict[str, Any]],
    rounds_dir: Path,
    *,
    title: str = "Peregrine 回归套件总览",
) -> str:
    """Render a self-contained HTML summary dashboard linking each round's repro-report.html."""
    counts = {"PASS": 0, "WARN": 0, "FAIL": 0}
    for r in rows:
        v = str(r.get("verdict") or "PASS")
        counts[v] = counts.get(v, 0) + 1

    tr_list: list[str] = []
    for r in rows:
        run_id = str(r.get("run_id") or "")
        bid = str(r.get("bundle_id") or run_id)
        aname = resolve_app_name(bid, explicit=str(r.get("app_name") or ""))
        title_cell = (
            f"<strong>{_html.escape(aname)}</strong><br><span class=\"muted\">{_html.escape(bid)} · {_html.escape(run_id)}</span>"
            if aname and aname != bid
            else f"<strong>{_html.escape(bid)}</strong><br><span class=\"muted\">{_html.escape(run_id)}</span>"
        )
        verdict = str(r.get("verdict") or "PASS")
        med = f"{r['median_ms']}/{r['max_ms']} ms" if r.get("median_ms") is not None else "-"
        peak = f"{r['peak_mb']} MiB" if r.get("peak_mb") is not None else "-"
        mkind = str(r.get("memory_curve_kind") or "-")
        if mkind == "leak_suspect" and r.get("memory_slope_mb_per_min") is not None:
            mkind = f"leak_suspect (+{float(r['memory_slope_mb_per_min']):.1f} MiB/m)"
        mem_hitch = f"{mkind} / {int(r.get('sustained_hitches') or 0)} 次"
        reasons = "; ".join(r.get("reasons") or []) or "-"
        repro_rel = f"{run_id}/repro-report.html"
        repro_exists = (Path(rounds_dir) / run_id / "repro-report.html").is_file()
        link = f'<a href="{_html.escape(repro_rel)}">复现报告</a>' if repro_exists else '<span class="muted">-</span>'
        tr_list.append(
            f"<tr data-verdict=\"{_html.escape(verdict)}\">"
            f"<td>{title_cell}</td>"
            f"<td><span class=\"badge {_html.escape(verdict)}\">{_html.escape(verdict)}</span></td>"
            f"<td>{r.get('actions', 0)} ({r.get('actions_per_min', 0)}/m)</td>"
            f"<td>{r.get('change_rate', 0):.2f}</td>"
            f"<td>{_html.escape(med)}</td>"
            f"<td>{_html.escape(peak)}</td>"
            f"<td>{_html.escape(mem_hitch)}</td>"
            f"<td>{r.get('crashes', 0)} / {r.get('jetsam', 0)} / {r.get('visual_defects', 0)}</td>"
            f"<td class=\"muted\">{_html.escape(reasons)}</td>"
            f"<td>{link}</td>"
            f"</tr>"
        )

    gen_at = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    return f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>{_html.escape(title)}</title>
<style>
  :root {{ color-scheme: dark; --bg: #0b1220; --panel: #121b2d; --line: #23314d; --fg: #e6eefc; --muted: #8fa2c4; }}
  body {{ margin: 0; padding: 20px 24px; background: var(--bg); color: var(--fg); font: 13px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; }}
  h1 {{ margin: 0 0 6px; }}
  .muted {{ color: var(--muted); font-size: 12px; }}
  .kpi {{ display: flex; gap: 12px; margin: 14px 0 14px; flex-wrap: wrap; align-items: center; }}
  .pill {{ background: var(--panel); border: 1px solid var(--line); border-radius: 6px; padding: 8px 14px; font-weight: 600; }}
  .toolbar {{ display: flex; gap: 8px; flex-wrap: wrap; align-items: center; margin-bottom: 12px; }}
  .toolbar input {{ height: 30px; width: 240px; padding: 0 10px; background: #0d1524; color: var(--fg); border: 1px solid var(--line); border-radius: 4px; }}
  .toolbar button {{ height: 30px; padding: 0 10px; background: #162238; color: var(--muted); border: 1px solid var(--line); border-radius: 4px; cursor: pointer; font-size: 12px; }}
  .toolbar button.active {{ background: #1f3354; border-color: #4d8dff; color: var(--fg); }}
  .table-wrap {{ width: 100%; overflow-x: auto; border: 1px solid var(--line); border-radius: 6px; }}
  table {{ width: 100%; min-width: 920px; border-collapse: collapse; background: var(--panel); }}
  th, td {{ padding: 9px 10px; border-bottom: 1px solid var(--line); text-align: left; vertical-align: top; }}
  th {{ background: #162238; font-size: 12px; color: var(--muted); }}
  a {{ color: #60a5fa; text-decoration: none; }}
  a:hover {{ text-decoration: underline; }}
  .badge {{ padding: 2px 8px; border-radius: 4px; font-weight: 700; font-size: 11px; }}
  .badge.PASS {{ background: #143d2b; color: #52e3a4; }}
  .badge.WARN {{ background: #3f3011; color: #f6c453; }}
  .badge.FAIL {{ background: #44181e; color: #ff8b94; }}
</style>
</head>
<body>
  <h1>{_html.escape(title)}</h1>
  <div class="muted">生成时间：{gen_at} · 共 {len(rows)} 款应用</div>
  <div class="kpi">
    <div class="pill">PASS: {counts['PASS']}</div>
    <div class="pill">WARN: {counts['WARN']}</div>
    <div class="pill">FAIL: {counts['FAIL']}</div>
  </div>
  <div class="toolbar">
    <input id="suite-search" type="search" placeholder="筛选应用名 / Bundle ID / 轮次" autocomplete="off">
    <button type="button" class="vf active" data-v="ALL">全部 ({len(rows)})</button>
    <button type="button" class="vf" data-v="FAIL">FAIL ({counts['FAIL']})</button>
    <button type="button" class="vf" data-v="WARN">WARN ({counts['WARN']})</button>
    <button type="button" class="vf" data-v="PASS">PASS ({counts['PASS']})</button>
  </div>
  <div class="table-wrap">
    <table>
      <thead>
        <tr>
          <th>应用 / 轮次</th><th>判定</th><th>动作</th><th>换屏率</th><th>视觉中位/最大</th><th>峰值内存</th><th>内存曲线 / 掉帧</th><th>崩溃/Jetsam/视觉异常</th><th>门禁说明</th><th>证据</th>
        </tr>
      </thead>
      <tbody id="suite-tbody">{''.join(tr_list)}</tbody>
    </table>
  </div>
  <script>
  (function(){{
    var q=document.getElementById('suite-search');
    var btns=Array.prototype.slice.call(document.querySelectorAll('.vf'));
    var rows=Array.prototype.slice.call(document.querySelectorAll('#suite-tbody tr'));
    var cur='ALL';
    function apply(){{
      var s=(q?q.value:'').trim().toLowerCase();
      rows.forEach(function(tr){{
        var v=(tr.getAttribute('data-verdict')||'').toUpperCase();
        var okV=(cur==='ALL'||v===cur);
        var okS=(!s||(tr.textContent||'').toLowerCase().indexOf(s)!==-1);
        tr.style.display=(okV&&okS)?'':'none';
      }});
    }}
    if(q)q.addEventListener('input',apply);
    btns.forEach(function(b){{b.addEventListener('click',function(){{cur=b.getAttribute('data-v')||'ALL';btns.forEach(function(x){{x.classList.toggle('active',x===b);}});apply();}});}});
  }})();
  </script>
</body>
</html>
"""


def _snapshot_round_names(rounds_dir: Path) -> set[str]:
    if not rounds_dir.exists():
        return set()
    return {p.name for p in rounds_dir.glob("run-*") if p.is_dir()}


def resolve_device_pool(udid: str | None, udids_raw: str | None, all_devices: bool) -> list[str | None]:
    """Return list of target UDIDs for parallel execution (or [None] for default single device)."""
    pool: list[str] = []
    if udids_raw:
        for part in udids_raw.replace("\n", ",").split(","):
            item = part.strip()
            if item and item not in pool:
                pool.append(item)
    if all_devices:
        try:
            import core as _core
            for dev in _core.list_devices():
                du = str(dev.get("udid") or "").strip()
                if du and du not in pool:
                    pool.append(du)
        except (OSError, RuntimeError, ImportError, ValueError, TypeError, subprocess.TimeoutExpired):
            pass
    if not pool and udid:
        pool.append(udid.strip())
    return pool if pool else [None]


def should_retry_round(round_path: Path | None) -> bool:
    """Retry ONLY on infrastructure/USB hiccups (missing round or incomplete evidence).

    Never masks a real crash, jetsam, or paywall failure when evidence is complete.
    """
    if round_path is None or not round_path.is_dir():
        return True
    status_path = round_path / "run-status.json"
    if not status_path.is_file():
        return True
    try:
        st = json.loads(status_path.read_text(encoding="utf-8"))
        return str(st.get("evidence") or "") != "complete"
    except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError, AttributeError):
        return True


def run_suite_visual_diffs(
    rows: list[dict[str, Any]],
    base_rows: list[dict[str, Any]] | None,
    rounds_dir: Path,
    threshold_pct: float = 2.0,
) -> dict[str, dict[str, Any]]:
    """Compare each produced round against its baseline round of the same bundle_id via visual_diff."""
    if not base_rows:
        return {}
    import visual_diff
    base_by_bundle = {str(b.get("bundle_id") or ""): b for b in base_rows if b.get("bundle_id")}
    results: dict[str, dict[str, Any]] = {}
    for r in rows:
        bid = str(r.get("bundle_id") or "")
        base = base_by_bundle.get(bid)
        if not base:
            continue
        before_dir = rounds_dir / str(base["run_id"])
        after_dir = rounds_dir / str(r["run_id"])
        if before_dir.is_dir() and after_dir.is_dir():
            try:
                results[bid] = visual_diff.compare_rounds(before_dir, after_dir, threshold_pct=threshold_pct)
            except (OSError, ValueError, TypeError, KeyError, AttributeError, ImportError):
                continue
    return results


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--config", type=Path, default=None, help="JSON manifest of suite apps")
    ap.add_argument("--apps", nargs="+", default=None, help="Inline bundle_id[:duration_min] specs")
    ap.add_argument("--default-duration", "--duration", dest="default_duration", type=int, default=10)
    ap.add_argument("--udid", default=None)
    ap.add_argument("--udids", default=None, help="Comma-separated UDIDs for multi-device parallel execution")
    ap.add_argument("--all-devices", action="store_true", help="Auto-discover all connected devices for parallel execution")
    ap.add_argument("--retries", type=int, default=0, help="Retry count on USB/evidence-incomplete hiccups (default 0)")
    ap.add_argument("--lifecycle-stress", type=int, default=0, help="Optional global background/foreground stress interval in seconds (30-600, 0=off)")
    ap.add_argument("--dsym", "--dsym-dir", dest="dsym", default=os.environ.get("PEREGRINE_DSYM_DIR") or None, help="Optional global .dSYM bundle or directory for automatic crash symbolication via atos")
    ap.add_argument("--ipa-dir", default=os.environ.get("PEREGRINE_IPA_DIR") or None, help="Optional local folder or Xcode Archives dir to auto-resolve latest .ipa/.app/.xcarchive per app before running")
    ap.add_argument("--builds-cache-dir", type=Path, default=build_fetch.DEFAULT_BUILDS_DIR, help="Download cache directory for pre-suite Pgyer/URL build fetches")
    ap.add_argument("--force-install", action="store_true", help="Reinstall fetched build even if the device already has the same version")
    ap.add_argument("--strict-fetch", action="store_true", help="Fail an app instead of falling back to the installed build when pre-suite build fetch fails")
    ap.add_argument("--vlm-audit", action="store_true", default=(os.environ.get("PEREGRINE_VLM_AUDIT") == "1"), help="Optional offline VLM semantic UI audit on sampled screenshots after each round")
    ap.add_argument("--vlm-max-frames", type=int, default=12, help="Max representative frames per round for --vlm-audit (default 12)")
    ap.add_argument("--team", default=None)
    ap.add_argument("--perf", action="store_true", default=True)
    ap.add_argument("--no-perf", dest="perf", action="store_false")
    ap.add_argument("--shots", choices=("off", "change", "all"), default="change")
    ap.add_argument("--keep", type=int, default=0)
    ap.add_argument("--baseline", nargs="+", default=None, help="Baseline run IDs/paths for diff")
    ap.add_argument("--rounds-dir", type=Path, default=DEFAULT_ROUNDS_DIR)
    ap.add_argument("--report-out", type=Path, default=None, help="Optional file path to save Markdown report")
    ap.add_argument("--html-out", type=Path, default=None, help="Optional HTML suite dashboard output path")
    ap.add_argument("--report-base-url", default=os.environ.get("PEREGRINE_REPORT_BASE_URL") or "", help="Optional LAN/HTTP base URL (e.g. http://10.0.0.5:8080) to attach clickable report button in Feishu cards")
    ap.add_argument("--gitlab-sync", action="store_true", default=(os.environ.get("PEREGRINE_GITLAB_AUTO_SYNC") == "1"), help="Auto-create/dedup GitLab issues for new & reopened defects (requires GITLAB_TOKEN & GITLAB_PROJECT_ID)")
    ap.add_argument("--diff-against", action="store_true", help="Auto-run visual_diff against matching --baseline rounds")
    ap.add_argument("--webhook", default=os.environ.get("PEREGRINE_SUITE_WEBHOOK") or "", help="Optional Feishu/JSON webhook URL")
    ap.add_argument("--no-postprocess", action="store_true", help="Skip visual-defects scan and repro HTML generation")
    ap.add_argument("--format", choices=("markdown", "json"), default="markdown")
    ap.add_argument("--dry-run", action="store_true", help="Print commands without running them")
    args = ap.parse_args(argv)

    entries = load_suite_entries(args.config, args.apps, args.default_duration)
    if not entries:
        print("No apps specified. Pass --apps <bundle_id[:min] ...> or --config <suite.json>.", file=sys.stderr)
        return 2

    device_pool = resolve_device_pool(args.udid, args.udids, args.all_devices)
    produced_runs: list[Path] = []
    baseline_ids: list[str] = list(args.baseline or [])
    for entry in entries:
        if entry.get("baseline") and entry["baseline"] not in baseline_ids:
            baseline_ids.append(str(entry["baseline"]))

    if args.dry_run:
        for idx, entry in enumerate(entries, 1):
            dev = device_pool[(idx - 1) % len(device_pool)]
            cmd = build_cli_command(
                entry,
                udid=dev,
                team=args.team,
                perf=args.perf,
                shots=args.shots,
                keep=args.keep,
            )
            print(f"[{idx}/{len(entries)}] {' '.join(cmd)}", flush=True)
        return 0

    claim_lock = threading.Lock()
    claimed_names: set[str] = _snapshot_round_names(args.rounds_dir)
    task_q: queue.Queue[tuple[int, dict[str, Any]]] = queue.Queue()
    for idx, entry in enumerate(entries, 1):
        task_q.put((idx, entry))
    max_retries = max(0, int(args.retries))

    def _claim_new_round(expected_bundle: str, stamp: str | None = None) -> Path | None:
        """Resolve the round produced by *this* cli.py run.

        The run prints ``run <stamp> log <path>``; that stamp identifies the round exactly. The directory
        diff is only a fallback when no stamp was observed, and then only an unclaimed round that already
        reports the expected bundle is accepted (never "any new directory").
        """
        with claim_lock:
            if stamp:
                for name in (f"run-{stamp}", stamp):
                    cand = args.rounds_dir / name
                    if cand.is_dir() and name not in claimed_names:
                        claimed_names.add(name)
                        return cand
            now_names = _snapshot_round_names(args.rounds_dir)
            for name in sorted(now_names - claimed_names):
                cand = args.rounds_dir / name
                try:
                    if rr.parse_round(cand).get("bundle_id") == expected_bundle:
                        claimed_names.add(name)
                        return cand
                except (OSError, ValueError, KeyError):
                    continue
            return None

    bundle_by_run: dict[str, str] = {}  # the suite knows the requested bundle even when the log doesn't print it
    strict_fetch_failures: list[str] = []
    stop_requested = threading.Event()

    force_kill = getattr(signal, "SIGKILL", -9)

    def _terminate_child_proc(child: subprocess.Popen[str], sig: int) -> None:
        if os.name == "nt" or not hasattr(os, "killpg"):
            try:
                if sig == force_kill:
                    child.kill()
                else:
                    child.send_signal(getattr(signal, "CTRL_BREAK_EVENT", signal.SIGTERM))
            except (OSError, ValueError):
                try: child.terminate()
                except OSError: pass
            return
        try: os.killpg(os.getpgid(child.pid), sig)
        except (ProcessLookupError, PermissionError, OSError):
            try: child.send_signal(sig)
            except OSError: pass

    def _on_suite_signal(_signum: int, _frame: Any) -> None:
        stop_requested.set()
    prev_sig_handlers: dict[int, Any] = {}
    if threading.current_thread() is threading.main_thread():
        for _sig_val in (getattr(signal, "SIGTERM", None), getattr(signal, "SIGINT", None), getattr(signal, "SIGBREAK", None)):
            if _sig_val is not None:
                try: prev_sig_handlers[_sig_val] = signal.signal(_sig_val, _on_suite_signal)
                except (OSError, ValueError): pass

    run_stamp_re = re.compile(r"^run (\d{8}-\d{6}) log ")

    def _run_cli(cmd: list[str], entry: dict[str, Any]) -> str | None:
        """Run one cli.py invocation, echo its output, enforce a wall-clock cap, return the round stamp."""
        if stop_requested.is_set():
            return None
        try:
            minutes = max(1, int(entry.get("duration") or args.default_duration or 5))
        except (TypeError, ValueError):
            minutes = 5
        deadline_s = (minutes + 25) * 60
        deadline_at = time.monotonic() + deadline_s
        stamp_box: list[str] = []
        popen_kwargs: dict[str, Any] = {"stdout": subprocess.PIPE, "stderr": subprocess.STDOUT, "text": True, "bufsize": 1}
        if os.name == "nt":
            popen_kwargs["creationflags"] = getattr(subprocess, "CREATE_NEW_PROCESS_GROUP", 0)
        else:
            popen_kwargs["start_new_session"] = True
        proc = subprocess.Popen(cmd, **popen_kwargs)

        def _pump() -> None:
            assert proc.stdout is not None
            for line in proc.stdout:
                sys.stdout.write(line)
                sys.stdout.flush()
                m = run_stamp_re.match(line)
                if m and not stamp_box:
                    stamp_box.append(m.group(1))

        reader = threading.Thread(target=_pump, daemon=True)
        reader.start()
        try:
            while True:
                remaining = deadline_at - time.monotonic()
                if stop_requested.is_set() or remaining <= 0:
                    if not stop_requested.is_set():
                        print(f"[suite] {entry.get('bundle_id')} exceeded {deadline_s // 60} min, terminating", flush=True)
                    for sig in (signal.SIGTERM, force_kill):
                        _terminate_child_proc(proc, sig)
                        try: proc.wait(timeout=15); break
                        except subprocess.TimeoutExpired: continue
                    break
                try: proc.wait(timeout=min(0.5, remaining)); break
                except subprocess.TimeoutExpired: continue
        finally:
            reader.join(timeout=10)
            if proc.stdout is not None:
                try: proc.stdout.close()
                except OSError: pass
        if proc.returncode not in (0, None):
            print(f"[suite] cli exit {proc.returncode} for {entry.get('bundle_id')}", flush=True)
        return stamp_box[0] if stamp_box else None

    def _prepare_entry_build(entry: dict[str, Any], dev_udid: str | None) -> tuple[dict[str, Any], bool]:
        """Resolve optional pre-suite build (local dir / xcarchive / Pgyer / URL / hook).

        Returns ``(prepared_entry, ok)``. When ``strict_fetch`` is False, fetch errors log a
        warning and fall back to the build already installed on the device.
        """
        has_source = bool(
            args.ipa_dir
            or entry.get("ipa")
            or entry.get("ipa_dir")
            or entry.get("ipa_url")
            or entry.get("pgyer_app_key")
            or entry.get("pgyer_shortcut")
            or entry.get("fetch_cmd")
        )
        if not has_source:
            return dict(entry), True
        prepared = dict(entry)
        bid = str(prepared.get("bundle_id") or "")
        try:
            art = build_fetch.resolve_entry_build(
                prepared,
                global_ipa_dir=Path(args.ipa_dir) if args.ipa_dir else None,
                cache_dir=args.builds_cache_dir,
                udid=dev_udid,
                force_install=bool(args.force_install),
            )
        except (OSError, RuntimeError, ValueError, TypeError, KeyError, urllib.error.URLError, subprocess.SubprocessError) as exc:
            if args.strict_fetch:
                print(f"[build-fetch] FAILED for {bid}: {exc}", file=sys.stderr, flush=True)
                return prepared, False
            print(f"[build-fetch] warning for {bid}: {exc}; falling back to installed build", file=sys.stderr, flush=True)
            prepared.pop("ipa", None)
            return prepared, True

        if art is None:
            return prepared, True

        ver_str = f" v{art.version_label}" if art.version_label else ""
        if art.dsym_path and not prepared.get("dsym"):
            prepared["dsym"] = str(art.dsym_path)
        if art.skipped_same_version:
            print(f"[build-fetch] {bid}{ver_str} already installed on device ({art.source}); skipping reinstall", flush=True)
            prepared.pop("ipa", None)
        else:
            print(f"[build-fetch] {bid}{ver_str} -> {art.path} ({art.source})", flush=True)
            prepared["ipa"] = str(art.path)
        return prepared, True

    def _worker(dev_udid: str | None) -> list[Path]:
        local_runs: list[Path] = []
        while True:
            try:
                item_idx, item_entry = task_q.get_nowait()
            except queue.Empty:
                break
            try:
                if stop_requested.is_set():
                    continue
                prepared_entry, fetch_ok = _prepare_entry_build(item_entry, dev_udid)
                if not fetch_ok:
                    with claim_lock:
                        strict_fetch_failures.append(str(item_entry.get("bundle_id") or ""))
                    continue
                attempts = 1 + max_retries
                last_round: Path | None = None
                for attempt in range(1, attempts + 1):
                    extra_cli: list[str] = []
                    if getattr(args, "lifecycle_stress", 0) and not prepared_entry.get("lifecycle_stress"):
                        extra_cli += ["--lifecycle-stress", str(int(args.lifecycle_stress))]
                    if getattr(args, "dsym", None) and not prepared_entry.get("dsym"):
                        extra_cli += ["--dsym", str(args.dsym)]
                    # Only install the fetched build on the first attempt to avoid redundant installs on retry.
                    attempt_entry = dict(prepared_entry)
                    if attempt > 1:
                        attempt_entry.pop("ipa", None)
                    run_cmd = build_cli_command(
                        attempt_entry,
                        udid=dev_udid,
                        team=args.team,
                        perf=args.perf,
                        shots=args.shots,
                        keep=args.keep,
                        extra_args=extra_cli,
                    )
                    tag = f" attempt {attempt}/{attempts}" if attempts > 1 else ""
                    dev_tag = f"@{dev_udid[:8]}" if dev_udid else ""
                    print(f"[{item_idx}/{len(entries)}{dev_tag}{tag}] {' '.join(run_cmd)}", flush=True)
                    round_stamp = _run_cli(run_cmd, prepared_entry)
                    if stop_requested.is_set():
                        break
                    last_round = _claim_new_round(str(prepared_entry["bundle_id"]), round_stamp)
                    if not should_retry_round(last_round):
                        break
                    if attempt < attempts:
                        print(f"[suite] incomplete evidence for {prepared_entry['bundle_id']}, retrying...", flush=True)
                if last_round is not None and not stop_requested.is_set():
                    local_runs.append(last_round)
                    bundle_by_run[last_round.name] = str(prepared_entry["bundle_id"])
                    if not args.no_postprocess:
                        try:
                            scan_round_visual_defects(last_round, write_json=True)
                            if getattr(args, "vlm_audit", False):
                                import vlm_audit
                                vres = vlm_audit.audit_round_with_vlm(
                                    last_round,
                                    max_frames=int(getattr(args, "vlm_max_frames", 12) or 12),
                                    write_json=True,
                                )
                                print(
                                    f"[suite] vlm-audit {last_round.name}: status={vres.get('status')} "
                                    f"frames={vres.get('inspected_frames')} defects={vres.get('total_defects')}",
                                    flush=True,
                                )
                            generate_repro_report(last_round)
                        except (OSError, RuntimeError, ValueError, TypeError, KeyError, ImportError, AttributeError) as exc:
                            print(f"[suite] postprocess warning for {last_round.name}: {exc}", file=sys.stderr)
            finally:
                task_q.task_done()
        return local_runs

    try:
        if len(device_pool) == 1:
            produced_runs.extend(_worker(device_pool[0]))
        else:
            print(f"[suite] parallel dispatch across {len(device_pool)} devices", flush=True)
            with concurrent.futures.ThreadPoolExecutor(max_workers=len(device_pool)) as pool:
                futs = [pool.submit(_worker, d) for d in device_pool]
                for fut in concurrent.futures.as_completed(futs):
                    try: produced_runs.extend(fut.result())
                    except (OSError, RuntimeError, ValueError, TypeError, KeyError, ImportError, AttributeError, subprocess.SubprocessError) as exc: print(f"[suite] worker failed: {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
            produced_runs.sort(key=lambda p: p.name)
    finally:
        for _sig_val, _prev in prev_sig_handlers.items():
            try: signal.signal(_sig_val, _prev)
            except (OSError, ValueError): pass

    if stop_requested.is_set():
        print("[suite] stopped by signal; skipping postprocess and webhook", flush=True)
        return 130

    rows = [rr.parse_round(p) for p in produced_runs if p.exists()]
    from models import resolve_app_name
    for r in rows:
        known = bundle_by_run.get(str(r.get("run_id") or ""))
        if known and (not r.get("bundle_id") or r.get("bundle_id") == r.get("run_id")):
            r["bundle_id"] = known
            r["app_name"] = resolve_app_name(known, str(r.get("app_name") or ""))
    defect_summary = None
    if rows and not args.no_postprocess:
        try:
            round_pairs = [(args.rounds_dir / r["run_id"], str(r.get("bundle_id") or r["run_id"])) for r in rows]
            ledger_file = args.rounds_dir / "defect-ledger.json"
            defect_summary = update_ledger(round_pairs, ledger_file, write=True)
            if getattr(args, "gitlab_sync", False) and defect_summary:
                import issue_draft
                for bucket in ("new_defects", "reopened_defects"):
                    for item in defect_summary.get(bucket) or []:
                        run_id = str(item.get("last_seen") or "")
                        rdir = args.rounds_dir / run_id
                        if rdir.is_dir():
                            sync_res = issue_draft.sync_defect_to_gitlab(rdir, item, ledger_file)
                            if sync_res.get("url"):
                                item["gitlab_issue_iid"] = sync_res.get("iid")
                                item["gitlab_issue_url"] = sync_res.get("url")
        except (OSError, RuntimeError, ValueError, TypeError, KeyError, ImportError, AttributeError) as exc:
            print(f"[suite] defect ledger / gitlab sync failed: {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
            defect_summary = None
    base_rows = (
        [rr.parse_round(p) for p in rr._resolve_runs(args.rounds_dir, baseline_ids, 0) if p.exists()]
        if baseline_ids
        else None
    )
    visual_diffs: dict[str, dict[str, Any]] = {}
    if getattr(args, "diff_against", False) and base_rows and not args.no_postprocess:
        visual_diffs = run_suite_visual_diffs(rows, base_rows, args.rounds_dir)
    if args.format == "json":
        rendered = json.dumps({"runs": rows, "baseline": base_rows, "visual_diffs": visual_diffs}, ensure_ascii=False, indent=2)
    else:
        rendered = rr.format_markdown(rows, base_rows)
    print("\n" + rendered)
    if args.report_out is not None:
        args.report_out.parent.mkdir(parents=True, exist_ok=True)
        args.report_out.write_text(rendered + "\n", encoding="utf-8")
        print(f"\nSuite report written to {args.report_out}")

    html_path: Path | None = None
    if rows and not args.no_postprocess:
        html_path = args.html_out or (args.rounds_dir / f"suite-report-{datetime.now().strftime('%Y%m%d-%H%M%S')}.html")
        html_path.parent.mkdir(parents=True, exist_ok=True)
        html_path.write_text(render_suite_html(rows, args.rounds_dir), encoding="utf-8")
        print(f"Suite HTML dashboard written to {html_path}")

    if args.webhook:
        report_url = ""
        base_url = str(getattr(args, "report_base_url", "") or "").rstrip("/")
        if base_url and html_path is not None:
            report_url = f"{base_url}/api/suite-reports/{html_path.name}"
        payload = build_webhook_payload(
            args.webhook, rows, base_rows, defect_summary=defect_summary, report_url=report_url
        )
        ok, info = post_webhook(args.webhook, payload)
        print(f"\nWebhook notify {'ok' if ok else 'failed'} ({info})", flush=True)

    if strict_fetch_failures:
        return 1
    return 1 if any(r["verdict"] == "FAIL" for r in rows) else 0


if __name__ == "__main__":
    raise SystemExit(main())
