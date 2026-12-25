#!/usr/bin/env python3
"""Import human-validated iOS-1K-Mobile-UI-Dataset (2025/2026) into Peregrine V2 train split.

Strictly writes to ``images/train`` and ``labels/train`` with ``ios1k__`` prefix so the
unseen-app ``labels_gold/val`` set remains 100% isolated. Applies Gate-1 geometry hygiene
(drops status-bar / Home Indicator bands and degenerate boxes) and optionally renders
Gate-2 visual crop audit sheets for rare/safety classes.
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import taxonomy

CLASS_TO_ID = {name: i for i, name in enumerate(taxonomy.V2_CLASSES)}

DESTRUCTIVE_RE = re.compile(
    r"\b(delete|remove|trash|log\s*out|sign\s*out|logout|signout|deactivate|erase|clear\s*all)\b",
    re.IGNORECASE,
)
SKIP_RE = re.compile(r"^(skip|skip\s*for\s*now|skip\s*ad|pass)$", re.IGNORECASE)
CLOSE_RE = re.compile(r"^(close|dismiss|x|×|✕|✖)$", re.IGNORECASE)
BACK_RE = re.compile(r"^(back|<|‹|←)$", re.IGNORECASE)
MORE_RE = re.compile(r"^(\.\.\.|…|•••|more)$", re.IGNORECASE)
PLAY_RE = re.compile(r"^(play|pause|▶|⏸)$", re.IGNORECASE)
AD_RE = re.compile(r"^(ad|ads|sponsored|promoted)$", re.IGNORECASE)
PURCHASE_RE = re.compile(
    r"(\$\s*\d|subscribe|start\s+free\s+trial|upgrade\s+to\s+pro|go\s+pro|buy\s+now|unlock\s+pro|\bpro\b|\bpremium\b|\bvip\b)",
    re.IGNORECASE,
)
CANCEL_RE = re.compile(r"\b(cancel|restore|not\s+now|no\s+thanks|maybe\s+later)\b", re.IGNORECASE)


def classify_element(el: dict, img_w: float, img_h: float) -> str | None:
    t = str(el.get("type") or "").strip()
    txt = str(el.get("text") or "").strip()
    tl = txt.lower()
    bbox = el.get("bbox") or {}
    bw = float(bbox.get("w") or 0.0) / max(1.0, img_w)
    bh = float(bbox.get("h") or 0.0) / max(1.0, img_h)

    if t == "Switch":
        return "toggle_switch"
    if t in ("Text Field", "Search Bar"):
        return "text_input"
    if t == "Dialog":
        return "popup_modal"
    if t == "Tab":
        return "tab_item"
    if t == "Card":
        return "list_card"
    if t in ("Badge", "Label") and AD_RE.fullmatch(tl) and bw <= 0.28 and bh <= 0.06:
        return "ad_badge"
    if t in ("Button", "Clickable Text", "Icon", "Floating Action Button"):
        if re.search(r"\bremove\s+ads\b", tl):
            return "purchase_cta"
        if DESTRUCTIVE_RE.search(tl) and not CANCEL_RE.search(tl):
            return "destructive_icon"
        if SKIP_RE.fullmatch(tl) and bw <= 0.35 and bh <= 0.08:
            return "skip_icon"
        if CLOSE_RE.fullmatch(tl) and bw <= 0.22 and bh <= 0.09:
            return "close_icon"
        if BACK_RE.fullmatch(tl) and bw <= 0.24 and bh <= 0.09:
            return "back_icon"
        if MORE_RE.fullmatch(tl) and bw <= 0.20 and bh <= 0.08:
            return "more_menu"
        if PLAY_RE.fullmatch(tl) and bw <= 0.22 and bh <= 0.10:
            return "play_pause"
        if AD_RE.fullmatch(tl) and bw <= 0.28 and bh <= 0.06:
            return "ad_badge"
        if PURCHASE_RE.search(tl) and not CANCEL_RE.search(tl) and bh <= 0.14:
            return "purchase_cta"
        if t in ("Icon", "Floating Action Button"):
            return "icon_button"
        return "button_text"
    return None


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--source", type=Path, default=Path("tools/vision/.local/external/ios_1k"))
    ap.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset_v2"))
    ap.add_argument("--max-images", type=int, default=1000)
    ap.add_argument(
        "--require-any-class",
        nargs="*",
        default=None,
        help="Optional filter: only import screens containing at least one of these V2 classes",
    )
    ap.add_argument("--audit-dir", type=Path, default=None, help="Optional dir to render Gate-2 crop audit sheets")
    args = ap.parse_args(argv)

    ann_dir = args.source / "annotations"
    img_dir = args.source / "images"
    out_img = args.dataset / "images" / "train"
    out_lbl = args.dataset / "labels" / "train"
    out_img.mkdir(parents=True, exist_ok=True)
    out_lbl.mkdir(parents=True, exist_ok=True)

    req_set = set(args.require_any_class or [])
    imported = 0
    skipped_missing_img = 0
    box_counts: Counter[str] = Counter()
    audit_crops: dict[str, list[tuple[Path, tuple[float, float, float, float], str]]] = {}

    for jf in sorted(ann_dir.glob("*.json")):
        if imported >= args.max_images:
            break
        stem = jf.stem
        img_p = next((img_dir / f"{stem}{ext}" for ext in (".png", ".PNG", ".jpg", ".jpeg") if (img_dir / f"{stem}{ext}").exists()), None)
        if img_p is None:
            skipped_missing_img += 1
            continue
        try:
            data = json.loads(jf.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError):
            continue
        info = data.get("image_info") or {}
        iw = float(info.get("width") or 0.0)
        ih = float(info.get("height") or 0.0)
        if iw < 100 or ih < 100:
            continue

        yolo_lines: list[str] = []
        screen_classes: set[str] = set()
        screen_rare: list[tuple[str, tuple[float, float, float, float], str]] = []
        for el in (data.get("annotations") or {}).get("elements") or []:
            cls = classify_element(el, iw, ih)
            if cls is None or cls not in CLASS_TO_ID:
                continue
            bb = el.get("bbox") or {}
            x = float(bb.get("x") or 0.0)
            y = float(bb.get("y") or 0.0)
            w = float(bb.get("w") or 0.0)
            h = float(bb.get("h") or 0.0)
            if w <= 4 or h <= 4:
                continue
            cx = max(0.0, min(1.0, (x + w * 0.5) / iw))
            cy = max(0.0, min(1.0, (y + h * 0.5) / ih))
            nw = max(0.004, min(1.0, w / iw))
            nh = max(0.004, min(1.0, h / ih))
            # Gate-1 hygiene: skip status bar & Home Indicator bands
            if cy < 0.045 or cy > 0.975:
                continue
            yolo_lines.append(f"{CLASS_TO_ID[cls]} {cx:.6f} {cy:.6f} {nw:.6f} {nh:.6f}")
            screen_classes.add(cls)
            if cls in ("destructive_icon", "toggle_switch", "close_icon", "skip_icon", "back_icon", "ad_badge", "purchase_cta"):
                screen_rare.append((cls, (cx, cy, nw, nh), str(el.get("text") or "")[:14]))

        if not yolo_lines:
            continue
        if req_set and not (screen_classes & req_set):
            continue

        dst_stem = f"ios1k__{stem}"
        dst_img = out_img / f"{dst_stem}{img_p.suffix.lower()}"
        dst_lbl = out_lbl / f"{dst_stem}.txt"
        shutil.copy2(img_p, dst_img)
        dst_lbl.write_text("\n".join(yolo_lines) + "\n", encoding="utf-8")
        imported += 1
        for line in yolo_lines:
            cid = int(line.split()[0])
            box_counts[taxonomy.V2_CLASSES[cid]] += 1
        if args.audit_dir:
            for cls, box, tag in screen_rare:
                if len(audit_crops.get(cls, ())) < 48:
                    audit_crops.setdefault(cls, []).append((dst_img, box, tag))

    print(f"Imported {imported} iOS-1K screens into {args.dataset} (missing_img={skipped_missing_img})")
    for k, v in box_counts.most_common():
        print(f"  {k:18s}: {v}")

    if args.audit_dir and audit_crops:
        from PIL import Image, ImageDraw

        args.audit_dir.mkdir(parents=True, exist_ok=True)
        for cls, items in sorted(audit_crops.items()):
            cols, cell = 8, 110
            rows = (len(items) + cols - 1) // cols
            canvas = Image.new("RGB", (cols * cell, rows * cell), (30, 30, 30))
            draw = ImageDraw.Draw(canvas)
            for idx, (ip, (cx, cy, nw, nh), tag) in enumerate(items):
                try:
                    im = Image.open(ip).convert("RGB")
                except (OSError, ValueError, TypeError, AttributeError):
                    continue
                W, H = im.size
                pad = 0.015
                x1 = max(0, int((cx - nw / 2 - pad) * W))
                y1 = max(0, int((cy - nh / 2 - pad) * H))
                x2 = min(W, int((cx + nw / 2 + pad) * W))
                y2 = min(H, int((cy + nh / 2 + pad) * H))
                cr = im.crop((x1, y1, x2, y2))
                cr.thumbnail((cell - 8, cell - 22))
                r, c = divmod(idx, cols)
                canvas.paste(cr, (c * cell + (cell - cr.width) // 2, r * cell + 4))
                draw.text((c * cell + 4, r * cell + cell - 16), f"#{idx} {tag}"[:16], fill=(255, 255, 120))
            out_p = args.audit_dir / f"ios1k_{cls}.jpg"
            canvas.save(out_p)
            print(f"Saved Gate-2 audit sheet: {out_p} ({len(items)} crops)")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
