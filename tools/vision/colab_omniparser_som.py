#!/usr/bin/env python3
"""Two-Stage Offline V3 Teacher: OmniParser V2 icon_detect + Qwen2.5-VL-7B Set-of-Mark (SoM).

Stage A (Proposal):
  Runs ``microsoft/OmniParser-v2.0`` (``icon_detect/model.pt``) to detect dense, pixel-accurate
  UI bounding boxes (~0.2s/img on T4), deduplicates proposals, and optionally reports
  class-agnostic proposal recall against ``--gold-dir``.

Stage B (Set-of-Mark Classification):
  Draws numbered markers ``[0]..[N-1]`` on each image and asks ``Qwen/Qwen2.5-VL-7B-Instruct``
  to classify each numbered box ID into Peregrine's 15 V2 classes (or omit non-UI boxes).
  Keeping exact OmniParser coordinates while offloading semantic classification to the VLM
  yields 3-5x faster generation and much higher localization accuracy than raw VLM box drawing.

Pure offline Colab data-pipeline tool: teacher weights/code NEVER enter the iOS app bundle.
"""
from __future__ import annotations

import argparse
import gc
import json
import re
import sys
import time
from pathlib import Path
from typing import Any

try:
    from colab_vlm_teacher import (
        CLASS_TO_ID,
        V2_CLASSES,
        box_iou_xyxy,
        evaluate_predictions,
        read_yolo_file,
        write_yolo_file,
        xyxy_to_yolo,
        yolo_to_xyxy,
    )
except ImportError:
    from tools.vision.colab_vlm_teacher import (
        CLASS_TO_ID,
        V2_CLASSES,
        box_iou_xyxy,
        evaluate_predictions,
        read_yolo_file,
        write_yolo_file,
        xyxy_to_yolo,
        yolo_to_xyxy,
    )

SOM_COLORS: tuple[tuple[int, int, int], ...] = (
    (230, 57, 70),    # red
    (29, 130, 216),   # blue
    (42, 157, 143),   # teal
    (233, 138, 21),   # orange
    (138, 79, 255),   # purple
    (0, 168, 107),    # green
)

SOM_PROMPT_HEADER = (
    "You are an expert iOS mobile UI classifier. Numbered bounding boxes [0], [1], ... are drawn on this screenshot.\n"
    "Classify each numbered box into EXACTLY ONE of these 15 classes (or omit if decorative/non-UI):\n"
    "- button_text: rectangular/pill text buttons\n"
    "- icon_button: general clickable icon buttons (search, share, like, settings, camera, bell, avatar, etc.)\n"
    "- tab_item: bottom tab bar or top segmented tab items\n"
    "- list_card: clickable feed/content cards, thumbnails, or list rows\n"
    "- text_input: text input fields or search bars\n"
    "- toggle_switch: on/off toggle switches\n"
    "- close_icon: explicit dismiss/close 'X' buttons on modals, sheets, or ads ONLY\n"
    "- skip_icon: explicit 'Skip' / '跳过' buttons on splash screens or ads ONLY\n"
    "- back_icon: explicit navigation back arrows '<' or '←' ONLY\n"
    "- more_menu: '...' or hamburger menu icons\n"
    "- play_pause: media play/pause icons\n"
    "- popup_modal: modal dialog / popup overlay containers\n"
    "- ad_badge: explicit 'Ad' / '广告' / 'Sponsored' badges (NOT clickable content)\n"
    "- purchase_cta: explicit subscribe/buy/pay/start-free-trial/VIP upgrade CTA buttons ONLY (NOT ordinary prices)\n"
    "- destructive_icon: explicit delete/trash/logout destructive buttons\n\n"
    "Box positions (id: x%,y%,w%x h%):\n"
)

SOM_PROMPT_FOOTER = (
    "\nReturn ONLY a compact JSON object mapping box id strings to class names, e.g. "
    "{\"0\": \"back_icon\", \"1\": \"button_text\", \"2\": \"close_icon\"}. "
    "Omit boxes that are decorative or not one of the 15 classes."
)


def filter_and_sort_proposals(
    boxes_xyxy: list[tuple[float, float, float, float, float]],
    *,
    max_boxes: int = 45,
    dedup_iou: float = 0.70,
    min_w: float = 0.008,
    min_h: float = 0.006,
) -> list[tuple[float, float, float, float]]:
    """Filter tiny/duplicate normalized ``(x1, y1, x2, y2, score)`` proposals and sort top-to-bottom."""
    sorted_by_score = sorted(boxes_xyxy, key=lambda b: b[4], reverse=True)
    kept: list[tuple[float, float, float, float]] = []
    for x1, y1, x2, y2, _score in sorted_by_score:
        x1, x2 = max(0.0, min(1.0, x1)), max(0.0, min(1.0, x2))
        y1, y2 = max(0.0, min(1.0, y1)), max(0.0, min(1.0, y2))
        if (x2 - x1) < min_w or (y2 - y1) < min_h:
            continue
        if (x2 - x1) > 0.98 and (y2 - y1) > 0.96:
            continue
        cand = (x1, y1, x2, y2)
        if any(box_iou_xyxy(cand, prev) >= dedup_iou for prev in kept):
            continue
        kept.append(cand)
        if len(kept) >= max_boxes:
            break
    # Sort spatially (row bands of 5% height, then left-to-right) so SoM IDs read naturally.
    kept.sort(key=lambda b: (int(b[1] * 20), b[0]))
    return kept


def parse_som_labels(raw_text: str, num_boxes: int) -> dict[int, int]:
    """Parse VLM JSON ``{"0": "close_icon", ...}`` into ``{box_idx: class_id}``."""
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
    parsed: Any = None
    try:
        parsed = json.loads(s)
    except ValueError:
        # Salvage partial JSON if generation hit max_new_tokens mid-object
        out: dict[int, int] = {}
        for m in re.finditer(r'"(\d+)"\s*:\s*"([a-zA-Z_]+)"', s):
            idx = int(m.group(1))
            cid = CLASS_TO_ID.get(m.group(2).strip().lower())
            if 0 <= idx < num_boxes and cid is not None:
                out[idx] = cid
        return out

    if isinstance(parsed, dict) and isinstance(parsed.get("labels"), dict):
        parsed = parsed["labels"]
    if not isinstance(parsed, dict):
        return {}

    out = {}
    for k, v in parsed.items():
        try:
            idx = int(str(k).strip().strip("[]"))
        except ValueError:
            continue
        if not (0 <= idx < num_boxes):
            continue
        cid = CLASS_TO_ID.get(str(v or "").strip().lower())
        if cid is not None:
            out[idx] = cid
    return out


def format_box_hints(proposals: list[tuple[float, float, float, float]]) -> str:
    parts: list[str] = []
    for idx, (x1, y1, x2, y2) in enumerate(proposals):
        cx = int(round(((x1 + x2) / 2.0) * 100))
        cy = int(round(((y1 + y2) / 2.0) * 100))
        bw = max(1, int(round((x2 - x1) * 100)))
        bh = max(1, int(round((y2 - y1) * 100)))
        parts.append(f"{idx}:{cx},{cy},{bw}x{bh}")
    return " ".join(parts)


def draw_som_overlay(image: Any, proposals: list[tuple[float, float, float, float]]) -> Any:
    """Draw numbered Set-of-Mark boxes onto a copy of a PIL RGB image."""
    from PIL import ImageDraw  # type: ignore

    canvas = image.convert("RGB").copy()
    draw = ImageDraw.Draw(canvas)
    w, h = canvas.size
    line_w = max(2, int(round(min(w, h) / 260.0)))
    for idx, (x1, y1, x2, y2) in enumerate(proposals):
        color = SOM_COLORS[idx % len(SOM_COLORS)]
        px1, py1, px2, py2 = int(x1 * w), int(y1 * h), int(x2 * w), int(y2 * h)
        draw.rectangle([px1, py1, px2, py2], outline=color, width=line_w)
        tag = str(idx)
        tw = 7 * len(tag) + 6
        th = 14
        ty1 = max(0, py1 - th) if py1 >= th else py1
        tx1 = max(0, min(w - tw, px1))
        draw.rectangle([tx1, ty1, tx1 + tw, ty1 + th], fill=color)
        draw.text((tx1 + 3, ty1 + 1), tag, fill=(255, 255, 255))
    return canvas


def evaluate_proposal_recall(
    proposals_by_stem: dict[str, list[tuple[float, float, float, float]]],
    gold_dir: Path,
    *,
    iou_thresh: float = 0.50,
) -> dict[str, Any]:
    """Compute class-agnostic proposal recall against Gold Val per class."""
    n_cls = len(V2_CLASSES)
    hit = [0] * n_cls
    total = [0] * n_cls
    gold_files = sorted(gold_dir.glob("*.txt"))
    for gf in gold_files:
        props = proposals_by_stem.get(gf.stem, [])
        for c, cx, cy, w, h in read_yolo_file(gf):
            if not (0 <= c < n_cls):
                continue
            total[c] += 1
            gb = yolo_to_xyxy(cx, cy, w, h)
            if any(box_iou_xyxy(pb, gb) >= iou_thresh for pb in props):
                hit[c] += 1
    per_class = {
        cname: {
            "hit": hit[c],
            "gt": total[c],
            "recall": round(hit[c] / total[c], 4) if total[c] > 0 else 0.0,
        }
        for c, cname in enumerate(V2_CLASSES)
        if total[c] > 0
    }
    tot_gt = sum(total)
    tot_hit = sum(hit)
    return {
        "eval_images": len(gold_files),
        "iou_thresh": iou_thresh,
        "overall_recall": round(tot_hit / max(1, tot_gt), 4),
        "overall_hit": tot_hit,
        "overall_gt": tot_gt,
        "per_class": per_class,
    }


def run_omniparser_proposals(
    images_dir: Path,
    proposals_cache: Path,
    *,
    conf: float = 0.10,
    iou: float = 0.50,
    imgsz: int = 640,
    max_boxes: int = 45,
    limit: int = 0,
) -> dict[str, list[tuple[float, float, float, float]]]:
    """Stage A: Run OmniParser V2 icon_detect across images_dir and cache proposals JSON."""
    if proposals_cache.is_file():
        cached = json.loads(proposals_cache.read_text(encoding="utf-8"))
        print(f"[stage-a] Loaded cached proposals for {len(cached)} images from {proposals_cache}", flush=True)
        return {k: [tuple(b) for b in v] for k, v in cached.items()}

    import torch  # type: ignore
    from huggingface_hub import hf_hub_download  # type: ignore
    from ultralytics import YOLO  # type: ignore

    weights_path = hf_hub_download(repo_id="microsoft/OmniParser-v2.0", filename="icon_detect/model.pt")
    print(f"[stage-a] Loading OmniParser V2 icon_detect from {weights_path}...", flush=True)
    yolo = YOLO(weights_path)

    imgs = sorted(p for p in images_dir.iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png"))
    if limit > 0:
        imgs = imgs[:limit]

    t0 = time.monotonic()
    proposals_by_stem: dict[str, list[tuple[float, float, float, float]]] = {}
    for idx, img_p in enumerate(imgs, 1):
        res = yolo.predict(str(img_p), conf=conf, iou=iou, imgsz=imgsz, verbose=False)[0]
        raw_boxes: list[tuple[float, float, float, float, float]] = []
        if res.boxes is not None and len(res.boxes) > 0:
            xyxyn = res.boxes.xyxyn.detach().cpu().tolist()
            confs = res.boxes.conf.detach().cpu().tolist()
            for (x1, y1, x2, y2), sc in zip(xyxyn, confs):
                raw_boxes.append((float(x1), float(y1), float(x2), float(y2), float(sc)))
        proposals_by_stem[img_p.stem] = filter_and_sort_proposals(raw_boxes, max_boxes=max_boxes)
        if idx % 20 == 0 or idx == len(imgs):
            print(f"  [stage-a {idx}/{len(imgs)}] {img_p.name} -> {len(proposals_by_stem[img_p.stem])} proposals ({time.monotonic() - t0:.1f}s)", flush=True)

    proposals_cache.parent.mkdir(parents=True, exist_ok=True)
    proposals_cache.write_text(json.dumps(proposals_by_stem), encoding="utf-8")

    # Free VRAM before loading Qwen2.5-VL-7B
    del yolo
    gc.collect()
    if torch.cuda.is_available():
        torch.cuda.empty_cache()
    return proposals_by_stem


def run_som_classification(
    images_dir: Path,
    proposals_by_stem: dict[str, list[tuple[float, float, float, float]]],
    out_dir: Path,
    *,
    model_id: str = "Qwen/Qwen2.5-VL-7B-Instruct",
    load_in_4bit: bool = True,
    max_new_tokens: int = 512,
    resume: bool = True,
    limit: int = 0,
) -> int:
    """Stage B: Classify numbered OmniParser proposals using Qwen2.5-VL-7B Set-of-Mark."""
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
    print(f"[stage-b] Loading {model_id} (4bit={load_in_4bit}, dtype={compute_dtype})...", flush=True)
    kwargs: dict[str, Any] = {"device_map": "auto", "torch_dtype": compute_dtype}
    if load_in_4bit:
        from transformers import BitsAndBytesConfig  # type: ignore
        kwargs["quantization_config"] = BitsAndBytesConfig(load_in_4bit=True, bnb_4bit_compute_dtype=compute_dtype)
    model = Qwen2_5_VLForConditionalGeneration.from_pretrained(model_id, **kwargs).eval()
    processor = AutoProcessor.from_pretrained(model_id, min_pixels=256 * 28 * 28, max_pixels=512 * 28 * 28)

    t0 = time.monotonic()
    done = 0
    for idx, img_p in enumerate(imgs, 1):
        out_txt = out_dir / f"{img_p.stem}.txt"
        if resume and out_txt.is_file():
            done += 1
            continue
        proposals = proposals_by_stem.get(img_p.stem, [])
        if not proposals:
            write_yolo_file(out_txt, [])
            done += 1
            continue
        with Image.open(img_p) as im:
            som_img = draw_som_overlay(im, proposals)
            prompt = SOM_PROMPT_HEADER + format_box_hints(proposals) + SOM_PROMPT_FOOTER
            messages = [{
                "role": "user",
                "content": [
                    {"type": "image", "image": som_img},
                    {"type": "text", "text": prompt},
                ],
            }]
            text_prompt = processor.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)
            inputs = processor(text=[text_prompt], images=[som_img], padding=True, return_tensors="pt").to(model.device)
            with torch.inference_mode():
                gen_ids = model.generate(**inputs, max_new_tokens=max_new_tokens, do_sample=False)
            trimmed = [g[len(i):] for i, g in zip(inputs.input_ids, gen_ids)]
            decoded = processor.batch_decode(trimmed, skip_special_tokens=True)[0]
            label_map = parse_som_labels(decoded, len(proposals))
            rows: list[tuple[int, float, float, float, float]] = []
            for box_idx, cid in sorted(label_map.items()):
                cx, cy, bw, bh = xyxy_to_yolo(*proposals[box_idx])
                rows.append((cid, cx, cy, bw, bh))
            write_yolo_file(out_txt, rows)
            done += 1
            if idx % 10 == 0 or idx == len(imgs):
                dt = time.monotonic() - t0
                print(f"  [stage-b {idx}/{len(imgs)}] {img_p.name} -> {len(rows)}/{len(proposals)} labeled ({dt:.1f}s)", flush=True)
    return done


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--images-dir", type=Path, required=True)
    ap.add_argument("--gold-dir", type=Path, default=None)
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--model", default="Qwen/Qwen2.5-VL-7B-Instruct")
    ap.add_argument("--load-in-4bit", action="store_true")
    ap.add_argument("--conf", type=float, default=0.10)
    ap.add_argument("--max-boxes", type=int, default=45)
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--no-resume", action="store_true")
    ap.add_argument("--proposals-only", action="store_true")
    args = ap.parse_args(argv)

    if not args.images_dir.is_dir():
        print("--images-dir must be an existing directory", file=sys.stderr)
        return 2

    args.out_dir.mkdir(parents=True, exist_ok=True)
    proposals_cache = args.out_dir / "proposals.json"
    proposals_by_stem = run_omniparser_proposals(
        args.images_dir,
        proposals_cache,
        conf=args.conf,
        max_boxes=args.max_boxes,
        limit=args.limit,
    )

    prop_recall: dict[str, Any] | None = None
    if args.gold_dir and args.gold_dir.is_dir():
        prop_recall = evaluate_proposal_recall(proposals_by_stem, args.gold_dir)
        print("[stage-a] Proposal recall vs Gold Val:", json.dumps(prop_recall, indent=2), flush=True)

    if args.proposals_only:
        return 0

    run_som_classification(
        args.images_dir,
        proposals_by_stem,
        args.out_dir,
        model_id=args.model,
        load_in_4bit=args.load_in_4bit,
        resume=not args.no_resume,
        limit=args.limit,
    )

    if args.gold_dir and args.gold_dir.is_dir():
        metrics = evaluate_predictions(args.out_dir, args.gold_dir)
        summary = {"proposal_recall": prop_recall, "som_metrics": metrics}
        (args.out_dir / "som_eval_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
        print("[stage-c] Final OmniParser+SoM metrics:", json.dumps(metrics, indent=2), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
