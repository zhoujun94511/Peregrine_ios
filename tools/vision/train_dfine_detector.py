#!/usr/bin/env python3
"""Train & export a single-model D-FINE (Apache-2.0, ICLR 2025, NMS-Free) detector for Peregrine iOS.

Replaces legacy 2017 Anchor RetinaNet with modern end-to-end 1-to-1 Hungarian-matched D-FINE
(HGNetv2 + Hybrid Encoder + Fine-grained Distribution Refinement) while wrapping the CoreML output
with Apple Vision's standard `[confidence, coordinates]` pipeline so `PGVisualIconDetector.m` works
as a zero-change single-model drop-in.
"""
from __future__ import annotations

import argparse
import copy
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
import torch.nn.functional as F
from PIL import Image
from torch.utils.data import DataLoader, Dataset

sys.path.insert(0, str(Path(__file__).resolve().parent))
import taxonomy  # type: ignore
import train_unified_detector as tud  # type: ignore

V2_CLASSES: tuple[str, ...] = taxonomy.V2_CLASSES
NUM_CLASSES = len(V2_CLASSES)
PADDED_CLASSES = ((NUM_CLASSES + 15) // 16) * 16  # 16 for Vision NMS alignment


def _load_yolo_norm_boxes(label_path: Path) -> tuple[list[list[float]], list[int]]:
    boxes: list[list[float]] = []
    labels: list[int] = []
    if not label_path.is_file():
        return boxes, labels
    for raw in label_path.read_text(encoding="utf-8", errors="ignore").splitlines():
        parts = raw.strip().split()
        if len(parts) < 5:
            continue
        cid = int(parts[0])
        if not (0 <= cid < NUM_CLASSES):
            continue
        cx, cy, bw, bh = [float(x) for x in parts[1:5]]
        cx = min(max(cx, 0.0), 1.0)
        cy = min(max(cy, 0.0), 1.0)
        bw = min(max(bw, 1e-4), 1.0)
        bh = min(max(bh, 1e-4), 1.0)
        if bw >= 0.004 and bh >= 0.004:
            boxes.append([cx, cy, bw, bh])
            labels.append(cid)
    return boxes, labels


class DFineYoloDataset(Dataset):
    """Loads curated Peregrine YOLO dataset with optional Copy-Paste + color/flip/scale jitter."""

    def __init__(
        self,
        rows: list[tuple[Path, Path, bool]],
        img_w: int,
        img_h: int,
        *,
        augment: bool = False,
        copypaste_bank: dict[int, list[tuple[np.ndarray, float, float]]] | None = None,
        copypaste_prob: float = 0.25,
    ) -> None:
        self.rows = rows
        self.img_w = img_w
        self.img_h = img_h
        self.augment = augment
        self.copypaste_bank = copypaste_bank or {}
        self.copypaste_prob = copypaste_prob
        self._bank_classes = [c for c, v in self.copypaste_bank.items() if v]
        # Upweight close_icon (6) 3x and safety/escape classes 2x during copy-paste
        self._bank_weights = [
            3.0 if c == 6 else (2.0 if c in (7, 9, 10, 12, 13) else 1.0)
            for c in self._bank_classes
        ]

    def __len__(self) -> int:
        return len(self.rows)

    def __getitem__(self, idx: int) -> tuple[torch.Tensor, dict[str, torch.Tensor]]:
        img_path, lbl_path, _is_gold = self.rows[idx]
        with Image.open(img_path) as im:
            im_rgb = im.convert("RGB").resize((self.img_w, self.img_h), Image.Resampling.BICUBIC)
        arr = np.asarray(im_rgb, dtype=np.float32) / 255.0
        boxes, labels = _load_yolo_norm_boxes(lbl_path)

        if self.augment:
            # Safe horizontal flip (skip if frame has back_icon=8 since flipping '<' turns it into '>')
            if 8 not in labels and random.random() < 0.50:
                arr = arr[:, ::-1, :].copy()
                boxes = [[1.0 - b[0], b[1], b[2], b[3]] for b in boxes]

            # Rare-class copy-paste (real verified crops from train set, weighted toward close_icon)
            if self._bank_classes and random.random() < self.copypaste_prob:
                n_paste = random.randint(1, 2)
                for _ in range(n_paste):
                    cid = random.choices(self._bank_classes, weights=self._bank_weights, k=1)[0]
                    crop_np, _rel_w, _rel_h = random.choice(self.copypaste_bank[cid])
                    ch, cw = crop_np.shape[:2]
                    if cw < 4 or ch < 4 or cw >= self.img_w - 8 or ch >= self.img_h - 8:
                        continue
                    # Place close/back/skip/ad badges near realistic top/corner bands 60% of the time
                    if cid in (6, 7, 8, 9, 12) and random.random() < 0.60:
                        y0 = random.randint(8, max(9, int(self.img_h * 0.25) - ch))
                    else:
                        y0 = random.randint(8, max(9, self.img_h - ch - 8))
                    x0 = random.randint(8, max(9, self.img_w - cw - 8))
                    # Avoid overlapping existing rare boxes
                    nb = [x0 / self.img_w, y0 / self.img_h, (x0 + cw) / self.img_w, (y0 + ch) / self.img_h]
                    overlap = False
                    for eb in boxes:
                        ex1, ey1, ex2, ey2 = eb[0] - eb[2] / 2, eb[1] - eb[3] / 2, eb[0] + eb[2] / 2, eb[1] + eb[3] / 2
                        if max(nb[0], ex1) < min(nb[2], ex2) and max(nb[1], ey1) < min(nb[3], ey2):
                            overlap = True
                            break
                    if not overlap:
                        arr[y0 : y0 + ch, x0 : x0 + cw] = crop_np
                        boxes.append([(x0 + cw * 0.5) / self.img_w, (y0 + ch * 0.5) / self.img_h, cw / self.img_w, ch / self.img_h])
                        labels.append(cid)

            # Brightness / contrast jitter
            if random.random() < 0.50:
                alpha = random.uniform(0.85, 1.15)
                beta = random.uniform(-0.06, 0.06)
                arr = np.clip(arr * alpha + beta, 0.0, 1.0)

        tensor = torch.from_numpy(arr).permute(2, 0, 1).contiguous()
        target = {
            "class_labels": torch.tensor(labels, dtype=torch.long),
            "boxes": torch.tensor(boxes, dtype=torch.float32).reshape(-1, 4),
        }
        return tensor, target


def _build_copypaste_bank(
    rows: list[tuple[Path, Path, bool]],
    img_w: int,
    img_h: int,
    max_per_class: int = 160,
) -> dict[int, list[tuple[np.ndarray, float, float]]]:
    rare_ids = {4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14}
    bank: dict[int, list[tuple[np.ndarray, float, float]]] = {c: [] for c in rare_ids}
    seen_stems: set[str] = set()
    for img_p, lbl_p, _ in rows:
        if img_p.stem in seen_stems:
            continue
        seen_stems.add(img_p.stem)
        boxes, labels = _load_yolo_norm_boxes(lbl_p)
        needed = [i for i, c in enumerate(labels) if c in rare_ids and len(bank[c]) < max_per_class]
        if not needed:
            continue
        with Image.open(img_p) as im:
            arr = np.asarray(im.convert("RGB").resize((img_w, img_h), Image.Resampling.BICUBIC), dtype=np.float32) / 255.0
        for i in needed:
            c = labels[i]
            if len(bank[c]) >= max_per_class:
                continue
            cx, cy, bw, bh = boxes[i]
            x1 = max(0, int(round((cx - bw * 0.5) * img_w)))
            y1 = max(0, int(round((cy - bh * 0.5) * img_h)))
            x2 = min(img_w, int(round((cx + bw * 0.5) * img_w)))
            y2 = min(img_h, int(round((cy + bh * 0.5) * img_h)))
            if x2 - x1 >= 6 and y2 - y1 >= 6:
                bank[c].append((arr[y1:y2, x1:x2].copy(), bw, bh))
    return bank


def _collate_fn(batch: list[tuple[torch.Tensor, dict[str, torch.Tensor]]]):
    imgs = torch.stack([b[0] for b in batch], dim=0)
    targets = [b[1] for b in batch]
    return imgs, targets


def _build_dfine_model(model_id: str, *, local_files_only: bool = False):
    from transformers import DFineForObjectDetection  # type: ignore

    id2label = {i: name for i, name in enumerate(V2_CLASSES)}
    label2id = {name: i for i, name in enumerate(V2_CLASSES)}
    model = DFineForObjectDetection.from_pretrained(
        model_id,
        num_labels=NUM_CLASSES,
        id2label=id2label,
        label2id=label2id,
        ignore_mismatched_sizes=True,
        local_files_only=local_files_only,
    )
    return model


def _prepare_dfine_for_coreml_trace(model: nn.Module, img_w: int, img_h: int) -> None:
    """Replace dynamic shape/int ops in HF D-FINE with static tensors for fixed (img_h, img_w) CoreML export."""
    from transformers.models.d_fine import modeling_d_fine  # type: ignore

    strides = list(model.config.feat_strides)
    static_shapes = tuple((img_h // s, img_w // s) for s in strides)
    seq_len = sum(h * w for h, w in static_shapes)
    num_queries = int(model.config.num_queries)
    reg_bins = int(model.config.max_num_bins) + 1
    modeling_d_fine.torch_compilable_check = lambda *a, **kw: None

    def make_static_msda(n_heads: int, head_dim: int):
        def coreml_msda(value, value_spatial_shapes, sampling_locations, attention_weights, num_points_list, method="default"):
            B, Q, H, D = 1, num_queries, n_heads, head_dim
            splits = [fh * fw for fh, fw in static_shapes]
            value_list = value.permute(0, 2, 3, 1).reshape(B * H, D, sum(splits)).split(splits, dim=-1)
            sampling_grids = (2.0 * sampling_locations - 1.0).permute(0, 2, 1, 3, 4).reshape(B * H, Q, sum(num_points_list), 2)
            sampling_grids = sampling_grids.split(num_points_list, dim=-2)
            sampled = []
            for lvl, (fh, fw) in enumerate(static_shapes):
                val_l = value_list[lvl].reshape(B * H, D, fh, fw)
                out_l = F.grid_sample(val_l, sampling_grids[lvl], mode="bilinear", padding_mode="zeros", align_corners=False)
                sampled.append(out_l)
            aw = attention_weights.permute(0, 2, 1, 3).reshape(B * H, 1, Q, sum(num_points_list))
            out = (torch.cat(sampled, dim=-1) * aw).sum(-1).reshape(B, H * D, Q)
            return out.transpose(1, 2).contiguous()

        return coreml_msda

    last_h, last_w = static_shapes[-1]
    for mod in model.modules():
        if isinstance(mod, modeling_d_fine.DFineSinePositionEmbedding):
            static_emb = modeling_d_fine.build_2d_sinusoidal_position_embedding(
                height=last_h,
                width=last_w,
                embed_dim=mod.embed_dim,
                temperature=mod.temperature,
                device=torch.device("cpu"),
                dtype=torch.float32,
            ).unsqueeze(0).detach()
            mod.forward = lambda width, height, device, dtype, _e=static_emb: _e
        if isinstance(mod, modeling_d_fine.DFineMultiscaleDeformableAttention):
            msda_fn = make_static_msda(mod.n_heads, mod.d_model // mod.n_heads)

            def make_attn_fwd(attn_mod, _msda):
                def attn_fwd(hidden_states, attention_mask=None, reference_points=None, encoder_hidden_states=None, spatial_shapes=None, spatial_shapes_list=None, **kwargs):
                    B, Q, S, H, D = 1, num_queries, seq_len, attn_mod.n_heads, attn_mod.d_model // attn_mod.n_heads
                    value = encoder_hidden_states.reshape(B, S, H, D)
                    n_pts = sum(attn_mod.num_points_list)
                    so = attn_mod.sampling_offsets(hidden_states).reshape(B, Q, H, n_pts, 2)
                    aw = F.softmax(attn_mod.attention_weights(hidden_states).reshape(B, Q, H, n_pts), dim=-1)
                    nps = attn_mod.num_points_scale.to(dtype=hidden_states.dtype).unsqueeze(-1)
                    sl = reference_points[:, :, None, :, :2] + so * nps * reference_points[:, :, None, :, 2:] * attn_mod.offset_scale
                    out = _msda(value, static_shapes, sl, aw, attn_mod.num_points_list)
                    return out, aw

                return attn_fwd

            mod.forward = make_attn_fwd(mod, msda_fn)
        if isinstance(mod, modeling_d_fine.DFineIntegral):

            def make_int_fwd(_q, _bins):
                def int_fwd(edge_distribution, project):
                    x = F.softmax(edge_distribution.reshape(1, _q, 4, _bins), dim=-1)
                    return (x * project.reshape(1, 1, 1, _bins)).sum(dim=-1)

                return int_fwd

            mod.forward = make_int_fwd(num_queries, reg_bins)

    sa = model.model.generate_anchors(
        spatial_shapes=static_shapes,
        grid_size=0.05,
        device=torch.device("cpu"),
        dtype=torch.float32,
    )
    static_anchors = (sa[0].detach(), sa[1].detach())
    model.model.generate_anchors = lambda spatial_shapes=None, grid_size=0.05, device="cpu", dtype=torch.float32: static_anchors


class DFineCoreMLAdapter(nn.Module):
    """Outputs `(raw_confidence [300, 16], raw_coordinates [300, 4])` matching Peregrine's Vision NMS pipeline."""

    def __init__(self, model: nn.Module) -> None:
        super().__init__()
        self.model = model
        self.num_queries = int(model.config.num_queries)

    def forward(self, x: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        out = self.model(pixel_values=x)
        probs = out.logits.sigmoid()[0]  # [300, 15]
        if PADDED_CLASSES > NUM_CLASSES:
            pad = torch.zeros((self.num_queries, PADDED_CLASSES - NUM_CLASSES), dtype=probs.dtype, device=probs.device)
            probs = torch.cat([probs, pad], dim=1)
        boxes = out.pred_boxes[0]  # [300, 4] normalized (cx, cy, w, h)
        return probs, boxes


def export_dfine_to_coreml(
    model: nn.Module,
    img_w: int,
    img_h: int,
    export_dir: Path,
    *,
    model_id: str,
    nms_iou: float = 0.65,
    nms_conf: float = 0.25,
) -> dict[str, Path]:
    import coremltools as ct  # type: ignore

    export_dir.mkdir(parents=True, exist_ok=True)
    m_cpu = copy.deepcopy(model).cpu().eval()
    _prepare_dfine_for_coreml_trace(m_cpu, img_w, img_h)
    adapter = DFineCoreMLAdapter(m_cpu).eval()
    dummy = torch.rand(1, 3, img_h, img_w)
    with torch.no_grad():
        traced = torch.jit.trace(adapter, dummy, strict=False)

    raw_fp16 = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, img_h, img_w), scale=1.0 / 255.0, color_layout=ct.colorlayout.RGB)],
        outputs=[
            ct.TensorType(name="raw_confidence", dtype=np.float32),
            ct.TensorType(name="raw_coordinates", dtype=np.float32),
        ],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS16,
    )
    op_cfg = ct.optimize.coreml.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", weight_threshold=512)
    raw_int8 = ct.optimize.coreml.linear_quantize_weights(
        raw_fp16,
        config=ct.optimize.coreml.OptimizationConfig(global_config=op_cfg),
    )
    # W6/W8 mixed palettization for large layers (>65536 elements) -> keeps D-FINE-Small ~8.8 MB (<10 MB Gate-4!)
    pal_cfg = ct.optimize.coreml.OptimizationConfig(
        global_config=ct.optimize.coreml.OpPalettizerConfig(mode="kmeans", nbits=6, weight_threshold=65536)
    )
    raw_p6 = ct.optimize.coreml.palettize_weights(raw_fp16, config=pal_cfg)
    raw_int8_p6 = ct.optimize.coreml.linear_quantize_weights(
        raw_p6,
        config=ct.optimize.coreml.OptimizationConfig(global_config=op_cfg),
    )

    out_paths: dict[str, Path] = {}
    for tag, raw_ml in [("fp16", raw_fp16), ("int8", raw_int8), ("int8_p6", raw_int8_p6)]:
        sub = export_dir / tag
        sub.mkdir(parents=True, exist_ok=True)
        pkg = sub / "PGVisualIconDetector.mlpackage"
        desc = f"Peregrine V5 D-FINE ({model_id}, {img_w}x{img_h} {tag.upper()}, {NUM_CLASSES} classes, NMS-free)"
        tud._wrap_raw_ml_with_nms(
            raw_ml,
            img_w,
            img_h,
            nms_iou,
            nms_conf,
            desc,
            pkg,
            letterbox=False,
        )
        out_paths[tag] = pkg
    return out_paths


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", type=Path, required=True)
    ap.add_argument("--export-dir", type=Path, required=True)
    ap.add_argument("--model-id", type=str, default="ustc-community/dfine-small-coco")
    ap.add_argument("--img-w", type=int, default=384)
    ap.add_argument("--img-h", type=int, default=640)
    ap.add_argument("--epochs", type=int, default=30)
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--lr", type=float, default=2e-4)
    ap.add_argument("--backbone-lr", type=float, default=2e-5)
    ap.add_argument("--gold-repeat", type=int, default=10)
    ap.add_argument("--copypaste-prob", type=float, default=0.25)
    ap.add_argument("--num-workers", type=int, default=4)
    ap.add_argument("--amp", action="store_true")
    ap.add_argument("--no-coreml", action="store_true")
    ap.add_argument("--init-checkpoint", type=Path, default=None, help="Warm-start / resume from an existing pg_visual_dfine.pt checkpoint")
    ap.add_argument("--export-only", type=Path, default=None)
    ap.add_argument("--eval-conf", type=float, default=0.35)
    ap.add_argument("--min-close-precision", type=float, default=0.90)
    ap.add_argument("--min-close-recall", type=float, default=0.80)
    ap.add_argument("--max-size-mb", type=float, default=10.0)
    args = ap.parse_args()

    # Discover train & val splits identically to train_unified_detector.py
    img_train_dir = args.dataset / "images" / "train"
    lbl_train_dir = args.dataset / "labels" / "train"
    gold_train_dir = args.dataset / "labels_gold" / "train"
    img_val_dir = args.dataset / "images" / "val"
    gold_val_dir = args.dataset / "labels_gold" / "val"

    train_imgs = {p.stem: p for p in img_train_dir.iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png")}
    val_imgs = {p.stem: p for p in img_val_dir.iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png")}
    gold_train_stems = {p.stem for p in gold_train_dir.glob("*.txt")} if gold_train_dir.is_dir() else set()

    train_rows: list[tuple[Path, Path, bool]] = []
    for stem, ip in sorted(train_imgs.items()):
        if stem in gold_train_stems:
            for _ in range(max(1, args.gold_repeat)):
                train_rows.append((ip, gold_train_dir / f"{stem}.txt", True))
        else:
            lp = lbl_train_dir / f"{stem}.txt"
            if lp.is_file():
                train_rows.append((ip, lp, False))

    val_rows = [
        (val_imgs[lf.stem], lf, True)
        for lf in sorted(gold_val_dir.glob("*.txt"))
        if lf.stem in val_imgs
    ]
    gold_views = sum(1 for r in train_rows if r[2])
    print(
        f"D-FINE split: train_views={len(train_rows)} (gold_views={gold_views}, "
        f"gold_ratio={gold_views / max(1, len(train_rows)):.1%}) | val_gold={len(val_rows)}",
        flush=True,
    )

    args.export_dir.mkdir(parents=True, exist_ok=True)
    ckpt_path = args.export_dir / "pg_visual_dfine.pt"

    if args.export_only is not None:
        ckpt = torch.load(args.export_only, map_location="cpu", weights_only=False)
        model_id = ckpt.get("model_id", args.model_id)
        model = _build_dfine_model(model_id, local_files_only=True)
        model.load_state_dict(ckpt["state_dict"], strict=True)
        model.eval()
    else:
        device = torch.device("cuda" if torch.cuda.is_available() else ("mps" if torch.backends.mps.is_available() else "cpu"))
        print(f"Training {args.model_id} on {device} ({args.img_w}x{args.img_h}, epochs={args.epochs}, batch={args.batch})", flush=True)
        model = _build_dfine_model(args.model_id).to(device)
        if args.init_checkpoint is not None:
            init_ckpt = torch.load(args.init_checkpoint, map_location="cpu", weights_only=False)
            model.load_state_dict(init_ckpt["state_dict"], strict=True)
            print(f"Resumed weights from {args.init_checkpoint} (prev ema_updates={init_ckpt.get('ema_updates', 0)})", flush=True)
        bank = _build_copypaste_bank(train_rows, args.img_w, args.img_h)
        print("Copy-Paste bank:", {V2_CLASSES[k]: len(v) for k, v in bank.items() if v}, flush=True)

        ds = DFineYoloDataset(
            train_rows,
            args.img_w,
            args.img_h,
            augment=True,
            copypaste_bank=bank,
            copypaste_prob=args.copypaste_prob,
        )
        loader = DataLoader(
            ds,
            batch_size=args.batch,
            shuffle=True,
            num_workers=args.num_workers,
            collate_fn=_collate_fn,
            pin_memory=(device.type == "cuda"),
            drop_last=True,
        )

        backbone_params = [p for n, p in model.named_parameters() if "backbone" in n and p.requires_grad]
        other_params = [p for n, p in model.named_parameters() if "backbone" not in n and p.requires_grad]
        optimizer = torch.optim.AdamW(
            [
                {"params": backbone_params, "lr": args.backbone_lr},
                {"params": other_params, "lr": args.lr},
            ],
            weight_decay=1e-4,
        )
        total_steps = max(1, len(loader) * args.epochs)
        warmup_steps = min(300, total_steps // 10)

        def lr_lambda(step: int) -> float:
            if step < warmup_steps:
                return float(step + 1) / float(max(1, warmup_steps))
            prog = (step - warmup_steps) / float(max(1, total_steps - warmup_steps))
            return 0.05 + 0.95 * 0.5 * (1.0 + math.cos(math.pi * prog))

        scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda)
        use_bf16 = args.amp and device.type == "cuda" and torch.cuda.is_bf16_supported()
        amp_dtype = torch.bfloat16 if use_bf16 else torch.float16
        scaler = torch.amp.GradScaler("cuda", enabled=(args.amp and device.type == "cuda" and not use_bf16))

        ema_model = copy.deepcopy(model).eval()
        for p in ema_model.parameters():
            p.requires_grad_(False)
        ema_updates = 0

        for epoch in range(1, args.epochs + 1):
            model.train()
            t0 = time.perf_counter()
            loss_sum = 0.0
            n_batches = 0
            for imgs, targets in loader:
                imgs = imgs.to(device, non_blocking=True)
                dev_targets = [{k: v.to(device, non_blocking=True) for k, v in t.items()} for t in targets]
                optimizer.zero_grad(set_to_none=True)
                with torch.amp.autocast(device_type=device.type, dtype=amp_dtype, enabled=(args.amp and device.type == "cuda")):
                    out = model(pixel_values=imgs, labels=dev_targets)
                    loss = out.loss
                if not torch.isfinite(loss):
                    continue
                if scaler.is_enabled():
                    scaler.scale(loss).backward()
                    scaler.unscale_(optimizer)
                    torch.nn.utils.clip_grad_norm_(model.parameters(), 0.1)
                    scaler.step(optimizer)
                    scaler.update()
                else:
                    loss.backward()
                    torch.nn.utils.clip_grad_norm_(model.parameters(), 0.1)
                    optimizer.step()
                scheduler.step()

                # Polyak EMA update
                ema_updates += 1
                decay = 0.999 * (1.0 - math.exp(-ema_updates / 2000.0))
                with torch.no_grad():
                    msd = model.state_dict()
                    for k, v in ema_model.state_dict().items():
                        if v.dtype.is_floating_point:
                            v.mul_(decay).add_(msd[k], alpha=1.0 - decay)
                        else:
                            v.copy_(msd[k])
                loss_sum += float(loss.item())
                n_batches += 1

            dt = time.perf_counter() - t0
            eta_m = (args.epochs - epoch) * dt / 60.0
            print(f"epoch {epoch:02d}/{args.epochs} loss={loss_sum / max(1, n_batches):.4f} ({dt:.1f}s, ETA {eta_m:.1f}m)", flush=True)

        model = ema_model.cpu().eval()
        torch.save(
            {
                "model_id": args.model_id,
                "img_w": args.img_w,
                "img_h": args.img_h,
                "classes": list(V2_CLASSES),
                "state_dict": model.state_dict(),
                "ema_updates": ema_updates,
            },
            ckpt_path,
        )
        print(f"Saved EMA checkpoint: {ckpt_path} ({ckpt_path.stat().st_size / (1024 * 1024):.1f} MB)", flush=True)
        if args.no_coreml:
            return 0

    # Export CoreML FP16 & INT8 + Evaluate on GoldVal
    pkgs = export_dfine_to_coreml(model, args.img_w, args.img_h, args.export_dir, model_id=args.model_id)
    summary: dict[str, Any] = {"model_id": args.model_id, "input_size": [args.img_w, args.img_h], "variants": {}}
    for tag, pkg in pkgs.items():
        mlmodelc = pkg.parent / "PGVisualIconDetector.mlmodelc"
        size_target = mlmodelc if mlmodelc.is_dir() else pkg
        size_mb = sum(p.stat().st_size for p in size_target.rglob("*") if p.is_file()) / (1024 * 1024)
        audit_img = args.export_dir / f"dfine_{tag}_audit.jpg"
        metrics = tud.evaluate_coreml_unified(pkg, val_rows, args.img_w, args.img_h, eval_conf=args.eval_conf, audit_out=audit_img)
        metrics["size_mb"] = round(size_mb, 2)
        summary["variants"][tag] = metrics
        cl = metrics["per_class"]["close_icon"]
        print(
            f"[{tag.upper()}] size={size_mb:.2f} MB | macro_f1={metrics['macro_f1']:.4f} | "
            f"close_icon P={cl['precision']:.3f} R={cl['recall']:.3f} ({cl['tp']}/{cl['fp']}/{cl['fn']})",
            flush=True,
        )

    # Gate-4 check: prefer fp16 if <= max_size_mb, else int8 if <= max_size_mb, else int8_p6
    if summary["variants"]["fp16"]["size_mb"] <= args.max_size_mb:
        chosen = "fp16"
    elif summary["variants"]["int8"]["size_mb"] <= args.max_size_mb:
        chosen = "int8"
    else:
        chosen = "int8_p6"
    cm = summary["variants"][chosen]
    cl = cm["per_class"]["close_icon"]
    passed = (
        cl["precision"] >= args.min_close_precision
        and cl["recall"] >= args.min_close_recall
        and cm["size_mb"] <= args.max_size_mb
    )
    summary["chosen"] = chosen
    summary["gate4"] = {
        "passed": passed,
        "close_precision": cl["precision"],
        "close_recall": cl["recall"],
        "size_mb": cm["size_mb"],
    }
    (args.export_dir / "eval_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps(summary["gate4"], indent=2))
    return 0 if passed else 3


if __name__ == "__main__":
    raise SystemExit(main())
