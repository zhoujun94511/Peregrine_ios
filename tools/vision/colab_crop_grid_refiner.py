#!/usr/bin/env python3
"""Stage-1/Stage-2 V3 Offline Teacher: RF-DETR Base Boxes + Qwen2.5-VL-7B Zoomed Crop-Grid Refiner.

Why this beats full-screen VLM detection and OmniParser V2 on iOS mobile UI:
  - RF-DETR already achieves ~98.6% class-agnostic proposal recall on iOS Gold Val (100% on
    button_text/icon_button/tab_item/list_card/popup_modal/play_pause, 93% on skip_icon,
    88% on ad_badge, 63% on close_icon), but tags rare/safety icons as generic ``icon_button``
    or ``button_text``.
  - Full-screen VLMs struggle with small 24px icons when resized to 512px.
  - Cropping each generic ``icon_button`` / ``button_text`` with 1.8x context padding into a
    high-resolution numbered contact grid (e.g. 4x4 of 144x144 tiles = 576x576) lets
    ``Qwen/Qwen2.5-VL-7B-Instruct`` inspect every tiny ``X``, ``<``, ``...``, ``Skip``,
    ``Ad``, ``Subscribe`` icon at crisp resolution while preserving RF-DETR's pixel-exact boxes.

Pure offline Colab data-pipeline tool: teacher weights NEVER enter the iOS app bundle.
"""
from __future__ import annotations

import argparse
import json
import math
import re
import sys
import time
from pathlib import Path
from typing import Any

try:
    from colab_vlm_teacher import (
        CLASS_TO_ID,
        evaluate_predictions,
        read_yolo_file,
        write_yolo_file,
        yolo_to_xyxy,
    )
except ImportError:
    from tools.vision.colab_vlm_teacher import (
        CLASS_TO_ID,
        evaluate_predictions,
        read_yolo_file,
        write_yolo_file,
        yolo_to_xyxy,
    )

UPGRADE_CLASSES: tuple[str, ...] = (
    "close_icon",
    "skip_icon",
    "back_icon",
    "more_menu",
    "play_pause",
    "ad_badge",
    "purchase_cta",
    "destructive_icon",
)
UPGRADE_CLASS_TO_ID = {name: CLASS_TO_ID[name] for name in UPGRADE_CLASSES}
ICON_ONLY_CLASS_IDS = {
    CLASS_TO_ID["close_icon"],
    CLASS_TO_ID["back_icon"],
    CLASS_TO_ID["more_menu"],
    CLASS_TO_ID["play_pause"],
    CLASS_TO_ID["destructive_icon"],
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


def classify_ocr_text(text: str, cx: float, cy: float, bw: float, bh: float) -> int | None:
    """Deterministic OCR upgrade matching prelabel_dataset.classify_ocr_button_text."""
    t = " ".join((text or "").strip().split())
    if not t or len(t) > 26:
        return None
    if cy < 0.055 or bh > 0.14 or bw < 0.015:
        return None
    if _OCR_SKIP_RE.match(t) and cy <= 0.35 and bw <= 0.38:
        return CLASS_TO_ID["skip_icon"]
    if _OCR_AD_BADGE_RE.match(t) and bw <= 0.28 and bh <= 0.07:
        return CLASS_TO_ID["ad_badge"]
    if _OCR_DESTRUCTIVE_RE.match(t) and bw <= 0.65:
        return CLASS_TO_ID["destructive_icon"]
    if len(t) <= 22 and _OCR_PURCHASE_RE.search(t) and not _OCR_PURCHASE_EXCLUDE_RE.search(t):
        return CLASS_TO_ID["purchase_cta"]
    return None


def apply_rapidocr_fusion(
    images_dir: Path,
    in_labels_dir: Path,
    base_labels_dir: Path,
    out_dir: Path,
    *,
    limit: int = 0,
) -> dict[str, int]:
    """Fuse RapidOCR text detection into VLM-refined labels (upgrades ad_badge/skip_icon/purchase_cta & prunes skip FPs)."""
    import numpy as np  # type: ignore
    from PIL import Image  # type: ignore
    from rapidocr_onnxruntime import RapidOCR  # type: ignore

    ocr = RapidOCR()
    out_dir.mkdir(parents=True, exist_ok=True)
    imgs = sorted(p for p in images_dir.iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png"))
    if limit > 0:
        imgs = imgs[:limit]

    stats = {"images": 0, "ocr_upgrades": 0, "skip_fp_pruned": 0}
    t0 = time.monotonic()
    for idx, img_p in enumerate(imgs, 1):
        rows = read_yolo_file(in_labels_dir / f"{img_p.stem}.txt")
        base_rows = read_yolo_file(base_labels_dir / f"{img_p.stem}.txt")
        if not rows:
            write_yolo_file(out_dir / f"{img_p.stem}.txt", [])
            continue
        with Image.open(img_p) as im:
            rgb = im.convert("RGB")
            iw, ih = rgb.size
            arr = np.asarray(rgb)
        res, _ = ocr(arr)
        ocr_boxes: list[tuple[tuple[float, float, float, float], str]] = []
        if res:
            for item in res:
                poly, txt = item[0], str(item[1] or "")
                xs = [pt[0] / max(1, iw) for pt in poly]
                ys = [pt[1] / max(1, ih) for pt in poly]
                ocr_boxes.append(((min(xs), min(ys), max(xs), max(ys)), txt))

        out_rows: list[tuple[int, float, float, float, float]] = []
        for ri, (cid, cx, cy, bw, bh) in enumerate(rows):
            bx1, by1, bx2, by2 = yolo_to_xyxy(cx, cy, bw, bh)
            # Collect OCR tokens whose center falls inside this box (with slight 0.008 margin)
            matched_texts: list[str] = []
            for (ox1, oy1, ox2, oy2), txt in ocr_boxes:
                ocx, ocy = (ox1 + ox2) / 2.0, (oy1 + oy2) / 2.0
                if (bx1 - 0.008) <= ocx <= (bx2 + 0.008) and (by1 - 0.008) <= ocy <= (by2 + 0.008):
                    matched_texts.append(txt)
            joined = " ".join(matched_texts).strip()

            new_cid = cid
            if joined:
                ocr_cid = classify_ocr_text(joined, cx, cy, bw, bh)
                if ocr_cid is not None and cid in (0, 1, 7, 12, 13, 14):
                    if ocr_cid != cid:
                        stats["ocr_upgrades"] += 1
                    new_cid = ocr_cid
                elif cid == CLASS_TO_ID["skip_icon"]:
                    # VLM predicted skip_icon, but OCR read non-skip text -> revert to base class!
                    base_cid = base_rows[ri][0] if ri < len(base_rows) else 0
                    new_cid = base_cid
                    stats["skip_fp_pruned"] += 1
            out_rows.append((new_cid, cx, cy, bw, bh))

        write_yolo_file(out_dir / f"{img_p.stem}.txt", out_rows)
        stats["images"] += 1
        if idx % 20 == 0 or idx == len(imgs):
            print(f"  [ocr-fuse {idx}/{len(imgs)}] upgrades={stats['ocr_upgrades']} skip_pruned={stats['skip_fp_pruned']} ({time.monotonic() - t0:.1f}s)", flush=True)
    return stats

VERIFY_QUESTIONS: dict[int, str] = {
    CLASS_TO_ID["close_icon"]: (
        "Look ONLY inside the red box. Is this specifically an explicit 'X' or '×' close/dismiss button "
        "(and NOT a '+', checkmark, arrow, search, share, avatar, or ordinary text)? Answer ONLY YES or NO."
    ),
    CLASS_TO_ID["skip_icon"]: (
        "Look ONLY inside the red box. Does it explicitly say 'Skip' or '跳过' (such as a splash/ad skip button)? "
        "Answer ONLY YES or NO."
    ),
    CLASS_TO_ID["back_icon"]: (
        "Look ONLY inside the red box. Is this specifically a left-pointing navigation back arrow ('<' or '←') "
        "(and NOT a right arrow '>', down arrow, share, or close 'X')? Answer ONLY YES or NO."
    ),
    CLASS_TO_ID["more_menu"]: (
        "Look ONLY inside the red box. Is this a 'more' or menu icon such as three dots ('...' / '•••' / '⋮'), "
        "two dots, or three horizontal menu lines ('☰')? Answer ONLY YES or NO."
    ),
    CLASS_TO_ID["play_pause"]: (
        "Look ONLY inside the red box. Is this specifically a media play triangle ('▶') or pause bars ('⏸') icon? "
        "Answer ONLY YES or NO."
    ),
    CLASS_TO_ID["ad_badge"]: (
        "Look ONLY inside the red box. Is this specifically a small 'Ad', '广告', 'Sponsored', or '赞助' badge? "
        "Answer ONLY YES or NO."
    ),
    CLASS_TO_ID["purchase_cta"]: (
        "Look ONLY inside the red box. Is this specifically a Subscribe, Buy, Pay, Start Free Trial, or VIP/Pro upgrade "
        "CTA button (and NOT an ordinary product price or item card)? Answer ONLY YES or NO."
    ),
    CLASS_TO_ID["destructive_icon"]: (
        "Look ONLY inside the red box. Is this specifically a trash-can, delete, or logout destructive button? "
        "Answer ONLY YES or NO."
    ),
}

CROP_GRID_PROMPT = (
    "You are an expert iOS mobile UI icon auditor. Each numbered tile [0], [1], ... shows a zoomed-in "
    "crop of a UI element (the exact target box is outlined in red).\n"
    "Most tiles are ordinary buttons/icons and MUST BE OMITTED.\n"
    "Output ONLY tiles that are UNMISTAKABLY one of these 8 specific classes:\n"
    "- close_icon: explicit 'X' / '×' close or dismiss button (NOT '+', NOT a letter X in a word)\n"
    "- skip_icon: explicit 'Skip' / '跳过' button (including countdown like '3s 跳过')\n"
    "- back_icon: explicit left-pointing back arrow '<' or '←' (NOT right arrow '>', NOT share/download)\n"
    "- more_menu: explicit three-dots '...' / '⋮' or hamburger '☰' menu icon\n"
    "- play_pause: explicit media play triangle '▶' or pause bars '⏸'\n"
    "- ad_badge: explicit small 'Ad' / '广告' / 'Sponsored' / '赞助' badge\n"
    "- purchase_cta: explicit Subscribe / Buy / Pay / Start Free Trial / VIP / Pro upgrade CTA button "
    "(NOT ordinary product prices or shopping items)\n"
    "- destructive_icon: explicit trash-can / delete / logout button\n\n"
    "Return ONLY a compact JSON object mapping matching tile IDs to class names, e.g. "
    "{\"2\": \"back_icon\", \"5\": \"close_icon\"}. If none match, return {}."
)


def parse_crop_grid_response(raw_text: str, num_tiles: int) -> dict[int, int]:
    """Parse VLM JSON ``{"2": "close_icon", ...}`` restricted to ``UPGRADE_CLASSES``."""
    s = str(raw_text or "").strip()
    if not s:
        return {}
    m_fence = re.search(r"```(?:json)?\s*(\{.*?\})\s*```", s, flags=re.DOTALL)
    if m_fence:
        s = m_fence.group(1)
    else:
        m_obj = re.search(r"(\{.*\})", s, flags=re.DOTALL)
        if m_obj:
            s = m_obj.group(1)

    out: dict[int, int] = {}
    try:
        parsed = json.loads(s)
    except ValueError:
        for m in re.finditer(r'"(\d+)"\s*:\s*"([a-zA-Z_]+)"', s):
            idx = int(m.group(1))
            cid = UPGRADE_CLASS_TO_ID.get(m.group(2).strip().lower())
            if 0 <= idx < num_tiles and cid is not None:
                out[idx] = cid
        return out

    if isinstance(parsed, dict) and isinstance(parsed.get("labels"), dict):
        parsed = parsed["labels"]
    if not isinstance(parsed, dict):
        return {}
    for k, v in parsed.items():
        try:
            idx = int(str(k).strip().strip("[]"))
        except ValueError:
            continue
        if not (0 <= idx < num_tiles):
            continue
        cid = UPGRADE_CLASS_TO_ID.get(str(v or "").strip().lower())
        if cid is not None:
            out[idx] = cid
    return out


def build_crop_grid(
    image: Any,
    boxes_xyxy: list[tuple[float, float, float, float]],
    *,
    tile_size: int = 144,
    cols: int = 4,
    context_scale: float = 1.8,
) -> Any:
    """Build a crisp numbered contact grid of zoomed context crops with red target outlines."""
    from PIL import Image, ImageDraw  # type: ignore

    im = image.convert("RGB")
    iw, ih = im.size
    header_h = 18
    cell_h = tile_size + header_h
    n = len(boxes_xyxy)
    rows = max(1, math.ceil(n / cols))
    grid = Image.new("RGB", (cols * tile_size, rows * cell_h), (24, 24, 28))
    draw = ImageDraw.Draw(grid)

    for idx, (x1, y1, x2, y2) in enumerate(boxes_xyxy):
        px1, py1, px2, py2 = x1 * iw, y1 * ih, x2 * iw, y2 * ih
        bw, bh = max(8.0, px2 - px1), max(8.0, py2 - py1)
        cx, cy = (px1 + px2) / 2.0, (py1 + py2) / 2.0
        # Square-ish context window so small icons stay sharp and wide buttons remain legible
        side = max(bw, bh) * context_scale
        half_w = max(bw * 0.65, side * 0.5)
        half_h = max(bh * 0.65, side * 0.5)
        # Keep aspect ratio <= 2.2 so text buttons aren't squashed
        if half_w > half_h * 2.2:
            half_h = half_w / 2.2
        elif half_h > half_w * 2.2:
            half_w = half_h / 2.2

        cx1 = max(0, int(round(cx - half_w)))
        cy1 = max(0, int(round(cy - half_h)))
        cx2 = min(iw, int(round(cx + half_w)))
        cy2 = min(ih, int(round(cy + half_h)))
        if cx2 <= cx1 + 2 or cy2 <= cy1 + 2:
            continue

        crop = im.crop((cx1, cy1, cx2, cy2))
        cw, ch = crop.size
        scale = min((tile_size - 4) / max(1, cw), (tile_size - 4) / max(1, ch))
        nw, nh = max(1, int(round(cw * scale))), max(1, int(round(ch * scale)))
        resized = crop.resize((nw, nh), Image.Resampling.BICUBIC)

        r, c = divmod(idx, cols)
        ox = c * tile_size
        oy = r * cell_h
        # Header bar with tile index
        draw.rectangle([ox, oy, ox + tile_size - 1, oy + header_h - 1], fill=(40, 44, 52))
        draw.text((ox + 6, oy + 3), f"[{idx}]", fill=(255, 255, 255))

        # Paste centered resized crop
        px = ox + (tile_size - nw) // 2
        py = oy + header_h + (tile_size - nh) // 2
        grid.paste(resized, (px, py))

        # Draw red outline around exact target box inside the tile
        tx1 = px + int(round((px1 - cx1) * scale))
        ty1 = py + int(round((py1 - cy1) * scale))
        tx2 = px + int(round((px2 - cx1) * scale))
        ty2 = py + int(round((py2 - cy1) * scale))
        draw.rectangle([tx1, ty1, tx2, ty2], outline=(255, 59, 48), width=2)
        draw.rectangle([ox, oy, ox + tile_size - 1, oy + cell_h - 1], outline=(70, 75, 85), width=1)
    return grid


def build_single_crop(
    image: Any,
    box_xyxy: tuple[float, float, float, float],
    *,
    out_size: int = 224,
    context_scale: float = 2.0,
) -> Any:
    """Build a single high-res zoomed context crop with red outline around the exact target box."""
    from PIL import Image, ImageDraw  # type: ignore

    im = image.convert("RGB")
    iw, ih = im.size
    x1, y1, x2, y2 = box_xyxy
    px1, py1, px2, py2 = x1 * iw, y1 * ih, x2 * iw, y2 * ih
    bw, bh = max(8.0, px2 - px1), max(8.0, py2 - py1)
    cx, cy = (px1 + px2) / 2.0, (py1 + py2) / 2.0
    side = max(bw, bh) * context_scale
    half_w = max(bw * 0.70, side * 0.5)
    half_h = max(bh * 0.70, side * 0.5)
    if half_w > half_h * 2.2:
        half_h = half_w / 2.2
    elif half_h > half_w * 2.2:
        half_w = half_h / 2.2

    cx1 = max(0, int(round(cx - half_w)))
    cy1 = max(0, int(round(cy - half_h)))
    cx2 = min(iw, int(round(cx + half_w)))
    cy2 = min(ih, int(round(cy + half_h)))
    crop = im.crop((cx1, cy1, max(cx1 + 2, cx2), max(cy1 + 2, cy2)))
    cw, ch = crop.size
    scale = min((out_size - 8) / max(1, cw), (out_size - 8) / max(1, ch))
    nw, nh = max(1, int(round(cw * scale))), max(1, int(round(ch * scale)))
    resized = crop.resize((nw, nh), Image.Resampling.BICUBIC)
    canvas = Image.new("RGB", (out_size, out_size), (24, 24, 28))
    px = (out_size - nw) // 2
    py = (out_size - nh) // 2
    canvas.paste(resized, (px, py))
    draw = ImageDraw.Draw(canvas)
    tx1 = px + int(round((px1 - cx1) * scale))
    ty1 = py + int(round((py1 - cy1) * scale))
    tx2 = px + int(round((px2 - cx1) * scale))
    ty2 = py + int(round((py2 - cy1) * scale))
    draw.rectangle([tx1, ty1, tx2, ty2], outline=(255, 59, 48), width=3)
    return canvas


def is_geometry_compatible(old_cid: int, new_cid: int, bw: float, bh: float) -> bool:
    """Reject impossible upgrades (e.g. wide button_text upgraded to close_icon/more_menu)."""
    if new_cid in ICON_ONLY_CLASS_IDS:
        if old_cid != 1:
            return False
        if bw > 0.28 or bh > 0.18:
            return False
    return True


def parse_yes_no(raw_text: str) -> bool:
    s = str(raw_text or "").strip().upper()
    return s.startswith("YES")


def select_candidate_indices(
    rows: list[tuple[int, float, float, float, float]],
    *,
    include_button_text: bool = True,
) -> list[int]:
    """Return row indices of generic ``icon_button`` (and optionally ``button_text``) boxes."""
    out: list[int] = []
    for i, (cid, _cx, _cy, _w, _h) in enumerate(rows):
        if cid == 1:  # icon_button
            out.append(i)
        elif include_button_text and cid == 0:  # button_text
            out.append(i)
    return out


def run_crop_grid_refinement(
    images_dir: Path,
    base_labels_dir: Path,
    out_dir: Path,
    *,
    model_id: str = "Qwen/Qwen2.5-VL-7B-Instruct",
    load_in_4bit: bool = True,
    max_tiles_per_grid: int = 16,
    max_new_tokens: int = 256,
    verify_crops: bool = True,
    verify_only_from: Path | None = None,
    audit_existing_rare: bool = False,
    resume: bool = True,
    limit: int = 0,
) -> int:
    """Refine base RF-DETR labels using Qwen2.5-VL-7B zoomed crop-grid + single-crop YES/NO verification."""
    import torch  # type: ignore
    from PIL import Image  # type: ignore
    from transformers import AutoProcessor, Qwen2_5_VLForConditionalGeneration  # type: ignore

    out_dir.mkdir(parents=True, exist_ok=True)
    imgs = sorted(p for p in images_dir.iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png"))
    if limit > 0:
        imgs = imgs[:limit]

    has_cuda = torch.cuda.is_available()
    has_bf16 = has_cuda and torch.cuda.get_device_capability(0)[0] >= 8
    compute_dtype = torch.bfloat16 if has_bf16 else (torch.float16 if has_cuda else torch.float32)
    print(f"[crop-grid] Loading {model_id} (4bit={load_in_4bit}, dtype={compute_dtype}, verify={verify_crops})...", flush=True)
    kwargs: dict[str, Any] = {"device_map": "auto", "torch_dtype": compute_dtype}
    if load_in_4bit:
        from transformers import BitsAndBytesConfig  # type: ignore
        kwargs["quantization_config"] = BitsAndBytesConfig(load_in_4bit=True, bnb_4bit_compute_dtype=compute_dtype)
    model = Qwen2_5_VLForConditionalGeneration.from_pretrained(model_id, **kwargs).eval()
    processor = AutoProcessor.from_pretrained(model_id, min_pixels=256 * 28 * 28, max_pixels=640 * 28 * 28)

    def _ask_vlm(pil_img: Any, prompt: str, max_toks: int) -> str:
        messages = [{
            "role": "user",
            "content": [
                {"type": "image", "image": pil_img},
                {"type": "text", "text": prompt},
            ],
        }]
        text_prompt = processor.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)
        inputs = processor(text=[text_prompt], images=[pil_img], padding=True, return_tensors="pt").to(model.device)
        with torch.inference_mode():
            gen_ids = model.generate(**inputs, max_new_tokens=max_toks, do_sample=False)
        trimmed = [g[len(i):] for i, g in zip(inputs.input_ids, gen_ids)]
        return processor.batch_decode(trimmed, skip_special_tokens=True)[0]

    t0 = time.monotonic()
    done = 0
    total_proposed = 0
    total_kept = 0
    for idx, img_p in enumerate(imgs, 1):
        out_txt = out_dir / f"{img_p.stem}.txt"
        if resume and out_txt.is_file():
            done += 1
            continue
        base_rows = read_yolo_file(base_labels_dir / f"{img_p.stem}.txt")
        if not base_rows:
            write_yolo_file(out_txt, [])
            done += 1
            continue

        updated = list(base_rows)
        proposals: list[tuple[int, int]] = []  # (row_i, proposed_cid)
        with Image.open(img_p) as im:
            im_rgb = im.convert("RGB")
            if verify_only_from is not None:
                pass1_rows = read_yolo_file(verify_only_from / f"{img_p.stem}.txt")
                for row_i, (b_row, p_row) in enumerate(zip(base_rows, pass1_rows)):
                    if p_row[0] != b_row[0] and p_row[0] in VERIFY_QUESTIONS:
                        if is_geometry_compatible(b_row[0], p_row[0], b_row[3], b_row[4]):
                            proposals.append((row_i, p_row[0]))
            else:
                cand_indices = select_candidate_indices(base_rows, include_button_text=True)
                for start in range(0, len(cand_indices), max_tiles_per_grid):
                    chunk_idx = cand_indices[start : start + max_tiles_per_grid]
                    chunk_boxes = [yolo_to_xyxy(*base_rows[ri][1:]) for ri in chunk_idx]
                    grid_img = build_crop_grid(im_rgb, chunk_boxes, tile_size=144, cols=4)
                    decoded = _ask_vlm(grid_img, CROP_GRID_PROMPT, max_new_tokens)
                    upgrades = parse_crop_grid_response(decoded, len(chunk_idx))
                    for tile_i, new_cid in upgrades.items():
                        row_i = chunk_idx[tile_i]
                        old_cid, _cx, _cy, bw, bh = base_rows[row_i]
                        if is_geometry_compatible(old_cid, new_cid, bw, bh):
                            proposals.append((row_i, new_cid))

            total_proposed += len(proposals)
            img_kept = 0
            for row_i, new_cid in proposals:
                _old_cid, cx, cy, bw, bh = base_rows[row_i]
                if verify_crops:
                    q = VERIFY_QUESTIONS.get(new_cid)
                    if q:
                        single_crop = build_single_crop(im_rgb, yolo_to_xyxy(cx, cy, bw, bh), out_size=224)
                        ans = _ask_vlm(single_crop, q, 4)
                        if not parse_yes_no(ans):
                            continue
                updated[row_i] = (new_cid, cx, cy, bw, bh)
                img_kept += 1

            # Optional: audit pre-existing noisy rare/safety boxes (e.g. old purchase_cta / close_icon / ad_badge)
            if audit_existing_rare and verify_crops:
                audit_cids = {
                    CLASS_TO_ID["purchase_cta"],
                    CLASS_TO_ID["close_icon"],
                    CLASS_TO_ID["ad_badge"],
                    CLASS_TO_ID["destructive_icon"],
                }
                for row_i, (orig_cid, cx, cy, bw, bh) in enumerate(base_rows):
                    if orig_cid not in audit_cids:
                        continue
                    q = VERIFY_QUESTIONS.get(orig_cid)
                    if not q:
                        continue
                    single_crop = build_single_crop(im_rgb, yolo_to_xyxy(cx, cy, bw, bh), out_size=224)
                    ans = _ask_vlm(single_crop, q, 4)
                    if not parse_yes_no(ans):
                        fallback_cid = 0 if orig_cid == CLASS_TO_ID["purchase_cta"] else 1
                        updated[row_i] = (fallback_cid, cx, cy, bw, bh)

        total_kept += img_kept
        write_yolo_file(out_txt, updated)
        done += 1
        if idx % 10 == 0 or idx == len(imgs):
            dt = time.monotonic() - t0
            print(
                f"  [crop-grid {idx}/{len(imgs)}] {img_p.name}: kept {img_kept}/{len(proposals)} "
                f"(cum={total_kept}/{total_proposed}, {dt:.1f}s)",
                flush=True,
            )
    return done


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--images-dir", type=Path, required=True)
    ap.add_argument("--base-labels-dir", type=Path, required=True)
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--gold-dir", type=Path, default=None)
    ap.add_argument("--model", default="Qwen/Qwen2.5-VL-7B-Instruct")
    ap.add_argument("--load-in-4bit", action="store_true")
    ap.add_argument("--no-verify-crops", action="store_true")
    ap.add_argument("--verify-only-from", type=Path, default=None)
    ap.add_argument("--audit-existing-rare", action="store_true", help="Also YES/NO-audit pre-existing purchase_cta/close_icon/ad_badge/destructive_icon boxes in base labels")
    ap.add_argument("--ocr-fuse-from", type=Path, default=None)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--no-resume", action="store_true")
    args = ap.parse_args(argv)

    if not args.images_dir.is_dir() or not args.base_labels_dir.is_dir():
        print("--images-dir and --base-labels-dir must be existing directories", file=sys.stderr)
        return 2

    if args.ocr_fuse_from is not None:
        stats = apply_rapidocr_fusion(
            args.images_dir,
            args.ocr_fuse_from,
            args.base_labels_dir,
            args.out_dir,
            limit=args.limit,
        )
        print("[ocr-fuse] Stats:", json.dumps(stats), flush=True)
    else:
        run_crop_grid_refinement(
            args.images_dir,
            args.base_labels_dir,
            args.out_dir,
            model_id=args.model,
            load_in_4bit=args.load_in_4bit,
            verify_crops=not args.no_verify_crops,
            verify_only_from=args.verify_only_from,
            audit_existing_rare=args.audit_existing_rare,
            resume=not args.no_resume,
            limit=args.limit,
        )

    if args.gold_dir and args.gold_dir.is_dir():
        metrics = evaluate_predictions(args.out_dir, args.gold_dir)
        (args.out_dir / "crop_grid_eval_summary.json").write_text(json.dumps(metrics, indent=2), encoding="utf-8")
        print("[crop-grid] Final metrics vs Gold Val:", json.dumps(metrics, indent=2), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
