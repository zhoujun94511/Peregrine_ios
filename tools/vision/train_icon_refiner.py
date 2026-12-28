#!/usr/bin/env python3
"""Train & export a ~1 MB 64x64 native-resolution CoreML Icon Refiner (MobileNetV3-Small) on Mac MPS.

Refines small icon proposals from V5 D-FINE-Small using full native iPhone screenshot pixels
(eliminating stride-8 10px stroke collapse for thin minimalist `close_icon`, `back_icon`,
`more_menu`, `play_pause`, and `skip_icon`).
"""
from __future__ import annotations

import argparse
import json
import math
import random
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

import numpy as np
import torch
import torch.nn as nn
from PIL import Image, ImageDraw
from torch.utils.data import DataLoader, Dataset, WeightedRandomSampler
from torchvision.models import MobileNet_V3_Small_Weights, mobilenet_v3_small

sys.path.insert(0, str(Path(__file__).resolve().parent))
import taxonomy  # type: ignore

REFINER_CLASSES: tuple[str, ...] = (
    "other_icon",
    "close_icon",
    "back_icon",
    "more_menu",
    "play_pause",
    "skip_icon",
)
# Map V2 dataset class id -> refiner class id
V2_TO_REFINER: dict[int, int] = {
    0: 0,  # button_text (small square ones) -> other_icon
    1: 0,  # icon_button -> other_icon
    6: 1,  # close_icon
    8: 2,  # back_icon
    9: 3,  # more_menu
    10: 4, # play_pause
    7: 5,  # skip_icon
}
REFINER_TO_V2: dict[int, int] = {1: 6, 2: 8, 3: 9, 4: 10, 5: 7}
CROP_SIZE = 64
CONTEXT_SCALE = 1.45


def crop_native_square(
    im: Image.Image,
    cx: float,
    cy: float,
    bw: float,
    bh: float,
    *,
    jitter: bool = False,
) -> Image.Image:
    iw, ih = im.size
    if jitter:
        cx = cx + random.uniform(-0.10, 0.10) * bw
        cy = cy + random.uniform(-0.10, 0.10) * bh
        bw = bw * random.uniform(0.85, 1.20)
        bh = bh * random.uniform(0.85, 1.20)
    px, py = cx * iw, cy * ih
    pw, ph = max(8.0, bw * iw), max(8.0, bh * ih)
    side = max(pw, ph) * CONTEXT_SCALE
    half = side * 0.5
    x1 = max(0, int(round(px - half)))
    y1 = max(0, int(round(py - half)))
    x2 = min(iw, int(round(px + half)))
    y2 = min(ih, int(round(py + half)))
    crop = im.crop((x1, y1, max(x1 + 2, x2), max(y1 + 2, y2)))
    return crop.resize((CROP_SIZE, CROP_SIZE), Image.Resampling.BICUBIC)


def _synth_minimalist_close_crop(rng: random.Random) -> np.ndarray:
    """Synthesize clean minimalist iOS close_icon `x` (thin gray/white/dark, plain or circular)."""
    bg_type = rng.choice(["light", "dark", "mid", "circle_light", "circle_dark"])
    if bg_type in ("light", "circle_light"):
        bg = tuple(rng.randint(220, 255) for _ in range(3))
    elif bg_type in ("dark", "circle_dark"):
        bg = tuple(rng.randint(10, 65) for _ in range(3))
    else:
        bg = tuple(rng.randint(90, 175) for _ in range(3))
    im = Image.new("RGB", (CROP_SIZE, CROP_SIZE), bg)
    draw = ImageDraw.Draw(im)

    cx = CROP_SIZE // 2 + rng.randint(-3, 3)
    cy = CROP_SIZE // 2 + rng.randint(-3, 3)
    rad = rng.randint(15, 23)
    if bg_type == "circle_light":
        c_fill = tuple(rng.randint(175, 235) for _ in range(3))
        draw.ellipse([cx - rad, cy - rad, cx + rad, cy + rad], fill=c_fill)
        fg = tuple(rng.randint(240, 255) for _ in range(3)) if rng.random() < 0.5 else tuple(rng.randint(60, 135) for _ in range(3))
    elif bg_type == "circle_dark":
        c_fill = tuple(rng.randint(55, 130) for _ in range(3))
        draw.ellipse([cx - rad, cy - rad, cx + rad, cy + rad], fill=c_fill)
        fg = tuple(rng.randint(215, 255) for _ in range(3))
    elif bg_type == "light":
        fg = tuple(rng.randint(90, 185) for _ in range(3))
    elif bg_type == "dark":
        fg = tuple(rng.randint(175, 255) for _ in range(3))
    else:
        fg = tuple(rng.randint(220, 255) for _ in range(3)) if rng.random() < 0.6 else tuple(rng.randint(20, 65) for _ in range(3))

    arm = rng.randint(7, 14)
    w = rng.randint(2, 4)
    draw.line([(cx - arm, cy - arm), (cx + arm, cy + arm)], fill=fg, width=w)
    draw.line([(cx - arm, cy + arm), (cx + arm, cy - arm)], fill=fg, width=w)
    return np.asarray(im, dtype=np.uint8)


class NativeCropDataset(Dataset):
    def __init__(self, samples: list[tuple[np.ndarray, int]], *, augment: bool = False) -> None:
        self.samples = samples
        self.augment = augment

    def __len__(self) -> int:
        return len(self.samples)

    def __getitem__(self, idx: int) -> tuple[torch.Tensor, int]:
        arr_u8, label = self.samples[idx]
        arr = arr_u8.astype(np.float32) / 255.0
        if self.augment:
            # Safe flips: close_icon (1), more_menu (3), other_icon (0) are symmetric under hflip
            if label in (0, 1, 3) and random.random() < 0.5:
                arr = arr[:, ::-1, :].copy()
            if label in (0, 1, 3) and random.random() < 0.3:
                arr = arr[::-1, :, :].copy()
            # Random 90-deg rotation for close_icon (1)
            if label == 1 and random.random() < 0.5:
                arr = np.rot90(arr, k=random.randint(1, 3), axes=(0, 1)).copy()
            # Mild shift (pad & crop)
            if random.random() < 0.6:
                dx, dy = random.randint(-4, 4), random.randint(-4, 4)
                arr = np.roll(arr, shift=(dy, dx), axis=(0, 1))
            # Brightness / contrast jitter
            if random.random() < 0.7:
                a = random.uniform(0.80, 1.20)
                b = random.uniform(-0.08, 0.08)
                arr = np.clip(arr * a + b, 0.0, 1.0)
        t = torch.from_numpy(arr).permute(2, 0, 1).contiguous()
        return t, label


def _synth_digit_or_grid_neg_crop(rng: random.Random) -> np.ndarray:
    """Synthesize hard-negative digits, letters, and grid cells (e.g. Sudoku/calculator/keyboard) as other_icon."""
    bg = tuple(rng.randint(195, 255) for _ in range(3)) if rng.random() < 0.7 else tuple(rng.randint(15, 70) for _ in range(3))
    im = Image.new("RGB", (CROP_SIZE, CROP_SIZE), bg)
    draw = ImageDraw.Draw(im)
    # Optional grid border lines
    if rng.random() < 0.6:
        gc = tuple(rng.randint(80, 160) for _ in range(3))
        m = rng.randint(2, 10)
        draw.rectangle([m, m, CROP_SIZE - m, CROP_SIZE - m], outline=gc, width=rng.randint(1, 2))
    fg = tuple(rng.randint(10, 90) for _ in range(3)) if sum(bg) > 380 else tuple(rng.randint(190, 255) for _ in range(3))
    kind = rng.choice(["digit", "plus", "chevron", "circle", "bars"])
    cx, cy = CROP_SIZE // 2 + rng.randint(-4, 4), CROP_SIZE // 2 + rng.randint(-4, 4)
    if kind == "digit":
        ch = rng.choice("0123456789ABCDEFGHKMNOPRSTUVWYZ")
        draw.text((cx - 5, cy - 6), ch, fill=fg)
    elif kind == "plus":
        arm = rng.randint(8, 15)
        w = rng.randint(2, 4)
        draw.line([(cx - arm, cy), (cx + arm, cy)], fill=fg, width=w)
        draw.line([(cx, cy - arm), (cx, cy + arm)], fill=fg, width=w)
    elif kind == "chevron":
        arm = rng.randint(7, 13)
        w = rng.randint(2, 4)
        draw.line([(cx - arm, cy + arm // 2), (cx, cy - arm // 2), (cx + arm, cy + arm // 2)], fill=fg, width=w)
    elif kind == "circle":
        rad = rng.randint(8, 16)
        draw.ellipse([cx - rad, cy - rad, cx + rad, cy + rad], outline=fg, width=rng.randint(2, 4))
    else:
        for dy in (-8, 0, 8):
            draw.line([(cx - 12, cy + dy), (cx + 12, cy + dy)], fill=fg, width=2)
    return np.asarray(im, dtype=np.uint8)


def extract_train_crops(dataset_root: Path, max_other: int = 16000) -> list[tuple[np.ndarray, int]]:
    img_dir = dataset_root / "images" / "train"
    lbl_dir = dataset_root / "labels" / "train"
    gold_dir = dataset_root / "labels_gold" / "train"
    img_by_stem = {p.stem: p for p in img_dir.iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png")}
    gold_stems = {p.stem for p in gold_dir.glob("*.txt")} if gold_dir.is_dir() else set()

    pos_samples: list[tuple[np.ndarray, int]] = []
    other_pool: list[tuple[Path, float, float, float, float]] = []

    for stem, img_p in sorted(img_by_stem.items()):
        lf = (gold_dir / f"{stem}.txt") if stem in gold_stems else (lbl_dir / f"{stem}.txt")
        if not lf.is_file():
            continue
        entries = []
        for raw in lf.read_text(encoding="utf-8", errors="ignore").splitlines():
            p = raw.strip().split()
            if len(p) < 5:
                continue
            cid = int(p[0])
            if cid not in V2_TO_REFINER:
                continue
            cx, cy, bw, bh = [float(x) for x in p[1:5]]
            rcid = V2_TO_REFINER[cid]
            if rcid == 0:
                # Include icon_button AND small button_text (digits, grid cells, short badges) as hard negatives
                if cid == 1 or (cid == 0 and bw <= 0.22 and bh <= 0.12):
                    other_pool.append((img_p, cx, cy, bw, bh))
            else:
                entries.append((rcid, cx, cy, bw, bh))
        if entries:
            with Image.open(img_p) as im:
                im_rgb = im.convert("RGB")
                for rcid, cx, cy, bw, bh in entries:
                    crop = crop_native_square(im_rgb, cx, cy, bw, bh, jitter=False)
                    pos_samples.append((np.asarray(crop, dtype=np.uint8), rcid))
                    # Also add 1 jittered view for rare classes (close/more/play/skip)
                    if rcid in (1, 3, 4, 5):
                        crop_j = crop_native_square(im_rgb, cx, cy, bw, bh, jitter=True)
                        pos_samples.append((np.asarray(crop_j, dtype=np.uint8), rcid))

    rng = random.Random(42)
    rng.shuffle(other_pool)
    other_selected = other_pool[:max_other]
    # Group by image path to open each image once
    by_img: dict[Path, list[tuple[float, float, float, float]]] = {}
    for ip, cx, cy, bw, bh in other_selected:
        by_img.setdefault(ip, []).append((cx, cy, bw, bh))
    neg_samples: list[tuple[np.ndarray, int]] = []
    for ip, boxes in by_img.items():
        with Image.open(ip) as im:
            im_rgb = im.convert("RGB")
            for cx, cy, bw, bh in boxes:
                crop = crop_native_square(im_rgb, cx, cy, bw, bh, jitter=False)
                neg_samples.append((np.asarray(crop, dtype=np.uint8), 0))

    # Add 250 synthetic minimalist close_icon crops + 600 synthetic digit/grid/plus/chevron hard negatives
    synth_close = [(_synth_minimalist_close_crop(rng), 1) for _ in range(250)]
    synth_negs = [(_synth_digit_or_grid_neg_crop(rng), 0) for _ in range(600)]
    all_samples = pos_samples + synth_close + neg_samples + synth_negs
    counts = {REFINER_CLASSES[c]: sum(1 for _, y in all_samples if y == c) for c in range(len(REFINER_CLASSES))}
    print("Extracted native 64x64 train crops:", counts, flush=True)
    return all_samples


def build_refiner_model() -> nn.Module:
    m = mobilenet_v3_small(weights=MobileNet_V3_Small_Weights.DEFAULT)
    in_f = m.classifier[-1].in_features
    m.classifier[-1] = nn.Linear(in_f, len(REFINER_CLASSES))
    return m


class RefinerCoreMLWrapper(nn.Module):
    def __init__(self, model: nn.Module) -> None:
        super().__init__()
        self.model = model
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        x = (x - self.mean) / self.std
        return torch.softmax(self.model(x), dim=1)[0]


def export_refiner_coreml(model: nn.Module, out_dir: Path) -> tuple[Path, Path, float]:
    import coremltools as ct  # type: ignore
    import coremltools.optimize.coreml as cto  # type: ignore

    out_dir.mkdir(parents=True, exist_ok=True)
    wrapper = RefinerCoreMLWrapper(model.cpu().eval()).eval()
    traced = torch.jit.trace(wrapper, torch.rand(1, 3, CROP_SIZE, CROP_SIZE))
    ml_fp16 = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, CROP_SIZE, CROP_SIZE), scale=1.0 / 255.0, color_layout=ct.colorlayout.RGB)],
        outputs=[ct.TensorType(name="probs", dtype=np.float32)],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS16,
    )
    # Palettize large layers (>8192 elements) to 6-bit (uniform, zero sklearn dep) + int8 rest -> ~0.95 MB!
    pal_cfg = cto.OptimizationConfig(global_config=cto.OpPalettizerConfig(mode="uniform", nbits=6, weight_threshold=8192))
    ml_p6 = cto.palettize_weights(ml_fp16, config=pal_cfg)
    op_cfg = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", weight_threshold=256)
    ml_int8 = cto.linear_quantize_weights(ml_p6, config=cto.OptimizationConfig(global_config=op_cfg))
    ml_int8.short_description = f"Peregrine Native 64x64 Icon Refiner ({', '.join(REFINER_CLASSES)})"
    ml_int8.user_defined_metadata["classes"] = ",".join(REFINER_CLASSES)
    ml_int8.user_defined_metadata["context_scale"] = str(CONTEXT_SCALE)

    pkg = out_dir / "PGVisualIconRefiner.mlpackage"
    if pkg.exists():
        shutil.rmtree(pkg)
    ml_int8.save(str(pkg))
    mlc = out_dir / "PGVisualIconRefiner.mlmodelc"
    if mlc.exists():
        shutil.rmtree(mlc)
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(pkg), str(out_dir)], check=True)
    sz = sum(p.stat().st_size for p in mlc.rglob("*") if p.is_file()) / (1024 * 1024)
    return pkg, mlc, sz


def evaluate_two_stage_on_goldval(
    det_pkg: Path,
    refiner_pkg: Path,
    dataset_root: Path,
    *,
    det_conf: float = 0.35,
    prop_conf: float = 0.15,
    refiner_thresh: float = 0.92,
) -> dict[str, Any]:
    import coremltools as ct  # type: ignore

    det_m = ct.models.MLModel(str(det_pkg))
    ref_m = ct.models.MLModel(str(refiner_pkg))
    val_imgs = dataset_root / "images" / "val"
    val_gold = dataset_root / "labels_gold" / "val"
    img_by_stem = {p.stem: p for p in val_imgs.iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png")}

    def iou(a, b):
        ix1, iy1 = max(a[0], b[0]), max(a[1], b[1])
        ix2, iy2 = min(a[2], b[2]), min(a[3], b[3])
        inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
        ua = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
        return inter / ua if ua > 0 else 0.0

    tp = {c: 0 for c in range(len(taxonomy.V2_CLASSES))}
    fp = {c: 0 for c in range(len(taxonomy.V2_CLASSES))}
    fn = {c: 0 for c in range(len(taxonomy.V2_CLASSES))}
    refiner_calls = 0

    for lf in sorted(val_gold.glob("*.txt")):
        if lf.stem not in img_by_stem:
            continue
        with Image.open(img_by_stem[lf.stem]) as im:
            im_rgb = im.convert("RGB")
            det_in = im_rgb.resize((384, 640), Image.Resampling.BICUBIC)
        out = det_m.predict({"image": det_in})
        coords, confs = out["coordinates"], out["confidence"]

        final_preds: list[tuple[int, float, list[float]]] = []
        for i in range(len(coords)):
            cls = int(confs[i].argmax())
            sc = float(confs[i][cls])
            if sc < prop_conf:
                continue
            cx, cy, bw, bh = [float(x) for x in coords[i]]
            box = [cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2]

            # Route icon-like proposals through 64x64 native-crop refiner
            is_icon_cand = (cls in (1, 6, 8, 9, 10)) or (cls == 0 and bw <= 0.16 and bh <= 0.08)
            if is_icon_cand:
                crop = crop_native_square(im_rgb, cx, cy, bw, bh, jitter=False)
                probs = ref_m.predict({"image": crop})["probs"]
                refiner_calls += 1
                best_r = int(np.argmax(probs))
                best_p = float(probs[best_r])
                if best_r == 1 and best_p >= refiner_thresh:
                    # Confirmed close_icon!
                    final_preds.append((6, best_p, box))
                    continue
                elif best_r in (2, 3, 4) and best_p >= 0.80:
                    final_preds.append((REFINER_TO_V2[best_r], best_p, box))
                    continue
                elif cls == 6:
                    # Match PGVisualIconDetector.m: only demote close_icon when refiner predicts background >= 0.50
                    if best_r == 0 and best_p >= 0.50:
                        if sc >= det_conf:
                            final_preds.append((1, sc, box))
                        continue
                    if sc >= det_conf:
                        final_preds.append((6, sc, box))
                    continue

            if sc >= det_conf:
                final_preds.append((cls, sc, box))

        # Same-class IoM (Intersection-over-Min-Area) dedup to suppress concentric duplicate boxes
        deduped_preds: list[tuple[int, float, list[float]]] = []
        for pc, sc, pb in sorted(final_preds, key=lambda x: -x[1]):
            dup = False
            pa = max(1e-9, (pb[2] - pb[0]) * (pb[3] - pb[1]))
            for kc, _, kb in deduped_preds:
                if kc != pc:
                    continue
                ix1, iy1 = max(pb[0], kb[0]), max(pb[1], kb[1])
                ix2, iy2 = min(pb[2], kb[2]), min(pb[3], kb[3])
                inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
                ka = max(1e-9, (kb[2] - kb[0]) * (kb[3] - kb[1]))
                if inter / min(pa, ka) >= 0.65:
                    dup = True
                    break
            if not dup:
                deduped_preds.append((pc, sc, pb))
        final_preds = deduped_preds

        # Load GT & evaluate per class
        gts_by_c: dict[int, list[list[float]]] = {}
        for raw in lf.read_text().splitlines():
            p = raw.split()
            if len(p) >= 5:
                c = int(p[0])
                cx, cy, w, h = [float(x) for x in p[1:5]]
                gts_by_c.setdefault(c, []).append([cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2])

        for c in range(len(taxonomy.V2_CLASSES)):
            c_preds = sorted([(sc, b) for pc, sc, b in final_preds if pc == c], reverse=True)
            c_gts = gts_by_c.get(c, [])
            matched = set()
            for sc, pb in c_preds:
                best_i, best_j = 0.0, -1
                for j, gb in enumerate(c_gts):
                    if j in matched:
                        continue
                    v = iou(pb, gb)
                    if v > best_i:
                        best_i, best_j = v, j
                if best_i >= 0.45 and best_j >= 0:
                    matched.add(best_j)
                    tp[c] += 1
                else:
                    fp[c] += 1
            fn[c] += len(c_gts) - len(matched)

    per_class = {}
    f1s = []
    for c, name in enumerate(taxonomy.V2_CLASSES):
        p = tp[c] / max(1, tp[c] + fp[c]) if (tp[c] + fp[c]) > 0 else 0.0
        r = tp[c] / max(1, tp[c] + fn[c]) if (tp[c] + fn[c]) > 0 else 0.0
        f1 = 2 * p * r / max(1e-9, p + r) if (p + r) > 0 else 0.0
        per_class[name] = {"precision": round(p, 4), "recall": round(r, 4), "f1": round(f1, 4), "tp": tp[c], "fp": fp[c], "fn": fn[c]}
        if (tp[c] + fn[c]) > 0:
            f1s.append(f1)
    return {
        "gt_macro_f1": round(sum(f1s) / max(1, len(f1s)), 4),
        "avg_refiner_calls_per_img": round(refiner_calls / max(1.0, float(len(img_by_stem))), 1),
        "per_class": per_class,
    }


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset_v4_curated"))
    ap.add_argument("--det-pkg", type=Path, default=Path("tools/vision/.local/export_v6_ane_384/int8_c15/PGVisualIconDetector.mlpackage"))
    ap.add_argument("--out-dir", type=Path, default=Path("tools/vision/.local/export_v5_icon_refiner"))
    ap.add_argument("--epochs", type=int, default=18)
    ap.add_argument("--batch", type=int, default=128)
    ap.add_argument("--lr", type=float, default=1.2e-3)
    args = ap.parse_args()

    device = torch.device("mps" if torch.backends.mps.is_available() else ("cuda" if torch.cuda.is_available() else "cpu"))
    print(f"Training 64x64 Native Icon Refiner on {device}...", flush=True)
    samples = extract_train_crops(args.dataset)

    # Balanced sampling so close_icon & rare classes get strong signal without drowning negatives
    class_counts = [sum(1 for _, y in samples if y == c) for c in range(len(REFINER_CLASSES))]
    class_w = [1.0 / max(1, cnt) ** 0.70 for cnt in class_counts]
    sample_weights = [class_w[y] for _, y in samples]
    sampler = WeightedRandomSampler(sample_weights, num_samples=len(samples), replacement=True)

    ds = NativeCropDataset(samples, augment=True)
    loader = DataLoader(ds, batch_size=args.batch, sampler=sampler, num_workers=0)

    model = build_refiner_model().to(device)
    mean = torch.tensor([0.485, 0.456, 0.406], device=device).view(1, 3, 1, 1)
    std = torch.tensor([0.229, 0.224, 0.225], device=device).view(1, 3, 1, 1)
    opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=1e-5)
    crit = nn.CrossEntropyLoss(label_smoothing=0.01)

    for ep in range(1, args.epochs + 1):
        model.train()
        t0 = time.perf_counter()
        loss_s, corr, tot = 0.0, 0, 0
        for x, y in loader:
            x, y = x.to(device), y.to(device)
            opt.zero_grad(set_to_none=True)
            logits = model((x - mean) / std)
            loss = crit(logits, y)
            loss.backward()
            opt.step()
            loss_s += float(loss.item()) * len(y)
            corr += int((logits.argmax(1) == y).sum().item())
            tot += len(y)
        sched.step()
        if ep in (1, 5, 10, 15, args.epochs):
            print(f"epoch {ep:02d}/{args.epochs} loss={loss_s/tot:.4f} acc={corr/tot:.4f} ({time.perf_counter()-t0:.1f}s)", flush=True)

    args.out_dir.mkdir(parents=True, exist_ok=True)
    torch.save({"classes": list(REFINER_CLASSES), "state_dict": model.cpu().state_dict()}, args.out_dir / "pg_visual_icon_refiner.pt")
    ref_pkg, ref_mlc, ref_mb = export_refiner_coreml(model, args.out_dir)
    print(f"Exported Refiner CoreML INT8: {ref_mlc} ({ref_mb:.2f} MB)", flush=True)

    # Sweep refiner_thresh on GoldVal66 combined with V5 D-FINE-Small W6/W8 (8.80 MB)
    print("\n=== TWO-STAGE EVAL: V5 D-FINE-Small W6/W8 (8.80 MB) + Native 64x64 Refiner ===", flush=True)
    best_res = None
    for r_th in [0.70, 0.80, 0.85, 0.90, 0.92, 0.95]:
        res = evaluate_two_stage_on_goldval(args.det_pkg, ref_pkg, args.dataset, det_conf=0.35, prop_conf=0.15, refiner_thresh=r_th)
        cl = res["per_class"]["close_icon"]
        bk = res["per_class"]["back_icon"]
        mm = res["per_class"]["more_menu"]
        pp = res["per_class"]["play_pause"]
        print(
            f"  ref_th={r_th:.2f} | gt_macro_f1={res['gt_macro_f1']:.4f} | "
            f"close P={cl['precision']:.3f} R={cl['recall']:.3f} ({cl['tp']}/{cl['fp']}/{cl['fn']}) | "
            f"back P={bk['precision']:.3f} R={bk['recall']:.3f} | "
            f"more ({mm['tp']}/{mm['fp']}) | play ({pp['tp']}/{pp['fp']}) | avg_crops={res['avg_refiner_calls_per_img']}"
        )
        if best_res is None or cl["f1"] > best_res["per_class"]["close_icon"]["f1"]:
            best_res = res
    (args.out_dir / "two_stage_eval.json").write_text(json.dumps({"refiner_size_mb": round(ref_mb, 2), "best": best_res}, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
