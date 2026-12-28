#!/usr/bin/env python3
"""Train & export Peregrine V6: 100% Pure-ANE Apache-2.0 Anchor-Free Detector.

Architecture:
  - Backbone + Neck: HGNetv2-S + HybridEncoder (AIFI global self-attention + CCFF/PAFPN, Apache-2.0),
    warm-started from COCO-48.5-AP `ustc-community/dfine-small-coco` (or our trained V5 checkpoint).
  - Head: Shared-128ch Decoupled Anchor-Free DFL Head (zero TopK, zero grid_sample -> 100% PURE ANE,
    5.03 ms on Mac ANE / ~15 ms on iPhone 15 Pro Max, 6.20 MB INT8!).
  - Training Loss: Task-Aligned Assigner (TAL) + Varifocal/BCE + CIoU + Distribution Focal Loss (DFL).
"""
from __future__ import annotations

import argparse
import copy
import json
import math
import random
import shutil
import sys
import time
from pathlib import Path
from typing import Any

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from PIL import Image
from torch.utils.data import DataLoader

sys.path.insert(0, str(Path(__file__).resolve().parent))
import taxonomy  # type: ignore
import train_dfine_detector as tdf  # type: ignore
import train_unified_detector as tud  # type: ignore

V2_CLASSES: tuple[str, ...] = taxonomy.V2_CLASSES
NUM_CLASSES = len(V2_CLASSES)
PADDED_CLASSES = ((NUM_CLASSES + 15) // 16) * 16  # 16


class DWConvBNAct(nn.Module):
    def __init__(self, c1: int, c2: int, k: int = 3) -> None:
        super().__init__()
        self.dw = nn.Conv2d(c1, c1, k, 1, k // 2, groups=c1, bias=False)
        self.pw = nn.Conv2d(c1, c2, 1, 1, 0, bias=False)
        self.bn = nn.BatchNorm2d(c2)
        self.act = nn.SiLU(inplace=True)

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.act(self.bn(self.pw(self.dw(x))))


class SharedDecoupledDFLHead(nn.Module):
    """Shared-tower RTMDet/PP-YOLOE+ decoupled anchor-free DFL head (~0.45 MB INT8, 100% pure ANE)."""

    def __init__(
        self,
        in_ch: int = 256,
        mid_ch: int = 128,
        num_classes: int = NUM_CLASSES,
        reg_max: int = 16,
        strides: tuple[int, ...] = (8, 16, 32),
    ) -> None:
        super().__init__()
        self.num_classes = num_classes
        self.reg_max = reg_max
        self.strides = strides
        self.stem = nn.Sequential(
            nn.Conv2d(in_ch, mid_ch, 1, bias=False),
            nn.BatchNorm2d(mid_ch),
            nn.SiLU(inplace=True),
        )
        self.cls_tower = nn.Sequential(DWConvBNAct(mid_ch, mid_ch, 3), DWConvBNAct(mid_ch, mid_ch, 3))
        self.reg_tower = nn.Sequential(DWConvBNAct(mid_ch, mid_ch, 3), DWConvBNAct(mid_ch, mid_ch, 3))
        self.cls_pred = nn.Conv2d(mid_ch, num_classes, 1)
        self.reg_pred = nn.Conv2d(mid_ch, 4 * reg_max, 1)
        self.register_buffer("proj", torch.arange(reg_max, dtype=torch.float32))
        # Prior prob init for stable focal/VFL convergence
        nn.init.constant_(self.cls_pred.bias, -math.log((1.0 - 0.01) / 0.01))
        nn.init.constant_(self.reg_pred.bias, 1.0)

    def forward_raw(self, feats: list[torch.Tensor]) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
        """Returns concatenated `(cls_logits [B,N,C], reg_dist [B,N,4,reg_max], anchor_pts [N,2], stride_t [N,1])`."""
        b = feats[0].shape[0]
        device = feats[0].device
        cls_list, reg_list, pts_list, str_list = [], [], [], []
        for f, stride in zip(feats, self.strides):
            _, _, h, w = f.shape
            s = self.stem(f)
            cls_l = self.cls_pred(self.cls_tower(s)).flatten(2).transpose(1, 2)  # [B, h*w, C]
            reg_l = self.reg_pred(self.reg_tower(s)).reshape(b, 4, self.reg_max, h * w).permute(0, 3, 1, 2)  # [B, h*w, 4, R]
            gy, gx = torch.meshgrid(
                torch.arange(h, device=device, dtype=torch.float32) + 0.5,
                torch.arange(w, device=device, dtype=torch.float32) + 0.5,
                indexing="ij",
            )
            pts = torch.stack([gx.reshape(-1), gy.reshape(-1)], dim=-1) * float(stride)
            cls_list.append(cls_l)
            reg_list.append(reg_l)
            pts_list.append(pts)
            str_list.append(torch.full((h * w, 1), float(stride), device=device, dtype=torch.float32))
        return (
            torch.cat(cls_list, dim=1),
            torch.cat(reg_list, dim=1),
            torch.cat(pts_list, dim=0),
            torch.cat(str_list, dim=0),
        )

    def forward_coreml(self, feats: list[torch.Tensor], img_w: int = 384, img_h: int = 640) -> tuple[torch.Tensor, torch.Tensor]:
        """Static B=1 CoreML-friendly forward (zero dynamic ops, 100% pure ANE)."""
        all_probs, all_boxes = [], []
        for f, stride in zip(feats, self.strides):
            h, w = img_h // stride, img_w // stride
            s = self.stem(f)
            cls_logits = self.cls_pred(self.cls_tower(s))
            reg_dist = self.reg_pred(self.reg_tower(s))
            reg_dist = F.softmax(reg_dist.reshape(1, 4, self.reg_max, h * w), dim=2)
            ltrb = (reg_dist * self.proj.view(1, 1, self.reg_max, 1)).sum(dim=2) * float(stride)
            gy, gx = torch.meshgrid(
                torch.arange(h, dtype=torch.float32) + 0.5,
                torch.arange(w, dtype=torch.float32) + 0.5,
                indexing="ij",
            )
            cx_grid = (gx.reshape(-1) * float(stride)).to(f.device)
            cy_grid = (gy.reshape(-1) * float(stride)).to(f.device)
            x1 = (cx_grid - ltrb[0, 0]).clamp(0.0, float(img_w))
            y1 = (cy_grid - ltrb[0, 1]).clamp(0.0, float(img_h))
            x2 = (cx_grid + ltrb[0, 2]).clamp(0.0, float(img_w))
            y2 = (cy_grid + ltrb[0, 3]).clamp(0.0, float(img_h))
            boxes = torch.stack(
                [
                    ((x1 + x2) * 0.5) / float(img_w),
                    ((y1 + y2) * 0.5) / float(img_h),
                    (x2 - x1).clamp(min=0.0) / float(img_w),
                    (y2 - y1).clamp(min=0.0) / float(img_h),
                ],
                dim=-1,
            )
            probs = cls_logits.sigmoid()[0].flatten(1).transpose(0, 1)
            all_probs.append(probs)
            all_boxes.append(boxes)
        probs = torch.cat(all_probs, dim=0)
        pad = torch.zeros_like(probs[:, :1]).expand(-1, PADDED_CLASSES - NUM_CLASSES)
        return torch.cat([probs, pad], dim=1), torch.cat(all_boxes, dim=0)


class PureANEDetectorV6(nn.Module):
    def __init__(self, dfine_model: nn.Module, img_w: int = 384, img_h: int = 640) -> None:
        super().__init__()
        self.img_w = img_w
        self.img_h = img_h
        self.backbone = dfine_model.model.backbone
        self.input_proj = dfine_model.model.encoder_input_proj
        self.encoder = dfine_model.model.encoder
        self.head = SharedDecoupledDFLHead(256, 128, NUM_CLASSES, reg_max=16)
        self.register_buffer("pm", torch.ones((1, img_h, img_w), dtype=torch.long))

    def extract_feats(self, x: torch.Tensor) -> list[torch.Tensor]:
        b = x.shape[0]
        pm = self.pm.expand(b, -1, -1) if b > 1 else self.pm
        feats = self.backbone(x, pm)
        projs = [proj(f[0]) for proj, f in zip(self.input_proj, feats)]
        enc = self.encoder(projs)
        return list(enc.last_hidden_state)

    def forward(self, x: torch.Tensor):
        feats = self.extract_feats(x)
        return self.head.forward_raw(feats)


def _bbox_ciou(pred: torch.Tensor, target: torch.Tensor, eps: float = 1e-7) -> torch.Tensor:
    """Pairwise or elementwise CIoU for xyxy boxes `[..., 4]`."""
    px1, py1, px2, py2 = pred.unbind(-1)
    gx1, gy1, gx2, gy2 = target.unbind(-1)
    ix1, iy1 = torch.maximum(px1, gx1), torch.maximum(py1, gy1)
    ix2, iy2 = torch.minimum(px2, gx2), torch.minimum(py2, gy2)
    inter = (ix2 - ix1).clamp(min=0.0) * (iy2 - iy1).clamp(min=0.0)
    pw, ph = (px2 - px1).clamp(min=eps), (py2 - py1).clamp(min=eps)
    gw, gh = (gx2 - gx1).clamp(min=eps), (gy2 - gy1).clamp(min=eps)
    union = pw * ph + gw * gh - inter + eps
    iou = inter / union
    cw = (torch.maximum(px2, gx2) - torch.minimum(px1, gx1)).clamp(min=eps)
    ch = (torch.maximum(py2, gy2) - torch.minimum(py1, gy1)).clamp(min=eps)
    c2 = cw * cw + ch * ch + eps
    rho2 = ((px1 + px2 - gx1 - gx2) ** 2 + (py1 + py2 - gy1 - gy2) ** 2) * 0.25
    v = (4.0 / (math.pi ** 2)) * (torch.atan(gw / gh) - torch.atan(pw / ph)) ** 2
    with torch.no_grad():
        alpha = v / (1.0 - iou + v + eps)
    return iou - (rho2 / c2 + alpha * v)


def _compute_tal_dfl_loss(
    cls_logits: torch.Tensor,
    reg_dist: torch.Tensor,
    anchor_pts: torch.Tensor,
    stride_t: torch.Tensor,
    targets: list[dict[str, torch.Tensor]],
    img_w: int,
    img_h: int,
    reg_max: int = 16,
    topk: int = 10,
) -> torch.Tensor:
    """Task-Aligned Assigner (TAL) + Quality-Aligned BCE + CIoU + DFL loss."""
    b, n_anchors, num_c = cls_logits.shape
    device = cls_logits.device
    proj = torch.arange(reg_max, device=device, dtype=torch.float32)

    # Decode predicted boxes in pixel xyxy: [B, N, 4]
    ltrb_pred = (F.softmax(reg_dist, dim=-1) * proj.view(1, 1, 1, reg_max)).sum(dim=-1) * stride_t.unsqueeze(0)
    pred_x1y1 = anchor_pts.unsqueeze(0) - ltrb_pred[..., :2]
    pred_x2y2 = anchor_pts.unsqueeze(0) + ltrb_pred[..., 2:]
    pred_xyxy = torch.cat([pred_x1y1, pred_x2y2], dim=-1)
    pred_scores = cls_logits.detach().sigmoid()

    target_scores = torch.zeros((b, n_anchors, num_c), device=device, dtype=torch.float32)
    pos_mask_all = torch.zeros((b, n_anchors), device=device, dtype=torch.bool)
    assigned_gt_xyxy = torch.zeros((b, n_anchors, 4), device=device, dtype=torch.float32)

    with torch.no_grad():
        for bi in range(b):
            gt_cls = targets[bi]["class_labels"]
            gt_norm = targets[bi]["boxes"]
            m = gt_cls.shape[0]
            if m == 0:
                continue
            # Convert normalized cxcywh -> pixel xyxy
            gx1 = (gt_norm[:, 0] - gt_norm[:, 2] * 0.5) * img_w
            gy1 = (gt_norm[:, 1] - gt_norm[:, 3] * 0.5) * img_h
            gx2 = (gt_norm[:, 0] + gt_norm[:, 2] * 0.5) * img_w
            gy2 = (gt_norm[:, 1] + gt_norm[:, 3] * 0.5) * img_h
            gt_xyxy = torch.stack([gx1, gy1, gx2, gy2], dim=-1)  # [M, 4]

            # Center-in-GT mask: [M, N]
            ax, ay = anchor_pts[:, 0].unsqueeze(0), anchor_pts[:, 1].unsqueeze(0)
            in_gt = (ax > gx1.unsqueeze(1)) & (ax < gx2.unsqueeze(1)) & (ay > gy1.unsqueeze(1)) & (ay < gy2.unsqueeze(1))
            # Fallback for tiny icons (< 8px): also include nearest 4 anchors within 1.5*stride of GT center
            gcx, gcy = (gx1 + gx2) * 0.5, (gy1 + gy2) * 0.5
            dist_c = torch.maximum((ax - gcx.unsqueeze(1)).abs(), (ay - gcy.unsqueeze(1)).abs())
            in_center = dist_c <= (stride_t.squeeze(-1).unsqueeze(0) * 1.25)
            cand_mask = in_gt | in_center

            # Pairwise IoU [M, N]
            p_b = pred_xyxy[bi].detach().unsqueeze(0)  # [1, N, 4]
            g_b = gt_xyxy.unsqueeze(1)  # [M, 1, 4]
            ix1, iy1 = torch.maximum(p_b[..., 0], g_b[..., 0]), torch.maximum(p_b[..., 1], g_b[..., 1])
            ix2, iy2 = torch.minimum(p_b[..., 2], g_b[..., 2]), torch.minimum(p_b[..., 3], g_b[..., 3])
            inter = (ix2 - ix1).clamp(min=0.0) * (iy2 - iy1).clamp(min=0.0)
            pa = (p_b[..., 2] - p_b[..., 0]).clamp(min=1e-5) * (p_b[..., 3] - p_b[..., 1]).clamp(min=1e-5)
            ga = (g_b[..., 2] - g_b[..., 0]).clamp(min=1e-5) * (g_b[..., 3] - g_b[..., 1]).clamp(min=1e-5)
            ious = inter / (pa + ga - inter + 1e-7)  # [M, N]

            # Alignment metric: s^0.5 * iou^6.0
            cls_s = pred_scores[bi][:, gt_cls].transpose(0, 1)  # [M, N]
            align = (cls_s.clamp(min=1e-6) ** 0.5) * (ious.clamp(min=1e-6) ** 6.0) * cand_mask.float()

            k = min(topk, n_anchors)
            _, topk_idx = torch.topk(align, k=k, dim=1)
            mask_pos = torch.zeros((m, n_anchors), device=device, dtype=torch.bool)
            mask_pos.scatter_(1, topk_idx, True)
            mask_pos = mask_pos & cand_mask

            # Resolve multi-GT conflicts by highest IoU
            fg_mask = mask_pos.sum(dim=0) > 0
            if not fg_mask.any():
                continue
            masked_iou = ious * mask_pos.float()
            best_gt_per_anchor = masked_iou.argmax(dim=0)  # [N]

            # Normalize alignment score per GT so quality target in (0, max_iou]
            max_align = align.max(dim=1, keepdim=True).values.clamp(min=1e-6)
            max_iou_gt = (ious * mask_pos.float()).max(dim=1, keepdim=True).values.clamp(min=1e-6)
            norm_align = (align / max_align) * max_iou_gt  # [M, N]

            fg_idx = torch.nonzero(fg_mask, as_tuple=False).squeeze(-1)
            gt_idx = best_gt_per_anchor[fg_idx]
            gt_labels_fg = gt_cls[gt_idx]
            q_scores = norm_align[gt_idx, fg_idx].clamp(min=0.05, max=1.0)

            target_scores[bi, fg_idx, gt_labels_fg] = q_scores
            pos_mask_all[bi, fg_idx] = True
            assigned_gt_xyxy[bi, fg_idx] = gt_xyxy[gt_idx]

    # 1) Quality-aligned BCE classification loss (normalized by sum of target scores)
    norm_factor = target_scores.sum().clamp(min=1.0)
    loss_cls = F.binary_cross_entropy_with_logits(cls_logits, target_scores, reduction="sum") / norm_factor

    # 2) CIoU + DFL box losses on positive anchors
    if pos_mask_all.any():
        pos_pred_xyxy = pred_xyxy[pos_mask_all]
        pos_gt_xyxy = assigned_gt_xyxy[pos_mask_all]
        pos_weight = target_scores.sum(dim=-1)[pos_mask_all]
        loss_iou = ((1.0 - _bbox_ciou(pos_pred_xyxy, pos_gt_xyxy)) * pos_weight).sum() / norm_factor

        # DFL target ltrb in stride units clamped to [0, reg_max - 1.01]
        pts_exp = anchor_pts.unsqueeze(0).expand(b, -1, -1)[pos_mask_all]
        str_exp = stride_t.unsqueeze(0).expand(b, -1, -1)[pos_mask_all]
        gt_ltrb = torch.cat([pts_exp - pos_gt_xyxy[:, :2], pos_gt_xyxy[:, 2:] - pts_exp], dim=-1) / str_exp
        gt_ltrb = gt_ltrb.clamp(0.0, float(reg_max) - 1.01)
        tl = gt_ltrb.long()
        tr = tl + 1
        wl = tr.float() - gt_ltrb
        wr = 1.0 - wl
        pos_dist = reg_dist[pos_mask_all].reshape(-1, reg_max)
        dfl = (
            F.cross_entropy(pos_dist, tl.reshape(-1), reduction="none") * wl.reshape(-1)
            + F.cross_entropy(pos_dist, tr.reshape(-1), reduction="none") * wr.reshape(-1)
        ).reshape(-1, 4).mean(dim=-1)
        loss_dfl = (dfl * pos_weight).sum() / norm_factor
    else:
        loss_iou = cls_logits.sum() * 0.0
        loss_dfl = cls_logits.sum() * 0.0

    return 1.0 * loss_cls + 7.5 * loss_iou + 1.5 * loss_dfl


class CoreMLV6Adapter(nn.Module):
    def __init__(self, model: PureANEDetectorV6) -> None:
        super().__init__()
        self.model = model

    def forward(self, x: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        feats = self.model.extract_feats(x)
        return self.model.head.forward_coreml(feats, self.model.img_w, self.model.img_h)


def export_v6_to_coreml(model: PureANEDetectorV6, export_dir: Path, *, nms_conf: float = 0.15) -> tuple[Path, Path, float]:
    import coremltools as ct  # type: ignore
    import coremltools.optimize.coreml as cto  # type: ignore

    export_dir.mkdir(parents=True, exist_ok=True)
    m_cpu = copy.deepcopy(model).cpu().eval()
    tdf._prepare_dfine_for_coreml_trace(m_cpu, m_cpu.img_w, m_cpu.img_h)
    adapter = CoreMLV6Adapter(m_cpu).eval()
    traced = torch.jit.trace(adapter, torch.rand(1, 3, m_cpu.img_h, m_cpu.img_w), strict=False)
    raw_fp16 = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=(1, 3, m_cpu.img_h, m_cpu.img_w), scale=1.0 / 255.0, color_layout=ct.colorlayout.RGB)],
        outputs=[
            ct.TensorType(name="raw_confidence", dtype=np.float32),
            ct.TensorType(name="raw_coordinates", dtype=np.float32),
        ],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.iOS16,
    )
    op_cfg = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", weight_threshold=512)
    raw_int8 = cto.linear_quantize_weights(raw_fp16, config=cto.OptimizationConfig(global_config=op_cfg))

    sub = export_dir / "int8"
    sub.mkdir(parents=True, exist_ok=True)
    pkg = sub / "PGVisualIconDetector.mlpackage"
    mlc = tud._wrap_raw_ml_with_nms(
        raw_int8,
        m_cpu.img_w,
        m_cpu.img_h,
        0.45,
        float(nms_conf),
        f"Peregrine V6 HGNetv2-HybridEnc-TAL-DFL ({m_cpu.img_w}x{m_cpu.img_h} INT8 PURE-ANE, {NUM_CLASSES} classes)",
        pkg,
        letterbox=False,
    )
    sz = sum(p.stat().st_size for p in mlc.rglob("*") if p.is_file()) / (1024 * 1024)
    return pkg, mlc, sz


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", type=Path, required=True)
    ap.add_argument("--export-dir", type=Path, required=True)
    ap.add_argument("--model-id", type=str, default="ustc-community/dfine-small-coco")
    ap.add_argument("--init-dfine-checkpoint", type=Path, default=None, help="Optional V5 pg_visual_dfine.pt to warm-start backbone+encoder")
    ap.add_argument("--img-w", type=int, default=384)
    ap.add_argument("--img-h", type=int, default=640)
    ap.add_argument("--epochs", type=int, default=35)
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--lr", type=float, default=6e-4)
    ap.add_argument("--backbone-lr", type=float, default=6e-5)
    ap.add_argument("--gold-repeat", type=int, default=10)
    ap.add_argument("--copypaste-prob", type=float, default=0.35)
    ap.add_argument("--num-workers", type=int, default=4)
    ap.add_argument("--amp", action="store_true")
    ap.add_argument("--no-coreml", action="store_true")
    ap.add_argument("--nms-conf", type=float, default=0.15, help="CoreML NMS confidence threshold (default 0.15 matching production V6)")
    ap.add_argument("--export-only", type=Path, default=None)
    args = ap.parse_args()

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
    val_rows = [(val_imgs[lf.stem], lf, True) for lf in sorted(gold_val_dir.glob("*.txt")) if lf.stem in val_imgs]
    gold_views = sum(1 for r in train_rows if r[2])
    print(f"V6 Pure-ANE split: train_views={len(train_rows)} (gold={gold_views}, ratio={gold_views/max(1,len(train_rows)):.1%}) | val_gold={len(val_rows)}", flush=True)

    args.export_dir.mkdir(parents=True, exist_ok=True)
    ckpt_path = args.export_dir / "pg_visual_v6_ane.pt"

    if args.export_only is not None:
        ck = torch.load(args.export_only, map_location="cpu", weights_only=True)
        img_w = int(ck.get("img_w", args.img_w))
        img_h = int(ck.get("img_h", args.img_h))
        m_dfine = tdf._build_dfine_model(ck.get("model_id", args.model_id), local_files_only=True).eval()
        tdf._prepare_dfine_for_coreml_trace(m_dfine, img_w, img_h)
        model = PureANEDetectorV6(m_dfine, img_w, img_h)
        model.load_state_dict(ck["state_dict"], strict=True)
        model.eval()
    else:
        device = torch.device("cuda" if torch.cuda.is_available() else ("mps" if torch.backends.mps.is_available() else "cpu"))
        m_dfine = tdf._build_dfine_model(args.model_id)
        if args.init_dfine_checkpoint is not None:
            v5_ck = torch.load(args.init_dfine_checkpoint, map_location="cpu", weights_only=True)
            m_dfine.load_state_dict(v5_ck["state_dict"], strict=True)
            print(f"Warm-started HGNetv2+HybridEncoder from V5 checkpoint {args.init_dfine_checkpoint}", flush=True)
        model = PureANEDetectorV6(m_dfine, args.img_w, args.img_h).to(device)

        bank = tdf._build_copypaste_bank(train_rows, args.img_w, args.img_h)
        ds = tdf.DFineYoloDataset(train_rows, args.img_w, args.img_h, augment=True, copypaste_bank=bank, copypaste_prob=args.copypaste_prob)
        loader = DataLoader(ds, batch_size=args.batch, shuffle=True, num_workers=args.num_workers, collate_fn=tdf._collate_fn, pin_memory=(device.type == "cuda"), drop_last=True)

        head_params = [p for n, p in model.named_parameters() if n.startswith("head.") and p.requires_grad]
        enc_params = [p for n, p in model.named_parameters() if not n.startswith("head.") and p.requires_grad]
        opt = torch.optim.AdamW(
            [{"params": enc_params, "lr": args.backbone_lr}, {"params": head_params, "lr": args.lr}],
            weight_decay=1e-4,
        )
        total_steps = max(1, len(loader) * args.epochs)
        warmup = min(300, total_steps // 10)
        sched = torch.optim.lr_scheduler.LambdaLR(
            opt,
            lambda st: (st + 1) / max(1, warmup) if st < warmup else 0.05 + 0.95 * 0.5 * (1.0 + math.cos(math.pi * (st - warmup) / max(1, total_steps - warmup))),
        )
        use_bf16 = args.amp and device.type == "cuda" and torch.cuda.is_bf16_supported()
        amp_dtype = torch.bfloat16 if use_bf16 else torch.float16
        scaler = torch.amp.GradScaler("cuda", enabled=(args.amp and device.type == "cuda" and not use_bf16))

        ema = copy.deepcopy(model).eval()
        for p in ema.parameters():
            p.requires_grad_(False)
        ema_updates = 0

        for ep in range(1, args.epochs + 1):
            model.train()
            t0 = time.perf_counter()
            ls, nb = 0.0, 0
            for imgs, targets in loader:
                imgs = imgs.to(device, non_blocking=True)
                dev_t = [{k: v.to(device, non_blocking=True) for k, v in t.items()} for t in targets]
                opt.zero_grad(set_to_none=True)
                with torch.amp.autocast(device_type=device.type, dtype=amp_dtype, enabled=(args.amp and device.type == "cuda")):
                    cls_l, reg_d, pts, str_t = model(imgs)
                    loss = _compute_tal_dfl_loss(cls_l.float(), reg_d.float(), pts, str_t, dev_t, args.img_w, args.img_h)
                if not torch.isfinite(loss):
                    continue
                if scaler.is_enabled():
                    scaler.scale(loss).backward()
                    scaler.unscale_(opt)
                    torch.nn.utils.clip_grad_norm_(model.parameters(), 10.0)
                    scaler.step(opt)
                    scaler.update()
                else:
                    loss.backward()
                    torch.nn.utils.clip_grad_norm_(model.parameters(), 10.0)
                    opt.step()
                sched.step()
                ema_updates += 1
                decay = 0.999 * (1.0 - math.exp(-ema_updates / 2000.0))
                with torch.no_grad():
                    msd = model.state_dict()
                    for k, v in ema.state_dict().items():
                        if v.dtype.is_floating_point:
                            v.mul_(decay).add_(msd[k], alpha=1.0 - decay)
                        else:
                            v.copy_(msd[k])
                ls += float(loss.item())
                nb += 1
            dt = time.perf_counter() - t0
            print(f"epoch {ep:02d}/{args.epochs} loss={ls/max(1,nb):.4f} ({dt:.1f}s, ETA {(args.epochs-ep)*dt/60:.1f}m)", flush=True)

        model = ema.cpu().eval()
        torch.save({"model_id": args.model_id, "img_w": args.img_w, "img_h": args.img_h, "state_dict": model.state_dict(), "ema_updates": ema_updates}, ckpt_path)
        print(f"Saved V6 Pure-ANE EMA checkpoint: {ckpt_path} ({ckpt_path.stat().st_size/(1024*1024):.1f} MB)", flush=True)
        if args.no_coreml:
            return 0

    pkg, _mlc, sz = export_v6_to_coreml(model, args.export_dir, nms_conf=args.nms_conf)
    res = tud.evaluate_coreml_unified(pkg, val_rows, args.img_w, args.img_h, eval_conf=0.40, audit_out=args.export_dir / "v6_int8_audit.jpg")
    cl = res["per_class"]["close_icon"]
    print(f"[V6 PURE-ANE INT8] size={sz:.2f} MB | gt_macro_f1={res['gt_macro_f1']:.4f} | close P={cl['precision']:.3f} R={cl['recall']:.3f} ({cl['tp']}/{cl['fp']}/{cl['fn']})")
    (args.export_dir / "eval_summary.json").write_text(json.dumps({"size_mb": round(sz, 2), "eval": res}, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
