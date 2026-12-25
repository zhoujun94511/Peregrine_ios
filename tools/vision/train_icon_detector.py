#!/usr/bin/env python3
"""Path 2 business-aligned distillation, auto FP16/INT8 quantization, and CoreML export.

Key capabilities:
  1. Gold + Teacher Weighted Distillation (`--backend torchvision`, BSD-3-Clause):
     - Prefers human-verified labels in `labels_gold/{train,val}/` over teacher `labels/{train,val}/`.
     - Upweights gold samples (2.0x) and safety-sensitive classes (`close_icon`, `skip_icon`, `ad_badge`),
       while downweighting uncertain teacher pseudo-labels (0.45..0.70 -> 0.6x) using `prelabel_scores.json`.
     - Mild UI-safe photometric jitter only; never horizontally flips UI icons.
  2. Auto FP16 / W8A16(INT8) Quantization Selector (`--quantize auto|fp16|int8`, default `auto`):
     - Exports FP16 (~4.6 MB) and W8A16 INT8 (~2.3 MB) CoreML + built-in NMS pipelines.
     - In `auto` mode, evaluates both CoreML models on the validation set and promotes INT8 ONLY if
       `close_icon` Recall drop < 1%, `macro_f1` drop < 1%, and the safety gate passes; otherwise keeps FP16.
"""

from __future__ import annotations

import argparse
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
SOURCE_CLASSES = get_classes("v1")
SAFETY_CLASS_IDS = {i for i, n in enumerate(CANONICAL_CLASSES) if n in ("close_icon", "skip_icon", "ad_badge", "purchase_cta", "destructive_icon")}


def set_active_taxonomy(taxonomy: str) -> tuple[str, ...]:
    global ACTIVE_TAXONOMY, CANONICAL_CLASSES, SOURCE_CLASSES, SAFETY_CLASS_IDS
    ACTIVE_TAXONOMY = taxonomy.strip().lower()
    CANONICAL_CLASSES = get_classes(ACTIVE_TAXONOMY)
    SOURCE_CLASSES = CANONICAL_CLASSES
    SAFETY_CLASS_IDS = {
        i for i, n in enumerate(CANONICAL_CLASSES)
        if n in ("close_icon", "skip_icon", "ad_badge", "purchase_cta", "destructive_icon")
    }
    return CANONICAL_CLASSES


def pick_torch_device() -> str:
    import torch  # type: ignore

    if torch.cuda.is_available():
        return "cuda"
    if hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
        return "mps"
    return "cpu"


def load_split_with_gold(dataset_root: Path, split: str) -> list[tuple[Path, Path, bool]]:
    """Return list of (image_path, label_path, is_gold) preferring labels_gold over teacher labels."""
    img_dir = dataset_root / "images" / split
    gold_dir = dataset_root / "labels_gold" / split
    lbl_dir = dataset_root / "labels" / split
    rows: list[tuple[Path, Path, bool]] = []
    if not img_dir.exists():
        return rows
    for p in sorted(img_dir.iterdir()):
        if p.suffix.lower() not in (".jpg", ".jpeg", ".png"):
            continue
        gold = gold_dir / f"{p.stem}.txt"
        if gold.exists():
            # Preserve verified empty pure-negative gold frames (0 boxes) as gold.
            rows.append((p, gold, True))
        else:
            lbl = lbl_dir / f"{p.stem}.txt"
            if lbl.exists() and lbl.read_text(encoding="utf-8").strip():
                rows.append((p, lbl, False))
    return rows


_load_split_with_gold = load_split_with_gold


def _parse_yolo_labels(lbl_path: Path, width: int, height: int) -> tuple[list[list[float]], list[int]]:
    boxes: list[list[float]] = []
    labels: list[int] = []
    if not lbl_path.exists():
        return boxes, labels
    cls_to_id = {c: i for i, c in enumerate(CANONICAL_CLASSES)}
    fallback_icon_id = cls_to_id.get("icon_button", -1)
    for raw in lbl_path.read_text(encoding="utf-8").splitlines():
        parts = raw.strip().split()
        if len(parts) < 5:
            continue
        src_cid = int(parts[0])
        if src_cid < 0 or src_cid >= len(SOURCE_CLASSES):
            continue
        cname = SOURCE_CLASSES[src_cid]
        if cname in cls_to_id:
            cid = cls_to_id[cname]
        elif ACTIVE_TAXONOMY == "v2_macro" and fallback_icon_id >= 0:
            cid = fallback_icon_id
        else:
            continue
        cx, cy, bw, bh = [float(x) for x in parts[1:5]]
        x1 = max(0.0, (cx - bw * 0.5) * width)
        y1 = max(0.0, (cy - bh * 0.5) * height)
        x2 = min(float(width), (cx + bw * 0.5) * width)
        y2 = min(float(height), (cy + bh * 0.5) * height)
        if x2 - x1 >= 2.0 and y2 - y1 >= 2.0:
            boxes.append([x1, y1, x2, y2])
            labels.append(cid + 1)  # background = 0
    return boxes, labels


def box_iou(a: list[float], b: list[float]) -> float:
    ix1, iy1 = max(a[0], b[0]), max(a[1], b[1])
    ix2, iy2 = min(a[2], b[2]), min(a[3], b[3])
    iw, ih = max(0.0, ix2 - ix1), max(0.0, iy2 - iy1)
    inter = iw * ih
    if inter <= 0.0:
        return 0.0
    area_a = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    area_b = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    denom = area_a + area_b - inter
    return inter / denom if denom > 0.0 else 0.0


_box_iou = box_iou


def compute_metrics_summary(tp: list[int], fp: list[int], fn: list[int], min_close_p: float, min_close_r: float) -> dict:
    per_class = {}
    for idx, cname in enumerate(CANONICAL_CLASSES):
        p = tp[idx] / (tp[idx] + fp[idx]) if (tp[idx] + fp[idx]) > 0 else 0.0
        r = tp[idx] / (tp[idx] + fn[idx]) if (tp[idx] + fn[idx]) > 0 else 0.0
        per_class[cname] = {
            "precision": round(p, 4),
            "recall": round(r, 4),
            "tp": tp[idx],
            "fp": fp[idx],
            "fn": fn[idx],
        }
    active = [v for v in per_class.values() if (v["tp"] + v["fp"] + v["fn"]) > 0]
    macro_p = sum(v["precision"] for v in active) / max(1, len(active))
    macro_r = sum(v["recall"] for v in active) / max(1, len(active))
    macro_f1 = (2.0 * macro_p * macro_r / (macro_p + macro_r)) if (macro_p + macro_r) > 0 else 0.0
    close_stats = per_class.get("close_icon") or {"precision": 0.0, "recall": 0.0}
    close_p = close_stats["precision"]
    close_r = close_stats["recall"]
    return {
        "macro_precision": round(macro_p, 4),
        "macro_recall": round(macro_r, 4),
        "macro_f1": round(macro_f1, 4),
        "per_class": per_class,
        "close_icon_gate": {
            "passed": ("close_icon" not in per_class) or (close_p >= min_close_p and close_r >= min_close_r),
            "precision": close_p,
            "recall": close_r,
            "min_precision": min_close_p,
            "min_recall": min_close_r,
        },
    }


def choose_quantized_variant(fp16_metrics: dict, int8_metrics: dict, max_drop: float = 0.01) -> tuple[str, dict]:
    """Select INT8 only when close_icon Recall drop < max_drop, macro_f1 drop < max_drop, and gate passes."""
    fp16_close_r = float(fp16_metrics["close_icon_gate"]["recall"])
    int8_close_r = float(int8_metrics["close_icon_gate"]["recall"])
    fp16_f1 = float(fp16_metrics["macro_f1"])
    int8_f1 = float(int8_metrics["macro_f1"])
    close_r_drop = fp16_close_r - int8_close_r
    macro_f1_drop = fp16_f1 - int8_f1
    int8_ok = (
        bool(int8_metrics["close_icon_gate"]["passed"])
        and close_r_drop < max_drop
        and macro_f1_drop < max_drop
    )
    chosen = "int8" if int8_ok else "fp16"
    delta = {
        "chosen": chosen,
        "close_recall_drop": round(close_r_drop, 4),
        "macro_f1_drop": round(macro_f1_drop, 4),
        "int8_gate_passed": bool(int8_metrics["close_icon_gate"]["passed"]),
        "max_allowed_drop": max_drop,
    }
    return chosen, delta


def dir_size_mb(path: Path) -> float:
    if not path.exists():
        return 0.0
    return sum(p.stat().st_size for p in path.rglob("*") if p.is_file()) / (1024.0 * 1024.0)


def build_ssdlite_ui_model(num_classes: int, img_w: int, img_h: int, weights_backbone: str | None = "DEFAULT"):
    """Build BSD-3-Clause SSDLite-MobileNetV3-Large tailored for portrait iPhone UI small icons.

    Default torchvision SSDLite320 uses square 320x320 and min_ratio=0.20 (smallest anchor 64x64px),
    which misses 4%-8% corner icons like close_icon / back_icon. Using portrait (320x576) + min_ratio=0.04
    gives 5,808 anchors down to ~7x13px with zero extra model parameters.
    """
    from torchvision.models.detection import ssdlite320_mobilenet_v3_large  # type: ignore
    from torchvision.models.detection.anchor_utils import DefaultBoxGenerator  # type: ignore

    model = ssdlite320_mobilenet_v3_large(weights=None, weights_backbone=weights_backbone, num_classes=num_classes)
    model.transform.min_size = (min(img_w, img_h),)
    model.transform.max_size = max(img_w, img_h)
    # NOTE: torchvision's _resize_image_and_masks unpacks fixed_size as (width, height) -> size=[height, width].
    model.transform.fixed_size = (img_w, img_h)
    model.anchor_generator = DefaultBoxGenerator([[2, 3] for _ in range(6)], min_ratio=0.04, max_ratio=0.65)
    return model


def _wrap_raw_ml_with_nms(raw_ml, img_w: int, img_h: int, iou_thresh: float, conf_thresh: float, desc: str, dst_pkg: Path) -> Path:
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
    pipeline.spec.description.metadata.userDefined["input_size"] = f"{img_w}x{img_h}"

    dst_pkg.parent.mkdir(parents=True, exist_ok=True)
    if dst_pkg.exists():
        shutil.rmtree(dst_pkg)
    ct.models.MLModel(pipeline.spec, weights_dir=raw_ml.weights_dir).save(str(dst_pkg))
    subprocess.run(["xcrun", "coremlcompiler", "compile", str(dst_pkg), str(dst_pkg.parent)], check=True)
    return dst_pkg.parent / f"{dst_pkg.stem}.mlmodelc"


def export_ssdlite_variants(
    model,
    export_dir: Path,
    quantize: str = "auto",
    img_w: int = 320,
    img_h: int = 576,
    iou_thresh: float = 0.45,
    conf_thresh: float = 0.25,
) -> dict[str, dict]:
    """Export requested CoreML variants ('fp16' and/or 'int8') with built-in NMS."""
    import coremltools as ct  # type: ignore
    import coremltools.optimize.coreml as cto  # type: ignore
    import numpy as np  # type: ignore
    import torch  # type: ignore
    import torch.nn as nn  # type: ignore

    model_cpu = model.to("cpu").eval()

    class SSDCoreMLWrapper(nn.Module):
        def __init__(self, ssd):
            super().__init__()
            self.ssd = ssd
            dummy = torch.zeros(1, 3, img_h, img_w)
            with torch.no_grad():
                feats = self.ssd.backbone(dummy)
                if isinstance(feats, torch.Tensor):
                    feats = {"0": feats}
                feat_list = list(feats.values())
                from torchvision.models.detection.image_list import ImageList  # type: ignore

                anchors = self.ssd.anchor_generator(ImageList(dummy, [(img_h, img_w)]), feat_list)[0]
            self.register_buffer("anchors", anchors)
            num_fg = len(CANONICAL_CLASSES)
            padded_fg = ((num_fg + 15) // 16) * 16 if num_fg > 8 else num_fg
            self.pad_cols = padded_fg - num_fg
            if self.pad_cols > 0:
                self.register_buffer("pad_zeros", torch.zeros((anchors.shape[0], self.pad_cols), dtype=torch.float32))

        def forward(self, image: torch.Tensor):
            x = (image - 0.5) / 0.5
            feats = self.ssd.backbone(x)
            if isinstance(feats, torch.Tensor):
                feats = {"0": feats}
            feat_list = list(feats.values())
            head_out = self.ssd.head(feat_list)
            bbox_reg = head_out["bbox_regression"][0]
            cls_logits = head_out["cls_logits"][0]
            probs = torch.softmax(cls_logits, dim=-1)[:, 1:].contiguous()
            # CoreML MLProgram pads multi-array row strides to 64 bytes (16 float32s), while
            # protobuf NonMaximumSuppression reads raw_confidence densely. Pad >8-class heads
            # with static zero columns to a multiple of 16 so row stride == logical width.
            if self.pad_cols > 0:
                probs = torch.cat([probs, self.pad_zeros], dim=1)

            ax1, ay1, ax2, ay2 = self.anchors[:, 0], self.anchors[:, 1], self.anchors[:, 2], self.anchors[:, 3]
            aw = ax2 - ax1
            ah = ay2 - ay1
            acx = ax1 + 0.5 * aw
            acy = ay1 + 0.5 * ah

            dx = bbox_reg[:, 0] * 0.1
            dy = bbox_reg[:, 1] * 0.1
            dw = torch.clamp(bbox_reg[:, 2] * 0.2, max=4.135)
            dh = torch.clamp(bbox_reg[:, 3] * 0.2, max=4.135)

            pcx = (dx * aw + acx) / float(img_w)
            pcy = (dy * ah + acy) / float(img_h)
            pw = (torch.exp(dw) * aw) / float(img_w)
            ph = (torch.exp(dh) * ah) / float(img_h)
            coords = torch.stack([pcx, pcy, pw, ph], dim=-1).clamp(0.0, 1.0).contiguous()
            return probs, coords

    wrapper = SSDCoreMLWrapper(model_cpu).eval()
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
            f"Peregrine PGVisualIconDetector (SSDLite-MobileNetV3-Large {img_w}x{img_h} FP16, {len(CANONICAL_CLASSES)} UI classes)",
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
            f"Peregrine PGVisualIconDetector (SSDLite-MobileNetV3-Large {img_w}x{img_h} W8A16 INT8, {len(CANONICAL_CLASSES)} UI classes)",
            pkg,
        )
        variants["int8"] = {"mlpackage": pkg, "mlmodelc": mlc, "size_mb": round(dir_size_mb(mlc), 2)}

    return variants


def evaluate_coreml_on_val(
    mlpackage_path: Path,
    val_rows: list[tuple[Path, Path, bool]],
    img_w: int,
    img_h: int,
    min_close_p: float,
    min_close_r: float,
    eval_conf: float = 0.35,
) -> dict:
    """Run actual CoreML inference on the validation set to verify post-quantization accuracy."""
    import coremltools as ct  # type: ignore
    from PIL import Image  # type: ignore

    mlmodel = ct.models.MLModel(str(mlpackage_path))
    tp = [0] * len(CANONICAL_CLASSES)
    fp = [0] * len(CANONICAL_CLASSES)
    fn = [0] * len(CANONICAL_CLASSES)

    for img_path, lbl_path, _is_gold in val_rows:
        with Image.open(img_path).convert("RGB") as im:
            resized = im.resize((img_w, img_h))
        out = mlmodel.predict({"image": resized})
        confs = out.get("confidence")
        coords = out.get("coordinates")
        gt_boxes, gt_labels_1based = _parse_yolo_labels(lbl_path, img_w, img_h)
        gt_labels = [x - 1 for x in gt_labels_1based]
        matched = [False] * len(gt_boxes)

        if confs is not None and coords is not None and len(coords) > 0:
            for row_conf, row_box in zip(confs, coords):
                best_cls = int(row_conf.argmax())
                best_score = float(row_conf[best_cls])
                if best_score < eval_conf or best_cls >= len(CANONICAL_CLASSES):
                    continue
                cx, cy, bw, bh = [float(v) for v in row_box]
                pb = [(cx - bw * 0.5) * img_w, (cy - bh * 0.5) * img_h, (cx + bw * 0.5) * img_w, (cy + bh * 0.5) * img_h]
                best_j, best_iou = -1, 0.0
                for j, (gb, gl) in enumerate(zip(gt_boxes, gt_labels)):
                    if matched[j] or gl != best_cls:
                        continue
                    iou = _box_iou(pb, gb)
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

    return compute_metrics_summary(tp, fp, fn, min_close_p, min_close_r)


def run_torchvision_pipeline(args: argparse.Namespace) -> int:
    import torch  # type: ignore
    from PIL import Image, ImageEnhance  # type: ignore
    from torch.utils.data import DataLoader, Dataset, WeightedRandomSampler  # type: ignore
    from torchvision.models.detection import ssdlite320_mobilenet_v3_large  # type: ignore
    from torchvision.transforms import functional as F  # type: ignore

    dataset_root = args.data.parent
    train_rows = _load_split_with_gold(dataset_root, "train")
    val_rows = _load_split_with_gold(dataset_root, "val")
    scores_path = dataset_root / "prelabel_scores.json"
    prelabel_scores = json.loads(scores_path.read_text(encoding="utf-8")) if scores_path.exists() else {}

    if len(train_rows) == 0 and not args.export_untrained_smoke:
        print(
            f"No labeled files found in {dataset_root / 'labels_gold/train'} or {dataset_root / 'labels/train'}. "
            "Run prelabel_dataset.py / annotate first (or pass --export-untrained-smoke).",
            file=sys.stderr,
        )
        return 2

    img_w = args.imgsz if args.imgsz is not None else args.img_w
    img_h = args.imgsz if args.imgsz is not None else args.img_h

    num_classes = len(CANONICAL_CLASSES) + 1
    # NOTE: torchvision's SSDLite picks a reduced-tail architecture when weights_backbone is None, so the
    # architecture used for training/--from-checkpoint must keep "DEFAULT" (cached after the first download).
    weights_backbone = "DEFAULT" if not args.export_untrained_smoke else None
    model = build_ssdlite_ui_model(num_classes=num_classes, img_w=img_w, img_h=img_h, weights_backbone=weights_backbone)

    if args.export_untrained_smoke:
        variants = export_ssdlite_variants(model, args.export_dir, quantize=args.quantize, img_w=img_w, img_h=img_h)
        smoke_report = {k: {"mlmodelc": str(v["mlmodelc"]), "size_mb": v["size_mb"]} for k, v in variants.items()}
        print(json.dumps({"smoke_export": smoke_report}, indent=2))
        return 0

    val_gold_rows = [r for r in val_rows if r[2]]
    eval_val_rows = val_gold_rows if len(val_gold_rows) >= 5 else val_rows
    gold_train = sum(1 for _, _, is_gold in train_rows if is_gold)

    if args.from_checkpoint:
        ckpt = args.from_checkpoint
        model.load_state_dict(torch.load(ckpt, map_location="cpu"))
        model.eval()
        args.export_dir.mkdir(parents=True, exist_ok=True)
    else:
        # Compute per-sample distillation weights: gold 2.5x, safety rare classes 4.0x,
        # other rare classes (back/play/more) 2.5x, uncertain teacher 0.6x.
        rare_non_safety = {2, 4, 5}  # back_icon, play_pause, more_menu
        sample_weights: list[float] = []
        for img_path, lbl_path, is_gold in train_rows:
            w = 2.5 if is_gold else 1.0
            if not is_gold:
                sc_list = prelabel_scores.get(f"train/{img_path.stem}", [])
                if sc_list:
                    mean_sc = sum(sc_list) / len(sc_list)
                    if mean_sc < 0.70:
                        w *= 0.6
            _, lbls = _parse_yolo_labels(lbl_path, img_w, img_h)
            cids = {c - 1 for c in lbls}
            if cids & SAFETY_CLASS_IDS:
                w *= 4.0
            elif cids & rare_non_safety:
                w *= 2.5
            sample_weights.append(w)

        class UIIconDataset(Dataset):
            def __init__(self, rows, augment: bool):
                self.rows = rows
                self.augment = augment

            def __len__(self):
                return len(self.rows)

            def __getitem__(self, idx):
                img_path, lbl_path, _is_gold = self.rows[idx]
                with Image.open(img_path).convert("RGB") as im:
                    im = im.resize((img_w, img_h))
                    if self.augment:
                        # Mild UI-safe photometric jitter only; never flip horizontally!
                        im = ImageEnhance.Brightness(im).enhance(random.uniform(0.88, 1.12))
                        im = ImageEnhance.Contrast(im).enhance(random.uniform(0.88, 1.12))
                    boxes, labels = _parse_yolo_labels(lbl_path, img_w, img_h)
                    tensor = F.to_tensor(im)
                target = {
                    "boxes": torch.tensor(boxes, dtype=torch.float32) if boxes else torch.zeros((0, 4), dtype=torch.float32),
                    "labels": torch.tensor(labels, dtype=torch.int64) if labels else torch.zeros((0,), dtype=torch.int64),
                }
                return tensor, target

        train_ds = UIIconDataset(train_rows, augment=True)
        device = pick_torch_device()
        print(
            f"Training SSDLite-MobileNetV3-Large ({img_w}x{img_h}, min_anchor=0.04) on {len(train_rows)} train (gold={gold_train}) "
            f"/ {len(eval_val_rows)} val (gold={len(val_gold_rows)}) [device={device}, quantize={args.quantize}]"
        )
        model.to(device)
        sampler = WeightedRandomSampler(sample_weights, num_samples=len(sample_weights), replacement=True)
        loader = DataLoader(train_ds, batch_size=args.batch, sampler=sampler, collate_fn=lambda b: tuple(zip(*b)))
        optimizer = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=1e-4)
        scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=max(1, args.epochs))

        for epoch in range(1, args.epochs + 1):
            model.train()
            total_loss = 0.0
            steps = 0
            for images, targets in loader:
                imgs = [im.to(device) for im in images]
                tgts = [{k: v.to(device) for k, v in t.items()} for t in targets]
                loss_dict = model(imgs, tgts)
                loss = sum(loss_dict.values())
                optimizer.zero_grad()
                loss.backward()
                optimizer.step()
                total_loss += float(loss.item())
                steps += 1
            scheduler.step()
            if epoch == 1 or epoch % 5 == 0 or epoch == args.epochs:
                print(f"  epoch {epoch:3d}/{args.epochs} loss={total_loss / max(1, steps):.4f}")

        args.export_dir.mkdir(parents=True, exist_ok=True)
        ckpt = args.export_dir / "pg_visual_icon_ssdlite.pt"
        torch.save(model.state_dict(), ckpt)

    variants = export_ssdlite_variants(model, args.export_dir, quantize=args.quantize, img_w=img_w, img_h=img_h)
    variant_metrics = {}
    for vname, vinfo in variants.items():
        variant_metrics[vname] = evaluate_coreml_on_val(
            vinfo["mlpackage"], eval_val_rows, img_w, img_h, args.min_close_precision, args.min_close_recall, eval_conf=args.eval_conf
        )

    if args.quantize == "auto" and "fp16" in variant_metrics and "int8" in variant_metrics:
        chosen, quant_delta = choose_quantized_variant(variant_metrics["fp16"], variant_metrics["int8"])
    else:
        chosen = "int8" if args.quantize == "int8" else "fp16"
        quant_delta = {"chosen": chosen, "mode": args.quantize}

    chosen_metrics = variant_metrics[chosen]
    gate_passed = bool(chosen_metrics["close_icon_gate"]["passed"])

    summary = {
        "backend": "torchvision:ssdlite_mobilenet_v3_large_ui",
        "input_size": [img_w, img_h],
        "anchor_min_ratio": 0.04,
        "eval_conf": args.eval_conf,
        "checkpoint": str(ckpt),
        "quantize_mode": chosen,
        "quantize_delta": quant_delta,
        "variants": {k: {"size_mb": v["size_mb"], "macro_f1": variant_metrics[k]["macro_f1"], "close_icon_gate": variant_metrics[k]["close_icon_gate"]} for k, v in variants.items()},
        "gold_ratio": round((gold_train + len(val_gold_rows)) / max(1, len(train_rows) + len(val_rows)), 4),
        "eval_images": len(eval_val_rows),
        "eval_gold_images": sum(1 for r in eval_val_rows if r[2]),
        "macro_precision": chosen_metrics["macro_precision"],
        "macro_recall": chosen_metrics["macro_recall"],
        "macro_f1": chosen_metrics["macro_f1"],
        "per_class": chosen_metrics["per_class"],
        "close_icon_gate": chosen_metrics["close_icon_gate"],
    }
    (args.export_dir / "eval_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps(summary, indent=2))

    if not gate_passed and not args.skip_gate:
        print("close_icon gate NOT met; skipping final promotion (pass --skip-gate to force).", file=sys.stderr)
        return 3

    # Copy chosen variant to top-level PGVisualIconDetector.mlpackage / .mlmodelc
    for ext_key in ("mlpackage", "mlmodelc"):
        src = variants[chosen][ext_key]
        dst = args.export_dir / src.name
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(src, dst)
    print(f"Ready for Runner ({chosen}, {variants[chosen]['size_mb']} MB): {args.export_dir / 'PGVisualIconDetector.mlmodelc'}")
    if args.install_runner:
        res_dir = Path(__file__).resolve().parents[2] / "Peregrine" / "peregrine-runner" / "resources"
        res_dir.mkdir(parents=True, exist_ok=True)
        dst = res_dir / "PGVisualIconDetector.mlmodelc"
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(variants[chosen]["mlmodelc"], dst)
        print(f"Installed into Runner resources: {dst}\nNext: cd Peregrine && pod install --no-repo-update, then reinstall the Runner.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Distill, quantize (auto FP16/INT8), and export PGVisualIconDetector.")
    parser.add_argument("--backend", choices=("torchvision",), default="torchvision")
    parser.add_argument("--taxonomy", choices=("v1", "v2"), default="v1", help="Target class taxonomy (v1=7, v2=15)")
    parser.add_argument("--data", type=Path, default=Path("tools/vision/.local/dataset/dataset.yaml"))
    parser.add_argument("--epochs", type=int, default=40)
    parser.add_argument("--imgsz", type=int, default=None, help="Optional square input size override (sets both --img-w and --img-h)")
    parser.add_argument("--img-w", type=int, default=320, help="Portrait input width (default: 320)")
    parser.add_argument("--img-h", type=int, default=576, help="Portrait input height (default: 576, matches iPhone 9:16.2)")
    parser.add_argument("--eval-conf", type=float, default=0.35, help="Confidence threshold for CoreML val evaluation (matches PGVisualIconDetector)")
    parser.add_argument("--batch", type=int, default=16)
    parser.add_argument("--lr", type=float, default=1e-3)
    parser.add_argument("--quantize", choices=("auto", "fp16", "int8"), default="auto")
    parser.add_argument("--export-dir", type=Path, default=Path("tools/vision/.local/export"))
    parser.add_argument("--min-close-precision", type=float, default=0.90)
    parser.add_argument("--min-close-recall", type=float, default=0.80)
    parser.add_argument("--skip-gate", action="store_true")
    parser.add_argument("--export-untrained-smoke", action="store_true")
    parser.add_argument("--from-checkpoint", type=Path, help="Skip training and re-export/evaluate from an existing .pt checkpoint")
    parser.add_argument("--install-runner", action="store_true", help="After passing the gate, copy the chosen .mlmodelc into Peregrine/peregrine-runner/resources/ (bundled via the PGVisualModel pod resource bundle)")
    args = parser.parse_args()
    set_active_taxonomy(args.taxonomy)
    return run_torchvision_pipeline(args)


if __name__ == "__main__":
    raise SystemExit(main())
