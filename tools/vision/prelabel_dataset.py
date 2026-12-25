#!/usr/bin/env python3
"""Semi-automated teacher distillation pre-labeling for Path 2 PGVisualIconDetector.

Key guarantees:
  1. Gold-label protection: human-verified labels under `<dataset>/labels_gold/{train,val}/`
     are NEVER overwritten; when a gold label exists for an image, teacher pre-labeling skips it.
  2. Soft-label confidence tracking: writes `<dataset>/prelabel_scores.json` storing per-image
     per-box teacher confidences so `train_icon_detector.py` can downweight uncertain pseudo-labels
     (<0.45 dropped, 0.45-0.70 downweighted, >=0.70 full teacher weight) while upweighting gold labels.
  3. Three teacher backends:
     - `--teacher rfdetr`: Apache-2.0 `prithivMLmods/rf-detr-mobile-gui-detection`
     - `--teacher yolo --weights <path.pt>`: local YOLO teacher
     - `--teacher json --teacher-json <path.json>`: generic VLM / multi-teacher JSON predictions
       formatted as `{"<image_stem>": [{"label": "...", "confidence": 0.9, "xywhn": [cx,cy,w,h]}]}`
"""

from __future__ import annotations

import argparse
import collections
import json
import re
import subprocess
import sys
from pathlib import Path

_SCRIPT_DIR = Path(__file__).resolve().parent
if str(_SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPT_DIR))

from taxonomy import get_classes  # noqa: E402

ACTIVE_TAXONOMY = "v1"
CANONICAL_CLASSES = get_classes("v1")
CLASS_TO_ID = {name: i for i, name in enumerate(CANONICAL_CLASSES)}
MIN_TEACHER_CONFIDENCE = 0.45


def set_active_taxonomy(taxonomy: str) -> tuple[str, ...]:
    global ACTIVE_TAXONOMY, CANONICAL_CLASSES, CLASS_TO_ID
    ACTIVE_TAXONOMY = taxonomy.strip().lower()
    CANONICAL_CLASSES = get_classes(ACTIVE_TAXONOMY)
    CLASS_TO_ID = {name: i for i, name in enumerate(CANONICAL_CLASSES)}
    return CANONICAL_CLASSES


def map_teacher_box(label: str, cx: float, cy: float, w: float, h: float) -> int | None:
    """Map teacher class + screen geometry to the active canonical taxonomy (v1 or v2)."""
    low = label.strip().lower().replace("-", "_").replace(" ", "_")
    if low in CLASS_TO_ID:
        return CLASS_TO_ID[low]
    if any(k in low for k in ("ad_badge", "sponsored", "advertisement")):
        return CLASS_TO_ID["ad_badge"]
    if "purchase_cta" in CLASS_TO_ID and any(k in low for k in ("purchase", "paywall", "subscribe", "vip", "buy", "checkout")):
        return CLASS_TO_ID["purchase_cta"]
    if "destructive_icon" in CLASS_TO_ID and any(k in low for k in ("delete", "trash", "remove", "destructive", "logout")):
        return CLASS_TO_ID["destructive_icon"]
    if any(k in low for k in ("skip",)):
        return CLASS_TO_ID["skip_icon"]
    if any(k in low for k in ("close", "dismiss", "cancel_icon")):
        return CLASS_TO_ID["close_icon"]
    if any(k in low for k in ("back", "chevron_left", "arrow_left")):
        return CLASS_TO_ID["back_icon"]
    if any(k in low for k in ("play", "pause")):
        return CLASS_TO_ID["play_pause"]
    if any(k in low for k in ("menu", "more", "hamburger", "ellipsis", "settings", "gear")):
        return CLASS_TO_ID["more_menu"]
    if "toggle_switch" in CLASS_TO_ID and any(k in low for k in ("switch", "toggle", "checkbox")):
        return CLASS_TO_ID["toggle_switch"]
    if "text_input" in CLASS_TO_ID and any(k in low for k in ("input", "textfield", "searchbar", "edittext")):
        return CLASS_TO_ID["text_input"]
    if "popup_modal" in CLASS_TO_ID and any(k in low for k in ("modal", "dialog", "popup", "sheet")):
        return CLASS_TO_ID["popup_modal"]
    if "tab_item" in CLASS_TO_ID and any(k in low for k in ("tab_item", "tabbar", "bottom_nav")):
        return CLASS_TO_ID["tab_item"]
    if "list_card" in CLASS_TO_ID and any(k in low for k in ("card", "list_item", "banner")):
        return CLASS_TO_ID["list_card"]

    if ACTIVE_TAXONOMY == "v2":
        # RF-DETR native GUI classes: {'group', 'image', 'rectangle', 'text'}
        if low == "group":
            return None
        if low == "text":
            if cy >= 0.88 and w <= 0.25 and h <= 0.08:
                return CLASS_TO_ID["tab_item"]
            if w <= 0.65 and h <= 0.09:
                return CLASS_TO_ID["button_text"]
            return None
        if low == "rectangle":
            if 0.55 <= w <= 0.96 and 0.25 <= h <= 0.78 and 0.25 <= cx <= 0.75 and 0.22 <= cy <= 0.78:
                return CLASS_TO_ID["popup_modal"]
            if cy >= 0.88 and w <= 0.26 and h <= 0.09:
                return CLASS_TO_ID["tab_item"]
            if w <= 0.16 and h <= 0.09:
                return CLASS_TO_ID["icon_button"]
            if w <= 0.96 and 0.04 <= h <= 0.45:
                return CLASS_TO_ID["list_card"]
            return None
        if low == "image":
            if w <= 0.18 and h <= 0.10:
                return CLASS_TO_ID["icon_button"]
            if w <= 0.96 and 0.06 <= h <= 0.45:
                return CLASS_TO_ID["list_card"]
            return None

    if any(k in low for k in ("icon", "button", "btn", "visual_element", "navigation", "image")):
        if w > 0.45 and h > 0.35:
            return None
        # Do NOT guess close_icon/back_icon purely from top-right/top-left geometry:
        # real apps place search/mail/mute/speed/avatar icons in those corners, which
        # poisoned both training and evaluation. Keep generic detections as icon_button
        # and let explicit labels, shot_meta rules, and gold labels supply rare classes.
        return CLASS_TO_ID["icon_button"]
    return None


def pick_device() -> str:
    import torch  # type: ignore

    if torch.cuda.is_available():
        return "cuda"
    if hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
        return "mps"
    return "cpu"


def has_gold_label(dataset_dir: Path, split: str, stem: str) -> bool:
    # An existing (even empty) gold .txt is a verified pure-negative frame and must never be overwritten.
    gold = dataset_dir / "labels_gold" / split / f"{stem}.txt"
    return gold.exists()


def ensure_gold_dirs(dataset_dir: Path) -> None:
    for split in ("train", "val"):
        (dataset_dir / "labels" / split).mkdir(parents=True, exist_ok=True)
        (dataset_dir / "labels_gold" / split).mkdir(parents=True, exist_ok=True)


def _xywhn_iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ax1, ay1, ax2, ay2 = a[0] - a[2] * 0.5, a[1] - a[3] * 0.5, a[0] + a[2] * 0.5, a[1] + a[3] * 0.5
    bx1, by1, bx2, by2 = b[0] - b[2] * 0.5, b[1] - b[3] * 0.5, b[0] + b[2] * 0.5, b[1] + b[3] * 0.5
    ix1, iy1 = max(ax1, bx1), max(ay1, by1)
    ix2, iy2 = min(ax2, bx2), min(ay2, by2)
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    if inter <= 0.0:
        return 0.0
    union = max(0.0, ax2 - ax1) * max(0.0, ay2 - ay1) + max(0.0, bx2 - bx1) * max(0.0, by2 - by1) - inter
    return inter / union if union > 0.0 else 0.0


_RULE_TOKEN_RE = re.compile(r"[a-z]+")
_CLOSE_GLYPHS = {"×", "✕", "✖", "x", "╳"}
_MORE_GLYPHS = {"more", "menu", "更多", "菜单", "⋯", "...", "•••", "···"}
_BACK_GLYPHS = {"back", "返回", "上一步", "‹", "←", "<"}
_MAX_RULE_TEXT_LEN = 16
_MAX_ICON_ID_LEN = 36
_SENTENCE_PUNCT_RE = re.compile(r"[.,?!。，！？;；:：]")


def infer_rule_box_from_meta(meta: dict, img_w: int, img_h: int) -> tuple[int, float, float, float, float, float] | None:
    """Derive a conservative weak label from PGStepShots index.jsonl target rect + text.

    Only short control-like labels (or compact AX icon identifiers like 'navigationbar back white v3')
    on CLICK actions qualify, and English keywords match whole tokens (so "read more", "display",
    "feedback" never trigger ad/play/back/more rules).
    """
    if img_w <= 0 or img_h <= 0:
        return None
    act = str(meta.get("act") or "").upper()
    if act not in ("CLICK", "TYPE"):
        return None
    target = meta.get("target") or []
    if len(target) != 4:
        return None
    left, top, width, height = [float(v) for v in target]
    if width <= 0.0 or height <= 0.0:
        return None
    cx = max(0.0, min(1.0, (left + width * 0.5) / img_w))
    cy = max(0.0, min(1.0, (top + height * 0.5) / img_h))
    bw = max(0.0, min(1.0, width / img_w))
    bh = max(0.0, min(1.0, height / img_h))
    if bw < 0.02 or bh < 0.01 or bw > 0.90 or bh > 0.22:
        return None
    if act == "TYPE":
        if "text_input" in CLASS_TO_ID and bw >= 0.15 and bh <= 0.12:
            return (CLASS_TO_ID["text_input"], cx, cy, bw, bh, 0.85)
        return None
    if bw > 0.45:
        return None

    text = str(meta.get("text") or "").strip().lower()
    if not text or len(text) > _MAX_ICON_ID_LEN or _SENTENCE_PUNCT_RE.search(text):
        return None
    tokens = set(_RULE_TOKEN_RE.findall(text))
    is_short = len(text) <= _MAX_RULE_TEXT_LEN
    is_compact_icon_id = len(text.split()) <= 5 and bw <= 0.18 and bh <= 0.08
    if not (is_short or is_compact_icon_id):
        return None
    score = 0.80

    if "purchase_cta" in CLASS_TO_ID and (
        tokens & {"vip", "premium", "subscribe", "purchase", "buy", "upgrade", "checkout"}
        or any(k in text for k in ("开通会员", "立即开通", "订阅", "充值", "购买", "续费", "￥", "$"))
    ):
        return (CLASS_TO_ID["purchase_cta"], cx, cy, bw, bh, score)
    if "destructive_icon" in CLASS_TO_ID and (
        tokens & {"delete", "trash", "remove", "logout", "deactivate"}
        or any(k in text for k in ("删除", "注销", "清空", "退出登录"))
    ):
        return (CLASS_TO_ID["destructive_icon"], cx, cy, bw, bh, score)

    if "skip" in tokens or "跳过" in text:
        return (CLASS_TO_ID["skip_icon"], cx, cy, bw, bh, score)
    if tokens & {"close", "dismiss"} or "关闭" in text or text in _CLOSE_GLYPHS:
        if bw <= 0.30 and bh <= 0.12:
            return (CLASS_TO_ID["close_icon"], cx, cy, bw, bh, score)
        return None
    if (tokens & {"ad", "ads", "sponsored"} or text in ("广告", "推广")) and bw <= 0.28 and bh <= 0.08:
        return (CLASS_TO_ID["ad_badge"], cx, cy, bw, bh, score)
    if (text in _BACK_GLYPHS or ("back" in tokens and is_compact_icon_id) or text == "返回") and cx <= 0.28 and cy <= 0.16:
        return (CLASS_TO_ID["back_icon"], cx, cy, bw, bh, score)
    if (tokens & {"play", "pause"} or text in ("播放", "暂停")) and bw <= 0.25 and bh <= 0.12:
        return (CLASS_TO_ID["play_pause"], cx, cy, bw, bh, score)
    if (text in _MORE_GLYPHS or (("more" in tokens) and "read" not in tokens and is_compact_icon_id)) and bw <= 0.22 and bh <= 0.10:
        return (CLASS_TO_ID["more_menu"], cx, cy, bw, bh, score)
    return None


def fuse_shot_meta_rules(dataset_dir: Path, scores_map: dict[str, list[float]]) -> dict:
    """Fuse rule-derived boxes from shot_meta.json into teacher labels (never touching labels_gold)."""
    meta_path = dataset_dir / "shot_meta.json"
    if not meta_path.exists():
        return {"rule_boxes_added": 0, "rule_boxes_upgraded": 0}
    try:
        shot_meta = json.loads(meta_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError):
        return {"rule_boxes_added": 0, "rule_boxes_upgraded": 0}

    try:
        from PIL import Image  # type: ignore
    except ImportError:
        Image = None  # type: ignore

    added = 0
    upgraded = 0
    # Rule boxes are weak labels: fuse into train only so val stays teacher/gold-only and unbiased.
    for split in ("train",):
        img_dir = dataset_dir / "images" / split
        lbl_dir = dataset_dir / "labels" / split
        if not img_dir.exists():
            continue
        for img_path in sorted(img_dir.iterdir()):
            if img_path.suffix.lower() not in (".jpg", ".jpeg", ".png"):
                continue
            if has_gold_label(dataset_dir, split, img_path.stem):
                continue
            key = f"{split}/{img_path.stem}"
            meta = shot_meta.get(key)
            if not meta:
                continue
            img_w, img_h = 430, 932
            ss = meta.get("screen_size") or []
            if len(ss) == 2 and float(ss[0]) > 0 and float(ss[1]) > 0:
                # `target` is in point space; normalize by the recorded screen size, not the image pixels.
                img_w, img_h = float(ss[0]), float(ss[1])
            elif Image is not None:
                try:
                    with Image.open(img_path) as im:
                        img_w, img_h = im.size
                except (OSError, ValueError, TypeError, AttributeError):
                    pass
            rule_box = infer_rule_box_from_meta(meta, img_w, img_h)
            if rule_box is None:
                continue
            r_cid, r_cx, r_cy, r_bw, r_bh, r_sc = rule_box

            lbl_path = lbl_dir / f"{img_path.stem}.txt"
            rows: list[tuple[int, float, float, float, float]] = []
            if lbl_path.exists():
                for line in lbl_path.read_text(encoding="utf-8").splitlines():
                    parts = line.strip().split()
                    if len(parts) != 5:
                        continue
                    try:
                        rows.append((int(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]), float(parts[4])))
                    except ValueError:
                        continue
            sc_list = list(scores_map.get(key, [0.75] * len(rows)))
            if len(sc_list) < len(rows):
                sc_list.extend([0.75] * (len(rows) - len(sc_list)))

            matched_idx = -1
            best_iou = 0.0
            for idx, (_cid, cx, cy, bw, bh) in enumerate(rows):
                iou = _xywhn_iou((r_cx, r_cy, r_bw, r_bh), (cx, cy, bw, bh))
                if iou > best_iou:
                    best_iou = iou
                    matched_idx = idx

            if matched_idx >= 0 and best_iou >= 0.45:
                # Upgrade generic icon_button to the more specific rule class
                if rows[matched_idx][0] == CLASS_TO_ID["icon_button"] and r_cid != CLASS_TO_ID["icon_button"]:
                    _, cx, cy, bw, bh = rows[matched_idx]
                    rows[matched_idx] = (r_cid, cx, cy, bw, bh)
                    sc_list[matched_idx] = max(sc_list[matched_idx], r_sc)
                    upgraded += 1
            else:
                rows.append((r_cid, r_cx, r_cy, r_bw, r_bh))
                sc_list.append(r_sc)
                added += 1

            lbl_path.write_text(
                "\n".join(f"{c} {x:.6f} {y:.6f} {w:.6f} {h:.6f}" for c, x, y, w, h in rows) + ("\n" if rows else ""),
                encoding="utf-8",
            )
            scores_map[key] = sc_list

    return {"rule_boxes_added": added, "rule_boxes_upgraded": upgraded}


def run_rfdetr_prelabel(dataset_dir: Path, model_id: str, conf: float, overwrite: bool) -> tuple[dict, dict]:
    import torch  # type: ignore
    from PIL import Image  # type: ignore
    from transformers import AutoImageProcessor, AutoModelForObjectDetection  # type: ignore

    device = pick_device()
    processor = AutoImageProcessor.from_pretrained(model_id)
    model = AutoModelForObjectDetection.from_pretrained(model_id).to(device)
    model.eval()
    id2label = model.config.id2label

    min_conf = max(MIN_TEACHER_CONFIDENCE, conf)
    counts: collections.Counter[str] = collections.Counter()
    scores_map: dict[str, list[float]] = {}
    labeled_images = 0
    skipped_gold = 0
    total_images = 0

    for split in ("train", "val"):
        img_dir = dataset_dir / "images" / split
        lbl_dir = dataset_dir / "labels" / split
        if not img_dir.exists():
            continue
        for img_path in sorted(img_dir.iterdir()):
            if img_path.suffix.lower() not in (".jpg", ".jpeg", ".png"):
                continue
            total_images += 1
            if has_gold_label(dataset_dir, split, img_path.stem):
                skipped_gold += 1
                continue
            lbl_path = lbl_dir / f"{img_path.stem}.txt"
            if not overwrite and lbl_path.exists() and lbl_path.read_text(encoding="utf-8").strip():
                continue
            with Image.open(img_path).convert("RGB") as img:
                iw, ih = img.size
                inputs = processor(images=img, return_tensors="pt").to(device)
                with torch.no_grad():
                    outputs = model(**inputs)
                results = processor.post_process_object_detection(
                    outputs, threshold=min_conf, target_sizes=torch.tensor([[ih, iw]], device=device)
                )[0]
            lines = []
            box_scores = []
            for score, label_idx, box in zip(results["scores"], results["labels"], results["boxes"]):
                sc = float(score.item())
                if sc < min_conf:
                    continue
                x1, y1, x2, y2 = [float(v) for v in box.tolist()]
                cx = max(0.0, min(1.0, ((x1 + x2) * 0.5) / iw))
                cy = max(0.0, min(1.0, ((y1 + y2) * 0.5) / ih))
                bw = max(0.0, min(1.0, (x2 - x1) / iw))
                bh = max(0.0, min(1.0, (y2 - y1) / ih))
                if cy < 0.052 or bw < 0.02 or bh < 0.01:
                    continue
                raw_label = str(id2label.get(int(label_idx), "icon"))
                cid = map_teacher_box(raw_label, cx, cy, bw, bh)
                if cid is None:
                    continue
                lines.append(f"{cid} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}")
                box_scores.append(round(sc, 4))
                counts[CANONICAL_CLASSES[cid]] += 1
            lbl_path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")
            if lines:
                scores_map[f"{split}/{img_path.stem}"] = box_scores
                labeled_images += 1

    report = {
        "teacher": f"rfdetr:{model_id}",
        "device": device,
        "min_confidence": min_conf,
        "total_images": total_images,
        "skipped_gold": skipped_gold,
        "labeled_images": labeled_images,
        "boxes_by_class": dict(counts),
    }
    return report, scores_map


def run_yolo_prelabel(dataset_dir: Path, weights: Path, conf: float, overwrite: bool) -> tuple[dict, dict]:
    from ultralytics import YOLO  # type: ignore

    device = pick_device()
    model = YOLO(str(weights))
    min_conf = max(MIN_TEACHER_CONFIDENCE, conf)
    counts: collections.Counter[str] = collections.Counter()
    scores_map: dict[str, list[float]] = {}
    labeled_images = 0
    skipped_gold = 0
    total_images = 0

    for split in ("train", "val"):
        img_dir = dataset_dir / "images" / split
        lbl_dir = dataset_dir / "labels" / split
        if not img_dir.exists():
            continue
        for img_path in sorted(img_dir.iterdir()):
            if img_path.suffix.lower() not in (".jpg", ".jpeg", ".png"):
                continue
            total_images += 1
            if has_gold_label(dataset_dir, split, img_path.stem):
                skipped_gold += 1
                continue
            lbl_path = lbl_dir / f"{img_path.stem}.txt"
            if not overwrite and lbl_path.exists() and lbl_path.read_text(encoding="utf-8").strip():
                continue
            preds = model.predict(source=str(img_path), conf=min_conf, device=device, verbose=False)
            lines = []
            box_scores = []
            for pred in preds:
                names = pred.names
                for box in pred.boxes:
                    sc = float(box.conf[0].item())
                    if sc < min_conf:
                        continue
                    cx, cy, bw, bh = [float(v) for v in box.xywhn[0].tolist()]
                    raw_label = str(names.get(int(box.cls[0]), "icon"))
                    cid = map_teacher_box(raw_label, cx, cy, bw, bh)
                    if cid is None:
                        continue
                    lines.append(f"{cid} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}")
                    box_scores.append(round(sc, 4))
                    counts[CANONICAL_CLASSES[cid]] += 1
            lbl_path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")
            if lines:
                scores_map[f"{split}/{img_path.stem}"] = box_scores
                labeled_images += 1

    report = {
        "teacher": f"yolo:{weights}",
        "device": device,
        "min_confidence": min_conf,
        "total_images": total_images,
        "skipped_gold": skipped_gold,
        "labeled_images": labeled_images,
        "boxes_by_class": dict(counts),
    }
    return report, scores_map


def run_json_prelabel(dataset_dir: Path, teacher_json: Path, conf: float, overwrite: bool) -> tuple[dict, dict]:
    payload = json.loads(teacher_json.read_text(encoding="utf-8"))
    min_conf = max(MIN_TEACHER_CONFIDENCE, conf)
    counts: collections.Counter[str] = collections.Counter()
    scores_map: dict[str, list[float]] = {}
    labeled_images = 0
    skipped_gold = 0
    total_images = 0

    for split in ("train", "val"):
        img_dir = dataset_dir / "images" / split
        lbl_dir = dataset_dir / "labels" / split
        if not img_dir.exists():
            continue
        for img_path in sorted(img_dir.iterdir()):
            if img_path.suffix.lower() not in (".jpg", ".jpeg", ".png"):
                continue
            total_images += 1
            if has_gold_label(dataset_dir, split, img_path.stem):
                skipped_gold += 1
                continue
            lbl_path = lbl_dir / f"{img_path.stem}.txt"
            if not overwrite and lbl_path.exists() and lbl_path.read_text(encoding="utf-8").strip():
                continue
            items = payload.get(img_path.stem) or payload.get(img_path.name) or []
            lines = []
            box_scores = []
            for item in items:
                sc = float(item.get("confidence", 0.0))
                if sc < min_conf:
                    continue
                xywhn = item.get("xywhn") or []
                if len(xywhn) != 4:
                    continue
                cx, cy, bw, bh = [max(0.0, min(1.0, float(v))) for v in xywhn]
                if cy < 0.052 or bw < 0.02 or bh < 0.01:
                    continue
                cid = map_teacher_box(str(item.get("label", "icon")), cx, cy, bw, bh)
                if cid is None:
                    continue
                lines.append(f"{cid} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}")
                box_scores.append(round(sc, 4))
                counts[CANONICAL_CLASSES[cid]] += 1
            lbl_path.write_text("\n".join(lines) + ("\n" if lines else ""), encoding="utf-8")
            if lines:
                scores_map[f"{split}/{img_path.stem}"] = box_scores
                labeled_images += 1

    report = {
        "teacher": f"json:{teacher_json}",
        "min_confidence": min_conf,
        "total_images": total_images,
        "skipped_gold": skipped_gold,
        "labeled_images": labeled_images,
        "boxes_by_class": dict(counts),
    }
    return report, scores_map


_CLIP_PROMPTS: list[tuple[str, str]] = [
    ("close_icon", "a mobile UI close X button icon"),
    ("close_icon", "a cross X dismiss icon in a corner or popup"),
    ("back_icon", "a left arrow or left chevron back button icon"),
    ("play_pause", "a video play triangle or pause two vertical bars icon"),
    ("more_menu", "a three dots ellipsis or three horizontal lines menu icon"),
    # Strong distractors so common non-rare UI icons stay icon_button
    ("icon_button", "a search magnifying glass icon"),
    ("icon_button", "a mail envelope message or notification bell icon"),
    ("icon_button", "a heart like, star favorite, share arrow, or comment bubble icon"),
    ("icon_button", "a user profile avatar photo or home navigation tab icon"),
    ("icon_button", "a shopping cart, settings gear, speaker volume, or generic app icon"),
    ("icon_button", "a mobile app text tab, banner, product logo, or video thumbnail card"),
    ("icon_button", "a speed multiplier like 1.0x or 2x, down arrow, or text badge"),
]


_CLIP_PROMPTS_V2_EXTRA: list[tuple[str, str]] = [
    ("toggle_switch", "a mobile iOS oval pill toggle switch on or off control"),
    ("purchase_cta", "a VIP membership badge or price subscription banner with VIP text"),
    ("text_input", "a mobile search bar input box with magnifying glass and placeholder text"),
    # Strong V2 distractors: prevent avatars and generic red/orange buttons from misclassifying as safety classes
    ("icon_button", "a circular user profile portrait avatar photo with colored frame"),
    ("icon_button", "a red or orange pill login or submit button with Chinese or English text"),
]


def refine_icon_crops_with_clip(
    dataset_dir: Path,
    clip_model_id: str = "openai/clip-vit-base-patch32",
    min_prob: float = 0.65,
    min_margin: float = 0.25,
    batch_size: int = 128,
) -> dict:
    """Stage-2 zero-shot CLIP crop classifier: upgrades compact icon_button crops to specific rare classes.

    Never touches labels_gold/{train,val}/ and only operates on train/ labels (never contaminates val).
    Uses conservative probability + distractor margin + basic geometry sanity checks to keep precision high.
    """
    import torch  # type: ignore
    from PIL import Image  # type: ignore
    from transformers import CLIPModel, CLIPProcessor  # type: ignore

    device = pick_device()
    processor = CLIPProcessor.from_pretrained(clip_model_id)
    model = CLIPModel.from_pretrained(clip_model_id).to(device).eval()

    active_prompts = list(_CLIP_PROMPTS)
    if ACTIVE_TAXONOMY == "v2":
        active_prompts.extend(_CLIP_PROMPTS_V2_EXTRA)
    prompt_classes = [c for c, _ in active_prompts if c in CLASS_TO_ID]
    prompt_texts = [t for c, t in active_prompts if c in CLASS_TO_ID]
    with torch.no_grad():
        txt_inputs = processor(text=prompt_texts, return_tensors="pt", padding=True).to(device)
        txt_feats = model.get_text_features(**txt_inputs)
        if not isinstance(txt_feats, torch.Tensor):
            txt_feats = txt_feats.pooler_output
        txt_feats = txt_feats / txt_feats.norm(dim=-1, keepdim=True)
        logit_scale = model.logit_scale.exp()

    upgraded: dict[str, int] = collections.Counter()
    crops_evaluated = 0
    icon_id = CLASS_TO_ID["icon_button"]

    img_dir = dataset_dir / "images" / "train"
    lbl_dir = dataset_dir / "labels" / "train"
    if not img_dir.exists() or not lbl_dir.exists():
        return {"semantic_crops_evaluated": 0, "semantic_upgraded": {}}

    pending_crops: list[Image.Image] = []
    pending_meta: list[tuple[Path, int, float, float, float, float]] = []  # (lbl_path, row_idx, cx, cy, bw, bh)
    file_rows: dict[Path, list[tuple[int, float, float, float, float]]] = {}
    dirty_files: set[Path] = set()

    def flush_batch() -> None:
        nonlocal crops_evaluated
        if not pending_crops:
            return
        with torch.no_grad():
            img_inputs = processor(images=pending_crops, return_tensors="pt").to(device)
            img_feats = model.get_image_features(**img_inputs)
            if not isinstance(img_feats, torch.Tensor):
                img_feats = img_feats.pooler_output
            img_feats = img_feats / img_feats.norm(dim=-1, keepdim=True)
            probs = (logit_scale * (img_feats @ txt_feats.T)).softmax(dim=-1).cpu()
        crops_evaluated += len(pending_crops)
        for prob_row, (lp, ridx, cx, cy, bw, bh) in zip(probs, pending_meta):
            # Aggregate max probability per canonical class
            cls_scores: dict[str, float] = {}
            for cname, sc in zip(prompt_classes, prob_row.tolist()):
                if sc > cls_scores.get(cname, 0.0):
                    cls_scores[cname] = sc
            icon_sc = cls_scores.get("icon_button", 0.0)
            best_rare = max((k for k in cls_scores if k != "icon_button"), key=lambda k: cls_scores[k])
            best_sc = cls_scores[best_rare]
            if best_sc < min_prob or (best_sc - icon_sc) < min_margin:
                continue
            # Basic geometry sanity guards (never force a class, only veto impossible locations/shapes)
            if best_rare == "back_icon" and not (cx <= 0.35 and cy <= 0.22):
                continue
            if best_rare == "close_icon" and (bw > 0.16 or bh > 0.09):
                continue
            if best_rare == "ad_badge" and (bw > 0.22 or bh > 0.06):
                continue
            if best_rare == "more_menu" and (bw > 0.14 or bh > 0.07 or best_sc < max(min_prob, 0.72) or (best_sc - icon_sc) < max(min_margin, 0.22)):
                continue
            if best_rare == "toggle_switch" and (bw > 0.22 or bh > 0.08):
                continue
            if best_rare == "destructive_icon" and (bw > 0.12 or bh > 0.06):
                continue
            if best_rare == "purchase_cta" and (bw > 0.45 or bh > 0.10 or (bw < 0.12 and bh > 0.04 and abs(bw * 9.0 - bh * 19.5) < 0.35)):
                continue
            file_rows[lp][ridx] = (CLASS_TO_ID[best_rare], cx, cy, bw, bh)
            dirty_files.add(lp)
            upgraded[best_rare] += 1
        pending_crops.clear()
        pending_meta.clear()

    for img_path in sorted(img_dir.iterdir()):
        if img_path.suffix.lower() not in (".jpg", ".jpeg", ".png"):
            continue
        if has_gold_label(dataset_dir, "train", img_path.stem):
            continue
        lbl_path = lbl_dir / f"{img_path.stem}.txt"
        if not lbl_path.exists():
            continue
        rows: list[tuple[int, float, float, float, float]] = []
        for raw in lbl_path.read_text(encoding="utf-8").splitlines():
            p = raw.strip().split()
            if len(p) == 5:
                rows.append((int(p[0]), float(p[1]), float(p[2]), float(p[3]), float(p[4])))
        if not rows:
            continue
        file_rows[lbl_path] = rows
        with Image.open(img_path).convert("RGB") as im:
            iw, ih = im.size
            for ridx, (cid, cx, cy, bw, bh) in enumerate(rows):
                if cid != icon_id:
                    continue
                # Skip iOS status bar (clock, Wi-Fi, battery, mute bell) and oversized cards
                if cy < 0.055 or bw > 0.22 or bh > 0.12 or bw < 0.015 or bh < 0.01:
                    continue
                # Pad crop slightly (20%) so CLIP sees icon shape + immediate button border
                pad_w, pad_h = bw * 0.20, bh * 0.20
                x1 = max(0, int((cx - bw * 0.5 - pad_w) * iw))
                y1 = max(0, int((cy - bh * 0.5 - pad_h) * ih))
                x2 = min(iw, int((cx + bw * 0.5 + pad_w) * iw))
                y2 = min(ih, int((cy + bh * 0.5 + pad_h) * ih))
                if x2 - x1 < 8 or y2 - y1 < 8:
                    continue
                pending_crops.append(im.crop((x1, y1, x2, y2)))
                pending_meta.append((lbl_path, ridx, cx, cy, bw, bh))
                if len(pending_crops) >= batch_size:
                    flush_batch()
    flush_batch()

    for lp in dirty_files:
        lines = [f"{r[0]} {r[1]:.6f} {r[2]:.6f} {r[3]:.6f} {r[4]:.6f}" for r in file_rows[lp]]
        lp.write_text("\n".join(lines) + "\n", encoding="utf-8")

    return {
        "semantic_classifier": clip_model_id,
        "semantic_crops_evaluated": crops_evaluated,
        "semantic_files_updated": len(dirty_files),
        "semantic_upgraded": dict(upgraded),
    }


_OCR_SKIP_RE = re.compile(
    r"^(?:跳过|skip)(?:\s*\d+\s*s?|\s*广告|\s*ad)?$|^\d+\s*s?\s*(?:跳过|skip)$|^(?:跳过|skip)\s*\|\s*\d+\s*s?$",
    re.IGNORECASE,
)
_OCR_AD_BADGE_RE = re.compile(
    r"^(?:广告|ad|ads|sponsored|推广|赞助|ad\s*choice|广告详情)$",
    re.IGNORECASE,
)
_OCR_PURCHASE_RE = re.compile(
    r"(?:开通\s*vip|立即开通|升级\s*vip|开通会员|续费|成为会员|去开通|解锁全部|免费试用|限时特惠|立即购买|立即订阅|充值|"
    r"subscribe|free\s*trial|unlock\s*(?:all|pro|vip)|go\s*pro|upgrade\s*(?:now|to\s*pro)|get\s*pro|start\s*trial|"
    r"(?:¥|\$|￥)\s*\d+(?:\.\d+)?(?:/(?:月|年|周|mo|yr|wk))?)",
    re.IGNORECASE,
)
_OCR_PURCHASE_EXCLUDE_RE = re.compile(
    r"(?:取消|暂不|以后再说|不感兴趣|跳过|关闭|cancel|not\s*now|later|restore|manage|terms|privacy)",
    re.IGNORECASE,
)
_OCR_DESTRUCTIVE_RE = re.compile(
    r"^(?:删除|注销|注销账号|清空|清除缓存|移除|退出登录|delete|remove|erase|clear\s*all|sign\s*out|log\s*out)$",
    re.IGNORECASE,
)


def classify_ocr_button_text(text: str, cx: float, cy: float, bw: float, bh: float) -> str | None:
    """Map OCR text inside a detected button box to a rare/safety V2 class (pure, unit-testable)."""
    t = " ".join((text or "").strip().split())
    if not t or len(t) > 26:
        return None
    if cy < 0.055 or bh > 0.14 or bw < 0.015:
        return None
    if _OCR_SKIP_RE.match(t) and cy <= 0.35 and bw <= 0.38:
        return "skip_icon"
    if _OCR_AD_BADGE_RE.match(t) and bw <= 0.28 and bh <= 0.07:
        return "ad_badge"
    if _OCR_DESTRUCTIVE_RE.match(t) and bw <= 0.65:
        return "destructive_icon"
    if len(t) <= 22 and _OCR_PURCHASE_RE.search(t) and not _OCR_PURCHASE_EXCLUDE_RE.search(t):
        return "purchase_cta"
    return None


def _ensure_ocr_helper() -> Path | None:
    swift_src = Path(__file__).resolve().parent / "vision_ocr_batch.swift"
    if not swift_src.exists():
        return None
    bin_path = Path("tools/vision/.local/vision_ocr_batch")
    bin_path.parent.mkdir(parents=True, exist_ok=True)
    if not bin_path.exists() or bin_path.stat().st_mtime < swift_src.stat().st_mtime:
        proc = subprocess.run(
            ["swiftc", "-O", str(swift_src), "-o", str(bin_path)],
            capture_output=True,
            text=True,
        )
        if proc.returncode != 0:
            print(f"WARNING: swiftc failed compiling OCR helper: {proc.stderr[-500:]}", file=sys.stderr)
            return None
    return bin_path


def refine_button_text_with_ocr(dataset_dir: Path) -> dict:
    """Upgrade train/ button_text boxes into skip_icon / ad_badge / purchase_cta / destructive_icon via Apple Vision OCR.

    Never touches labels_gold/{train,val}/ and never touches val/.
    """
    helper = _ensure_ocr_helper()
    if helper is None:
        return {"ocr_skipped": "swift_ocr_helper_unavailable"}

    btn_id = CLASS_TO_ID.get("button_text")
    icon_id = CLASS_TO_ID.get("icon_button")
    if btn_id is None:
        return {"ocr_skipped": "taxonomy_has_no_button_text"}

    split = "train"
    img_dir = dataset_dir / "images" / split
    lbl_dir = dataset_dir / "labels" / split
    if not img_dir.exists() or not lbl_dir.exists():
        return {"ocr_skipped": "missing_train_dir"}

    targets: list[tuple[Path, Path]] = []
    for img_path in sorted(img_dir.iterdir()):
        if not img_path.is_file() or img_path.suffix.lower() not in (".jpg", ".jpeg", ".png"):
            continue
        if has_gold_label(dataset_dir, split, img_path.stem):
            continue
        lbl_path = lbl_dir / f"{img_path.stem}.txt"
        if not lbl_path.exists():
            continue
        targets.append((img_path, lbl_path))

    if not targets:
        return {"ocr_images_scanned": 0, "ocr_files_updated": 0, "ocr_upgraded": {}}

    stdin_payload = "\n".join(str(p[0].resolve()) for p in targets) + "\n"
    proc = subprocess.run([str(helper)], input=stdin_payload, capture_output=True, text=True)
    if proc.returncode != 0:
        return {"ocr_failed": proc.stderr[-500:]}

    ocr_by_path: dict[str, list[dict]] = {}
    for line in proc.stdout.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
            ocr_by_path[row["path"]] = row.get("boxes", [])
        except (json.JSONDecodeError, TypeError, ValueError, AttributeError, KeyError):
            continue

    upgraded: dict[str, int] = {}
    files_updated = 0
    for img_path, lbl_path in targets:
        ocr_boxes = ocr_by_path.get(str(img_path.resolve()), [])
        if not ocr_boxes:
            continue
        rows: list[list[float]] = []
        for raw in lbl_path.read_text(encoding="utf-8").splitlines():
            parts = raw.strip().split()
            if len(parts) == 5:
                rows.append([int(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]), float(parts[4])])
        if not rows:
            continue
        changed = False
        for row in rows:
            cid, cx, cy, bw, bh = int(row[0]), row[1], row[2], row[3], row[4]
            if cid != btn_id and cid != icon_id:
                continue
            bx1, by1, bx2, by2 = cx - bw * 0.5, cy - bh * 0.5, cx + bw * 0.5, cy + bh * 0.5
            matched_texts: list[tuple[float, str]] = []
            for ob in ocr_boxes:
                ox, oy, ow, oh = ob["x"], ob["y"], ob["w"], ob["h"]
                inside = (bx1 <= ox <= bx2) and (by1 <= oy <= by2)
                if not inside:
                    ix1 = max(bx1, ox - ow * 0.5)
                    iy1 = max(by1, oy - oh * 0.5)
                    ix2 = min(bx2, ox + ow * 0.5)
                    iy2 = min(by2, oy + oh * 0.5)
                    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
                    oa = max(1e-6, ow * oh)
                    if inter / oa < 0.45:
                        continue
                matched_texts.append((ox, ob["text"]))
            if not matched_texts:
                continue
            matched_texts.sort(key=lambda t: t[0])
            joined = " ".join(t[1] for t in matched_texts)
            target_cls = classify_ocr_button_text(joined, cx, cy, bw, bh)
            if target_cls is not None and target_cls in CLASS_TO_ID:
                new_cid = CLASS_TO_ID[target_cls]
                if new_cid != cid:
                    row[0] = new_cid
                    upgraded[target_cls] = upgraded.get(target_cls, 0) + 1
                    changed = True
        # Also inject unmatched Apple Vision OCR boxes for compact skip_icon / ad_badge pills
        # that RF-DETR missed completely (e.g. tiny translucent "跳过 3s" or "广告"/"AD" badges).
        for ob in ocr_boxes:
            ox, oy, ow, oh = ob["x"], ob["y"], ob["w"], ob["h"]
            target_cls = classify_ocr_button_text(ob["text"], ox, oy, ow, oh)
            if target_cls not in ("skip_icon", "ad_badge") or target_cls not in CLASS_TO_ID:
                continue
            new_cid = CLASS_TO_ID[target_cls]
            # Pad slightly around text so box covers the surrounding pill/badge border
            pw = min(0.32, ow * 1.25 + 0.012)
            ph = min(0.065, oh * 1.35 + 0.008)
            already = False
            for r in rows:
                if abs(r[1] - ox) < max(0.04, pw * 0.6) and abs(r[2] - oy) < max(0.03, ph * 0.6):
                    if int(r[0]) != new_cid:
                        r[0] = new_cid
                        upgraded[target_cls] = upgraded.get(target_cls, 0) + 1
                        changed = True
                    already = True
                    break
            if not already:
                rows.append([new_cid, ox, oy, pw, ph])
                upgraded[f"{target_cls}_injected"] = upgraded.get(f"{target_cls}_injected", 0) + 1
                changed = True
        if changed:
            files_updated += 1
            out_lines = [f"{int(r[0])} {r[1]:.6f} {r[2]:.6f} {r[3]:.6f} {r[4]:.6f}" for r in rows]
            lbl_path.write_text("\n".join(out_lines) + "\n", encoding="utf-8")

    return {
        "ocr_engine": "apple_vision_vnrecognizetext",
        "ocr_images_scanned": len(targets),
        "ocr_files_updated": files_updated,
        "ocr_upgraded": upgraded,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Teacher distillation pre-labeling with gold-label protection.")
    parser.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset"), help="Dataset directory")
    parser.add_argument("--taxonomy", choices=("v1", "v2"), default="v1", help="Target class taxonomy (default: v1)")
    parser.add_argument("--teacher", choices=("rfdetr", "yolo", "json"), default="rfdetr")
    parser.add_argument("--model-id", default="prithivMLmods/rf-detr-mobile-gui-detection")
    parser.add_argument("--weights", type=Path, help="Path to YOLO .pt teacher when --teacher=yolo")
    parser.add_argument("--teacher-json", type=Path, help="Path to JSON predictions when --teacher=json")
    parser.add_argument("--conf", type=float, default=0.45, help="Minimum teacher confidence (>= 0.45)")
    parser.add_argument("--overwrite", action="store_true", help="Overwrite non-empty teacher labels (never overwrites labels_gold)")
    parser.add_argument("--no-fuse-rules", action="store_true", help="Disable rule-based fusion from shot_meta.json")
    parser.add_argument("--semantic-classify", action="store_true", help="Run Stage-2 CLIP zero-shot crop classification on compact train icons")
    parser.add_argument("--semantic-only", action="store_true", help="Skip Stage-1 detector and only run Stage-2 CLIP crop classification on existing labels")
    parser.add_argument("--clip-model", default="openai/clip-vit-base-patch32", help="HuggingFace CLIP model ID for Stage-2 crop classification")
    parser.add_argument("--semantic-min-prob", type=float, default=0.65)
    parser.add_argument("--semantic-min-margin", type=float, default=0.25)
    parser.add_argument("--ocr-upgrade", action="store_true", help="Upgrade train button_text boxes into skip_icon/ad_badge/purchase_cta/destructive_icon via Apple Vision OCR")
    parser.add_argument("--ocr-only", action="store_true", help="Skip Stage-1 detector and only run Apple Vision OCR text-button upgrade on existing train labels")
    args = parser.parse_args()

    set_active_taxonomy(args.taxonomy)
    ensure_gold_dirs(args.dataset)
    if args.semantic_only or args.ocr_only:
        report: dict = {"teacher": "existing_labels"}
        scores_map: dict = {}
    elif args.teacher == "yolo":
        if not args.weights:
            parser.error("--weights is required when --teacher=yolo")
        report, scores_map = run_yolo_prelabel(args.dataset, args.weights, args.conf, args.overwrite)
    elif args.teacher == "json":
        if not args.teacher_json:
            parser.error("--teacher-json is required when --teacher=json")
        report, scores_map = run_json_prelabel(args.dataset, args.teacher_json, args.conf, args.overwrite)
    else:
        report, scores_map = run_rfdetr_prelabel(args.dataset, args.model_id, args.conf, args.overwrite)

    scores_path = args.dataset / "prelabel_scores.json"
    existing_scores = {}
    if scores_path.exists():
        try:
            existing_scores = json.loads(scores_path.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, json.JSONDecodeError, TypeError, ValueError):
            existing_scores = {}
    existing_scores.update(scores_map)

    if not args.no_fuse_rules and not args.semantic_only and not args.ocr_only:
        rule_stats = fuse_shot_meta_rules(args.dataset, existing_scores)
        report.update(rule_stats)

    if args.semantic_classify or args.semantic_only:
        sem_stats = refine_icon_crops_with_clip(
            args.dataset,
            clip_model_id=args.clip_model,
            min_prob=args.semantic_min_prob,
            min_margin=args.semantic_min_margin,
        )
        report.update(sem_stats)

    if args.ocr_upgrade or args.ocr_only:
        ocr_stats = refine_button_text_with_ocr(args.dataset)
        report.update(ocr_stats)

    scores_path.write_text(json.dumps(existing_scores, indent=2, ensure_ascii=False), encoding="utf-8")

    out_report = args.dataset / "prelabel_report.json"
    out_report.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
