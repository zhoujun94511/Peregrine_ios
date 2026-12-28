#!/usr/bin/env python3
"""Generate a ready-to-file Markdown Bug/Issue draft for a completed Peregrine round.

Combines metrics, detected incidents (crash/jetsam/memory-spike/visual-defect),
Top-5 memory attribution, preceding repro steps, symbolicated crash excerpt,
and a one-line ``cli.py replay`` command.
"""
from __future__ import annotations

import argparse
import json
import os
import ssl
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

LAUNCH_DIR = Path(__file__).resolve().parent
if str(LAUNCH_DIR) not in sys.path:
    sys.path.insert(0, str(LAUNCH_DIR))

import http_util
from models import format_app_label
from regression_report import parse_round  # noqa: E402


_tls_context = http_util.tls_context


def build_issue_draft(round_dir: Path, *, repro_data: dict[str, Any] | None = None) -> dict[str, str]:
    round_dir = Path(round_dir)
    summary = parse_round(round_dir)
    bid = str(summary.get("bundle_id") or summary["run_id"])
    verdict = str(summary.get("verdict") or "PASS")

    if repro_data is None:
        cases_path = round_dir / "repro-cases.json"
        if cases_path.is_file():
            try:
                repro_data = json.loads(cases_path.read_text(encoding="utf-8"))
            except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError):
                repro_data = {}
        else:
            repro_data = {}

    incidents = repro_data.get("incidents") or []
    mem_top = repro_data.get("memory_attribution") or []
    mem_leaks = repro_data.get("memory_leaks") or []
    mem_diag = repro_data.get("memory_diagnosis") or {}
    fps_top = repro_data.get("fps_attribution") or []
    sustained_hitches = repro_data.get("sustained_hitches") or []
    net_summary = repro_data.get("net_errors") or {}
    steps = repro_data.get("steps") or []

    headline = incidents[0]["title"] if incidents else ("; ".join(summary.get("reasons") or []) or "探索巡检记录")
    app_label = format_app_label(bid, str(summary.get("app_name") or ""))
    title = f"[Peregrine][{verdict}] {app_label}: {headline}"

    lines = [
        f"## {title}",
        "",
        "### 基本信息与门禁指标",
        f"- **Run ID**: `{summary['run_id']}`",
        f"- **应用 / Bundle ID**: {format_app_label(bid, str(summary.get('app_name') or ''), markdown_code=True)}",
        f"- **门禁判定**: **{verdict}**（{'; '.join(summary.get('reasons') or []) or '全部通过'}）",
        f"- **探索指标**: 动作 `{summary['actions']}`（`{summary['actions_per_min']}/min`），换屏率 `{summary['change_rate']:.2f}`，重启 `{summary['launches']}`，门外 `{summary['outside_steps']}`",
        f"- **视觉与性能**: 去首帧中位 `{summary['median_ms']} ms` / 最大 `{summary['max_ms']} ms`，内存峰值 `{summary['peak_mb']} MiB`",
        f"- **异常计数**: Crash `{summary['crashes']}` · Jetsam `{summary['jetsam']}` · 视觉异常 `{summary.get('visual_defects', 0)}` · 购买误点 `{summary['purchase_clicks']}`",
        "",
        f"### 检测到的异常 ({len(incidents)})",
    ]
    if incidents:
        for inc in incidents[:10]:
            lines.append(f"- **{inc.get('title', '')}** — {inc.get('detail', '')}")
    else:
        lines.append("- 无明显异常事件")

    if mem_top:
        lines += ["", "### 内存增长 Top-5 页面 / 动作归因"]
        for m in mem_top[:5]:
            ctx = f"#{m['step']} {m['act']} {m['text']} @ {m['activity']}" if m.get("step") else "无对齐截图"
            lines.append(f"- **+{m['delta_mb']:.1f} MiB** (`{m['before_mb']:.1f} → {m['after_mb']:.1f} MiB`, t={m['t']}s) · {ctx}")

    if mem_leaks:
        lines += ["", "### 疑似内存泄漏页面（回访持续不回落）"]
        for lk in mem_leaks[:5]:
            lines.append(f"- **`{lk['activity']}`**: **+{lk['net_growth_mb']:.1f} MiB**（回访 {lk['visits']} 次，`{lk['first_mb']:.1f} → {lk['last_mb']:.1f} MiB`）")

    if isinstance(mem_diag, dict) and mem_diag.get("segments"):
        lines += ["", "### 内存曲线诊断（被测应用自身 physFootprint）"]
        for seg in (mem_diag.get("segments") or [])[:5]:
            lines.append(
                f"- **PID {seg.get('pid', 0)}**: `{seg.get('kind', 'unknown')}` · 峰值 `{seg.get('peak_mb', 0):.1f} MiB` · "
                f"斜率 `{seg.get('slope_mb_per_min', 0):+.2f} MiB/min` · 底线变化 `{seg.get('floor_rise_mb', 0):+.1f} MiB`（时长 {seg.get('span_s', 0)}s）"
            )

    if sustained_hitches:
        lines += ["", f"### 严重持续掉帧 (< 15 fps, ≥ 3s) Top-{min(5, len(sustained_hitches))}"]
        for h in sustained_hitches[:5]:
            lines.append(f"- **{h.get('title', '')}** · {h.get('detail', '')}")

    if fps_top:
        lines += ["", "### 活跃掉帧 (< 40 fps) Top-3"]
        for f in fps_top[:3]:
            ctx = f"#{f['step']} {f['act']} {f['text']} @ {f['activity']}" if f.get("step") else "无对齐截图"
            lines.append(f"- **{f['fps']:.1f} fps** (t={f['t']}s) · {ctx}")

    if isinstance(net_summary, dict) and net_summary.get("total", 0) > 0:
        lines += [
            "",
            f"### Stub 脱敏网络异常 (总 {net_summary['total']} · 5xx={net_summary.get('http_5xx', 0)} · 4xx={net_summary.get('http_4xx', 0)})",
        ]
        for n in (net_summary.get("top") or [])[:5]:
            tag = f"HTTP {n['status']}" if n.get("status") else f"ERR {n.get('error_code')}"
            lines.append(f"- **{tag}** `{n.get('url_path', '')}` ({n.get('duration_ms', 0):.0f} ms)")

    if steps:
        lines += ["", f"### 复现操作路径（前 {len(steps)} 步）"]
        for s in steps:
            coord = f" ({s['x']}, {s['y']})" if "x" in s and "y" in s else ""
            lines.append(f"{s.get('step', '-')}. `{s.get('act', 'CLICK')}` {s.get('text') or ''}{coord} · `{s.get('activity') or ''}`")

    cases_rel = round_dir / "repro-cases.json"
    lines += [
        "",
        "### 一键真机回放命令",
        "```bash",
        f"python3 tools/launch/cli.py replay {cases_rel} --bundle-id {bid}",
        "```",
    ]

    crash_md = round_dir / "crash" / "crash-report.md"
    if crash_md.is_file():
        excerpt = crash_md.read_text(encoding="utf-8", errors="ignore").strip()[:3000]
        if excerpt:
            lines += ["", "### 崩溃报告摘录", "````text", excerpt, "````"]

    body = "\n".join(lines) + "\n"
    return {"title": title, "body": body}


def _gitlab_api_post(
    api_url: str,
    token: str,
    payload: dict[str, Any],
    timeout: float = 15.0,
) -> tuple[bool, dict[str, Any] | str]:
    """POST JSON to GitLab REST API v4 with macOS Keychain curl fallback on SSL cert errors."""
    data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    headers = {
        "Content-Type": "application/json; charset=utf-8",
        "PRIVATE-TOKEN": token,
    }
    try:
        status, raw, _ = http_util.post_raw(api_url, data, headers, timeout=timeout)
        return 200 <= status < 300, (json.loads(raw) if raw.strip() else {})
    except (urllib.error.URLError, OSError, RuntimeError, ValueError) as exc:
        return False, str(exc)


def sync_defect_to_gitlab(
    round_dir: Path,
    defect: dict[str, Any],
    ledger_path: Path,
    *,
    gitlab_url: str = "",
    project_id: str = "",
    token: str = "",
    labels: str = "peregrine,auto-qa",
    repro_data: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Create a GitLab issue for a new defect fingerprint, or append a recurrence note if already filed."""
    base = (gitlab_url or os.environ.get("GITLAB_URL") or "https://gitlab.example.com").rstrip("/")
    pid = str(project_id or os.environ.get("GITLAB_PROJECT_ID") or "").strip()
    tok = str(token or os.environ.get("GITLAB_TOKEN") or "").strip()
    if not pid or not tok:
        return {"ok": False, "action": "skipped", "error": "missing GITLAB_PROJECT_ID or GITLAB_TOKEN"}

    sig = str(defect.get("signature") or "").strip()
    ledger_path = Path(ledger_path)
    state: dict[str, Any] = {}
    if ledger_path.is_file():
        try:
            loaded = json.loads(ledger_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                state = loaded
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError):
            state = {}

    existing = state.get(sig) if sig else None
    existing_iid = existing.get("gitlab_issue_iid") if isinstance(existing, dict) else None
    existing_url = existing.get("gitlab_issue_url") if isinstance(existing, dict) else ""
    encoded_pid = urllib.parse.quote(pid, safe="")

    app_label = format_app_label(defect.get("bundle_id", ""), defect.get("app_name", ""))
    if existing_iid:
        note_body = (
            f"🔁 **Peregrine 夜间回归复发** (`{round_dir.name}`)\n"
            f"- 缺陷指纹: `{sig}` · 累计出现: `{defect.get('seen_count', '?')}` 次\n"
            f"- 应用: {app_label} · 标题: {defect.get('title', '')}\n"
        )
        ok, resp = _gitlab_api_post(
            f"{base}/api/v4/projects/{encoded_pid}/issues/{existing_iid}/notes",
            tok,
            {"body": note_body},
        )
        return {
            "ok": ok,
            "action": "commented" if ok else "failed",
            "iid": existing_iid,
            "url": existing_url,
            "error": "" if ok else str(resp),
        }

    draft = build_issue_draft(round_dir, repro_data=repro_data)
    issue_title = f"[Peregrine] {app_label}: {defect.get('title', draft['title'])}"[:240]
    ok, resp = _gitlab_api_post(
        f"{base}/api/v4/projects/{encoded_pid}/issues",
        tok,
        {"title": issue_title, "description": draft["body"], "labels": labels},
    )
    if not ok or not isinstance(resp, dict):
        return {"ok": False, "action": "failed", "iid": None, "url": "", "error": str(resp)}

    iid = resp.get("iid")
    web_url = str(resp.get("web_url") or "")
    if sig:
        from fsutil import atomic_write_text, file_lock

        with file_lock(ledger_path):
            fresh: dict[str, Any] = {}
            if ledger_path.is_file():
                try:
                    loaded = json.loads(ledger_path.read_text(encoding="utf-8"))
                    if isinstance(loaded, dict):
                        fresh = loaded
                except (OSError, ValueError):
                    fresh = {}
            if isinstance(fresh.get(sig), dict):
                fresh[sig]["gitlab_issue_iid"] = iid
                fresh[sig]["gitlab_issue_url"] = web_url
                atomic_write_text(ledger_path, json.dumps(fresh, ensure_ascii=False, indent=2) + "\n")
    return {"ok": True, "action": "created", "iid": iid, "url": web_url, "error": ""}


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("round_dir", type=Path, help="Path to a run-* directory")
    ap.add_argument("--out", type=Path, default=None, help="Output Markdown path (default <round_dir>/issue-draft.md)")
    ap.add_argument("--stdout", action="store_true", help="Print draft to stdout")
    args = ap.parse_args(argv)

    draft = build_issue_draft(args.round_dir)
    out_path = args.out or (args.round_dir / "issue-draft.md")
    if not args.stdout:
        out_path.write_text(draft["body"], encoding="utf-8")
        print(f"Issue draft written to {out_path}")
    else:
        print(draft["body"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
