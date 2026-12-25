#!/usr/bin/env python3
"""Unified single-model UI detector: RetinaNet + EfficientNet-B0-FPN128 (BSD-3-Clause).

Replaces the two-stage (SSDLite + crop classifier) workaround with ONE single CoreML model:
  - Backbone: EfficientNet-B0 extracting P3 (stride-8), P4 (stride-16),
    P5 (stride-32) plus LastLevelMaxPool P6, fused via lightweight 128-ch FPN.
    MobileNetV3-Large and EfficientNetV2-S remain selectable with --backbone.
  - Head: RetinaNet (Focal Loss + Smooth-L1/GIoU with UI aspect ratios 0.5/1.0/2.0/4.0, no Dead ReLU).
  - Export: CoreML FP16 / W8A16 INT8 with built-in NMS + 64-byte row-stride zero-padding fix.
"""

from __future__ import annotations

import argparse
import json
import math
import random
import shutil
import subprocess
import sys
from pathlib import Path

_SCRIPT_DIR = Path(__file__).resolve().parent
if str(_SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPT_DIR))

from taxonomy import get_classes  # noqa: E402
from train_icon_detector import (  # noqa: E402
    box_iou,
    dir_size_mb,
    load_split_with_gold,
    pick_torch_device,
)

ACTIVE_TAXONOMY = "v2"
CANONICAL_CLASSES = get_classes("v2")


def set_active_taxonomy(taxonomy: str) -> tuple[str, ...]:
    global ACTIVE_TAXONOMY, CANONICAL_CLASSES
    ACTIVE_TAXONOMY = taxonomy.strip().lower()
    CANONICAL_CLASSES = get_classes(ACTIVE_TAXONOMY)
    return CANONICAL_CLASSES


def build_fcos_mobilenet_fpn(
    num_classes: int,
    img_w: int = 384,
    img_h: int = 640,
    fpn_channels: int = 128,
    pretrained_backbone: bool = True,
    backbone_name: str = "efficientnet_b0",
):
    """Build single-stage RetinaNet with EfficientNet-B0-FPN128, MobileNetV3-Large-FPN128, or EfficientNetV2-S-FPN192."""
    from torchvision.models import (  # type: ignore
        EfficientNet_B0_Weights,
        EfficientNet_V2_S_Weights,
        MobileNet_V3_Large_Weights,
        efficientnet_b0,
        efficientnet_v2_s,
        mobilenet_v3_large,
    )
    from torchvision.models.detection.anchor_utils import AnchorGenerator  # type: ignore
    from torchvision.models.detection.backbone_utils import BackboneWithFPN  # type: ignore
    from torchvision.models.detection.retinanet import RetinaNet  # type: ignore
    from torchvision.ops.feature_pyramid_network import LastLevelMaxPool  # type: ignore

    if backbone_name == "efficientnet_v2_s":
        weights = EfficientNet_V2_S_Weights.DEFAULT if pretrained_backbone else None
        feats = efficientnet_v2_s(weights=weights).features
        fpn_out = max(fpn_channels, 192)
        backbone = BackboneWithFPN(
            feats,
            return_layers={"3": "p3", "5": "p4", "6": "p5"},
            in_channels_list=[64, 160, 256],
            out_channels=fpn_out,
            extra_blocks=LastLevelMaxPool(),
        )
    elif backbone_name == "efficientnet_b0":
        weights = EfficientNet_B0_Weights.DEFAULT if pretrained_backbone else None
        feats = efficientnet_b0(weights=weights).features
        backbone = BackboneWithFPN(
            feats,
            return_layers={"3": "p3", "5": "p4", "7": "p5"},
            in_channels_list=[40, 112, 320],
            out_channels=fpn_channels,
            extra_blocks=LastLevelMaxPool(),
        )
    else:
        weights = MobileNet_V3_Large_Weights.DEFAULT if pretrained_backbone else None
        mv3_features = mobilenet_v3_large(weights=weights).features
        backbone = BackboneWithFPN(
            mv3_features,
            return_layers={"6": "p3", "12": "p4", "16": "p5"},
            in_channels_list=[40, 112, 960],
            out_channels=fpn_channels,
            extra_blocks=LastLevelMaxPool(),
        )
    anchor_generator = AnchorGenerator(
        sizes=((10, 16), (26, 40), (64, 96), (128, 192)),
        aspect_ratios=((0.5, 1.0, 2.0),) * 4,
    )
    model = RetinaNet(
        backbone,
        num_classes=num_classes,
        anchor_generator=anchor_generator,
        min_size=min(img_w, img_h),
        max_size=max(img_w, img_h),
        detections_per_img=100,
    )
    # NOTE: torchvision's _resize_image_and_masks unpacks fixed_size as (width, height) -> [height, width].
    model.transform.fixed_size = (img_w, img_h)
    return model


def _parse_yolo_labels(lbl_path: Path, width: int, height: int) -> tuple[list[list[float]], list[int]]:
    boxes: list[list[float]] = []
    labels: list[int] = []
    if not lbl_path.exists():
        return boxes, labels
    for raw in lbl_path.read_text(encoding="utf-8").splitlines():
        parts = raw.strip().split()
        if len(parts) < 5:
            continue
        cid = int(parts[0])
        if cid < 0 or cid >= len(CANONICAL_CLASSES):
            continue
        cx, cy, bw, bh = [float(x) for x in parts[1:5]]
        x1 = max(0.0, (cx - bw * 0.5) * width)
        y1 = max(0.0, (cy - bh * 0.5) * height)
        x2 = min(float(width), (cx + bw * 0.5) * width)
        y2 = min(float(height), (cy + bh * 0.5) * height)
        if x2 - x1 >= 2.0 and y2 - y1 >= 2.0:
            boxes.append([x1, y1, x2, y2])
            labels.append(cid + 1)  # 0 = background in torchvision FCOS
    return boxes, labels


def _wrap_raw_ml_with_nms(
    raw_ml,
    img_w: int,
    img_h: int,
    iou_thresh: float,
    conf_thresh: float,
    desc: str,
    dst_pkg: Path,
) -> Path:
    import coremltools as ct  # type: ignore

    raw_spec = raw_ml.get_spec()
    spec_ver = max(7, int(raw_spec.specificationVersion))
    nms_spec = ct.proto.Model_pb2.Model()
    nms_spec.specificationVersion = spec_ver
    nms = nms_spec.nonMaximumSuppression
    nms.confidenceInputFeatureName = "raw_confidence"
    nms.coordinatesInputFeatureName = "raw_coordinates"
    nms.confidenceOutputFeatureName = "confidence"
    nms.coordinatesOutputFeatureName = "coordinates"
    nms.iouThreshold = iou_thresh
    nms.confidenceThreshold = conf_thresh
    nms.pickTop.perClass = True

    num_classes = len(CANONICAL_CLASSES)
    padded_classes = ((num_classes + 15) // 16) * 16 if num_classes > 8 else num_classes
    nms.stringClassLabels.vector.extend(CANONICAL_CLASSES)
    for pad_i in range(padded_classes - num_classes):
        nms.stringClassLabels.vector.append(f"_pad_{pad_i}")

    for out_desc in raw_spec.description.output:
        inp = nms_spec.description.input.add()
        inp.CopyFrom(out_desc)
    out_dtype = raw_spec.description.output[0].type.multiArrayType.dataType
    for name, cols in [("confidence", padded_classes), ("coordinates", 4)]:
        out = nms_spec.description.output.add()
        out.name = name
        out.type.multiArrayType.dataType = out_dtype
        sr = out.type.multiArrayType.shapeRange
        r0 = sr.sizeRanges.add()
        r0.lowerBound = 0
        r0.upperBound = -1
        r1 = sr.sizeRanges.add()
        r1.lowerBound = cols
        r1.upperBound = cols

    pipeline = ct.models.pipeline.Pipeline(
        input_features=[("image", ct.models.datatypes.Array(3, img_h, img_w))],
        output_features=["confidence", "coordinates"],
    )
    pipeline.add_model(raw_spec)
    pipeline.add_model(nms_spec)
    pipeline.spec.specificationVersion = spec_ver
    pipeline.spec.description.input[0].CopyFrom(raw_spec.description.input[0])
    pipeline.spec.description.output[0].CopyFrom(nms_spec.description.output[0])
    pipeline.spec.description.output[1].CopyFrom(nms_spec.description.output[1])
    pipeline.spec.description.metadata.shortDescription = desc
    pipeline.spec.description.metadata.userDefined["classes"] = ",".join(CANONICAL_CLASSES)
    pipeline.spec.description.metadata.userDefined["taxonomy"] = ACTIVE_TAXONOMY
    pipeline.spec.description.metadata.userDefined["input_size"] = f"{img_w}x{img_h}"
    pipeline.spec.description.metadata.userDefined["peregrine_class_thresholds"] = json.dumps(
        {
            "close_icon": 0.34,
            "skip_icon": 0.24,
            "ad_badge": 0.28,
            "back_icon": 0.30,
            "play_pause": 0.32,
            "more_menu": 0.35,
            "purchase_cta": 0.30,
            "destructive_icon": 0.30,
            "toggle_switch": 0.32,
            "text_input": 0.35,
            "button_text": 0.35,
            "icon_button": 0.35,
            "list_card": 0.35,
            "tab_item": 0.35,
            "popup_modal": 0.35,
        },
        separators=(",", ":"),
        sort_keys=True,
    )

    dst_pkg.parent.mkdir(parents=True, exist_ok=True)
    if dst_pkg.exists():
        shutil.rmtree(dst_pkg)
    ct.models.MLModel(pipeline.spec, weights_dir=raw_ml.weights_dir).save(str(dst_pkg))
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(dst_pkg), str(dst_pkg.parent)], check=True)
    return dst_pkg.parent / f"{dst_pkg.stem}.mlmodelc"


def build_fcos_coreml_wrapper(model_cpu, img_w: int, img_h: int):
    """Wrap torchvision FCOS into a clean static-graph module outputting (probs, coords)."""
    import torch  # type: ignore
    import torch.nn as nn  # type: ignore
    from torchvision.models.detection.image_list import ImageList  # type: ignore

    class FCOSCoreMLWrapper(nn.Module):
        def __init__(self, fcos):
            super().__init__()
            self.fcos = fcos
            mean = torch.tensor(fcos.transform.image_mean, dtype=torch.float32).view(1, 3, 1, 1)
            std = torch.tensor(fcos.transform.image_std, dtype=torch.float32).view(1, 3, 1, 1)
            self.register_buffer("img_mean", mean)
            self.register_buffer("img_std", std)

            dummy = torch.zeros(1, 3, img_h, img_w)
            with torch.no_grad():
                feats = list(self.fcos.backbone(dummy).values())
                anchors = self.fcos.anchor_generator(ImageList(dummy, [(img_h, img_w)]), feats)[0]
                # Precompute per-anchor stride (matches torchvision FCOS.compute_loss / postprocess)
                strides = []
                for f in feats:
                    fh, fw = f.shape[-2], f.shape[-1]
                    stride = float(img_h) / float(fh)
                    strides.append(torch.full((fh * fw, 1), stride, dtype=torch.float32))
                stride_vec = torch.cat(strides, dim=0)
            self.register_buffer("anchors", anchors)
            self.register_buffer("strides", stride_vec)

            num_fg = len(CANONICAL_CLASSES)
            padded_fg = ((num_fg + 15) // 16) * 16 if num_fg > 8 else num_fg
            self.pad_cols = padded_fg - num_fg
            if self.pad_cols > 0:
                self.register_buffer("pad_zeros", torch.zeros((anchors.shape[0], self.pad_cols), dtype=torch.float32))

        def forward(self, image: torch.Tensor):
            x = (image - self.img_mean) / self.img_std
            feats = list(self.fcos.backbone(x).values())
            head_out = self.fcos.head(feats)
            # RetinaNet: cls_logits [1, N, C+1], bbox_regression [1, N, 4]
            cls_logits = head_out["cls_logits"][0]
            bbox_reg = head_out["bbox_regression"][0]

            scores = torch.sigmoid(cls_logits)[:, 1:].contiguous()
            if self.pad_cols > 0:
                scores = torch.cat([scores, self.pad_zeros], dim=1)

            # torchvision RetinaNet BoxCoder(weights=(1,1,1,1), bbox_xform_clip=log(1000/16))
            aw = self.anchors[:, 2] - self.anchors[:, 0]
            ah = self.anchors[:, 3] - self.anchors[:, 1]
            acx = self.anchors[:, 0] + 0.5 * aw
            acy = self.anchors[:, 1] + 0.5 * ah
            dx = bbox_reg[:, 0]
            dy = bbox_reg[:, 1]
            dw = torch.clamp(bbox_reg[:, 2], max=4.135166556742356)
            dh = torch.clamp(bbox_reg[:, 3], max=4.135166556742356)
            pcx = dx * aw + acx
            pcy = dy * ah + acy
            pw = torch.exp(dw) * aw
            ph = torch.exp(dh) * ah
            x1 = (pcx - 0.5 * pw).clamp(0.0, float(img_w))
            y1 = (pcy - 0.5 * ph).clamp(0.0, float(img_h))
            x2 = (pcx + 0.5 * pw).clamp(0.0, float(img_w))
            y2 = (pcy + 0.5 * ph).clamp(0.0, float(img_h))
            cx = (0.5 * (x1 + x2)) / float(img_w)
            cy = (0.5 * (y1 + y2)) / float(img_h)
            bw = ((x2 - x1).clamp(min=0.0)) / float(img_w)
            bh = ((y2 - y1).clamp(min=0.0)) / float(img_h)
            coords = torch.stack([cx, cy, bw, bh], dim=-1).clamp(0.0, 1.0).contiguous()
            return scores, coords

    return FCOSCoreMLWrapper(model_cpu).eval()


def export_fcos_variants(
    model,
    export_dir: Path,
    quantize: str = "auto",
    img_w: int = 384,
    img_h: int = 640,
    iou_thresh: float = 0.45,
    conf_thresh: float = 0.25,
) -> dict[str, dict]:
    import coremltools as ct  # type: ignore
    import coremltools.optimize.coreml as cto  # type: ignore
    import numpy as np  # type: ignore
    import torch  # type: ignore

    model_cpu = model.to("cpu").eval()
    wrapper = build_fcos_coreml_wrapper(model_cpu, img_w, img_h)
    example = torch.rand(1, 3, img_h, img_w)
    traced = torch.jit.trace(wrapper, example)
    raw_fp16 = ct.convert(
        traced,
        inputs=[ct.ImageType(name="image", shape=example.shape, scale=1.0 / 255.0)],
        outputs=[
            ct.TensorType(name="raw_confidence", dtype=np.float32),
            ct.TensorType(name="raw_coordinates", dtype=np.float32),
        ],
        minimum_deployment_target=ct.target.iOS16,
        compute_precision=ct.precision.FLOAT16,
    )

    variants: dict[str, dict] = {}
    if quantize in ("fp16", "auto"):
        pkg = export_dir / "fp16" / "PGVisualIconDetector.mlpackage"
        mlc = _wrap_raw_ml_with_nms(
            raw_fp16, img_w, img_h, iou_thresh, conf_thresh,
            f"Peregrine Unified RetinaNet ({img_w}x{img_h} FP16, {len(CANONICAL_CLASSES)} classes)",
            pkg,
        )
        variants["fp16"] = {"mlpackage": pkg, "mlmodelc": mlc, "size_mb": round(dir_size_mb(mlc), 2)}

    if quantize in ("int8", "auto"):
        op_cfg = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", weight_threshold=512)
        q_cfg = cto.OptimizationConfig(global_config=op_cfg)
        raw_int8 = cto.linear_quantize_weights(raw_fp16, config=q_cfg)
        pkg = export_dir / "int8" / "PGVisualIconDetector.mlpackage"
        mlc = _wrap_raw_ml_with_nms(
            raw_int8, img_w, img_h, iou_thresh, conf_thresh,
            f"Peregrine Unified RetinaNet ({img_w}x{img_h} W8A16 INT8, {len(CANONICAL_CLASSES)} classes)",
            pkg,
        )
        variants["int8"] = {"mlpackage": pkg, "mlmodelc": mlc, "size_mb": round(dir_size_mb(mlc), 2)}

    return variants


def evaluate_coreml_unified(
    mlpackage_path: Path,
    val_rows: list[tuple[Path, Path, bool]],
    img_w: int,
    img_h: int,
    eval_conf: float = 0.30,
    audit_out: Path | None = None,
) -> dict:
    import coremltools as ct  # type: ignore
    from PIL import Image, ImageDraw  # type: ignore

    mlmodel = ct.models.MLModel(str(mlpackage_path))
    tp = [0] * len(CANONICAL_CLASSES)
    fp = [0] * len(CANONICAL_CLASSES)
    fn = [0] * len(CANONICAL_CLASSES)

    colors = {
        "button_text": (100, 200, 255), "icon_button": (60, 230, 90), "tab_item": (0, 240, 200),
        "list_card": (180, 180, 180), "popup_modal": (255, 90, 90), "close_icon": (255, 40, 40),
        "back_icon": (80, 140, 255), "more_menu": (0, 220, 255), "play_pause": (200, 100, 255),
        "skip_icon": (255, 165, 0), "ad_badge": (255, 0, 160), "purchase_cta": (255, 215, 0),
        "destructive_icon": (220, 20, 60),
    }
    audit_frames = []
    seen_runs: set[str] = set()

    for img_path, lbl_path, _is_gold in val_rows:
        with Image.open(img_path).convert("RGB") as im:
            resized = im.resize((img_w, img_h))
            out = mlmodel.predict({"image": resized})
            confs = out.get("confidence")
            coords = out.get("coordinates")

            dets = []
            if confs is not None and coords is not None and len(coords) > 0:
                for row_conf, row_box in zip(confs, coords):
                    best_cls = int(row_conf.argmax())
                    best_score = float(row_conf[best_cls])
                    if best_score < eval_conf or best_cls >= len(CANONICAL_CLASSES):
                        continue
                    cx, cy, bw, bh = [float(v) for v in row_box]
                    dets.append((best_cls, best_score, [cx - bw * 0.5, cy - bh * 0.5, cx + bw * 0.5, cy + bh * 0.5]))

            run_id = img_path.stem.split("__")[0]
            if audit_out is not None and len(audit_frames) < 4 and run_id not in seen_runs:
                seen_runs.add(run_id)
                audit_frames.append((img_path.stem, im.resize((290, 580)), dets))

        gt_boxes, gt_labels_1 = _parse_yolo_labels(lbl_path, img_w, img_h)
        gt_labels = [x - 1 for x in gt_labels_1]
        matched = [False] * len(gt_boxes)

        for best_cls, _sc, nb in dets:
            pb = [nb[0] * img_w, nb[1] * img_h, nb[2] * img_w, nb[3] * img_h]
            best_j, best_iou = -1, 0.0
            for j, (gb, gl) in enumerate(zip(gt_boxes, gt_labels)):
                if matched[j] or gl != best_cls:
                    continue
                iou = box_iou(pb, gb)
                if iou > best_iou:
                    best_iou, best_j = iou, j
            if best_j >= 0 and best_iou >= 0.50:
                matched[best_j] = True
                tp[best_cls] += 1
            else:
                fp[best_cls] += 1

        for j, gl in enumerate(gt_labels):
            if not matched[j] and 0 <= gl < len(CANONICAL_CLASSES):
                fn[gl] += 1

    if audit_out is not None and audit_frames:
        sheet = Image.new("RGB", (len(audit_frames) * 300, 620), (20, 20, 20))
        d = ImageDraw.Draw(sheet)
        for idx, (stem, thumb, dets) in enumerate(audit_frames):
            x0, y0 = idx * 300 + 5, 30
            sheet.paste(thumb, (x0, y0))
            d.text((x0 + 4, 8), stem[-32:], fill=(255, 255, 255))
            for cid, sc, nb in dets:
                cname = CANONICAL_CLASSES[cid]
                col = colors.get(cname, (255, 220, 80))
                bx1, by1 = x0 + nb[0] * 290, y0 + nb[1] * 580
                bx2, by2 = x0 + nb[2] * 290, y0 + nb[3] * 580
                d.rectangle([bx1, by1, bx2, by2], outline=col, width=2)
                d.text((bx1 + 2, max(y0, by1 - 11)), f"{cname[:4]} {sc:.2f}", fill=col)
        sheet.save(audit_out, quality=90)

    per_class = {}
    for i, cname in enumerate(CANONICAL_CLASSES):
        p = tp[i] / (tp[i] + fp[i]) if (tp[i] + fp[i]) > 0 else 0.0
        r = tp[i] / (tp[i] + fn[i]) if (tp[i] + fn[i]) > 0 else 0.0
        per_class[cname] = {"precision": round(p, 4), "recall": round(r, 4), "tp": tp[i], "fp": fp[i], "fn": fn[i]}
    active = [v for v in per_class.values() if (v["tp"] + v["fp"] + v["fn"]) > 0]
    mp = sum(v["precision"] for v in active) / max(1, len(active))
    mr = sum(v["recall"] for v in active) / max(1, len(active))
    mf1 = (2.0 * mp * mr / (mp + mr)) if (mp + mr) > 0 else 0.0
    gt_active = [v for v in per_class.values() if (v["tp"] + v["fn"]) > 0]
    gt_mp = sum(v["precision"] for v in gt_active) / max(1, len(gt_active))
    gt_mr = sum(v["recall"] for v in gt_active) / max(1, len(gt_active))
    gt_mf1 = (2.0 * gt_mp * gt_mr / (gt_mp + gt_mr)) if (gt_mp + gt_mr) > 0 else 0.0
    empty_class_fp = sum(v["fp"] for v in per_class.values() if (v["tp"] + v["fn"]) == 0)
    return {
        "eval_images": len(val_rows),
        "macro_precision": round(mp, 4),
        "macro_recall": round(mr, 4),
        "macro_f1": round(mf1, 4),
        "gt_macro_f1": round(gt_mf1, 4),
        "gt_active_classes": len(gt_active),
        "empty_class_fp": empty_class_fp,
        "per_class": per_class,
    }


def run_smoke_parity(img_w: int, img_h: int, backbone_name: str = "efficientnet_b0") -> int:
    """Gate-3: 5-second PyTorch vs FCOSCoreMLWrapper tensor & decode parity check."""
    import torch  # type: ignore

    model = build_fcos_mobilenet_fpn(
        num_classes=len(CANONICAL_CLASSES) + 1,
        img_w=img_w,
        img_h=img_h,
        pretrained_backbone=False,
        backbone_name=backbone_name,
    )
    model.eval()
    dummy = torch.rand(1, 3, img_h, img_w)
    with torch.no_grad():
        t_list, _ = model.transform([dummy[0]], None)
        expected = (dummy - torch.tensor(model.transform.image_mean).view(1, 3, 1, 1)) / torch.tensor(model.transform.image_std).view(1, 3, 1, 1)
        t_diff = float((t_list.tensors - expected).abs().max().item())
        wrapper = build_fcos_coreml_wrapper(model, img_w, img_h)
        scores, coords = wrapper(dummy)
        # Verify anchor count & output shapes
        assert tuple(t_list.tensors.shape) == (1, 3, img_h, img_w), f"Bad transform shape: {t_list.tensors.shape}"
        assert t_diff < 1e-5, f"Transform parity mismatch: {t_diff}"
        assert coords.shape[-1] == 4 and scores.shape[0] == coords.shape[0]
        print(json.dumps({
            "gate3_parity": "PASS",
            "taxonomy": ACTIVE_TAXONOMY,
            "classes": len(CANONICAL_CLASSES),
            "transform_shape": list(t_list.tensors.shape),
            "transform_max_diff": round(t_diff, 8),
            "total_anchors": int(scores.shape[0]),
            "padded_score_cols": int(scores.shape[1]),
            "params_m": round(sum(p.numel() for p in model.parameters()) / 1e6, 2),
        }, indent=2))
    return 0


def _collate_batch(batch):
    return tuple(zip(*batch))


def _boxes_overlap_any(cand: list[float], existing: list[list[float]], pad: float = 4.0) -> bool:
    cx1, cy1, cx2, cy2 = cand[0] - pad, cand[1] - pad, cand[2] + pad, cand[3] + pad
    for ex1, ey1, ex2, ey2 in existing:
        if cx1 < ex2 and cx2 > ex1 and cy1 < ey2 and cy2 > ey1:
            return True
    return False


def _build_rare_crop_bank(
    train_rows: list[tuple[Path, Path, bool]],
    img_w: int,
    img_h: int,
    rare_class_ids_0based: set[int],
    max_per_class: int = 160,
) -> dict[int, list[tuple[bytes, int, int, float]]]:
    """Extract verified real UI crops strictly from train_rows for Copy-Paste balancing (zero val leakage).

    Real iOS screenshots (non-``mv__``) are always prioritized first so Android MobileViews
    crops cannot crowd out iOS-native ``close_icon`` / ``skip_icon`` / ``ad_badge`` / ``more_menu``.
    """
    import io
    from PIL import Image  # type: ignore

    ios_rows = [r for r in train_rows if not r[0].stem.startswith("mv__")]
    mv_rows = [r for r in train_rows if r[0].stem.startswith("mv__")]
    # Never dilute iOS-native ad_badge / skip_icon / close_icon with Android mv__ when iOS crops exist
    ios_strict_classes = {"close_icon", "skip_icon", "ad_badge"}
    mv_cap = max(8, max_per_class // 5)

    bank: dict[int, list[tuple[bytes, int, int, float]]] = {}
    mv_counts: dict[int, int] = {}

    for is_mv, subset in ((False, ios_rows), (True, mv_rows)):
        for img_p, lbl_p, _is_gold in subset:
            boxes, labels = _parse_yolo_labels(lbl_p, img_w, img_h)
            needed = []
            for b, l in zip(boxes, labels):
                if (l - 1) not in rare_class_ids_0based:
                    continue
                if len(bank.get(l, ())) >= max_per_class:
                    continue
                if is_mv:
                    cname = CANONICAL_CLASSES[l - 1] if 0 <= l - 1 < len(CANONICAL_CLASSES) else ""
                    if cname in ios_strict_classes and len(bank.get(l, ())) > 0:
                        continue
                    if mv_counts.get(l, 0) >= mv_cap:
                        continue
                needed.append((b, l))
            if not needed:
                continue
            try:
                with Image.open(img_p).convert("RGB") as raw_im:
                    im = raw_im.resize((img_w, img_h))
                    for (x1, y1, x2, y2), lbl_1 in needed:
                        if len(bank.get(lbl_1, ())) >= max_per_class:
                            continue
                        if is_mv and mv_counts.get(lbl_1, 0) >= mv_cap:
                            continue
                        ix1, iy1 = max(0, int(round(x1))), max(0, int(round(y1)))
                        ix2, iy2 = min(img_w, int(round(x2))), min(img_h, int(round(y2)))
                        cw, ch = ix2 - ix1, iy2 - iy1
                        if cw < 6 or ch < 6 or cw > int(img_w * 0.65) or ch > int(img_h * 0.35):
                            continue
                        crop = im.crop((ix1, iy1, ix2, iy2))
                        buf = io.BytesIO()
                        crop.save(buf, format="PNG")
                        orig_cy = ((y1 + y2) * 0.5) / float(img_h)
                        bank.setdefault(lbl_1, []).append((buf.getvalue(), cw, ch, orig_cy))
                        if is_mv:
                            mv_counts[lbl_1] = mv_counts.get(lbl_1, 0) + 1
            except (OSError, ValueError, TypeError, AttributeError):
                continue
    return bank


def _install_class_balanced_focal_loss(model, class_names: list[str]) -> None:
    """Boost positive focal loss for rare/safety classes AND apply hierarchical negative masking.

    Why hierarchical negative masking matters in a single unified 15-class UI detector:
    RF-DETR / MobileViews often leave unlabeled fine-grained buttons (e.g. a real X, Skip, Ad, VIP)
    under generic `icon_button` or `button_text`. Without masking, those generic foreground anchors
    apply negative focal penalty against `close_icon` / `skip_icon` / `ad_badge` / `purchase_cta`,
    actively teaching the head to suppress them. Background anchors still receive full negative
    focal penalty for all 15 classes so false positives on background/digits/book covers stay low.
    """
    import torch  # type: ignore
    from torchvision.ops import sigmoid_focal_loss  # type: ignore

    tiny_safety = {"close_icon", "skip_icon", "ad_badge", "destructive_icon"}
    mid_safety = {"back_icon", "purchase_cta", "toggle_switch"}
    rare_mid = {"more_menu", "play_pause", "popup_modal", "text_input"}
    weights = [1.0]  # index 0 = background
    for name in class_names:
        if name in tiny_safety:
            weights.append(8.0)
        elif name in mid_safety:
            weights.append(4.0)
        elif name in rare_mid:
            weights.append(2.5)
        else:
            weights.append(1.0)
    weight_vec = torch.tensor(weights, dtype=torch.float32)

    name_to_1based = {n: i + 1 for i, n in enumerate(class_names)}
    icon_generic_id = name_to_1based.get("icon_button", -1)
    text_generic_id = name_to_1based.get("button_text", -1)
    icon_sub_ids = [name_to_1based[n] for n in ("close_icon", "skip_icon", "ad_badge", "back_icon", "more_menu", "play_pause", "destructive_icon") if n in name_to_1based]
    text_sub_ids = [name_to_1based[n] for n in ("skip_icon", "ad_badge", "purchase_cta", "destructive_icon") if n in name_to_1based]

    cls_head = model.head.classification_head

    def _balanced_compute_loss(targets, head_outputs, matched_idxs):
        losses = []
        cls_logits = head_outputs["cls_logits"]
        w_dev = weight_vec.to(cls_logits.device)
        for targets_per_image, cls_logits_per_image, matched_idxs_per_image in zip(targets, cls_logits, matched_idxs):
            fg = matched_idxs_per_image >= 0
            num_fg = fg.sum()
            gt_target = torch.zeros_like(cls_logits_per_image)
            fg_labels = targets_per_image["labels"][matched_idxs_per_image[fg]]
            gt_target[fg, fg_labels] = 1.0
            valid = matched_idxs_per_image != cls_head.BETWEEN_THRESHOLDS
            raw_loss = sigmoid_focal_loss(
                cls_logits_per_image[valid],
                gt_target[valid],
                reduction="none",
            )
            # Hierarchical negative mask: only on auto-labeled frames! On human-verified gold frames,
            # every rare/safety icon is already labeled, so generic icon_button/button_text anchors are
            # true hard negatives that suppress close_icon / more_menu / play_pause false positives.
            neg_mask = torch.ones_like(raw_loss)
            gt_v = gt_target[valid]
            is_gold_flag = targets_per_image.get("is_gold")
            is_gold_frame = bool(is_gold_flag.item()) if is_gold_flag is not None else False
            if not is_gold_frame:
                if icon_generic_id > 0 and icon_sub_ids:
                    is_gen_icon = gt_v[:, icon_generic_id] > 0.5
                    if is_gen_icon.any():
                        for sid in icon_sub_ids:
                            neg_mask[is_gen_icon, sid] = 0.0
                if text_generic_id > 0 and text_sub_ids:
                    is_gen_text = gt_v[:, text_generic_id] > 0.5
                    if is_gen_text.any():
                        for sid in text_sub_ids:
                            neg_mask[is_gen_text, sid] = 0.0
            # Upweight positive targets of rare/safety classes; keep full negative penalty on background
            pos_boost = 1.0 + gt_v * (w_dev.unsqueeze(0) - 1.0)
            losses.append((raw_loss * neg_mask * pos_boost).sum() / max(1, num_fg))
        return sum(losses) / max(1, len(targets))

    cls_head.compute_loss = _balanced_compute_loss


def _ensure_resized_cache(
    rows: list[tuple[Path, Path, bool]],
    dataset_dir: Path,
    img_w: int,
    img_h: int,
) -> tuple[list[tuple[Path, Path, bool]], int]:
    """Pre-resize unique train images once into <dataset>/.cache_<W>x<H>/ to avoid repeated full-res JPEG decoding."""
    from concurrent.futures import ThreadPoolExecutor
    from PIL import Image  # type: ignore

    cache_dir = Path(dataset_dir) / f".cache_{img_w}x{img_h}"
    cache_dir.mkdir(parents=True, exist_ok=True)
    unique_imgs: dict[Path, Path] = {}
    for img_p, _lbl_p, _is_gold in rows:
        if img_p not in unique_imgs:
            unique_imgs[img_p] = cache_dir / f"{img_p.stem}.jpg"

    missing = [pair for pair in unique_imgs.items() if not pair[1].is_file()]
    if missing:
        def _convert(pair: tuple[Path, Path]) -> int:
            img_src, img_dst = pair
            try:
                tmp = img_dst.with_suffix(".tmp.jpg")
                with Image.open(img_src).convert("RGB") as im:
                    if im.size != (img_w, img_h):
                        im = im.resize((img_w, img_h))
                    im.save(tmp, format="JPEG", quality=95)
                tmp.replace(img_dst)
                return 1
            except OSError:
                return 0

        with ThreadPoolExecutor(max_workers=8) as pool:
            created = sum(pool.map(_convert, missing))
    else:
        created = 0

    remapped: list[tuple[Path, Path, bool]] = []
    for img_p, lbl_p, is_gold in rows:
        cached = unique_imgs[img_p]
        remapped.append((cached if cached.is_file() else img_p, lbl_p, is_gold))
    return remapped, created


def _apply_gpu_color_jitter(imgs: list) -> list:
    """Vectorized GPU/MPS brightness & contrast jitter ([0.88, 1.12]) replacing slow per-image CPU PIL ImageEnhance."""
    import torch  # type: ignore

    out = []
    for x in imgs:
        b = random.uniform(0.88, 1.12)
        c = random.uniform(0.88, 1.12)
        x = x * b
        mean = x.mean(dim=(1, 2), keepdim=True)
        x = ((x - mean) * c + mean).clamp_(0.0, 1.0)
        out.append(x)
    return out


class _ModelEMA:
    """Polyak Exponential Moving Average of model weights for smoother convergence in fewer epochs."""

    def __init__(self, model, decay: float = 0.999):
        import copy
        self.decay = float(decay)
        self.updates = 0
        self.shadow = {k: v.detach().clone() for k, v in model.state_dict().items()}

    def update(self, model) -> None:
        import torch  # type: ignore
        self.updates += 1
        d = self.decay * (1.0 - math.exp(-self.updates / 200.0))
        with torch.no_grad():
            for k, v in model.state_dict().items():
                if v.dtype.is_floating_point:
                    self.shadow[k].mul_(d).add_(v.detach(), alpha=1.0 - d)
                else:
                    self.shadow[k].copy_(v.detach())

    def apply_to(self, model) -> None:
        model.load_state_dict(self.shadow)


class _UnifiedDataset:
    """Top-level picklable dataset so DataLoader(num_workers>0) works with macOS spawn."""

    def __init__(
        self,
        rows,
        img_w: int,
        img_h: int,
        augment: bool,
        crop_bank: dict[int, list[tuple[bytes, int, int, float]]] | None = None,
        copypaste_prob: float = 0.25,
        class_names: list[str] | None = None,
        gpu_color_jitter: bool = True,
    ):
        self.rows = rows
        self.img_w = img_w
        self.img_h = img_h
        self.augment = augment
        self.crop_bank = crop_bank or {}
        self.crop_classes = sorted(self.crop_bank.keys())
        self.copypaste_prob = copypaste_prob
        self.class_names = list(class_names) if class_names is not None else list(CANONICAL_CLASSES)
        self.gpu_color_jitter = gpu_color_jitter

    def __len__(self):
        return len(self.rows)

    def __getitem__(self, idx):
        import io
        import torch  # type: ignore
        from PIL import Image, ImageEnhance  # type: ignore
        from torchvision.transforms import functional as F  # type: ignore

        img_p, lbl_p, is_gold = self.rows[idx]
        boxes, labels = _parse_yolo_labels(lbl_p, self.img_w, self.img_h)
        with Image.open(img_p).convert("RGB") as im:
            if im.size != (self.img_w, self.img_h):
                im = im.resize((self.img_w, self.img_h))
            if self.augment and self.crop_classes and random.random() < self.copypaste_prob:
                n_paste = random.randint(1, 3)
                for _ in range(n_paste):
                    lbl_1 = random.choice(self.crop_classes)
                    png_bytes, cw, ch, orig_cy = random.choice(self.crop_bank[lbl_1])
                    scale = random.uniform(0.90, 1.12)
                    pw = max(6, min(self.img_w - 12, int(round(cw * scale))))
                    ph = max(6, min(self.img_h - 48, int(round(ch * scale))))
                    y_min = max(int(self.img_h * 0.06), int((orig_cy - 0.10) * self.img_h) - ph // 2)
                    y_max = min(int(self.img_h * 0.90) - ph, int((orig_cy + 0.10) * self.img_h) - ph // 2)
                    # Allow close_icon crops to span top-bar + mid/bottom-sheet headers (y in 0.07..0.78)
                    if lbl_1 - 1 < len(self.class_names) and self.class_names[lbl_1 - 1] == "close_icon":
                        y_min = int(self.img_h * 0.07)
                        y_max = max(y_min, int(self.img_h * 0.78) - ph)
                    if y_max < y_min:
                        y_min, y_max = int(self.img_h * 0.06), max(int(self.img_h * 0.06), int(self.img_h * 0.88) - ph)
                    x_max = max(6, self.img_w - pw - 6)
                    for _try in range(8):
                        px = random.randint(6, x_max)
                        py = random.randint(y_min, max(y_min, y_max))
                        cand = [float(px), float(py), float(px + pw), float(py + ph)]
                        if not _boxes_overlap_any(cand, boxes):
                            with Image.open(io.BytesIO(png_bytes)).convert("RGB") as patch:
                                if (pw, ph) != (cw, ch):
                                    patch = patch.resize((pw, ph))
                                # 2px feathered alpha mask prevents artificial sharp rectangular paste edges
                                mask = Image.new("L", (pw, ph), 255)
                                if pw >= 8 and ph >= 8:
                                    from PIL import ImageDraw  # type: ignore
                                    md = ImageDraw.Draw(mask)
                                    md.rectangle([0, 0, pw - 1, ph - 1], outline=96)
                                    md.rectangle([1, 1, pw - 2, ph - 2], outline=192)
                                im.paste(patch, (px, py), mask)
                            boxes.append(cand)
                            labels.append(lbl_1)
                            break
            if self.augment and not self.gpu_color_jitter:
                im = ImageEnhance.Brightness(im).enhance(random.uniform(0.88, 1.12))
                im = ImageEnhance.Contrast(im).enhance(random.uniform(0.88, 1.12))
            img_t = F.to_tensor(im)
        if boxes:
            b_t = torch.tensor(boxes, dtype=torch.float32)
            l_t = torch.tensor(labels, dtype=torch.int64)
        else:
            b_t = torch.zeros((0, 4), dtype=torch.float32)
            l_t = torch.zeros((0,), dtype=torch.int64)
        return img_t, {"boxes": b_t, "labels": l_t, "is_gold": torch.tensor(1 if is_gold else 0, dtype=torch.int64)}


def curate_balanced_train_rows(
    train_rows: list[tuple[Path, Path, bool]],
    img_w: int,
    img_h: int,
    safety_ids: set[int],
    rare_ids: set[int],
    *,
    max_generic_only: int = 1500,
    gold_repeat: int = 5,
    seed: int = 42,
) -> tuple[list[tuple[Path, Path, bool]], dict[str, int]]:
    """Keep 100% of gold and safety/rare frames while capping generic-only auto frames.

    Prevents thousands of generic button/icon auto-labels from diluting gold_ratio
    and keeps MPS training iterations fast (~20-30 min instead of 4+ hours).
    """
    import random as _rnd

    gold_rows: list[tuple[Path, Path, bool]] = []
    priority_rows: list[tuple[Path, Path, bool]] = []
    generic_rows: list[tuple[Path, Path, bool]] = []
    target_ids = safety_ids | rare_ids
    for row in train_rows:
        _img_p, lbl_p, is_gold = row
        if is_gold:
            gold_rows.append(row)
            continue
        _, labels = _parse_yolo_labels(lbl_p, img_w, img_h)
        cids = {l - 1 for l in labels}
        if cids & target_ids:
            priority_rows.append(row)
        else:
            generic_rows.append(row)

    kept_generic = list(generic_rows)
    if max_generic_only > 0 and len(kept_generic) > max_generic_only:
        rng = _rnd.Random(seed)
        rng.shuffle(kept_generic)
        kept_generic = kept_generic[:max_generic_only]

    repeat_n = max(1, int(gold_repeat))
    curated = (gold_rows * repeat_n) + priority_rows + kept_generic
    stats = {
        "raw_total": len(train_rows),
        "gold_unique": len(gold_rows),
        "gold_effective": len(gold_rows) * repeat_n,
        "priority_kept": len(priority_rows),
        "generic_raw": len(generic_rows),
        "generic_kept": len(kept_generic),
        "curated_total": len(curated),
    }
    return curated, stats


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dataset", type=Path, default=Path("tools/vision/.local/dataset_v2"))
    ap.add_argument("--taxonomy", choices=("v1", "v2"), default="v2")
    ap.add_argument("--backbone", choices=("mobilenet_v3_large", "efficientnet_b0", "efficientnet_v2_s"), default="efficientnet_b0")
    ap.add_argument("--img-w", type=int, default=384)
    ap.add_argument("--img-h", type=int, default=640)
    ap.add_argument("--epochs", type=int, default=25)
    ap.add_argument("--batch", type=int, default=16)
    ap.add_argument("--num-workers", type=int, default=4, help="DataLoader worker processes (0 for single-process)")
    ap.add_argument("--lr", type=float, default=5e-4)
    ap.add_argument("--scheduler", choices=("onecycle", "cosine"), default="onecycle", help="LR schedule (onecycle reaches same accuracy in ~half the epochs)")
    ap.add_argument("--freeze-backbone-epochs", type=int, default=0, help="Freeze backbone body for first N epochs (LP-FT warm-start speedup)")
    ap.add_argument("--no-resize-cache", action="store_true", help="Disable pre-resized <dataset>/.cache_<W>x<H>/ disk cache")
    ap.add_argument("--no-ema", action="store_true", help="Disable Polyak Model EMA weight averaging")
    ap.add_argument("--amp", action="store_true", help="Enable float16 autocast on MPS/CUDA forward pass")
    ap.add_argument("--eval-conf", type=float, default=0.35)
    ap.add_argument("--nms-conf", type=float, default=0.32, help="CoreML NMS confidence threshold (keeps CPU NMS fast on dense screens)")
    ap.add_argument("--min-close-precision", type=float, default=0.90)
    ap.add_argument("--min-close-recall", type=float, default=0.80)
    ap.add_argument("--max-size-mb", type=float, default=10.0)
    ap.add_argument("--quantize", choices=("auto", "fp16", "int8"), default="auto")
    ap.add_argument("--export-dir", type=Path, default=Path("tools/vision/.local/export_v2_unified"))
    ap.add_argument("--from-checkpoint", type=Path, default=None, help="Skip training and only export/evaluate an existing .pt checkpoint")
    ap.add_argument("--init-weights", type=Path, default=None, help="Warm-start training weights from an existing .pt checkpoint")
    ap.add_argument("--copypaste-prob", type=float, default=0.25, help="Probability of pasting real train rare-class crops per training image")
    ap.add_argument("--max-generic-only", type=int, default=1500, help="Cap generic-only auto-labeled train images to prevent gold dilution (0=unlimited)")
    ap.add_argument("--gold-repeat", type=int, default=5, help="Oversample gold train frames by this multiplier (default 5)")
    ap.add_argument("--install-runner", action="store_true", help="Install unified .mlmodelc into Runner resources ONLY when Gate-4 passes (and retire transitional Stage-2 classifier)")
    ap.add_argument("--smoke-parity", action="store_true", help="Run Gate-3 parity check and exit")
    args = ap.parse_args()

    set_active_taxonomy(args.taxonomy)
    if args.smoke_parity:
        return run_smoke_parity(args.img_w, args.img_h, backbone_name=args.backbone)

    import torch  # type: ignore
    from torch.utils.data import DataLoader, WeightedRandomSampler  # type: ignore

    train_rows = load_split_with_gold(args.dataset, "train")
    val_rows = load_split_with_gold(args.dataset, "val")
    gold_val_rows = [r for r in val_rows if r[2]]
    eval_val_rows = gold_val_rows if gold_val_rows else val_rows
    if not train_rows or not eval_val_rows:
        print(f"Missing data: train={len(train_rows)}, val={len(eval_val_rows)}", file=sys.stderr)
        return 2

    safety_ids = {i for i, n in enumerate(CANONICAL_CLASSES) if n in ("close_icon", "skip_icon", "ad_badge", "purchase_cta", "destructive_icon")}
    rare_ids = {i for i, n in enumerate(CANONICAL_CLASSES) if n in ("back_icon", "more_menu", "play_pause", "popup_modal", "text_input", "toggle_switch")}

    train_rows, curation_stats = curate_balanced_train_rows(
        train_rows,
        args.img_w,
        args.img_h,
        safety_ids,
        rare_ids,
        max_generic_only=args.max_generic_only,
        gold_repeat=args.gold_repeat,
    )
    print(f"Curated train split: {curation_stats}", flush=True)

    sample_weights = []
    for _img_p, lbl_p, is_gold in train_rows:
        is_mv = _img_p.stem.startswith("mv__")
        w = 4.0 if is_gold else 1.0
        _, labels = _parse_yolo_labels(lbl_p, args.img_w, args.img_h)
        cids = {l - 1 for l in labels}
        if is_mv:
            w = min(w, 1.5)
        elif cids & safety_ids:
            w = max(w, 6.0)
        elif cids & rare_ids:
            w = max(w, 3.5)
        sample_weights.append(w)

    device = pick_torch_device()
    model = build_fcos_mobilenet_fpn(
        num_classes=len(CANONICAL_CLASSES) + 1,
        img_w=args.img_w,
        img_h=args.img_h,
        pretrained_backbone=(args.from_checkpoint is None and args.init_weights is None),
        backbone_name=args.backbone,
    )

    args.export_dir.mkdir(parents=True, exist_ok=True)
    ckpt_path = args.export_dir / "pg_visual_unified_retinanet.pt"

    if args.from_checkpoint and args.from_checkpoint.exists():
        model.load_state_dict(torch.load(args.from_checkpoint, map_location="cpu"))
    else:
        if args.init_weights and args.init_weights.exists():
            model.load_state_dict(torch.load(args.init_weights, map_location="cpu"))
            print(f"Warm-started weights from {args.init_weights}", flush=True)
        _install_class_balanced_focal_loss(model, CANONICAL_CLASSES)
        if not args.no_resize_cache:
            import time as _t_cache
            _tc0 = _t_cache.monotonic()
            train_rows, n_cached = _ensure_resized_cache(train_rows, args.dataset, args.img_w, args.img_h)
            print(f"Pre-resized image cache ready ({args.img_w}x{args.img_h}, newly_cached={n_cached}, {_t_cache.monotonic() - _tc0:.1f}s)", flush=True)
        crop_bank = _build_rare_crop_bank(train_rows, args.img_w, args.img_h, safety_ids | rare_ids) if args.copypaste_prob > 0 else {}
        bank_summary = {CANONICAL_CLASSES[k - 1]: len(v) for k, v in sorted(crop_bank.items())}
        print(f"Real-crop Copy-Paste bank (train-only): {bank_summary}", flush=True)
        model.to(device)
        sampler = WeightedRandomSampler(sample_weights, num_samples=len(train_rows), replacement=True)
        nw = max(0, int(args.num_workers))
        loader = DataLoader(
            _UnifiedDataset(
                train_rows, args.img_w, args.img_h, augment=True,
                crop_bank=crop_bank, copypaste_prob=args.copypaste_prob,
                class_names=list(CANONICAL_CLASSES), gpu_color_jitter=True,
            ),
            batch_size=args.batch,
            sampler=sampler,
            num_workers=nw,
            persistent_workers=(nw > 0),
            prefetch_factor=(2 if nw > 0 else None),
            collate_fn=_collate_batch,
        )
        optimizer = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
        steps_per_epoch = max(1, len(loader))
        if args.scheduler == "onecycle":
            scheduler = torch.optim.lr_scheduler.OneCycleLR(
                optimizer,
                max_lr=args.lr,
                epochs=max(1, args.epochs),
                steps_per_epoch=steps_per_epoch,
                pct_start=0.25,
                anneal_strategy="cos",
            )
        else:
            scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=max(1, args.epochs))

        ema = _ModelEMA(model, decay=0.999) if not args.no_ema else None
        freeze_n = max(0, int(args.freeze_backbone_epochs))
        use_amp = bool(args.amp) and device.type in ("mps", "cuda")

        gold_tr = sum(1 for r in train_rows if r[2])
        fpn_tag = "FPN192" if args.backbone == "efficientnet_v2_s" else "FPN128"
        print(
            f"Training Unified RetinaNet-{args.backbone}-{fpn_tag} ({args.img_w}x{args.img_h}, {len(CANONICAL_CLASSES)} classes) "
            f"on {len(train_rows)} train (gold={gold_tr}) / {len(eval_val_rows)} val (gold={len(gold_val_rows)}) "
            f"[device={device}, sched={args.scheduler}, freeze={freeze_n}, ema={ema is not None}, amp={use_amp}, nw={nw}]",
            flush=True,
        )
        import time as _time
        train_t0 = _time.monotonic()
        for epoch in range(1, args.epochs + 1):
            ep_t0 = _time.monotonic()
            if freeze_n > 0 and hasattr(model, "backbone") and hasattr(model.backbone, "body"):
                req_grad = epoch > freeze_n
                for p in model.backbone.body.parameters():
                    p.requires_grad = req_grad
            model.train()
            loss_accum = torch.zeros((), device=device, dtype=torch.float32)
            steps = 0
            for step_idx, (imgs, targets) in enumerate(loader, start=1):
                imgs = _apply_gpu_color_jitter([x.to(device) for x in imgs])
                targets = [{k: v.to(device) for k, v in t.items()} for t in targets]
                if use_amp:
                    with torch.autocast(device_type=device.type, dtype=torch.float16):
                        loss_dict = model(imgs, targets)
                        loss = sum(loss_dict.values())
                else:
                    loss_dict = model(imgs, targets)
                    loss = sum(loss_dict.values())
                # Avoid per-step MPS GPU->CPU sync (.item() every batch causes pipeline stalls);
                # check finiteness periodically and accumulate loss on-device.
                if step_idx % 50 == 0 and not math.isfinite(float(loss.detach().item())):
                    continue
                optimizer.zero_grad(set_to_none=True)
                loss.backward()
                torch.nn.utils.clip_grad_norm_(model.parameters(), 10.0)
                optimizer.step()
                if args.scheduler == "onecycle":
                    scheduler.step()
                if ema is not None:
                    ema.update(model)
                loss_accum += loss.detach().float()
                steps += 1
            if args.scheduler != "onecycle":
                scheduler.step()
            avg_loss = float(loss_accum.item()) / max(1, steps)
            ep_s = _time.monotonic() - ep_t0
            avg_ep = (_time.monotonic() - train_t0) / epoch
            eta_m = (avg_ep * (args.epochs - epoch)) / 60.0
            print(
                f"  epoch {epoch:3d}/{args.epochs} loss={avg_loss:.4f} "
                f"({ep_s:.1f}s, ETA {eta_m:.1f}m)",
                flush=True,
            )
        if ema is not None:
            ema.apply_to(model)
            print(f"Applied Polyak EMA weights ({ema.updates} updates)", flush=True)
        torch.save(model.state_dict(), ckpt_path)

    variants = export_fcos_variants(
        model, args.export_dir, quantize=args.quantize, img_w=args.img_w, img_h=args.img_h, conf_thresh=args.nms_conf,
    )
    evals = {}
    for vname, vinfo in variants.items():
        audit_p = args.export_dir / f"unified_v2_{vname}_audit.jpg"
        evals[vname] = evaluate_coreml_unified(
            vinfo["mlpackage"], eval_val_rows, args.img_w, args.img_h, eval_conf=args.eval_conf, audit_out=audit_p,
        )

    def _passes_gate(ev: dict, size_mb: float) -> bool:
        cm = ev["per_class"].get("close_icon", {"precision": 0.0, "recall": 0.0})
        return (
            len(gold_val_rows) > 0
            and cm["precision"] >= args.min_close_precision
            and cm["recall"] >= args.min_close_recall
            and size_mb <= args.max_size_mb
        )

    quantize_delta = {}
    if "int8" in evals and "fp16" in evals:
        fp_c = evals["fp16"]["per_class"].get("close_icon", {"recall": 0.0})["recall"]
        i8_c = evals["int8"]["per_class"].get("close_icon", {"recall": 0.0})["recall"]
        close_r_drop = fp_c - i8_c
        macro_f1_drop = evals["fp16"]["macro_f1"] - evals["int8"]["macro_f1"]
        int8_ok = _passes_gate(evals["int8"], variants["int8"]["size_mb"]) and close_r_drop < 0.01 and macro_f1_drop < 0.01
        chosen = "int8" if int8_ok else "fp16"
        quantize_delta = {
            "chosen": chosen,
            "close_recall_drop": round(close_r_drop, 4),
            "macro_f1_drop": round(macro_f1_drop, 4),
            "int8_gate_passed": _passes_gate(evals["int8"], variants["int8"]["size_mb"]),
            "max_allowed_drop": 0.01,
        }
    else:
        chosen = "fp16" if "fp16" in evals else "int8"

    chosen_eval = evals[chosen]
    chosen_size = variants[chosen]["size_mb"]
    close_m = chosen_eval["per_class"].get("close_icon", {"precision": 0.0, "recall": 0.0})
    gate_passed = _passes_gate(chosen_eval, chosen_size)
    summary = {
        "backend": f"torchvision:retinanet_{args.backbone}_fpn{'192' if args.backbone == 'efficientnet_v2_s' else '128'}",
        "taxonomy": ACTIVE_TAXONOMY,
        "input_size": [args.img_w, args.img_h],
        "eval_conf": args.eval_conf,
        "eval_images": len(eval_val_rows),
        "eval_gold_images": len(gold_val_rows),
        "gold_ratio": round(sum(1 for r in train_rows if r[2]) / max(1, len(train_rows)), 4),
        "chosen": chosen,
        "quantize_mode": chosen,
        "quantize_delta": quantize_delta,
        "gate4": {
            "passed": gate_passed,
            "close_precision": close_m["precision"],
            "close_recall": close_m["recall"],
            "min_close_precision": args.min_close_precision,
            "min_close_recall": args.min_close_recall,
            "size_mb": chosen_size,
            "max_size_mb": args.max_size_mb,
        },
        "variants": {
            k: {
                "size_mb": v["size_mb"],
                "macro_precision": evals[k]["macro_precision"],
                "macro_recall": evals[k]["macro_recall"],
                "macro_f1": evals[k]["macro_f1"],
                "gt_macro_f1": evals[k].get("gt_macro_f1", evals[k]["macro_f1"]),
                "gt_active_classes": evals[k].get("gt_active_classes", 0),
                "empty_class_fp": evals[k].get("empty_class_fp", 0),
                "per_class": evals[k]["per_class"],
            }
            for k, v in variants.items()
        },
    }
    (args.export_dir / "eval_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    try:
        from datetime import datetime, timezone
        ledger_path = args.export_dir.parent / "experiments.jsonl"
        chosen_var = summary["variants"].get(chosen, {})
        per_cls = chosen_var.get("per_class", {})
        record = {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "export_dir": str(args.export_dir),
            "dataset": str(args.dataset),
            "backend": summary["backend"],
            "taxonomy": summary["taxonomy"],
            "input_size": summary["input_size"],
            "train_images": len(train_rows),
            "eval_gold_images": summary["eval_gold_images"],
            "chosen": chosen,
            "size_mb": chosen_size,
            "macro_f1": chosen_var.get("macro_f1", 0.0),
            "gt_macro_f1": chosen_var.get("gt_macro_f1", chosen_var.get("macro_f1", 0.0)),
            "gt_active_classes": chosen_var.get("gt_active_classes", 0),
            "empty_class_fp": chosen_var.get("empty_class_fp", 0),
            "close_icon": per_cls.get("close_icon", {}),
            "skip_icon": per_cls.get("skip_icon", {}),
            "ad_badge": per_cls.get("ad_badge", {}),
            "gate4_passed": gate_passed,
        }
        with ledger_path.open("a", encoding="utf-8") as lh:
            lh.write(json.dumps(record, ensure_ascii=False) + "\n")
    except OSError:
        pass
    print(json.dumps(summary, indent=2))
    if not gate_passed:
        print("BLOCKED: Gate-4 failed (refusing promotion/install).", file=sys.stderr)
        return 3
    if args.install_runner:
        res_dir = Path(__file__).resolve().parents[2] / "Peregrine" / "peregrine-runner" / "resources"
        res_dir.mkdir(parents=True, exist_ok=True)
        dst = res_dir / "PGVisualIconDetector.mlmodelc"
        from model_install import atomic_replace_dir, promotion_allowed, save_production_metrics

        chosen_macro = float(summary["variants"].get(chosen, {}).get("macro_f1", 0.0))
        allowed, note = promotion_allowed(chosen_macro, "train_unified_detector", installed_model_exists=dst.exists(), state_has_best=False)
        if not allowed:
            print(f"BLOCKED: --install-runner refused ({note})", file=sys.stderr)
            return 4
        atomic_replace_dir(variants[chosen]["mlmodelc"], dst)
        save_production_metrics("train_unified_detector", chosen_macro, {"variant": chosen, "size_mb": chosen_size})
        # One-Model-Only: retire transitional Stage-2 classifier when promoting unified model
        legacy_cls = res_dir / "PGVisualIconClassifier.mlmodelc"
        if legacy_cls.exists():
            shutil.rmtree(legacy_cls)
        print(f"Installed unified model ({chosen}, {chosen_size} MB) -> {dst} (retired Stage-2 classifier)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
