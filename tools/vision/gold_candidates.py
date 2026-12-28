#!/usr/bin/env python3
"""Pick the most valuable frames to hand-verify as gold labels, and promote reviewed ones.

  # 1) rank candidates + render review sheets (boxes drawn on thumbnails)
  python tools/vision/gold_candidates.py --dataset tools/vision/.local/dataset --top 48

  # 2) after eyeballing the sheets, promote the frames whose auto labels are correct
  python tools/vision/gold_candidates.py --dataset tools/vision/.local/dataset --promote <stem> <stem> ...

Ranking favours the classes the model is weakest at and that matter for safety: skip_icon, ad_badge,
play_pause, more_menu, then close_icon, plus frames whose label came from a text rule. Promotion only
copies `labels/<split>/<stem>.txt` to `labels_gold/<split>/` (it never edits the box contents), so fix any
wrong boxes by editing the txt first.
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path

_SCRIPT_DIR = Path(__file__).resolve().parent
if str(_SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPT_DIR))

from taxonomy import get_classes  # noqa: E402

CLASSES = get_classes("v1")
RARE_WEIGHT = {
    "skip_icon": 6.0, "ad_badge": 6.0, "purchase_cta": 8.0, "destructive_icon": 8.0,
    "play_pause": 5.0, "more_menu": 4.0, "toggle_switch": 4.0, "text_input": 3.5,
    "popup_modal": 3.0, "close_icon": 2.0, "back_icon": 0.8,
    "tab_item": 0.2, "button_text": 0.1, "list_card": 0.05, "icon_button": 0.05,
}
COLORS = {
    "close_icon": (255, 60, 60), "skip_icon": (255, 160, 0), "back_icon": (60, 160, 255),
    "icon_button": (60, 220, 90), "play_pause": (200, 80, 255), "more_menu": (0, 220, 220),
    "ad_badge": (255, 0, 160), "purchase_cta": (255, 215, 0), "destructive_icon": (220, 20, 60),
    "button_text": (120, 200, 255), "tab_item": (80, 240, 180), "list_card": (140, 140, 140),
    "text_input": (255, 120, 220), "toggle_switch": (180, 255, 80), "popup_modal": (255, 100, 100),
}


def read_rows(path: Path):
    rows = []
    for line in path.read_text(encoding="utf-8").splitlines():
        p = line.split()
        if len(p) != 5:
            continue
        try:
            rows.append((int(p[0]), *[float(v) for v in p[1:]]))
        except ValueError:
            continue
    return rows


def find_image(dataset: Path, split: str, stem: str) -> Path | None:
    for ext in (".jpg", ".jpeg", ".png"):
        p = dataset / "images" / split / f"{stem}{ext}"
        if p.exists():
            return p
    return None


def score_frame(rows, rule_keys: set[str], key: str) -> float:
    total = 0.0
    seen = set()
    for cid, *_ in rows:
        name = CLASSES[cid]
        # diminishing returns for repeated boxes of one class
        total += RARE_WEIGHT[name] * (0.5 if name in seen else 1.0)
        seen.add(name)
    if key in rule_keys:
        total += 3.0
    return total


def candidates(dataset: Path, top: int):
    meta_path = dataset / "shot_meta.json"
    meta = json.loads(meta_path.read_text(encoding="utf-8")) if meta_path.exists() else {}
    rule_keys = {k for k, m in meta.items() if str(m.get("act", "")).upper() == "CLICK" and m.get("text")}
    out = []
    for split in ("train", "val"):
        for lbl in sorted((dataset / "labels" / split).glob("*.txt")):
            if (dataset / "labels_gold" / split / lbl.name).exists():
                continue
            rows = read_rows(lbl)
            if not rows:
                continue
            key = f"{split}/{lbl.stem}"
            s = score_frame(rows, rule_keys, key)
            img = find_image(dataset, split, lbl.stem)
            if img is None:
                continue
            out.append({"key": key, "split": split, "stem": lbl.stem, "run": lbl.stem.split("__")[0], "score": round(s, 3),
                        "classes": sorted({CLASSES[r[0]] for r in rows}), "image": str(img)})
    out.sort(key=lambda c: -c["score"])
    # spread over runs so one app does not fill the whole review queue
    picked, per_run = [], {}
    cap = max(4, top // 4)
    for c in out:
        if per_run.get(c["run"], 0) >= cap:
            continue
        per_run[c["run"]] = per_run.get(c["run"], 0) + 1
        picked.append(c)
        if len(picked) >= top:
            break
    return picked


def render_sheets(dataset: Path, picked, out_dir: Path, cols: int = 4, rows_per_sheet: int = 3) -> list[Path]:
    from PIL import Image, ImageDraw  # type: ignore

    out_dir.mkdir(parents=True, exist_ok=True)
    per_sheet = cols * rows_per_sheet
    tw, th = 300, 650
    sheets = []
    for sheet_idx in range(0, len(picked), per_sheet):
        chunk = picked[sheet_idx:sheet_idx + per_sheet]
        sheet = Image.new("RGB", (cols * tw, rows_per_sheet * (th + 24)), (24, 24, 24))
        d = ImageDraw.Draw(sheet)
        for i, c in enumerate(chunk):
            x0, y0 = (i % cols) * tw, (i // cols) * (th + 24)
            with Image.open(c["image"]).convert("RGB") as im:
                w, h = im.size
                scale = min(tw / w, th / h)
                tim = im.resize((int(w * scale), int(h * scale)))
            sheet.paste(tim, (x0, y0 + 24))
            sw, sh = tim.size
            lbl = dataset / "labels" / c["split"] / f"{c['stem']}.txt"
            for cid, cx, cy, bw, bh in read_rows(lbl):
                name = CLASSES[cid]
                if name == "icon_button" and len(c["classes"]) > 1:
                    col = (90, 90, 90)  # de-emphasise generic buttons when rarer classes exist
                else:
                    col = COLORS[name]
                x1, y1 = x0 + (cx - bw / 2) * sw, y0 + 24 + (cy - bh / 2) * sh
                x2, y2 = x0 + (cx + bw / 2) * sw, y0 + 24 + (cy + bh / 2) * sh
                d.rectangle([x1, y1, x2, y2], outline=col, width=2)
            d.text((x0 + 4, y0 + 4), f"#{sheet_idx + i + 1} {c['stem'][-26:]} {','.join(c['classes'])}"[:60], fill=(255, 255, 255))
        path = out_dir / f"sheet-{sheet_idx // per_sheet + 1:02d}.jpg"
        sheet.save(path, quality=88)
        sheets.append(path)
    return sheets


def promote(dataset: Path, stems: list[str]) -> int:
    done = 0
    for stem in stems:
        for split in ("train", "val"):
            src = dataset / "labels" / split / f"{stem}.txt"
            if src.exists():
                dst_dir = dataset / "labels_gold" / split
                dst_dir.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(src, dst_dir / src.name)
                done += 1
                break
        else:
            print(f"not found: {stem}")
    print(f"promoted {done}/{len(stems)} to labels_gold/")
    return 0


def main() -> int:
    global CLASSES
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset"))
    ap.add_argument("--taxonomy", choices=("v1", "v2"), default="v1")
    ap.add_argument("--top", type=int, default=48)
    ap.add_argument("--out", type=Path, default=Path("tools/vision/.local/gold_review"))
    ap.add_argument("--promote", nargs="+", metavar="STEM")
    args = ap.parse_args()
    CLASSES = get_classes(args.taxonomy)
    if args.promote:
        return promote(args.dataset, args.promote)
    picked = candidates(args.dataset, args.top)
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "candidates.json").write_text(json.dumps(picked, indent=2, ensure_ascii=False), encoding="utf-8")
    sheets = render_sheets(args.dataset, picked, args.out)
    print(json.dumps({"candidates": len(picked), "sheets": [str(s) for s in sheets], "list": str(args.out / "candidates.json")}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
