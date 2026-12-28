#!/usr/bin/env python3
"""Import modern general mobile UI samples from MobileViews (MIT, 2024) into Peregrine V2 taxonomy.

Parses MobileViews `screen_*.jpg` + `state_*.json` view hierarchies directly into clean V2 15-class
YOLO labels, deduplicates by perceptual dHash and per-app cap, and writes ONLY into `<dataset>/images/train`
and `<dataset>/labels/train` (never touching `val/` or `labels_gold/`).
"""

from __future__ import annotations

import argparse
import collections
import io
import json
import re
import sys
import zipfile
from pathlib import Path

_SCRIPT_DIR = Path(__file__).resolve().parent
if str(_SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPT_DIR))

from taxonomy import get_classes  # noqa: E402

V2_CLASSES = get_classes("v2")
V2_ID = {c: i for i, c in enumerate(V2_CLASSES)}

_WORD_RE = re.compile(r"[a-z]+")
_CLOSE_WORDS = {"close", "dismiss", "cancel", "关闭"}
_SKIP_WORDS = {"skip", "跳过"}
_BACK_WORDS = {"back", "navigate", "up", "previous", "返回"}
_MORE_WORDS = {"more", "menu", "overflow", "options", "drawer", "更多", "菜单"}
_PLAY_WORDS = {"play", "pause", "播放", "暂停"}
_DESTRUCTIVE_WORDS = {"delete", "remove", "trash", "bin", "clear", "logout", "signout", "删除", "清空", "注销"}
_PURCHASE_WORDS = {"subscribe", "premium", "vip", "pro", "upgrade", "buy", "purchase", "checkout", "会员", "开通", "订阅", "购买", "充值"}
_AD_WORDS = {"ad", "ads", "sponsored", "advertisement", "广告", "推广"}


_SYSTEM_APP_PREFIXES = (
    "com.android.",
    "com.google.android.permissioncontroller",
    "com.google.android.packageinstaller",
    "com.miui.",
)


def _has_letterbox_bars(img) -> bool:
    """Reject legacy aspect-ratio screenshots with solid black letterbox bars at the bottom."""
    iw, ih = img.size
    if ih <= iw:
        return True
    band = img.crop((0, int(ih * 0.88), iw, ih)).convert("L")
    px = list(band.getdata())
    return (sum(px) / max(1, len(px))) < 14.0


def _dhash(img, size: int = 8) -> int:
    gray = img.convert("L").resize((size + 1, size))
    px = list(gray.getdata())
    bits = 0
    for y in range(size):
        row = px[y * (size + 1):(y + 1) * (size + 1)]
        for x in range(size):
            bits = (bits << 1) | (1 if row[x] > row[x + 1] else 0)
    return bits


def _iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ax1, ay1, ax2, ay2 = a[0] - a[2] / 2, a[1] - a[3] / 2, a[0] + a[2] / 2, a[1] + a[3] / 2
    bx1, by1, bx2, by2 = b[0] - b[2] / 2, b[1] - b[3] / 2, b[0] + b[2] / 2, b[1] + b[3] / 2
    ix1, iy1, ix2, iy2 = max(ax1, bx1), max(ay1, by1), min(ax2, bx2), min(ay2, by2)
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    if inter <= 0.0:
        return 0.0
    return inter / max(1e-9, a[2] * a[3] + b[2] * b[3] - inter)


def classify_mobileviews_node(view: dict, img_w: int, img_h: int) -> tuple[int, float, float, float, float] | None:
    """Map a single MobileViews JSON view node to a clean V2 15-class normalized box."""
    if not view.get("visible", False) or not view.get("enabled", True):
        return None
    bounds = view.get("bounds")
    if not bounds or len(bounds) != 2 or len(bounds[0]) != 2 or len(bounds[1]) != 2:
        return None
    x1, y1 = float(bounds[0][0]), float(bounds[0][1])
    x2, y2 = float(bounds[1][0]), float(bounds[1][1])
    if x2 <= x1 or y2 <= y1 or img_w <= 0 or img_h <= 0:
        return None

    cx = ((x1 + x2) * 0.5) / img_w
    cy = ((y1 + y2) * 0.5) / img_h
    bw = (x2 - x1) / img_w
    bh = (y2 - y1) / img_h
    # Strip top status bar (4.5%) and Android bottom gesture/nav bar (4%)
    if cy < 0.045 or cy > 0.965 or bw < 0.025 or bh < 0.012 or bw > 0.96 or bh > 0.80:
        return None

    cls = str(view.get("class") or "").lower()
    res_id = str(view.get("resource_id") or "").lower()
    desc = str(view.get("content_description") or "").strip().lower()
    text = str(view.get("text") or "").strip().lower()
    clickable = bool(view.get("clickable", False))
    editable = bool(view.get("editable", False))
    checkable = bool(view.get("checkable", False))
    child_count = int(view.get("child_count") or 0)

    meta_text = f"{desc} {text}".strip()
    tokens = set(_WORD_RE.findall(meta_text))
    id_tokens = set(_WORD_RE.findall(res_id))
    all_tokens = tokens | id_tokens

    # 1. Explicit functional controls by native class (highest precision)
    if editable or "edittext" in cls or "autocompletetextview" in cls:
        if bw >= 0.18 and bh <= 0.16:
            return (V2_ID["text_input"], cx, cy, bw, bh)
        return None

    if ("switch" in cls or "togglebutton" in cls or "compoundbutton" in cls or (checkable and "checkbox" in cls)) and bw <= 0.28 and bh <= 0.09:
        return (V2_ID["toggle_switch"], cx, cy, bw, bh)

    # 2. Modal dialog container
    if ("dialog" in res_id or "alert" in res_id or "popup" in res_id) and 0.55 <= bw <= 0.95 and 0.20 <= bh <= 0.75 and 0.25 <= cx <= 0.75:
        return (V2_ID["popup_modal"], cx, cy, bw, bh)

    # 3. Interactive leaf/near-leaf controls
    if not clickable and child_count > 0:
        return None
    if not clickable and not text and not desc:
        return None

    is_compact = bw <= 0.18 and bh <= 0.09
    is_small_btn = bw <= 0.35 and bh <= 0.10

    # Safety & navigation semantics from explicit content_description / text / resource_id
    is_icon_glyph = (not text) or text in ("×", "x", "✕", "✖", "╳")
    if is_compact and is_icon_glyph and (tokens & _CLOSE_WORDS or ("close" in id_tokens and "disclose" not in res_id)):
        return (V2_ID["close_icon"], cx, cy, bw, bh)
    if is_small_btn and (tokens & _SKIP_WORDS or "跳过" in meta_text):
        return (V2_ID["skip_icon"], cx, cy, bw, bh)
    if is_compact and cx <= 0.28 and cy <= 0.16 and (tokens & _BACK_WORDS or "navigate up" in desc or "back" in id_tokens):
        return (V2_ID["back_icon"], cx, cy, bw, bh)
    if is_compact and not (all_tokens & {"download", "save", "share"}) and (tokens & _DESTRUCTIVE_WORDS or ("delete" in id_tokens or "trash" in id_tokens)):
        return (V2_ID["destructive_icon"], cx, cy, bw, bh)
    if is_compact and (tokens & _PLAY_WORDS or "play" in id_tokens or "pause" in id_tokens):
        return (V2_ID["play_pause"], cx, cy, bw, bh)
    if is_compact and (tokens & _MORE_WORDS or "more options" in desc or "overflow" in id_tokens) and not (all_tokens & {"add", "create", "fab", "plus", "new"}):
        return (V2_ID["more_menu"], cx, cy, bw, bh)
    if bw <= 0.28 and bh <= 0.07 and (tokens & _AD_WORDS or meta_text in ("广告", "推广")):
        return (V2_ID["ad_badge"], cx, cy, bw, bh)
    if clickable and bw <= 0.85 and bh <= 0.12 and (tokens & _PURCHASE_WORDS or any(k in meta_text for k in ("￥", "$", "开通会员", "立即开通", "订阅"))):
        return (V2_ID["purchase_cta"], cx, cy, bw, bh)

    # 4. General interactive controls
    if clickable and cy >= 0.87 and bw <= 0.30 and bh <= 0.10:
        return (V2_ID["tab_item"], cx, cy, bw, bh)
    if ("imagebutton" in cls or ("imageview" in cls and clickable)) and is_compact:
        return (V2_ID["icon_button"], cx, cy, bw, bh)
    if clickable and ("button" in cls or ("textview" in cls and len(text) > 0 and len(text) <= 28)) and bw <= 0.88 and bh <= 0.11:
        return (V2_ID["button_text"], cx, cy, bw, bh)
    if clickable and ("cardview" in cls or ("layout" in cls and child_count >= 2)) and 0.25 <= bw <= 0.96 and 0.08 <= bh <= 0.40:
        return (V2_ID["list_card"], cx, cy, bw, bh)
    return None


def import_zip(
    zip_path: Path,
    dataset_dir: Path,
    max_images: int = 800,
    max_per_app: int = 25,
    audit_out: Path | None = None,
    require_any_class: set[str] | None = None,
) -> dict:
    from PIL import Image, ImageDraw  # type: ignore

    img_out_dir = dataset_dir / "images" / "train"
    lbl_out_dir = dataset_dir / "labels" / "train"
    img_out_dir.mkdir(parents=True, exist_ok=True)
    lbl_out_dir.mkdir(parents=True, exist_ok=True)

    counts = collections.Counter()
    per_app = collections.Counter()
    seen_hashes: list[int] = []
    exported = 0
    audit_samples = []

    with zipfile.ZipFile(zip_path) as zf:
        names = set(zf.namelist())
        state_files = sorted(n for n in names if n.endswith(".json") and "/state_" in n)
        for sf in state_files:
            if exported >= max_images:
                break
            m = re.search(r"state_(\d+)\.json$", sf)
            if not m:
                continue
            sid = m.group(1)
            img_name = sf[: -len(f"state_{sid}.json")] + f"screen_{sid}.jpg"
            if img_name not in names:
                img_name = sf[: -len(f"state_{sid}.json")] + f"screen_{sid}.png"
                if img_name not in names:
                    continue
            try:
                state = json.loads(zf.read(sf).decode("utf-8", "ignore"))
            except (OSError, KeyError, TypeError, ValueError, AttributeError, json.JSONDecodeError, UnicodeError):
                continue
            fg = str(state.get("foreground_activity") or "")
            app = fg.split("/")[0] if "/" in fg else Path(sf).parts[0]
            if any(app.startswith(p) for p in _SYSTEM_APP_PREFIXES) or app == "android":
                continue
            if per_app[app] >= max_per_app:
                continue

            raw_bytes = zf.read(img_name)
            try:
                with Image.open(io.BytesIO(raw_bytes)) as im_raw:
                    im = im_raw.convert("RGB")
                    iw, ih = im.size
            except (OSError, ValueError, TypeError, AttributeError):
                continue
            # Portrait full-screen modern mobile screens only (reject black letterbox bars)
            if ih <= iw or _has_letterbox_bars(im):
                continue

            h = _dhash(im)
            if any((h ^ prev).bit_count() <= 5 for prev in seen_hashes[-200:]):
                continue

            boxes: list[tuple[int, float, float, float, float]] = []
            for v in state.get("views") or []:
                b = classify_mobileviews_node(v, iw, ih)
                if b is None:
                    continue
                # Deduplicate overlapping same-class or nested boxes (keep tighter/more specific)
                if any(_iou(b[1:], prev[1:]) >= 0.65 for prev in boxes):
                    continue
                boxes.append(b)

            if len(boxes) < 3:
                continue
            if require_any_class and not any(V2_CLASSES[c] in require_any_class for c, *_ in boxes):
                continue

            # Prioritize screens that contribute rare/valuable general UI controls
            safe_app = re.sub(r"[^a-zA-Z0-9._-]", "_", app)[:36]
            stem = f"mv__{safe_app}__{sid}"
            im.save(img_out_dir / f"{stem}.jpg", quality=90)
            (lbl_out_dir / f"{stem}.txt").write_text(
                "\n".join(f"{c} {x:.6f} {y:.6f} {w:.6f} {h_:.6f}" for c, x, y, w, h_ in boxes) + "\n",
                encoding="utf-8",
            )
            seen_hashes.append(h)
            per_app[app] += 1
            exported += 1
            for c, *_ in boxes:
                counts[V2_CLASSES[c]] += 1
            if audit_out is not None and len(audit_samples) < 12 and any(
                V2_CLASSES[c] in ("toggle_switch", "text_input", "close_icon", "back_icon", "destructive_icon", "more_menu", "play_pause", "popup_modal")
                for c, *_ in boxes
            ):
                audit_samples.append((stem, im.resize((270, 540)), boxes))

    if audit_out is not None and audit_samples:
        colors = {
            "button_text": (100, 200, 255), "icon_button": (60, 230, 90), "tab_item": (0, 240, 200),
            "list_card": (160, 160, 160), "text_input": (255, 120, 220), "toggle_switch": (180, 255, 80),
            "close_icon": (255, 40, 40), "back_icon": (80, 140, 255), "more_menu": (0, 220, 255),
            "play_pause": (200, 100, 255), "popup_modal": (255, 90, 90), "destructive_icon": (220, 20, 60),
            "purchase_cta": (255, 215, 0), "ad_badge": (255, 0, 160), "skip_icon": (255, 165, 0),
        }
        cols = 4
        rows_n = (len(audit_samples) + cols - 1) // cols
        sheet = Image.new("RGB", (cols * 280, rows_n * 570), (20, 20, 20))
        d = ImageDraw.Draw(sheet)
        for i, (stem, thumb, boxes) in enumerate(audit_samples):
            x0, y0 = (i % cols) * 280 + 5, (i // cols) * 570 + 25
            sheet.paste(thumb, (x0, y0))
            d.text((x0 + 4, y0 - 18), stem[:36], fill=(255, 255, 255))
            for cid, cx, cy, bw, bh in boxes:
                cname = V2_CLASSES[cid]
                col = colors.get(cname, (255, 255, 255))
                bx1, by1 = x0 + (cx - bw / 2) * 270, y0 + (cy - bh / 2) * 540
                bx2, by2 = x0 + (cx + bw / 2) * 270, y0 + (cy + bh / 2) * 540
                d.rectangle([bx1, by1, bx2, by2], outline=col, width=2)
                if cname not in ("button_text", "list_card"):
                    d.text((bx1 + 2, max(y0, by1 - 11)), cname[:5], fill=col)
        audit_out.parent.mkdir(parents=True, exist_ok=True)
        sheet.save(audit_out, quality=90)

    return {
        "zip": str(zip_path),
        "images_exported": exported,
        "distinct_apps": len(per_app),
        "boxes_by_class": dict(counts.most_common()),
        "audit_sheet": str(audit_out) if audit_out else None,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--zip", type=Path, required=True)
    ap.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset_v2"))
    ap.add_argument("--max-images", type=int, default=800)
    ap.add_argument("--max-per-app", type=int, default=25)
    ap.add_argument("--audit-out", type=Path, default=Path("tools/vision/.local/gold_review_v2_clean/mobileviews_audit.jpg"))
    ap.add_argument("--require-any-class", default="", help="Comma-separated V2 class names; only export screens containing at least one")
    args = ap.parse_args()
    req = {c.strip() for c in args.require_any_class.split(",") if c.strip()} or None
    report = import_zip(args.zip, args.dataset, args.max_images, args.max_per_app, args.audit_out, require_any_class=req)
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
