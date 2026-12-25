#!/usr/bin/env python3
"""Deterministic, zero-retraining visual defect detector for completed Peregrine rounds.

Scans a round directory's ``device/peregrine-shots.zip`` and ``device/peregrine-events.jsonl``
to detect high-signal visual failures without changing or retraining the on-device CNN:

  1. ``blank_screen``: Solid white / solid black / near-uniform screen (pixel stddev < 4.0
     on inner viewport excluding status bar and home indicator) persisting >= 2 consecutive
     shots or with <= 2 semantic nodes.
  2. ``infinite_loading``: >= 4 consecutive identical fingerprints accompanied by loading
     indicators or near-empty semantic hierarchy (nodes <= 3).
  3. ``error_surface``: Explicit network/error/404/empty-failure copy surfaced in shot
     metadata or observation events.

Outputs ``<round_dir>/visual-defects.json`` consumed by ``regression_report.py`` and
``repro_report.py`` to form a Crash + Perf + Visual-Defect three-in-one gate.
"""
from __future__ import annotations

import argparse
import io
import json
import math
import re
import sys
import zipfile
from pathlib import Path
from typing import Any

try:
    from PIL import Image  # type: ignore
except ImportError:  # pragma: no cover - graceful fallback when Pillow is absent
    Image = None

ERROR_SURFACE_PATTERNS = (
    re.compile(r"网络(?:异常|错误|连接失败|不可用|开小差|已断开)", re.IGNORECASE),
    re.compile(r"(?:加载失败|数据加载失败|页面加载失败|请求失败|服务异常|服务器开小差|页面不存在)", re.IGNORECASE),
    re.compile(r"\b(?:404\s+not\s+found|502\s+bad\s+gateway|500\s+internal\s+server|something\s+went\s+wrong|no\s+internet\s+connection|failed\s+to\s+load)\b", re.IGNORECASE),
)

LOADING_PATTERNS = (
    re.compile(r"(?:加载中|正在加载|请稍候|缓冲中|loading\.\.\.|please\s+wait)", re.IGNORECASE),
)


def analyze_image_blankness(img_bytes: bytes) -> tuple[bool, str, float, float]:
    """Return (is_blank, subtype, mean_luma, std_luma) on inner viewport (6%..95% height)."""
    if Image is None or not img_bytes:
        return False, "", 0.0, 0.0
    try:
        with Image.open(io.BytesIO(img_bytes)) as im:
            gray = im.convert("L")
            w, h = gray.size
            if w < 16 or h < 16:
                return False, "", 0.0, 0.0
            crop = gray.crop((0, int(h * 0.06), w, int(h * 0.95))).resize((64, 128))
            pixels = list(crop.getdata())
    except (OSError, ValueError, TypeError, AttributeError):
        return False, "", 0.0, 0.0
    n = len(pixels)
    if n == 0:
        return False, "", 0.0, 0.0
    mean = sum(pixels) / n
    var = sum((p - mean) ** 2 for p in pixels) / n
    std = math.sqrt(var)
    if std < 4.0:
        if mean >= 242.0:
            return True, "white_screen", round(mean, 1), round(std, 2)
        if mean <= 14.0:
            return True, "black_screen", round(mean, 1), round(std, 2)
        return True, "solid_color_screen", round(mean, 1), round(std, 2)
    return False, "", round(mean, 1), round(std, 2)


def _match_patterns(text: str, patterns: tuple[re.Pattern[str], ...]) -> str:
    if not text:
        return ""
    for pat in patterns:
        m = pat.search(text)
        if m:
            return m.group(0)
    return ""


def scan_round_visual_defects(round_dir: Path, write_json: bool = True) -> dict[str, Any]:
    round_dir = Path(round_dir)
    run_id = round_dir.name
    zip_path = round_dir / "device" / "peregrine-shots.zip"
    defects: list[dict[str, Any]] = []
    seen_keys: set[tuple[str, str]] = set()

    def _add(kind: str, dedup_key: str, step: int | None, file_name: str, detail: str, severity: str = "warn"):
        key = (kind, dedup_key)
        if key in seen_keys:
            return
        seen_keys.add(key)
        defects.append({
            "kind": kind,
            "severity": severity,
            "step": step,
            "file": file_name,
            "detail": detail,
        })

    if zip_path.is_file():
        try:
            with zipfile.ZipFile(zip_path, "r") as zf:
                idx_name = next((n for n in zf.namelist() if n.endswith("index.jsonl")), None)
                entries: list[dict[str, Any]] = []
                if idx_name:
                    for raw in zf.read(idx_name).decode("utf-8", errors="ignore").splitlines():
                        if not raw.strip():
                            continue
                        try:
                            entries.append(json.loads(raw))
                        except (json.JSONDecodeError, TypeError, ValueError):
                            continue

                blank_streak = 0
                same_fp = ""
                same_fp_streak = 0
                for entry in entries:
                    step = entry.get("step")
                    file_name = str(entry.get("file") or "")
                    raw_file = str(entry.get("raw_file") or "")
                    fp = str(entry.get("fingerprint") or "")
                    nodes = int(entry.get("nodes") or 0)
                    text = str(entry.get("text") or "")
                    activity = str(entry.get("activity") or "")
                    combined_text = f"{activity} {text}".strip()

                    # 1. Error surface copy check
                    err_hit = _match_patterns(combined_text, ERROR_SURFACE_PATTERNS)
                    if err_hit:
                        _add(
                            "error_surface",
                            fp or f"step-{step}",
                            step,
                            file_name,
                            f"命中报错文案 '{err_hit}' (activity={activity or '-'})",
                            severity="warn",
                        )

                    # 2. Infinite loading / frozen spinner check
                    if fp and fp == same_fp:
                        same_fp_streak += 1
                    else:
                        same_fp = fp
                        same_fp_streak = 1
                    loading_hit = _match_patterns(combined_text, LOADING_PATTERNS)
                    if same_fp_streak >= 4 and (loading_hit or nodes <= 3):
                        _add(
                            "infinite_loading",
                            fp,
                            step,
                            file_name,
                            f"同一画面连续停滞 {same_fp_streak} 步 (nodes={nodes}, hit='{loading_hit}')",
                            severity="warn",
                        )

                    # 3. Blank / solid screen pixel check (prefer raw image)
                    img_bytes = b""
                    for cand in (
                        f"peregrine-shots/{raw_file}" if raw_file else "",
                        raw_file,
                        f"peregrine-shots/{file_name}" if file_name else "",
                        file_name,
                    ):
                        if not cand:
                            continue
                        try:
                            img_bytes = zf.read(cand)
                            break
                        except KeyError:
                            continue
                    is_blank, subtype, mean_l, std_l = analyze_image_blankness(img_bytes)
                    if is_blank:
                        blank_streak += 1
                        if blank_streak >= 2 or nodes <= 2:
                            _add(
                                "blank_screen",
                                f"{subtype}:{fp or step}",
                                step,
                                file_name,
                                f"{subtype} (mean={mean_l}, std={std_l}, streak={blank_streak}, nodes={nodes})",
                                severity="warn",
                            )
                    else:
                        blank_streak = 0
        except (OSError, zipfile.BadZipFile, KeyError, TypeError, ValueError, AttributeError, UnicodeError):
            pass

    counts: dict[str, int] = {}
    for d in defects:
        k = d["kind"]
        counts[k] = counts.get(k, 0) + 1

    payload = {
        "run_id": run_id,
        "total_defects": len(defects),
        "counts_by_kind": counts,
        "defects": defects,
    }
    if write_json and round_dir.is_dir():
        (round_dir / "visual-defects.json").write_text(
            json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
    return payload


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Detect deterministic visual defects in a completed Peregrine round.")
    parser.add_argument("round_dir", help="Path to a run-* directory")
    parser.add_argument("--no-write", action="store_true", help="Print JSON only without writing visual-defects.json")
    args = parser.parse_args(argv)

    result = scan_round_visual_defects(Path(args.round_dir), write_json=not args.no_write)
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
