#!/usr/bin/env python3
"""Before/After visual UI regression comparator for two Peregrine rounds.

Pairs screenshots by ``activity`` across ``baseline_round`` and ``current_round``
(preferring clean ``raw/`` images), computes inner-viewport pixel change ratio
excluding status bar and home indicator, and renders a self-contained dark-mode
HTML side-by-side visual diff report sorted by largest visual delta first.
"""
from __future__ import annotations

import argparse
import base64
import html
import io
import json
import sys
import zipfile
from pathlib import Path
from typing import Any

try:
    from PIL import Image, ImageChops  # type: ignore
except ImportError:  # pragma: no cover
    Image = None
    ImageChops = None


def _load_activity_shots(round_dir: Path) -> dict[str, tuple[dict[str, Any], bytes]]:
    zip_path = Path(round_dir) / "device" / "peregrine-shots.zip"
    if not zip_path.is_file():
        return {}
    by_act: dict[str, tuple[dict[str, Any], bytes]] = {}
    try:
        with zipfile.ZipFile(zip_path, "r") as zf:
            idx_name = next((n for n in zf.namelist() if n.endswith("index.jsonl")), None)
            if not idx_name:
                return {}
            for raw in zf.read(idx_name).decode("utf-8", errors="ignore").splitlines():
                if not raw.strip():
                    continue
                try:
                    entry = json.loads(raw)
                except (json.JSONDecodeError, TypeError, ValueError, AttributeError):
                    continue
                act = str(entry.get("activity") or "").strip()
                if not act or act in by_act:
                    continue
                raw_f = str(entry.get("raw_file") or "")
                ann_f = str(entry.get("file") or "")
                img_bytes = b""
                for cand in (
                    f"peregrine-shots/{raw_f}" if raw_f else "",
                    raw_f,
                    f"peregrine-shots/{ann_f}" if ann_f else "",
                    ann_f,
                ):
                    if not cand:
                        continue
                    try:
                        img_bytes = zf.read(cand)
                        break
                    except KeyError:
                        continue
                if img_bytes:
                    by_act[act] = (entry, img_bytes)
    except (OSError, zipfile.BadZipFile, KeyError, TypeError, ValueError, AttributeError, UnicodeError):
        return {}
    return by_act


def compute_visual_delta(before_bytes: bytes, after_bytes: bytes) -> tuple[float, bytes]:
    """Return (changed_pct, red_highlighted_diff_jpeg_bytes) excluding status bar & home bar."""
    if Image is None or ImageChops is None or not before_bytes or not after_bytes:
        return 0.0, b""
    try:
        im_a = Image.open(io.BytesIO(before_bytes)).convert("RGB")
        im_b = Image.open(io.BytesIO(after_bytes)).convert("RGB")
        size = (270, 540)
        im_a = im_a.resize(size)
        im_b = im_b.resize(size)
        w, h = size
        y0, y1 = int(h * 0.06), int(h * 0.95)
        diff = ImageChops.difference(im_a, im_b).convert("L")
        inner = diff.crop((0, y0, w, y1))
        pixels = list(inner.getdata())
        changed = sum(1 for p in pixels if p >= 25)
        pct = round(100.0 * changed / max(1, len(pixels)), 2)

        # Build red-tinted overlay on top of after image
        overlay = im_b.copy()
        ov_px = overlay.load()
        df_px = diff.load()
        for y in range(y0, y1):
            for x in range(w):
                if df_px[x, y] >= 25:
                    r, g, b = ov_px[x, y]
                    ov_px[x, y] = (min(255, int(r * 0.5 + 140)), int(g * 0.4), int(b * 0.4))
        buf = io.BytesIO()
        overlay.save(buf, format="JPEG", quality=82)
        return pct, buf.getvalue()
    except (OSError, ValueError, TypeError, AttributeError):
        return 0.0, b""


def _b64_uri(data: bytes) -> str:
    return ("data:image/jpeg;base64," + base64.b64encode(data).decode("ascii")) if data else ""


def compare_rounds(
    baseline_dir: Path,
    current_dir: Path,
    *,
    out_html: Path | None = None,
    html_out: Path | None = None,
    threshold_pct: float = 2.0,
    max_pages: int = 30,
) -> dict[str, Any]:
    base_dir, cur_dir = Path(baseline_dir), Path(current_dir)
    target_html = Path(out_html or html_out) if (out_html or html_out) else (cur_dir / "visual-diff.html")
    base_map = _load_activity_shots(base_dir)
    cur_map = _load_activity_shots(cur_dir)
    common = sorted(set(base_map.keys()) & set(cur_map.keys()))

    pairs: list[dict[str, Any]] = []
    for act in common:
        _, b_bytes = base_map[act]
        _, c_bytes = cur_map[act]
        pct, diff_bytes = compute_visual_delta(b_bytes, c_bytes)
        pairs.append({
            "activity": act,
            "changed_pct": pct,
            "before_uri": _b64_uri(b_bytes),
            "after_uri": _b64_uri(c_bytes),
            "diff_uri": _b64_uri(diff_bytes),
        })
    pairs.sort(key=lambda x: (-x["changed_pct"], x["activity"]))
    pairs = pairs[:max_pages]

    cards: list[str] = []
    for p in pairs:
        diff_img = f'<figure><img src="{p["diff_uri"]}"><figcaption>Diff 高亮 ({p["changed_pct"]:.1f}%)</figcaption></figure>' if p["diff_uri"] else ""
        cards.append(
            f'<section class="pair">'
            f'<h3>{html.escape(p["activity"])} <span class="pct">变化 {p["changed_pct"]:.1f}%</span></h3>'
            f'<div class="grid">'
            f'<figure><img src="{p["before_uri"]}"><figcaption>Baseline ({html.escape(base_dir.name)})</figcaption></figure>'
            f'<figure><img src="{p["after_uri"]}"><figcaption>Current ({html.escape(cur_dir.name)})</figcaption></figure>'
            f"{diff_img}</div></section>"
        )

    doc = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>Peregrine UI 视觉回归对照 · {html.escape(base_dir.name)} vs {html.escape(cur_dir.name)}</title>
<style>
  :root {{ color-scheme: dark; --bg: #0b1220; --panel: #121b2d; --line: #23314d; --fg: #e6eefc; --muted: #8fa2c4; }}
  body {{ margin: 0; padding: 20px 24px; background: var(--bg); color: var(--fg); font: 13px/1.5 -apple-system, BlinkMacSystemFont, sans-serif; }}
  h1, h3 {{ margin: 0 0 8px; }}
  .muted {{ color: var(--muted); font-size: 12px; margin-bottom: 16px; }}
  .pair {{ background: var(--panel); border: 1px solid var(--line); border-radius: 6px; padding: 12px; margin-bottom: 14px; }}
  .pct {{ font-size: 12px; color: #fbbf24; margin-left: 8px; }}
  .grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(200px, 260px)); gap: 12px; }}
  figure {{ margin: 0; background: #0d1526; border: 1px solid var(--line); border-radius: 4px; overflow: hidden; }}
  figure img {{ width: 100%; display: block; cursor: zoom-in; }}
  figcaption {{ padding: 6px 8px; font-size: 11px; color: var(--muted); }}
  #diff-lightbox {{ max-width: 92vw; max-height: 92vh; padding: 12px; background: #0d1526; color: var(--fg); border: 1px solid var(--line); border-radius: 8px; }}
  #diff-lightbox::backdrop {{ background: rgba(4, 8, 16, 0.82); }}
  #diff-lightbox img {{ max-width: 86vw; max-height: 78vh; display: block; margin: 0 auto; border-radius: 4px; }}
  #diff-lightbox .lb-head {{ display: flex; justify-content: space-between; align-items: center; gap: 12px; margin-bottom: 8px; font-size: 12px; color: var(--muted); }}
  #diff-lightbox button {{ height: 26px; padding: 0 10px; background: #18253a; color: var(--fg); border: 1px solid var(--line); border-radius: 4px; cursor: pointer; }}
</style>
</head>
<body>
  <h1>UI 视觉回归对照：{html.escape(base_dir.name)} → {html.escape(cur_dir.name)}</h1>
  <div class="muted">共配对 {len(pairs)} 个同页面（基线 {len(base_map)} 页，当前 {len(cur_map)} 页），按差异占比降序排列</div>
  {''.join(cards) or '<p class="muted">两轮之间无共同可配对的页面截图</p>'}
  <dialog id="diff-lightbox">
    <div class="lb-head"><span id="dlb-caption"></span><button type="button" onclick="document.getElementById('diff-lightbox').close()">关闭 (ESC)</button></div>
    <img id="dlb-img" alt="visual diff preview">
  </dialog>
  <script>
  (function(){{
    var dlg=document.getElementById('diff-lightbox');
    var img=document.getElementById('dlb-img');
    var cap=document.getElementById('dlb-caption');
    if(!dlg||!img)return;
    document.querySelectorAll('figure img').forEach(function(el){{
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
    target_html.parent.mkdir(parents=True, exist_ok=True)
    target_html.write_text(doc, encoding="utf-8")

    flagged = sum(1 for p in pairs if p["changed_pct"] >= float(threshold_pct))
    return {
        "baseline": base_dir.name,
        "current": cur_dir.name,
        "matched_pages": len(pairs),
        "flagged_pages": flagged,
        "threshold_pct": float(threshold_pct),
        "html_path": str(target_html),
        "top_changes": [{"activity": p["activity"], "changed_pct": p["changed_pct"]} for p in pairs[:10]],
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("baseline_dir", type=Path)
    ap.add_argument("current_dir", type=Path)
    ap.add_argument("--out", type=Path, default=None, help="Output HTML path (default <current_dir>/visual-diff.html)")
    ap.add_argument("--max-pages", type=int, default=30)
    args = ap.parse_args(argv)
    out = args.out or (args.current_dir / "visual-diff.html")
    res = compare_rounds(args.baseline_dir, args.current_dir, out_html=out, max_pages=max(1, args.max_pages))
    print(json.dumps(res, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
