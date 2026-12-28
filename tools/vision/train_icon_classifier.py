#!/usr/bin/env python3
"""Stage-2 high-resolution 64x64 UI icon crop classifier (MobileNetV3-Small, BSD-3-Clause).

Paired with a lightweight Stage-1 localizer (SSDLite / pixel segmentation):
  - Stage 1 finds candidate icon boxes on the full screen.
  - Stage 2 crops each candidate from the ORIGINAL full-res screenshot (with 15% context pad),
    resizes to 64x64, and classifies into the 7 canonical Peregrine UI icon classes.

Why two-stage beats stride-16 SSDLite on tiny iOS icons:
  A 30x30pt close/back/skip icon becomes ~1x1 cell on a stride-16 feature map, losing all glyph
  stroke geometry. Cropping from the original 1290x2796 screenshot preserves crystal-clear 64x64
  detail, trains in ~60s on MPS with balanced per-class sampling, and exports to ~1.5 MB INT8 CoreML.
"""

from __future__ import annotations

import argparse
import collections
import json
import random
import shutil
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


SOURCE_CLASSES = get_classes("v1")


def set_active_taxonomy(taxonomy: str, source_taxonomy: str | None = None) -> tuple[str, ...]:
    global ACTIVE_TAXONOMY, CANONICAL_CLASSES, CLASS_TO_ID, SOURCE_CLASSES
    ACTIVE_TAXONOMY = taxonomy.strip().lower()
    CANONICAL_CLASSES = get_classes(ACTIVE_TAXONOMY)
    CLASS_TO_ID = {name: i for i, name in enumerate(CANONICAL_CLASSES)}
    src = (source_taxonomy or ACTIVE_TAXONOMY).strip().lower()
    SOURCE_CLASSES = get_classes(src)
    return CANONICAL_CLASSES


def pick_device() -> str:
    import torch  # type: ignore

    if torch.cuda.is_available():
        return "cuda"
    if hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
        return "mps"
    return "cpu"


def dir_size_mb(path: Path) -> float:
    if not path.exists():
        return 0.0
    return sum(p.stat().st_size for p in path.rglob("*") if p.is_file()) / (1024.0 * 1024.0)


def _load_split_crops(dataset_root: Path, split: str, gold_only: bool = False) -> list[tuple[Path, int, float, float, float, float, bool]]:
    """Return list of (img_path, cid, cx, cy, bw, bh, is_gold)."""
    img_dir = dataset_root / "images" / split
    gold_dir = dataset_root / "labels_gold" / split
    lbl_dir = dataset_root / "labels" / split
    rows: list[tuple[Path, int, float, float, float, float, bool]] = []
    if not img_dir.exists():
        return rows
    for img_path in sorted(img_dir.iterdir()):
        if img_path.suffix.lower() not in (".jpg", ".jpeg", ".png"):
            continue
        gold_path = gold_dir / f"{img_path.stem}.txt"
        is_gold = gold_path.exists() and bool(gold_path.read_text(encoding="utf-8").strip())
        if gold_only and not is_gold:
            continue
        lbl_path = gold_path if is_gold else (lbl_dir / f"{img_path.stem}.txt")
        if not lbl_path.exists():
            continue
        for raw in lbl_path.read_text(encoding="utf-8").splitlines():
            p = raw.strip().split()
            if len(p) != 5:
                continue
            src_cid = int(p[0])
            if 0 <= src_cid < len(SOURCE_CLASSES):
                cname = SOURCE_CLASSES[src_cid]
                if cname not in CLASS_TO_ID:
                    continue
                cid = CLASS_TO_ID[cname]
                cx, cy, bw, bh = [float(x) for x in p[1:5]]
                if bw >= 0.015 and bh >= 0.008:
                    rows.append((img_path, cid, cx, cy, bw, bh, is_gold))
    return rows


def crop_icon(img, cx: float, cy: float, bw: float, bh: float, size: int = 64, pad_ratio: float = 0.18, jitter: bool = False):
    """Crop icon with context padding from original screenshot and resize to square (size, size)."""
    iw, ih = img.size
    if jitter:
        cx += random.uniform(-0.08, 0.08) * bw
        cy += random.uniform(-0.08, 0.08) * bh
        bw *= random.uniform(0.90, 1.12)
        bh *= random.uniform(0.90, 1.12)
    # Use slight context pad so circular borders and button pills remain visible
    pw = max(bw * pad_ratio, 0.008)
    ph = max(bh * pad_ratio, 0.004)
    x1 = max(0, int((cx - bw * 0.5 - pw) * iw))
    y1 = max(0, int((cy - bh * 0.5 - ph) * ih))
    x2 = min(iw, int((cx + bw * 0.5 + pw) * iw))
    y2 = min(ih, int((cy + bh * 0.5 + ph) * ih))
    if x2 - x1 < 4 or y2 - y1 < 4:
        return img.resize((size, size))
    return img.crop((x1, y1, x2, y2)).resize((size, size))


def export_classifier_variants(model, export_dir: Path, quantize: str = "auto", crop_size: int = 64) -> dict[str, dict]:
    """Export MobileNetV3-Small classifier to CoreML FP16 and/or W8A16 INT8."""
    import coremltools as ct  # type: ignore
    import coremltools.optimize.coreml as cto  # type: ignore
    import torch  # type: ignore
    import torch.nn as nn  # type: ignore

    class ClassifierCoreMLWrapper(nn.Module):
        def __init__(self, net):
            super().__init__()
            self.net = net
            mean = torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1)
            std = torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1)
            self.register_buffer("mean", mean)
            self.register_buffer("std", std)

        def forward(self, image: torch.Tensor):
            x = (image - self.mean) / self.std
            logits = self.net(x)
            return torch.softmax(logits, dim=-1)

    wrapper = ClassifierCoreMLWrapper(model.to("cpu").eval()).eval()
    example = torch.rand(1, 3, crop_size, crop_size)
    traced = torch.jit.trace(wrapper, example)
    cls_cfg = ct.ClassifierConfig(list(CANONICAL_CLASSES))

    raw_fp16 = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=example.shape, scale=1.0 / 255.0)],
        classifier_config=cls_cfg,
        minimum_deployment_target=ct.target.iOS16,
        compute_precision=ct.precision.FLOAT16,
    )

    variants: dict[str, dict] = {}
    if quantize in ("fp16", "auto"):
        pkg = export_dir / "fp16" / "PGVisualIconClassifier.mlpackage"
        pkg.parent.mkdir(parents=True, exist_ok=True)
        if pkg.exists():
            shutil.rmtree(pkg)
        raw_fp16.short_description = f"Peregrine PGVisualIconClassifier (MobileNetV3-Small {crop_size}x{crop_size} FP16, 7 UI icon classes)"
        raw_fp16.save(str(pkg))
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(pkg), str(pkg.parent)], check=True)
        mlc = pkg.parent / f"{pkg.stem}.mlmodelc"
        variants["fp16"] = {"mlpackage": pkg, "mlmodelc": mlc, "size_mb": round(dir_size_mb(mlc), 2)}

    if quantize in ("int8", "auto"):
        op_cfg = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", weight_threshold=512)
        q_cfg = cto.OptimizationConfig(global_config=op_cfg)
        raw_int8 = cto.linear_quantize_weights(raw_fp16, config=q_cfg)
        pkg = export_dir / "int8" / "PGVisualIconClassifier.mlpackage"
        pkg.parent.mkdir(parents=True, exist_ok=True)
        if pkg.exists():
            shutil.rmtree(pkg)
        raw_int8.short_description = f"Peregrine PGVisualIconClassifier (MobileNetV3-Small {crop_size}x{crop_size} W8A16 INT8, 7 UI icon classes)"
        raw_int8.save(str(pkg))
        subprocess.run(["xcrun", "coremlcompiler", "compile", str(pkg), str(pkg.parent)], check=True)
        mlc = pkg.parent / f"{pkg.stem}.mlmodelc"
        variants["int8"] = {"mlpackage": pkg, "mlmodelc": mlc, "size_mb": round(dir_size_mb(mlc), 2)}

    return variants


def evaluate_coreml_classifier(mlpackage_path: Path, val_crops, crop_size: int = 64) -> dict:
    import coremltools as ct  # type: ignore
    from PIL import Image  # type: ignore

    mlmodel = ct.models.MLModel(str(mlpackage_path))
    tp = [0] * len(CANONICAL_CLASSES)
    fp = [0] * len(CANONICAL_CLASSES)
    fn = [0] * len(CANONICAL_CLASSES)
    predictions = []

    img_cache: dict[Path, Image.Image] = {}
    for img_path, gt_cid, cx, cy, bw, bh, _is_gold in val_crops:
        if img_path not in img_cache:
            img_cache[img_path] = Image.open(img_path).convert("RGB")
        crop = crop_icon(img_cache[img_path], cx, cy, bw, bh, size=crop_size, jitter=False)
        out = mlmodel.predict({"image": crop})
        pred_label = str(out.get("classLabel", "icon_button"))
        probs = out.get("classLabel_probs") or out.get("classLabelProbs") or {}
        pred_cid = CLASS_TO_ID.get(pred_label, CLASS_TO_ID["icon_button"])
        pred_prob = float(probs.get(pred_label, 0.0)) if isinstance(probs, dict) else 0.0
        # Conservative upgrade threshold: only promote to a rare class when confident (>= 0.65)
        if pred_cid != CLASS_TO_ID["icon_button"] and pred_prob < 0.65:
            pred_cid = CLASS_TO_ID["icon_button"]
            pred_label = "icon_button"
        if pred_cid == gt_cid:
            tp[gt_cid] += 1
        else:
            fp[pred_cid] += 1
            fn[gt_cid] += 1
        predictions.append({
            "image": str(img_path),
            "gt": CANONICAL_CLASSES[gt_cid],
            "pred": CANONICAL_CLASSES[pred_cid],
            "prob": round(pred_prob, 4),
            "box": [round(cx, 4), round(cy, 4), round(bw, 4), round(bh, 4)],
        })
    for im in img_cache.values():
        im.close()

    per_class = {}
    for i, cname in enumerate(CANONICAL_CLASSES):
        p = tp[i] / (tp[i] + fp[i]) if (tp[i] + fp[i]) > 0 else 0.0
        r = tp[i] / (tp[i] + fn[i]) if (tp[i] + fn[i]) > 0 else 0.0
        per_class[cname] = {"precision": round(p, 4), "recall": round(r, 4), "tp": tp[i], "fp": fp[i], "fn": fn[i]}
    active = [v for v in per_class.values() if (v["tp"] + v["fp"] + v["fn"]) > 0]
    macro_p = sum(v["precision"] for v in active) / max(1, len(active))
    macro_r = sum(v["recall"] for v in active) / max(1, len(active))
    macro_f1 = (2.0 * macro_p * macro_r / (macro_p + macro_r)) if (macro_p + macro_r) > 0 else 0.0
    overall_acc = sum(tp) / max(1, len(val_crops))
    return {
        "overall_accuracy": round(overall_acc, 4),
        "macro_precision": round(macro_p, 4),
        "macro_recall": round(macro_r, 4),
        "macro_f1": round(macro_f1, 4),
        "total_crops": len(val_crops),
        "per_class": per_class,
        "predictions": predictions,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset"))
    ap.add_argument("--taxonomy", choices=("v1", "v2"), default="v1")
    ap.add_argument("--source-taxonomy", choices=("v1", "v2"), default=None, help="Label file taxonomy when projecting to a subset like v2_icon")
    ap.add_argument("--export-dir", type=Path, default=Path("tools/vision/.local/export_classifier"))
    ap.add_argument("--crop-size", type=int, default=64)
    ap.add_argument("--epochs", type=int, default=25)
    ap.add_argument("--batch", type=int, default=64)
    ap.add_argument("--lr", type=float, default=1e-3)
    ap.add_argument("--samples-per-epoch", type=int, default=2800)
    ap.add_argument("--quantize", choices=("auto", "fp16", "int8"), default="auto")
    args = ap.parse_args()
    set_active_taxonomy(args.taxonomy, args.source_taxonomy)

    import torch  # type: ignore
    import torch.nn as nn  # type: ignore
    from PIL import Image, ImageDraw, ImageEnhance, ImageFont, ImageOps  # type: ignore
    from torch.utils.data import DataLoader, Dataset, WeightedRandomSampler  # type: ignore
    from torchvision.models import mobilenet_v3_small  # type: ignore
    from torchvision.transforms import functional as F  # type: ignore

    train_crops = _load_split_crops(args.dataset, "train", gold_only=False)
    val_gold_crops = _load_split_crops(args.dataset, "val", gold_only=True)
    if not train_crops or not val_gold_crops:
        print(f"Missing crops: train={len(train_crops)}, val_gold={len(val_gold_crops)}", file=sys.stderr)
        return 2

    compact_icon_ids = {CLASS_TO_ID[n] for n in ("close_icon", "back_icon", "more_menu", "destructive_icon") if n in CLASS_TO_ID}
    close_id = CLASS_TO_ID.get("close_icon", -1)
    invert_ids = {CLASS_TO_ID[n] for n in ("close_icon", "back_icon", "play_pause", "more_menu", "destructive_icon") if n in CLASS_TO_ID}
    # Filter out oversized card crops accidentally tagged as compact icons (e.g. book covers in close_icon)
    filtered_train = []
    for row in train_crops:
        _, cid, _, _, bw, bh, is_gold = row
        if not is_gold and cid in compact_icon_ids and (bw > 0.12 or bh > 0.07):
            continue
        filtered_train.append(row)
    train_crops = filtered_train
    counts = collections.Counter(r[1] for r in train_crops)
    val_counts = collections.Counter(r[1] for r in val_gold_crops)
    print("Train crop distribution:", {CANONICAL_CLASSES[k]: v for k, v in sorted(counts.items())})
    print("Val GOLD crop distribution:", {CANONICAL_CLASSES[k]: v for k, v in sorted(val_counts.items())})

    # Stream-crop by sorted img_path (keep only 1 open RGB screenshot in RAM to avoid OOM at 2k-5k+ images).
    cached_train: list[tuple[Image.Image, int, bool]] = []
    cur_path: Path | None = None
    cur_img: Image.Image | None = None
    for img_path, cid, cx, cy, bw, bh, is_gold in train_crops:
        if img_path != cur_path:
            if cur_img is not None:
                cur_img.close()
            cur_img = Image.open(img_path).convert("RGB")
            cur_path = img_path
        c = crop_icon(cur_img, cx, cy, bw, bh, size=96, pad_ratio=0.22, jitter=False)
        cached_train.append((c, cid, is_gold))
    if cur_img is not None:
        cur_img.close()

    # Exact inverse-frequency class balancing (with 2x boost on gold crops)
    sample_weights = []
    for _, cid, is_gold in cached_train:
        w = 1.0 / max(1, counts[cid])
        if is_gold:
            w *= 2.0
        sample_weights.append(w)

    mean = torch.tensor([0.485, 0.456, 0.406]).view(3, 1, 1)
    std = torch.tensor([0.229, 0.224, 0.225]).view(3, 1, 1)

    def synthesize_close_badge(bg_img: Image.Image, size: int) -> Image.Image:
        """Overlay a realistic iOS circular/square close 'X' badge on a real screenshot patch."""
        im = bg_img.resize((size, size)).copy()
        draw = ImageDraw.Draw(im)
        style = random.choice(("filled_circle", "outline_circle", "rounded_box"))
        dark_badge = random.random() < 0.70
        fill_v = random.randint(40, 145) if dark_badge else random.randint(215, 250)
        stroke_v = random.randint(230, 255) if dark_badge else random.randint(25, 95)
        pad = random.randint(size // 9, size // 5)
        bbox = [pad, pad, size - pad, size - pad]
        if style == "filled_circle":
            draw.ellipse(bbox, fill=(fill_v, fill_v, fill_v))
        elif style == "outline_circle":
            draw.ellipse(bbox, fill=(fill_v, fill_v, fill_v), outline=(stroke_v, stroke_v, stroke_v), width=max(1, size // 28))
        else:
            draw.rounded_rectangle(bbox, radius=size // 6, fill=(fill_v, fill_v, fill_v), outline=(stroke_v, stroke_v, stroke_v), width=max(1, size // 32))
        x_pad = pad + int((size - 2 * pad) * random.uniform(0.24, 0.34))
        stroke_w = max(2, int(size * random.uniform(0.035, 0.065)))
        col = (stroke_v, stroke_v, stroke_v)
        draw.line([(x_pad, x_pad), (size - x_pad, size - x_pad)], fill=col, width=stroke_w)
        draw.line([(size - x_pad, x_pad), (x_pad, size - x_pad)], fill=col, width=stroke_w)
        return im

    def _load_ui_font(px: int):
        for fp in (
            "/System/Library/Fonts/PingFang.ttc",
            "/System/Library/Fonts/STHeiti Medium.ttc",
            "/System/Library/Fonts/Helvetica.ttc",
        ):
            if Path(fp).exists():
                try:
                    return ImageFont.truetype(fp, px)
                except (OSError, ValueError, TypeError):
                    continue
        return ImageFont.load_default()

    def synthesize_text_badge(bg_img: Image.Image, size: int, kind: str) -> Image.Image:
        """Overlay a realistic iOS pill/badge ('跳过 3s', 'Skip', '广告', 'AD', 'VIP') on a real patch."""
        im = bg_img.resize((size, size)).copy()
        draw = ImageDraw.Draw(im)
        if kind == "skip_icon":
            txt = random.choice(("跳过", "跳过 3", "跳过 5s", "跳过广告", "Skip", "Skip >"))
            bg_col = random.choice(((35, 35, 40), (60, 60, 65), (235, 235, 240), (20, 20, 20)))
            fg_col = (245, 245, 245) if sum(bg_col) < 380 else (40, 40, 45)
            pad_x, pad_y = random.randint(3, 8), random.randint(size // 5, size // 3)
            font_px = random.randint(max(11, size // 5), max(14, size // 4))
        elif kind == "ad_badge":
            txt = random.choice(("广告", "AD", "Ad", "推广", "广告 |", "赞助"))
            bg_col = random.choice(((55, 55, 60), (90, 90, 95), (230, 230, 235), (40, 45, 55)))
            fg_col = (235, 235, 235) if sum(bg_col) < 420 else (90, 90, 95)
            pad_x, pad_y = random.randint(6, 12), random.randint(size // 4, size // 3)
            font_px = random.randint(max(11, size // 5), max(15, size // 4))
        else:  # purchase_cta
            txt = random.choice(("VIP", "SVIP", "PRO", "会员", "¥18", "开通"))
            bg_col = random.choice(((245, 165, 35), (235, 120, 30), (40, 35, 30), (220, 65, 55)))
            fg_col = (255, 245, 210) if sum(bg_col) < 500 else (255, 255, 255)
            pad_x, pad_y = random.randint(4, 10), random.randint(size // 5, size // 3)
            font_px = random.randint(max(12, size // 4), max(16, size // 3))
        bbox = [pad_x, pad_y, size - pad_x, size - pad_y]
        radius = max(4, (bbox[3] - bbox[1]) // 2)
        draw.rounded_rectangle(bbox, radius=radius, fill=bg_col, outline=fg_col if random.random() < 0.3 else None, width=1)
        font = _load_ui_font(font_px)
        tb = draw.textbbox((0, 0), txt, font=font)
        tw, th = tb[2] - tb[0], tb[3] - tb[1]
        tx = (size - tw) // 2 - tb[0]
        ty = (size - th) // 2 - tb[1]
        draw.text((tx, ty), txt, fill=fg_col, font=font)
        return im

    skip_id = CLASS_TO_ID.get("skip_icon", -1)
    ad_id = CLASS_TO_ID.get("ad_badge", -1)
    purchase_id = CLASS_TO_ID.get("purchase_cta", -1)

    class CropDataset(Dataset):
        def __len__(self):
            return len(cached_train)

        def __getitem__(self, idx):
            im, cid, _ = cached_train[idx]
            if cid == close_id and random.random() < 0.45:
                bg_im = cached_train[random.randrange(len(cached_train))][0]
                c = synthesize_close_badge(bg_im, args.crop_size)
            elif cid == skip_id and random.random() < 0.70:
                bg_im = cached_train[random.randrange(len(cached_train))][0]
                c = synthesize_text_badge(bg_im, args.crop_size, "skip_icon")
            elif cid == ad_id and random.random() < 0.70:
                bg_im = cached_train[random.randrange(len(cached_train))][0]
                c = synthesize_text_badge(bg_im, args.crop_size, "ad_badge")
            elif cid == purchase_id and random.random() < 0.45:
                bg_im = cached_train[random.randrange(len(cached_train))][0]
                c = synthesize_text_badge(bg_im, args.crop_size, "purchase_cta")
            else:
                # UI-safe mild crop/shift + photometric jitter; NEVER horizontally flip!
                margin = int(96 * 0.12)
                dx = random.randint(0, margin)
                dy = random.randint(0, margin)
                side = random.randint(int(96 * 0.78), 96 - max(dx, dy))
                c = im.crop((dx, dy, dx + side, dy + side)).resize((args.crop_size, args.crop_size))
                c = ImageEnhance.Brightness(c).enhance(random.uniform(0.85, 1.15))
                c = ImageEnhance.Contrast(c).enhance(random.uniform(0.85, 1.15))
                # Dark/light polarity invariance for geometric icons (white X on dark circle vs dark X on white)
                if cid in invert_ids and random.random() < 0.35:
                    c = ImageOps.invert(c)
            t = (F.to_tensor(c) - mean) / std
            return t, cid

    device = pick_device()
    model = mobilenet_v3_small(weights="DEFAULT")
    model.classifier[-1] = nn.Linear(model.classifier[-1].in_features, len(CANONICAL_CLASSES))
    model.to(device)

    sampler = WeightedRandomSampler(sample_weights, num_samples=args.samples_per_epoch, replacement=True)
    loader = DataLoader(CropDataset(), batch_size=args.batch, sampler=sampler)
    criterion = nn.CrossEntropyLoss(label_smoothing=0.05)
    optimizer = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=max(1, args.epochs))

    print(f"Training MobileNetV3-Small {args.crop_size}x{args.crop_size} on {len(cached_train)} crops (balanced {args.samples_per_epoch}/epoch) [device={device}]")
    for epoch in range(1, args.epochs + 1):
        model.train()
        loss_sum, correct, total = 0.0, 0, 0
        for x, y in loader:
            x, y = x.to(device), y.to(device)
            logits = model(x)
            loss = criterion(logits, y)
            optimizer.zero_grad()
            loss.backward()
            optimizer.step()
            loss_sum += float(loss.item()) * len(y)
            correct += int((logits.argmax(dim=-1) == y).sum().item())
            total += len(y)
        scheduler.step()
        if epoch == 1 or epoch % 5 == 0 or epoch == args.epochs:
            print(f"  epoch {epoch:2d}/{args.epochs} loss={loss_sum/max(1,total):.4f} train_acc={correct/max(1,total):.4f}")

    args.export_dir.mkdir(parents=True, exist_ok=True)
    ckpt = args.export_dir / "pg_visual_icon_classifier.pt"
    torch.save(model.state_dict(), ckpt)

    variants = export_classifier_variants(model, args.export_dir, quantize=args.quantize, crop_size=args.crop_size)
    evals = {}
    for vname, vinfo in variants.items():
        evals[vname] = evaluate_coreml_classifier(vinfo["mlpackage"], val_gold_crops, crop_size=args.crop_size)

    chosen = "int8" if ("int8" in evals and "fp16" in evals and (evals["fp16"]["macro_f1"] - evals["int8"]["macro_f1"]) < 0.01) else ("fp16" if "fp16" in evals else "int8")
    summary = {
        "backend": "torchvision:mobilenet_v3_small_crop_classifier",
        "taxonomy": ACTIVE_TAXONOMY,
        "classes": list(CANONICAL_CLASSES),
        "crop_size": args.crop_size,
        "chosen": chosen,
        "variants": {
            k: {
                "size_mb": v["size_mb"],
                "overall_accuracy": evals[k]["overall_accuracy"],
                "macro_precision": evals[k]["macro_precision"],
                "macro_recall": evals[k]["macro_recall"],
                "macro_f1": evals[k]["macro_f1"],
                "per_class": evals[k]["per_class"],
            }
            for k, v in variants.items()
        },
        "eval_gold_crops": len(val_gold_crops),
    }
    (args.export_dir / "eval_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    (args.export_dir / "val_predictions.json").write_text(json.dumps(evals[chosen]["predictions"], indent=2), encoding="utf-8")
    print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
