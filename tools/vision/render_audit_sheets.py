#!/usr/bin/env python3
"""Render per-class 5x5 zoomed contact sheets for local Gemini visual auditing & apply audit verdicts.

Zero API key, zero cloud upload: renders crisp 180x180 context-padded crops (red target outline +
bold [0]..[24] header) for every rare/safety box in a YOLO label folder so multimodal agents
(`read_file`) can visually verify every box and prune false positives before training.
"""
from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
from typing import Any

V2_CLASSES: tuple[str, ...] = (
    "button_text",
    "icon_button",
    "tab_item",
    "list_card",
    "text_input",
    "toggle_switch",
    "close_icon",
    "skip_icon",
    "back_icon",
    "more_menu",
    "play_pause",
    "popup_modal",
    "ad_badge",
    "purchase_cta",
    "destructive_icon",
)
AUDIT_CLASS_IDS: tuple[int, ...] = (6, 7, 8, 9, 10, 12, 13, 14)
FALLBACK_CID: dict[int, int] = {
    6: 1,   # close_icon -> icon_button
    7: 0,   # skip_icon -> button_text
    8: 1,   # back_icon -> icon_button
    9: 1,   # more_menu -> icon_button
    10: 1,  # play_pause -> icon_button
    12: 0,  # ad_badge -> button_text
    13: 0,  # purchase_cta -> button_text
    14: 1,  # destructive_icon -> icon_button
}


def _yolo_to_xyxy(cx: float, cy: float, w: float, h: float) -> tuple[float, float, float, float]:
    return (max(0.0, cx - w * 0.5), max(0.0, cy - h * 0.5), min(1.0, cx + w * 0.5), min(1.0, cy + h * 0.5))


def render_sheets(
    images_dir: Path,
    labels_dir: Path,
    out_dir: Path,
    *,
    tile_size: int = 180,
    cols: int = 5,
    rows_per_sheet: int = 5,
    context_scale: float = 2.0,
) -> dict[str, Any]:
    from PIL import Image, ImageDraw  # type: ignore

    out_dir.mkdir(parents=True, exist_ok=True)
    img_by_stem = {
        p.stem: p for p in images_dir.iterdir()
        if p.suffix.lower() in (".jpg", ".jpeg", ".png")
    }

    by_class: dict[int, list[dict[str, Any]]] = {cid: [] for cid in AUDIT_CLASS_IDS}
    for lf in sorted(labels_dir.glob("*.txt")):
        if lf.stem not in img_by_stem:
            continue
        lines = lf.read_text(encoding="utf-8", errors="ignore").splitlines()
        for line_idx, raw in enumerate(lines):
            parts = raw.strip().split()
            if len(parts) < 5:
                continue
            cid = int(parts[0])
            if cid not in by_class:
                continue
            cx, cy, bw, bh = [float(x) for x in parts[1:5]]
            by_class[cid].append({
                "stem": lf.stem,
                "line_idx": line_idx,
                "cid": cid,
                "box": [cx, cy, bw, bh],
            })

    per_sheet = cols * rows_per_sheet
    header_h = 20
    cell_h = tile_size + header_h
    manifest: dict[str, Any] = {"classes": {}, "total_boxes": 0, "total_sheets": 0}
    img_cache: dict[str, Any] = {}

    def _get_img(stem: str):
        if stem not in img_cache:
            if len(img_cache) > 64:
                img_cache.clear()
            with Image.open(img_by_stem[stem]) as im:
                img_cache[stem] = im.convert("RGB")
        return img_cache[stem]

    for cid in AUDIT_CLASS_IDS:
        cname = V2_CLASSES[cid]
        items = by_class[cid]
        cls_dir = out_dir / cname
        cls_dir.mkdir(parents=True, exist_ok=True)
        sheets_info = []
        n_sheets = math.ceil(len(items) / per_sheet) if items else 0
        for s_idx in range(n_sheets):
            chunk = items[s_idx * per_sheet : (s_idx + 1) * per_sheet]
            n_rows = max(1, math.ceil(len(chunk) / cols))
            sheet = Image.new("RGB", (cols * tile_size, n_rows * cell_h), (24, 24, 28))
            draw = ImageDraw.Draw(sheet)
            tile_records = []
            for t_idx, it in enumerate(chunk):
                im = _get_img(it["stem"])
                iw, ih = im.size
                x1, y1, x2, y2 = _yolo_to_xyxy(*it["box"])
                px1, py1, px2, py2 = x1 * iw, y1 * ih, x2 * iw, y2 * ih
                bw, bh = max(8.0, px2 - px1), max(8.0, py2 - py1)
                cx, cy = (px1 + px2) * 0.5, (py1 + py2) * 0.5
                side = max(bw, bh) * context_scale
                half_w = max(bw * 0.70, side * 0.5)
                half_h = max(bh * 0.70, side * 0.5)
                if half_w > half_h * 2.2:
                    half_h = half_w / 2.2
                elif half_h > half_w * 2.2:
                    half_w = half_h / 2.2
                cx1, cy1 = max(0, int(round(cx - half_w))), max(0, int(round(cy - half_h)))
                cx2, cy2 = min(iw, int(round(cx + half_w))), min(ih, int(round(cy + half_h)))
                crop = im.crop((cx1, cy1, max(cx1 + 2, cx2), max(cy1 + 2, cy2)))
                cw, ch = crop.size
                scale = min((tile_size - 6) / max(1, cw), (tile_size - 6) / max(1, ch))
                nw, nh = max(1, int(round(cw * scale))), max(1, int(round(ch * scale)))
                resized = crop.resize((nw, nh), Image.Resampling.BICUBIC)

                r, c = divmod(t_idx, cols)
                ox, oy = c * tile_size, r * cell_h
                draw.rectangle([ox, oy, ox + tile_size - 1, oy + header_h - 1], fill=(42, 46, 56))
                draw.text((ox + 6, oy + 4), f"[{t_idx}] {cname}", fill=(255, 255, 255))
                px = ox + (tile_size - nw) // 2
                py = oy + header_h + (tile_size - nh) // 2
                sheet.paste(resized, (px, py))

                tx1 = px + int(round((px1 - cx1) * scale))
                ty1 = py + int(round((py1 - cy1) * scale))
                tx2 = px + int(round((px2 - cx1) * scale))
                ty2 = py + int(round((py2 - cy1) * scale))
                draw.rectangle([tx1, ty1, tx2, ty2], outline=(255, 59, 48), width=2)
                draw.rectangle([ox, oy, ox + tile_size - 1, oy + cell_h - 1], outline=(75, 80, 90), width=1)
                tile_records.append({
                    "tile": t_idx,
                    "stem": it["stem"],
                    "line_idx": it["line_idx"],
                    "cid": cid,
                })
            sheet_path = cls_dir / f"sheet_{s_idx:03d}.jpg"
            sheet.save(sheet_path, format="JPEG", quality=92)
            sheets_info.append({
                "sheet": str(sheet_path),
                "sheet_idx": s_idx,
                "tiles": tile_records,
            })
        manifest["classes"][cname] = {
            "cid": cid,
            "boxes": len(items),
            "sheets": len(sheets_info),
            "items": sheets_info,
        }
        manifest["total_boxes"] += len(items)
        manifest["total_sheets"] += len(sheets_info)

    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return {
        "total_boxes": manifest["total_boxes"],
        "total_sheets": manifest["total_sheets"],
        "per_class": {k: {"boxes": v["boxes"], "sheets": v["sheets"]} for k, v in manifest["classes"].items()},
    }


def apply_decisions(
    manifest_path: Path,
    decisions_dir: Path,
    in_labels_dir: Path,
    out_labels_dir: Path,
) -> dict[str, Any]:
    """Apply per-class JSON verdict files ``{sheet_idx: [keep_tile_indices]}`` -> purified YOLO labels."""
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    # Map (stem, line_idx) -> fallback_cid for every rejected tile
    reverts: dict[tuple[str, int], int] = {}
    kept_counts: dict[str, int] = {}
    rejected_counts: dict[str, int] = {}

    for cname, cinfo in manifest["classes"].items():
        cid = int(cinfo["cid"])
        dec_file = decisions_dir / f"{cname}.json"
        if not dec_file.is_file():
            continue
        verdicts = json.loads(dec_file.read_text(encoding="utf-8"))
        kept = 0
        rej = 0
        for s_info in cinfo["items"]:
            s_key = str(s_info["sheet_idx"])
            keep_set = {int(x) for x in verdicts.get(s_key, [])}
            for tr in s_info["tiles"]:
                if int(tr["tile"]) in keep_set:
                    kept += 1
                else:
                    rej += 1
                    reverts[(tr["stem"], int(tr["line_idx"]))] = FALLBACK_CID[cid]
        kept_counts[cname] = kept
        rejected_counts[cname] = rej

    out_labels_dir.mkdir(parents=True, exist_ok=True)
    files_written = 0
    for lf in sorted(in_labels_dir.glob("*.txt")):
        out_lines = []
        for line_idx, raw in enumerate(lf.read_text(encoding="utf-8", errors="ignore").splitlines()):
            parts = raw.strip().split()
            if len(parts) < 5:
                continue
            key = (lf.stem, line_idx)
            if key in reverts:
                parts[0] = str(reverts[key])
            out_lines.append(" ".join(parts[:5]))
        (out_labels_dir / lf.name).write_text("\n".join(out_lines) + ("\n" if out_lines else ""), encoding="utf-8")
        files_written += 1

    return {
        "files_written": files_written,
        "total_reverted": len(reverts),
        "kept_per_class": kept_counts,
        "rejected_per_class": rejected_counts,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_ren = sub.add_parser("render")
    p_ren.add_argument("--images-dir", type=Path, required=True)
    p_ren.add_argument("--labels-dir", type=Path, required=True)
    p_ren.add_argument("--out-dir", type=Path, required=True)

    p_app = sub.add_parser("apply")
    p_app.add_argument("--manifest", type=Path, required=True)
    p_app.add_argument("--decisions-dir", type=Path, required=True)
    p_app.add_argument("--in-labels-dir", type=Path, required=True)
    p_app.add_argument("--out-labels-dir", type=Path, required=True)

    args = ap.parse_args()
    if args.cmd == "render":
        res = render_sheets(args.images_dir, args.labels_dir, args.out_dir)
        print(json.dumps(res, indent=2))
    else:
        res = apply_decisions(args.manifest, args.decisions_dir, args.in_labels_dir, args.out_labels_dir)
        print(json.dumps(res, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
