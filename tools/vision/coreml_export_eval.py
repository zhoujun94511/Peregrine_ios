"""CoreML export, NMS wrapping, letterbox geometry, and gold-set evaluation helpers extracted from train_unified_detector.py."""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
from pathlib import Path

_SCRIPT_DIR = Path(__file__).resolve().parent
if str(_SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPT_DIR))

from taxonomy import get_classes  # noqa: E402
from train_icon_detector import box_iou, dir_size_mb  # noqa: E402

ACTIVE_TAXONOMY = "v2"
CANONICAL_CLASSES = get_classes("v2")



def letterbox_params(src_w: int, src_h: int, dst_w: int, dst_h: int) -> tuple[float, int, int, int, int]:
    """Compute aspect-preserving centered letterbox geometry ``(scale, pad_x, pad_y, draw_w, draw_h)``."""
    sw, sh = max(1, int(src_w)), max(1, int(src_h))
    dw, dh = max(1, int(dst_w)), max(1, int(dst_h))
    scale = min(dw / float(sw), dh / float(sh))
    draw_w = max(1, int(round(sw * scale)))
    draw_h = max(1, int(round(sh * scale)))
    pad_x = (dw - draw_w) // 2
    pad_y = (dh - draw_h) // 2
    return scale, pad_x, pad_y, draw_w, draw_h


def letterbox_pil(im, dst_w: int, dst_h: int, fill: tuple[int, int, int] = (114, 114, 114)):
    """Resize PIL RGB image preserving aspect ratio onto a centered gray canvas."""
    from PIL import Image  # type: ignore

    sw, sh = im.size
    _scale, pad_x, pad_y, draw_w, draw_h = letterbox_params(sw, sh, dst_w, dst_h)
    canvas = Image.new("RGB", (dst_w, dst_h), fill)
    resized = im if (sw, sh) == (draw_w, draw_h) else im.resize((draw_w, draw_h))
    canvas.paste(resized, (pad_x, pad_y))
    return canvas


def unletterbox_norm_box(
    nb: list[float],
    src_w: int,
    src_h: int,
    dst_w: int,
    dst_h: int,
) -> list[float]:
    """Map normalized ``[x1, y1, x2, y2]`` from letterboxed canvas back to original image ``[0, 1]``."""
    _scale, pad_x, pad_y, draw_w, draw_h = letterbox_params(src_w, src_h, dst_w, dst_h)
    span_w = draw_w / float(max(1, dst_w))
    span_h = draw_h / float(max(1, dst_h))
    npx = pad_x / float(max(1, dst_w))
    npy = pad_y / float(max(1, dst_h))
    x1 = max(0.0, min(1.0, (nb[0] - npx) / max(1e-6, span_w)))
    y1 = max(0.0, min(1.0, (nb[1] - npy) / max(1e-6, span_h)))
    x2 = max(0.0, min(1.0, (nb[2] - npx) / max(1e-6, span_w)))
    y2 = max(0.0, min(1.0, (nb[3] - npy) / max(1e-6, span_h)))
    return [x1, y1, x2, y2]


def _parse_yolo_labels(
    lbl_path: Path,
    width: int,
    height: int,
    *,
    letterbox: bool = False,
    src_size: tuple[int, int] | None = None,
) -> tuple[list[list[float]], list[int]]:
    boxes: list[list[float]] = []
    labels: list[int] = []
    if not lbl_path.exists():
        return boxes, labels
    if letterbox and src_size is not None:
        _scale, pad_x, pad_y, draw_w, draw_h = letterbox_params(src_size[0], src_size[1], width, height)
    else:
        pad_x, pad_y, draw_w, draw_h = 0, 0, width, height
    for raw in lbl_path.read_text(encoding="utf-8").splitlines():
        parts = raw.strip().split()
        if len(parts) < 5:
            continue
        cid = int(parts[0])
        if cid < 0 or cid >= len(CANONICAL_CLASSES):
            continue
        cx, cy, bw, bh = [float(x) for x in parts[1:5]]
        x1 = max(0.0, pad_x + (cx - bw * 0.5) * draw_w)
        y1 = max(0.0, pad_y + (cy - bh * 0.5) * draw_h)
        x2 = min(float(width), pad_x + (cx + bw * 0.5) * draw_w)
        y2 = min(float(height), pad_y + (cy + bh * 0.5) * draw_h)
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
    *,
    letterbox: bool = False,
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
    pipeline.spec.description.metadata.userDefined["preprocess"] = "letterbox" if letterbox else "scale_fill"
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
    letterbox: bool = False,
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
            letterbox=letterbox,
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
            letterbox=letterbox,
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
    letterbox: bool = False,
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
            src_w, src_h = im.size
            resized = letterbox_pil(im, img_w, img_h) if letterbox else im.resize((img_w, img_h))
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
                    nb = [cx - bw * 0.5, cy - bh * 0.5, cx + bw * 0.5, cy + bh * 0.5]
                    if letterbox:
                        nb = unletterbox_norm_box(nb, src_w, src_h, img_w, img_h)
                        if nb[2] <= nb[0] or nb[3] <= nb[1]:
                            continue
                    dets.append((best_cls, best_score, nb))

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


parse_yolo_labels = _parse_yolo_labels
wrap_raw_ml_with_nms = _wrap_raw_ml_with_nms
