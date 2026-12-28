#!/usr/bin/env python3
"""Colab/GPU VLM Teacher Benchmarking, Auto-Labeling & Dual-Teacher Consensus for Peregrine V3.

Runs open-weight multimodal UI grounding teachers (e.g. ``Qwen/Qwen2.5-VL-7B-Instruct`` or
``ByteDance-Seed/UI-TARS-1.5-7B``) on a Linux CUDA GPU (such as Google Colab L4 24GB / A100)
to:
  1. ``--mode eval``     : Blind-benchmark teacher accuracy on Peregrine's verified Gold Val set.
  2. ``--mode label``    : Batch-generate high-precision YOLO labels for raw screenshots (resumable).
  3. ``--mode consensus``: Merge two teacher label folders, requiring IoU >= 0.45 agreement on
                           rare/safety classes while logging disagreements for visual review.

Pure offline data-pipeline tool: teacher weights NEVER enter the iOS app bundle.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import time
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
CLASS_TO_ID = {name: idx for idx, name in enumerate(V2_CLASSES)}
GENERIC_CLASS_IDS = {0, 1, 2, 3}
RARE_SAFETY_IDS = {6, 7, 8, 9, 10, 11, 12, 13, 14}

TEACHER_PROMPT = (
    "You are an expert iOS mobile UI object detector. Detect interactive controls, navigation icons, "
    "overlays, and safety elements in this mobile screenshot.\n"
    "Use ONLY these 15 class names:\n"
    "- button_text: rectangular/pill text buttons\n"
    "- icon_button: general clickable icon buttons (search, share, like, settings, camera, etc.)\n"
    "- tab_item: bottom tab bar or top segmented tab items\n"
    "- list_card: clickable feed/content cards or list rows\n"
    "- text_input: text input fields or search bars\n"
    "- toggle_switch: on/off toggle switches\n"
    "- close_icon: explicit dismiss/close 'X' buttons on modals, sheets, or ads ONLY\n"
    "- skip_icon: explicit 'Skip' / '跳过' buttons on splash screens or ads ONLY\n"
    "- back_icon: explicit navigation back arrows '<' or '←' ONLY\n"
    "- more_menu: '...' or hamburger menu icons\n"
    "- play_pause: media play/pause icons\n"
    "- popup_modal: modal dialog / popup overlay containers\n"
    "- ad_badge: explicit 'Ad' / '广告' / 'Sponsored' badges (NOT clickable content)\n"
    "- purchase_cta: explicit subscribe/buy/pay/start-free-trial/VIP upgrade CTA buttons ONLY "
    "(do NOT label ordinary item prices or product info)\n"
    "- destructive_icon: explicit delete/trash/logout destructive buttons\n\n"
    "Return ONLY valid JSON: "
    "{\"boxes\": [{\"label\": \"<class_name>\", \"bbox\": [x1, y1, x2, y2]}]} "
    "where x1, y1, x2, y2 are integers normalized to [0, 1000] (top-left x1,y1 to bottom-right x2,y2)."
)


def box_iou_xyxy(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix1, iy1 = max(a[0], b[0]), max(a[1], b[1])
    ix2, iy2 = min(a[2], b[2]), min(a[3], b[3])
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    if inter <= 0.0:
        return 0.0
    area_a = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    area_b = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    denom = area_a + area_b - inter
    return inter / denom if denom > 0.0 else 0.0


def yolo_to_xyxy(cx: float, cy: float, w: float, h: float) -> tuple[float, float, float, float]:
    return (max(0.0, cx - w / 2.0), max(0.0, cy - h / 2.0), min(1.0, cx + w / 2.0), min(1.0, cy + h / 2.0))


def xyxy_to_yolo(x1: float, y1: float, x2: float, y2: float) -> tuple[float, float, float, float]:
    x1, x2 = max(0.0, min(1.0, x1)), max(0.0, min(1.0, x2))
    y1, y2 = max(0.0, min(1.0, y1)), max(0.0, min(1.0, y2))
    w, h = max(0.0, x2 - x1), max(0.0, y2 - y1)
    return (x1 + w / 2.0, y1 + h / 2.0, w, h)


def parse_vlm_boxes(
    raw_text: str,
    *,
    img_w: int = 1000,
    img_h: int = 1000,
    coord_mode: str = "auto",
) -> list[tuple[int, float, float, float, float]]:
    """Parse VLM JSON output into normalized YOLO tuples ``(class_id, cx, cy, w, h)``."""
    s = str(raw_text or "").strip()
    if not s:
        return []
    m_fence = re.search(r"```(?:json)?\s*(\{.*?\}|\[.*?\])\s*```", s, flags=re.DOTALL)
    if m_fence:
        s = m_fence.group(1)
    else:
        m_obj = re.search(r"(\{.*\}|\[.*\])", s, flags=re.DOTALL)
        if m_obj:
            s = m_obj.group(1)
    try:
        parsed = json.loads(s)
    except ValueError:
        return []

    items = parsed.get("boxes") if isinstance(parsed, dict) else parsed
    if not isinstance(items, list):
        return []

    out: list[tuple[int, float, float, float, float]] = []
    for it in items:
        if not isinstance(it, dict):
            continue
        label = str(it.get("label") or it.get("class") or it.get("category") or "").strip().lower()
        cid = CLASS_TO_ID.get(label)
        if cid is None:
            continue
        coords = it.get("bbox") or it.get("bbox_2d") or it.get("box_2d")
        if not isinstance(coords, (list, tuple)) or len(coords) < 4:
            continue
        try:
            c0, c1, c2, c3 = [float(v) for v in coords[:4]]
        except (TypeError, ValueError):
            continue
        if coord_mode == "yxyx" or (coord_mode == "auto" and "box_2d" in it and "bbox" not in it):
            y1, x1, y2, x2 = c0, c1, c2, c3
        else:
            x1, y1, x2, y2 = c0, c1, c2, c3
        # Normalize [0,1000] or pixel coordinates to [0,1]
        max_v = max(abs(x1), abs(y1), abs(x2), abs(y2))
        if max_v <= 1.05:
            nx1, ny1, nx2, ny2 = x1, y1, x2, y2
        elif max_v <= 1005.0 and coord_mode != "pixel":
            nx1, ny1, nx2, ny2 = x1 / 1000.0, y1 / 1000.0, x2 / 1000.0, y2 / 1000.0
        else:
            nx1, ny1 = x1 / max(1, img_w), y1 / max(1, img_h)
            nx2, ny2 = x2 / max(1, img_w), y2 / max(1, img_h)
        if nx2 <= nx1 or ny2 <= ny1:
            continue
        cx, cy, bw, bh = xyxy_to_yolo(nx1, ny1, nx2, ny2)
        if bw < 0.008 or bh < 0.006:
            continue
        out.append((cid, cx, cy, bw, bh))
    return out


def read_yolo_file(path: Path) -> list[tuple[int, float, float, float, float]]:
    if not path.is_file():
        return []
    rows: list[tuple[int, float, float, float, float]] = []
    for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        parts = line.strip().split()
        if len(parts) < 5:
            continue
        try:
            rows.append((int(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]), float(parts[4])))
        except ValueError:
            continue
    return rows


def write_yolo_file(path: Path, rows: list[tuple[int, float, float, float, float]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    text = "\n".join(f"{c} {cx:.6f} {cy:.6f} {w:.6f} {h:.6f}" for c, cx, cy, w, h in rows)
    path.write_text(text + ("\n" if text else ""), encoding="utf-8")


def evaluate_predictions(
    pred_dir: Path,
    gold_dir: Path,
    *,
    iou_thresh: float = 0.50,
) -> dict[str, Any]:
    """Evaluate predicted YOLO labels against verified Gold labels (matching Gate-4 metrics)."""
    n_cls = len(V2_CLASSES)
    tp = [0] * n_cls
    fp = [0] * n_cls
    fn = [0] * n_cls
    gold_files = sorted(gold_dir.glob("*.txt"))

    for gf in gold_files:
        gt_rows = read_yolo_file(gf)
        pr_rows = read_yolo_file(pred_dir / gf.name)
        gt_by_cls: dict[int, list[tuple[float, float, float, float]]] = {}
        for c, cx, cy, w, h in gt_rows:
            if 0 <= c < n_cls:
                gt_by_cls.setdefault(c, []).append(yolo_to_xyxy(cx, cy, w, h))
        pr_by_cls: dict[int, list[tuple[float, float, float, float]]] = {}
        for c, cx, cy, w, h in pr_rows:
            if 0 <= c < n_cls:
                pr_by_cls.setdefault(c, []).append(yolo_to_xyxy(cx, cy, w, h))

        for c in range(n_cls):
            gts = gt_by_cls.get(c, [])
            prs = pr_by_cls.get(c, [])
            matched = [False] * len(gts)
            for pb in prs:
                best_iou = 0.0
                best_j = -1
                for j, gb in enumerate(gts):
                    if matched[j]:
                        continue
                    iou = box_iou_xyxy(pb, gb)
                    if iou > best_iou:
                        best_iou = iou
                        best_j = j
                if best_j >= 0 and best_iou >= iou_thresh:
                    matched[best_j] = True
                    tp[c] += 1
                else:
                    fp[c] += 1
            fn[c] += sum(1 for m in matched if not m)

    per_class: dict[str, dict[str, Any]] = {}
    f1s: list[float] = []
    gt_f1s: list[float] = []
    empty_class_fp = 0
    for c, cname in enumerate(V2_CLASSES):
        p = tp[c] / (tp[c] + fp[c]) if (tp[c] + fp[c]) > 0 else 0.0
        r = tp[c] / (tp[c] + fn[c]) if (tp[c] + fn[c]) > 0 else 0.0
        f1 = (2 * p * r / (p + r)) if (p + r) > 0 else 0.0
        per_class[cname] = {"precision": round(p, 4), "recall": round(r, 4), "f1": round(f1, 4), "tp": tp[c], "fp": fp[c], "fn": fn[c]}
        f1s.append(f1)
        if (tp[c] + fn[c]) > 0:
            gt_f1s.append(f1)
        elif fp[c] > 0:
            empty_class_fp += fp[c]

    return {
        "eval_images": len(gold_files),
        "macro_f1": round(sum(f1s) / max(1, len(f1s)), 4),
        "gt_macro_f1": round(sum(gt_f1s) / max(1, len(gt_f1s)), 4),
        "gt_active_classes": len(gt_f1s),
        "empty_class_fp": empty_class_fp,
        "per_class": per_class,
    }


def merge_dual_teacher_consensus(
    dir_a: Path,
    dir_b: Path,
    out_dir: Path,
    *,
    iou_thresh: float = 0.45,
) -> dict[str, Any]:
    """Merge two teacher label directories with strict IoU consensus on rare/safety classes."""
    out_dir.mkdir(parents=True, exist_ok=True)
    stems = sorted({p.stem for p in dir_a.glob("*.txt")} | {p.stem for p in dir_b.glob("*.txt")})
    agreed_rare = 0
    disagreed_rare: list[dict[str, Any]] = []
    total_boxes = 0

    for stem in stems:
        rows_a = read_yolo_file(dir_a / f"{stem}.txt")
        rows_b = read_yolo_file(dir_b / f"{stem}.txt")
        merged: list[tuple[int, float, float, float, float]] = []

        # Generic layout classes: keep teacher A boxes + non-overlapping teacher B boxes
        gen_a = [r for r in rows_a if r[0] in GENERIC_CLASS_IDS]
        gen_b = [r for r in rows_b if r[0] in GENERIC_CLASS_IDS]
        merged.extend(gen_a)
        for rb in gen_b:
            bb = yolo_to_xyxy(*rb[1:])
            if not any(box_iou_xyxy(bb, yolo_to_xyxy(*ra[1:])) >= 0.5 for ra in gen_a if ra[0] == rb[0]):
                merged.append(rb)

        # Rare / safety classes: require same-class IoU consensus between Teacher A and Teacher B
        rare_a = [r for r in rows_a if r[0] in RARE_SAFETY_IDS]
        rare_b = [r for r in rows_b if r[0] in RARE_SAFETY_IDS]
        used_b = [False] * len(rare_b)
        for ra in rare_a:
            ba = yolo_to_xyxy(*ra[1:])
            best_j, best_iou = -1, 0.0
            for j, rb in enumerate(rare_b):
                if used_b[j] or rb[0] != ra[0]:
                    continue
                iou = box_iou_xyxy(ba, yolo_to_xyxy(*rb[1:]))
                if iou > best_iou:
                    best_iou, best_j = iou, j
            if best_j >= 0 and best_iou >= iou_thresh:
                used_b[best_j] = True
                rb = rare_b[best_j]
                avg = (ra[0], (ra[1] + rb[1]) / 2.0, (ra[2] + rb[2]) / 2.0, (ra[3] + rb[3]) / 2.0, (ra[4] + rb[4]) / 2.0)
                merged.append(avg)
                agreed_rare += 1
            else:
                disagreed_rare.append({"stem": stem, "source": "teacher_a", "class": V2_CLASSES[ra[0]], "box": list(ra[1:])})
        for j, rb in enumerate(rare_b):
            if not used_b[j]:
                disagreed_rare.append({"stem": stem, "source": "teacher_b", "class": V2_CLASSES[rb[0]], "box": list(rb[1:])})

        write_yolo_file(out_dir / f"{stem}.txt", merged)
        total_boxes += len(merged)

    summary = {
        "images": len(stems),
        "total_boxes": total_boxes,
        "agreed_rare_boxes": agreed_rare,
        "disagreed_rare_boxes": len(disagreed_rare),
    }
    (out_dir / "consensus_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    (out_dir / "disagreements.json").write_text(json.dumps(disagreed_rare[:500], indent=2), encoding="utf-8")
    return summary


def run_hf_vlm_inference(
    images_dir: Path,
    out_dir: Path,
    *,
    model_id: str,
    max_new_tokens: int = 1024,
    load_in_4bit: bool = False,
    resume: bool = True,
    limit: int = 0,
) -> int:
    """Run local HuggingFace Qwen2.5-VL / UI-TARS inference over images_dir -> YOLO .txt labels."""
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
    print(f"[teacher] Loading {model_id} (4bit={load_in_4bit}, dtype={compute_dtype}) on {torch.cuda.get_device_name(0) if has_cuda else 'cpu'}...", flush=True)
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
        with Image.open(img_p) as im:
            im_rgb = im.convert("RGB")
            iw, ih = im_rgb.size
            messages = [{
                "role": "user",
                "content": [
                    {"type": "image", "image": im_rgb},
                    {"type": "text", "text": TEACHER_PROMPT},
                ],
            }]
            text_prompt = processor.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)
            inputs = processor(text=[text_prompt], images=[im_rgb], padding=True, return_tensors="pt").to(model.device)
            with torch.inference_mode():
                gen_ids = model.generate(**inputs, max_new_tokens=max_new_tokens, do_sample=False)
            trimmed = [g[len(i):] for i, g in zip(inputs.input_ids, gen_ids)]
            decoded = processor.batch_decode(trimmed, skip_special_tokens=True)[0]
            # Qwen2.5-VL outputs pixel coordinates in the smart-resized grid space (grid_h*14 x grid_w*14).
            grid_thw = inputs.get("image_grid_thw") if hasattr(inputs, "get") else None
            if grid_thw is not None and len(grid_thw) > 0:
                rh, rw = int(grid_thw[0][1]) * 14, int(grid_thw[0][2]) * 14
                rows = parse_vlm_boxes(decoded, img_w=rw, img_h=rh, coord_mode="pixel")
            else:
                rows = parse_vlm_boxes(decoded, img_w=iw, img_h=ih)
            write_yolo_file(out_txt, rows)
            done += 1
            if idx % 10 == 0 or idx == len(imgs):
                dt = time.monotonic() - t0
                print(f"  [{idx}/{len(imgs)}] {img_p.name} -> {len(rows)} boxes ({dt:.1f}s)", flush=True)
    return done


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--mode", choices=("eval", "label", "consensus"), required=True)
    ap.add_argument("--images-dir", type=Path, default=None)
    ap.add_argument("--gold-dir", type=Path, default=None)
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--dir-a", type=Path, default=None)
    ap.add_argument("--dir-b", type=Path, default=None)
    ap.add_argument("--model", default="Qwen/Qwen2.5-VL-7B-Instruct")
    ap.add_argument("--load-in-4bit", action="store_true")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--no-resume", action="store_true")
    args = ap.parse_args(argv)

    if args.mode == "consensus":
        if not args.dir_a or not args.dir_b:
            print("--dir-a and --dir-b are required for consensus mode", file=sys.stderr)
            return 2
        res = merge_dual_teacher_consensus(args.dir_a, args.dir_b, args.out_dir)
        print(json.dumps(res, indent=2))
        return 0

    if not args.images_dir or not args.images_dir.is_dir():
        print("--images-dir must be an existing directory", file=sys.stderr)
        return 2
    run_hf_vlm_inference(
        args.images_dir,
        args.out_dir,
        model_id=args.model,
        load_in_4bit=args.load_in_4bit,
        resume=not args.no_resume,
        limit=args.limit,
    )
    if args.mode == "eval":
        if not args.gold_dir or not args.gold_dir.is_dir():
            print("--gold-dir is required for eval mode", file=sys.stderr)
            return 2
        metrics = evaluate_predictions(args.out_dir, args.gold_dir)
        (args.out_dir / "teacher_eval_summary.json").write_text(json.dumps(metrics, indent=2), encoding="utf-8")
        print(json.dumps(metrics, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
